import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;

import '../app_version.dart';
import '../library/app_release.dart' as app_release;
import 'profile_store.dart';

/// 检查更新过程中的可预期错误（网络、限流、缺少资产等）。
class UpdateException implements Exception {
  UpdateException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// GitHub Release 里的一个附件。
class UpdateAsset {
  const UpdateAsset(
      {required this.name, required this.url, required this.size});
  final String name;
  final String url;
  final int size;

  String get sizeText {
    if (size <= 0) return '';
    final mb = size / 1024 / 1024;
    return mb >= 1
        ? '${mb.toStringAsFixed(1)} MB'
        : '${(size / 1024).round()} KB';
  }
}

/// 一次版本检查的结果。
class UpdateInfo {
  const UpdateInfo({
    required this.tag,
    required this.version,
    required this.title,
    required this.notes,
    required this.pageUrl,
    required this.publishedAt,
    required this.assets,
  });

  final String tag;
  final String version; // 去掉 v 前缀的 CalVer，如 2026.12.13.3
  final String title;
  final String notes;
  final String pageUrl;
  final DateTime? publishedAt;
  final List<UpdateAsset> assets;

  /// 静默安装包（Inno Setup，支持 /SILENT /CLOSEAPPLICATIONS）。
  UpdateAsset? get setup => _pick('music-setup');

  /// 便携包，安装包缺失时的退路。
  UpdateAsset? get portable => _pick('music-win64');

  /// Android 安装包（arm64 APK）。
  UpdateAsset? get androidApk {
    for (final a in assets) {
      final n = a.name.toLowerCase();
      if (n.startsWith('music-android') && n.endsWith('.apk')) return a;
    }
    return null;
  }

  /// 校验用的 SHA256SUMS.txt。
  UpdateAsset? get sums => _pick('sha256sums');

  UpdateAsset? _pick(String prefix) {
    final p = prefix.toLowerCase();
    for (final a in assets) {
      if (a.name.toLowerCase().startsWith(p)) return a;
    }
    return null;
  }
}

/// 基于 GitHub Releases 的更新检查（无自建服务端）。
///
/// 约定：Release tag 为 `v<完整 CalVer>`，如 `v2026.12.13.3`；
/// 版本比较用四段数字逐段比，跨天自然递增，无需额外通道配置。
class UpdateService {
  UpdateService._();
  static final UpdateService instance = UpdateService._();

  static const String owner = 'ciaotanjiajun';
  static const String repo = 'Music';

  /// **续67**：读发布列表而不是 `/releases/latest`——同一仓库里还发插件
  /// （tag 形如 `demo-v2026.01.01`），`latest` 可能给回一条插件发布。
  /// 这里只认 `v<CalVer>` 形状的 tag（见 `isAppReleaseTag`）。
  static String get releasesApi =>
      'https://api.github.com/repos/$owner/$repo/releases';
  static String get repoUrl => 'https://github.com/$owner/$repo';
  static String get releasesUrl => '$repoUrl/releases';

  static const String _ua = 'Music-Desktop';

  /// 拉取当前渠道最新的可用版本。
  ///
  /// [channel] 为 `stable` 时只接收正式 Release；为 `beta` 时同时接收
  /// Pre-release（测试版 tag `vYYYY.MM.DD.N`，如 `.1` `.2`）。默认稳定版。
  /// 失败抛 [UpdateException]，调用方自行决定是否提示。
  Future<UpdateInfo?> fetchLatest({
    String channel = 'stable',
    Duration timeout = const Duration(seconds: 8),
  }) async {
    final client = http.Client();
    try {
      final resp = await client.get(
        Uri.parse('$releasesApi?per_page=50'),
        headers: {
          'Accept': 'application/vnd.github+json',
          'X-GitHub-Api-Version': '2022-11-28',
          'User-Agent': '$_ua/${AppVersion.full}',
        },
      ).timeout(timeout);

      if (resp.statusCode == 404) {
        throw UpdateException('仓库还没有发布版本');
      }
      if (resp.statusCode == 403) {
        throw UpdateException('GitHub 接口限流，请稍后再试');
      }
      if (resp.statusCode != 200) {
        throw UpdateException('GitHub 返回 HTTP ${resp.statusCode}');
      }

      final rawList = jsonDecode(utf8.decode(resp.bodyBytes));
      final list = rawList is List ? rawList : const <dynamic>[];
      // 按当前平台筛选出带对应安装包的发布：同一仓库可能先发 Android-only 版本，
      // Windows 客户端不应被提示去下载一个没有桌面安装包的版本，反之亦然。
      final compatible = list.where((e) {
        if (e is! Map) return false;
        final assets = e['assets'];
        if (assets is! List) return false;
        bool has(String prefix, String suffix) => assets.any((a) {
              if (a is! Map) return false;
              final name = ((a['name'] ?? '') as String).toLowerCase();
              return name.startsWith(prefix) && name.endsWith(suffix);
            });
        if (Platform.isAndroid) return has('music-android', '.apk');
        if (Platform.isWindows) {
          return has('music-setup', '.exe') || has('music-win64', '.zip');
        }
        // Linux / macOS 暂无发布资产：不把其它平台的安装包当成更新，避免误报新版本。
        return false;
      }).toList();
      // **续81**：不取第一条，扫描全部并按版本号取最大——GitHub 列表在两位数
      // 构建号（.10 vs .9）下不按版本排序，取第一条会漏掉真正最新版。
      // **续96**：双通道口径——正式版只认 `vYYYY.MM.DD`（非 prerelease）；
      // 测试版渠道额外认 `vYYYY.MM.DD.N`（GitHub 上标 prerelease 的预发布通道，N = 当天第 N 版）。
      final map = app_release.pickLatestAppRelease(
        compatible,
        includeDebug: channel == 'beta',
      );
      if (map == null) {
        // 仓库里有正式版，但还没有当前平台的安装包：不向用户虚报新版本。
        return null;
      }

      final rawTag = (map['tag_name'] as String?) ?? '';
      final assets = <UpdateAsset>[];
      for (final a in (map['assets'] as List<dynamic>? ?? const [])) {
        final m = a as Map<String, dynamic>;
        assets.add(UpdateAsset(
          name: (m['name'] as String?) ?? '',
          url: (m['browser_download_url'] as String?) ?? '',
          size: (m['size'] as num?)?.toInt() ?? 0,
        ));
      }

      DateTime? published;
      final p = map['published_at'] as String?;
      if (p != null) published = DateTime.tryParse(p)?.toLocal();

      return UpdateInfo(
        tag: rawTag,
        version: normalize(rawTag),
        title: (map['name'] as String?)?.trim().isNotEmpty == true
            ? map['name'] as String
            : rawTag,
        notes: (map['body'] as String?) ?? '',
        pageUrl: (map['html_url'] as String?) ?? releasesUrl,
        publishedAt: published,
        assets: assets,
      );
    } on TimeoutException {
      throw UpdateException('连接 GitHub 超时');
    } on SocketException catch (e) {
      throw UpdateException('网络不可用：${e.message}');
    } finally {
      client.close();
    }
  }

  /// `v2026.12.13.3` → `2026.12.13.3`（实现见纯 Dart 的 [app_release]）。
  static String normalize(String raw) => app_release.normalizeAppTag(raw);

  /// 主程序发布的 tag 形状：正式版 `vYYYY.MM.DD` 或 debug 版 `vYYYY.MM.DD.N`。
  ///
  /// 与 `framework\plugin\plugin_release.dart` 的 `isAppReleaseTag` 同一条判据；
  /// 这里留一份是因为 `update_service.dart` 不依赖插件层。
  static bool isAppReleaseTag(String tag) => app_release.isAppReleaseTag(tag);

  /// 四段 CalVer 逐段数字比较：>0 表示 [remote] 更新。
  static int compare(String remote, String local) =>
      app_release.compareAppVersions(remote, local);

  static bool isNewer(String remote, String local) =>
      app_release.isNewerAppVersion(remote, local);

  /// 下载到 `<数据根>\update\`，边下边算 SHA-256。
  Future<File> download(
    UpdateAsset asset, {
    void Function(int received, int total)? onProgress,
    Duration timeout = const Duration(minutes: 10),
  }) async {
    final dirPath = _join(
        ProfileStore.instance.rootPath.isNotEmpty
            ? ProfileStore.instance.rootPath
            : Directory.systemTemp.path,
        'update');
    final dir = Directory(dirPath);
    if (!dir.existsSync()) dir.createSync(recursive: true);

    final target = File(_join(dirPath, asset.name));
    if (target.existsSync()) target.deleteSync();

    final client = http.Client();
    final sink = target.openWrite();
    try {
      final req = http.Request('GET', Uri.parse(asset.url));
      req.headers['User-Agent'] = '$_ua/${AppVersion.full}';
      final resp = await client.send(req).timeout(timeout);
      if (resp.statusCode != 200) {
        throw UpdateException('下载失败：HTTP ${resp.statusCode}');
      }
      final total = resp.contentLength ?? asset.size;
      var received = 0;
      await for (final chunk in resp.stream.timeout(timeout)) {
        sink.add(chunk);
        received += chunk.length;
        onProgress?.call(received, total);
      }
      await sink.flush();
      await sink.close();
      return target;
    } catch (e) {
      await sink.close();
      if (target.existsSync()) {
        try {
          target.deleteSync();
        } catch (_) {}
      }
      if (e is UpdateException) rethrow;
      throw UpdateException('下载中断：$e');
    } finally {
      client.close();
    }
  }

  /// 拉取 SHA256SUMS.txt 并校验；文件缺失或无该条目时返回 null（不阻断）。
  Future<bool?> verifyChecksum(File file, UpdateInfo info) async {
    final sums = info.sums;
    if (sums == null) return null;
    try {
      final resp = await http.get(
        Uri.parse(sums.url),
        headers: {
          'User-Agent': '$_ua/${AppVersion.full}',
        },
      ).timeout(const Duration(seconds: 15));
      if (resp.statusCode != 200) return null;
      final text = utf8.decode(resp.bodyBytes);
      final name = file.uri.pathSegments.last.toLowerCase();
      String? expect;
      for (final line in const LineSplitter().convert(text)) {
        final t = line.trim();
        if (t.isEmpty) continue;
        final sp = t.split(RegExp(r'\s+\*?'));
        if (sp.length < 2) continue;
        if (sp.last.toLowerCase() == name) {
          expect = sp.first.toLowerCase();
          break;
        }
      }
      if (expect == null) return null;
      final actual = (await sha256.bind(file.openRead()).first).toString();
      return actual.toLowerCase() == expect;
    } catch (_) {
      return null;
    }
  }

  /// 启动安装器。Inno Setup 参数：静默 + 关闭占用应用 + 装完重启。
  ///
  /// **续68**：返回启动的 [Process] 并允许覆盖参数 / 启动模式——给
  /// `tool\verify_app_update_live.dart` 做真实端到端（`/VERYSILENT` + 等退出码）用；
  /// 设置页调用不带参数，行为与之前完全一致（detached，不等安装结束）。
  Future<Process> launchInstaller(
    File setup, {
    List<String> args = const [
      '/SILENT',
      '/CLOSEAPPLICATIONS',
      '/RESTARTAPPLICATIONS',
    ],
    ProcessStartMode mode = ProcessStartMode.detached,
  }) {
    return Process.start(setup.path, args, mode: mode);
  }

  static String _join(String a, String b) => a.endsWith(r'\') || a.endsWith('/')
      ? '$a$b'
      : '$a${Platform.pathSeparator}$b';
}
