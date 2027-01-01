import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:http/http.dart' as http;

import '../app_version.dart';
import '../library/app_release.dart' as app_release;
import 'business_core.dart';
import 'network_router.dart';
import 'profile_store.dart';
import 'rust_core.dart';
import 'rust_http.dart';

/// 检查更新过程中的可预期错误（网络、限流、缺少资产等）。
class UpdateException implements Exception {
  UpdateException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// 更新资产对应的平台分支。
enum UpdatePlatform { android, windows, linux, other }

/// Linux deb 安装分支的结果。
enum LinuxDebInstallOutcome {
  /// 系统包管理器返回成功，更新已安装。
  installed,

  /// 无法自动安装，已用 xdg-open 打开 deb 或所在目录，等待用户手动确认。
  manualOpened,

  /// xdg-open 也不可用，界面需提示用户手动打开下载文件。
  manualPath,
}

/// GitHub Release 里的一个附件。
class UpdateAsset {
  const UpdateAsset({
    required this.name,
    required this.url,
    required this.size,
    this.digest,
  });

  final String name;
  final String url;
  final int size;

  /// GitHub 提供的资产摘要，形如 `sha256:<64 位十六进制>`。
  final String? digest;

  String get sizeText {
    final env = BusinessCore.instance
        .command('storage', 'updateAssetSizeText', {'size': size});
    if (env['ok'] != true) {
      throw StateError('storage.updateAssetSizeText 失败：${env['error']}');
    }
    return (Map<String, dynamic>.from(env['result'] as Map))['text'] as String;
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

  List<Map<String, dynamic>> get _assetMaps => assets
      .map((a) => <String, dynamic>{
            'name': a.name,
            'url': a.url,
            'size': a.size,
            'digest': a.digest,
          })
      .toList();

  UpdateAsset? _select(String action, Map<String, dynamic> payload) {
    final env = BusinessCore.instance.command('storage', action, {
      ...payload,
      'assets': _assetMaps,
    });
    if (env['ok'] != true) {
      throw StateError('storage.$action 失败：${env['error']}');
    }
    final raw = (Map<String, dynamic>.from(env['result'] as Map))['asset'];
    if (raw is! Map) return null;
    final m = Map<String, dynamic>.from(raw);
    return UpdateAsset(
      name: m['name'] as String? ?? '',
      url: m['url'] as String? ?? '',
      size: (m['size'] as num?)?.toInt() ?? 0,
      digest: m['digest'] as String?,
    );
  }

  /// 静默安装包（Inno Setup，支持 /SILENT /CLOSEAPPLICATIONS）。
  UpdateAsset? get setup => _select('updateAssetKind', {'kind': 'setup'});

  /// 便携包，安装包缺失时的退路；兼容旧版 music-win64 命名。
  UpdateAsset? get portable => _select('updateAssetKind', {'kind': 'portable'});

  /// Android 安装包（arm64 APK）。
  UpdateAsset? get androidApk => _select('updateAssetKind', {'kind': 'androidApk'});

  /// Linux 安装包（amd64 deb）。
  UpdateAsset? get linuxDeb => _select('updateAssetKind', {'kind': 'linuxDeb'});

  /// 校验用的 SHA256SUMS.txt。
  UpdateAsset? get sums => _select('updateAssetKind', {'kind': 'sums'});

  /// 按平台明确选择更新资产，Linux 永远不会选到 Windows exe/zip。
  UpdateAsset? assetFor(UpdatePlatform platform) =>
      _select('updateSelectAsset', {'platform': platform.name});

  /// 当前运行平台对应的更新资产。
  UpdateAsset? get currentAsset => assetFor(UpdateInfo.currentPlatform);

  static UpdatePlatform get currentPlatform {
    if (Platform.isAndroid) return UpdatePlatform.android;
    if (Platform.isLinux) return UpdatePlatform.linux;
    if (Platform.isWindows) return UpdatePlatform.windows;
    return UpdatePlatform.other;
  }

}

/// 基于 GitHub Releases 的更新检查（无自建服务端）。
///
/// 约定：Release tag 为 `v<完整 CalVer>`，如 `v2026.12.13.3`；
/// 版本比较用四段数字逐段比，跨天自然递增，无需额外通道配置。
class UpdateService {
  UpdateService._();

  /// 仅测试用构造：无状态实例供测试子类覆写网络与安装行为。
  UpdateService.forTesting();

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
    UpdatePlatform? platform,
  }) async {
    final target = platform ?? UpdateInfo.currentPlatform;
    try {
      final resp = await NetworkRouter.instance.get(
        Uri.parse('$releasesApi?per_page=50'),
        purpose: NetworkPurpose.github,
        headers: {
          'Accept': 'application/vnd.github+json',
          'X-GitHub-Api-Version': '2022-11-28',
          'User-Agent': '$_ua/${AppVersion.full}',
        },
        timeout: timeout,
      );

      if (resp.statusCode == 404) {
        throw UpdateException('仓库还没有发布版本');
      }
      if (resp.statusCode == 403) {
        throw UpdateException('GitHub 接口限流，请稍后再试');
      }
      if (resp.statusCode != 200) {
        throw UpdateException('GitHub 返回 HTTP ${resp.statusCode}');
      }

      final body = utf8.decode(resp.bodyBytes, allowMalformed: true);
      final env = BusinessCore.instance.command('storage', 'updateParseLatest', {
        'body': body,
        'platform': target.name,
        'includeDebug': channel == 'beta',
        'defaultPageUrl': releasesUrl,
      });
      if (env['ok'] != true) {
        throw UpdateException('解析版本信息失败');
      }
      final result = Map<String, dynamic>.from(env['result'] as Map);
      final raw = result['info'];
      if (raw is! Map) return null;
      final map = Map<String, dynamic>.from(raw);
      final rawTag = (map['tag'] ?? '').toString();
      final assets = <UpdateAsset>[];
      for (final a in (map['assets'] as List? ?? const []).whereType<Map>()) {
        assets.add(UpdateAsset(
          name: (a['name'] ?? '').toString(),
          url: (a['url'] ?? '').toString(),
          size: (a['size'] as num?)?.toInt() ?? 0,
          digest: a['digest'] is String ? a['digest'] as String : null,
        ));
      }
      final publishedMs = (map['publishedAtMs'] as num?)?.toInt();
      final published = publishedMs == null
          ? null
          : DateTime.fromMillisecondsSinceEpoch(publishedMs, isUtc: true)
              .toLocal();
      return UpdateInfo(
        tag: rawTag,
        version: (map['version'] ?? normalize(rawTag)).toString(),
        title: (map['title'] ?? rawTag).toString(),
        notes: (map['notes'] ?? '').toString(),
        pageUrl: (map['pageUrl'] ?? releasesUrl).toString(),
        publishedAt: published,
        assets: assets,
      );
    } on TimeoutException {
      throw UpdateException(NetworkRouter.networkErrorMessage);
    } on SocketException {
      throw UpdateException(NetworkRouter.networkErrorMessage);
    } on HandshakeException {
      throw UpdateException(NetworkRouter.networkErrorMessage);
    } on HttpException {
      throw UpdateException(NetworkRouter.networkErrorMessage);
    } on http.ClientException {
      throw UpdateException(NetworkRouter.networkErrorMessage);
    }
  }

  /// 判断一条 Release 是否包含 [platform] 可用的资产。
  ///
  /// Linux 只认 `Music-Linux-<版本>-amd64.deb`（兼容旧小写 `music-linux-...-amd64.deb`），
  /// 不把 Linux 便携 tar.gz 或其它 `.deb` 当作应用内更新包；
  /// Windows 认 `Music-Setup` exe 或 `Music-Portable` zip（兼容旧 `music-win64` zip）；
  /// Android 认 `Music-Android*.apk`。其它平台不匹配任何资产。
  static bool releaseHasPlatformAsset(
      dynamic release, UpdatePlatform platform) {
    if (release is! Map) return false;
    final env = BusinessCore.instance.command('storage', 'updateReleaseHasPlatform', {
      'release': Map<String, dynamic>.from(release),
      'platform': platform.name,
    });
    if (env['ok'] != true) {
      throw StateError('storage.updateReleaseHasPlatform 失败：${env['error']}');
    }
    return (Map<String, dynamic>.from(env['result'] as Map))['has'] == true;
  }

  /// 从 GitHub `/releases` 原始列表里选出当前 [platform] 可用的最高版本。
  static Map<String, dynamic>? pickLatestReleaseForPlatform(
    List<dynamic> rawList,
    UpdatePlatform platform, {
    bool includeDebug = false,
  }) {
    final env = BusinessCore.instance.command('storage', 'updatePickForPlatform', {
      'list': rawList,
      'platform': platform.name,
      'includeDebug': includeDebug,
    });
    if (env['ok'] != true) {
      throw StateError('storage.updatePickForPlatform 失败：${env['error']}');
    }
    final release = (Map<String, dynamic>.from(env['result'] as Map))['release'];
    return release is Map ? Map<String, dynamic>.from(release) : null;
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

  /// 下载到 `<数据根>\update\`，逐条线路尝试并校验 SHA-256。
  ///
  /// [info] 用于在资产没有 digest 时读取 `SHA256SUMS.txt` 获取期望摘要。
  /// 每条线路下载完成立即校验；校验失败或可重试网络错误会切换下一线路，
  /// 所有线路均失败时给出简洁错误，不会跳过校验。
  Future<File> download(
    UpdateAsset asset, {
    UpdateInfo? info,
    String? expectedSha256,
    void Function(int received, int total)? onProgress,
    Duration timeout = const Duration(minutes: 10),
  }) async {
    final root = ProfileStore.instance.rootPath;
    final prepared = BusinessCore.instance.command('storage',
        'updatePrepareDownload', {'root': root, 'assetName': asset.name});
    final prepResult = prepared['result'];
    if (prepared['ok'] != true || prepResult is! Map) {
      throw UpdateException('无法准备更新下载目录：${prepared['error']}');
    }
    final targetPath = prepResult['path'].toString();
    final target = File(targetPath);

    final expected =
        (expectedSha256 ?? _sha256FromDigest(asset.digest) ?? await _fetchSumsSha256(asset, info))
            ?.trim()
            .toLowerCase();
    if (expected == null || expected.isEmpty) {
      throw UpdateException('缺少安装包校验信息，无法继续下载');
    }

    try {
      return await NetworkRouter.instance.runWithRustGithubRoutes<File>(
        uri: Uri.parse(asset.url),
        action: (routeUri) async {
          final id = await rustHttpSubmitDownload({
            'url': routeUri.toString(),
            'finalPath': targetPath,
            'replaceExisting': true,
            'headers': {'User-Agent': '$_ua/${AppVersion.full}'},
            'connectMs': timeout.inMilliseconds,
            'responseMs': timeout.inMilliseconds,
            'readMs': timeout.inMilliseconds,
            'timeoutMs': timeout.inMilliseconds,
            'fallbackSize': asset.size,
          });
          rustHttpRegisterProgress(
              id, (received, total) => onProgress?.call(received, total));
          Map<String, dynamic> result;
          try {
            result = await rustHttpWaitJob(id);
          } finally {
            rustHttpUnregisterProgress(id);
          }
          if (result['ok'] != true) {
            final status = (result['statusCode'] as num?)?.toInt();
            if (status != null) {
              _removePath(targetPath);
              throw RouteAttemptException(
                '下载失败：HTTP $status',
                statusCode: status,
                retryable: NetworkRouter.isRetryableStatus(status),
              );
            }
            _removePath(targetPath);
            throw RouteAttemptException(
              result['message']?.toString() ?? NetworkRouter.networkErrorMessage,
              retryable: true,
            );
          }
          final actual = (await _fileSha256Async(targetPath)) ?? '';
          if (actual != expected) {
            _removePath(targetPath);
            throw RouteAttemptException(
              '安装包校验失败',
              retryable: true,
              checksumFailure: true,
            );
          }
          return target;
        },
      );
    } catch (e) {
      if (e is UpdateException) rethrow;
      if (e is RouteAttemptException) {
        if (e.checksumFailure) {
          throw UpdateException('安装包校验失败，已中止\n请到 Release 页手动下载');
        }
        if (e.statusCode != null) {
          if (NetworkRouter.isRetryableStatus(e.statusCode!)) {
            throw UpdateException(NetworkRouter.networkErrorMessage);
          }
          throw UpdateException('下载失败：HTTP ${e.statusCode}');
        }
        throw UpdateException(NetworkRouter.networkErrorMessage);
      }
      if (NetworkRouter.isNetworkError(e)) {
        throw UpdateException(NetworkRouter.networkErrorMessage);
      }
      throw UpdateException('下载中断：$e');
    }
  }

  static String? _sha256FromDigest(String? digest) {
    final env = BusinessCore.instance.command('storage', 'updateSha256FromDigest', {
      'digest': digest ?? '',
    });
    if (env['ok'] != true) return null;
    final value = (Map<String, dynamic>.from(env['result'] as Map))['sha256'];
    return value is String ? value : null;
  }

  static String? parseSha256SumsEntry(String text, String fileName) {
    final env = BusinessCore.instance.command('storage', 'updateParseSumsEntry', {
      'text': text,
      'fileName': fileName,
    });
    if (env['ok'] != true) {
      throw StateError('storage.updateParseSumsEntry 失败：${env['error']}');
    }
    final value = (Map<String, dynamic>.from(env['result'] as Map))['sha256'];
    return value is String ? value : null;
  }

  Future<String?> _fetchSumsSha256(UpdateAsset asset, UpdateInfo? info) async {
    final sums = info?.sums;
    if (sums == null) return null;
    try {
      final resp = await NetworkRouter.instance.get(
        Uri.parse(sums.url),
        purpose: NetworkPurpose.github,
        headers: {
          'User-Agent': '$_ua/${AppVersion.full}',
        },
        timeout: const Duration(seconds: 15),
      );
      if (resp.statusCode != 200) return null;
      return parseSha256SumsEntry(
          utf8.decode(resp.bodyBytes, allowMalformed: true), asset.name);
    } catch (_) {
      return null;
    }
  }

  /// 拉取 SHA256SUMS.txt 并校验；文件缺失或无该条目时返回 null（不阻断，
  /// 下载阶段已按资产 digest 或 SHA256SUMS 完成强制校验）。
  Future<bool?> verifyChecksum(File file, UpdateInfo info) async {
    final sums = info.sums;
    if (sums == null) return null;
    try {
      final resp = await NetworkRouter.instance.get(
        Uri.parse(sums.url),
        purpose: NetworkPurpose.github,
        headers: {
          'User-Agent': '$_ua/${AppVersion.full}',
        },
        timeout: const Duration(seconds: 15),
      );
      if (resp.statusCode != 200) return null;
      final text = utf8.decode(resp.bodyBytes, allowMalformed: true);
      final hashOut = await _fileSha256InfoAsync(file.path);
      if (hashOut == null) return null;
      final name = (hashOut['name'] as String).toLowerCase();
      final expect = parseSha256SumsEntry(text, name);
      if (expect == null) return null;
      final actual = hashOut['sha256'] as String;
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

  /// Linux 安装分支：优先用系统包管理器安装已校验的 deb。
  ///
  /// 依次尝试 `pkexec apt-get/apt install -y <deb>`、`pkexec dpkg -i <deb>`；
  /// 没有 pkexec、缺少包管理器或安装失败时，用 `xdg-open` 打开 deb 或所在目录，
  /// 提示用户手动确认安装。不会调用 Windows 的 Inno 参数 / explorer.exe，
  /// 也不会让应用退出。
  Future<LinuxDebInstallOutcome> installLinuxDeb(File deb) async {
    final pkexec = _which('pkexec');
    if (pkexec != null) {
      final apt = _which('apt-get') ?? _which('apt');
      final dpkg = _which('dpkg');
      List<String>? args;
      if (apt != null) {
        args = [apt, 'install', '-y', deb.path];
      } else if (dpkg != null) {
        args = [dpkg, '-i', deb.path];
      }
      if (args != null) {
        try {
          final result = await Process.run(pkexec, args);
          if (result.exitCode == 0) {
            return LinuxDebInstallOutcome.installed;
          }
        } catch (_) {
          // 包管理器失败或用户取消授权：继续走手动安装提示。
        }
      }
    }
    if (await _openWithXdg(deb.path)) {
      return LinuxDebInstallOutcome.manualOpened;
    }
    if (await _openWithXdg(deb.parent.path)) {
      return LinuxDebInstallOutcome.manualOpened;
    }
    return LinuxDebInstallOutcome.manualPath;
  }

  Future<bool> _openWithXdg(String target) async {
    final xdg = _which('xdg-open');
    if (xdg == null) return false;
    try {
      await Process.start(xdg, [target], mode: ProcessStartMode.detached);
      return true;
    } catch (_) {
      return false;
    }
  }

  String? _which(String name) {
    final env = BusinessCore.instance.command('storage', 'updateWhich', {
      'name': name,
      'pathEnv': Platform.environment['PATH'] ?? '',
      'separator': ':',
      'pathSeparator': Platform.pathSeparator,
      'fallbacks': const [
        '/usr/bin',
        '/bin',
        '/usr/sbin',
        '/sbin',
        '/usr/local/bin',
      ],
    });
    if (env['ok'] != true) return null;
    final value = (Map<String, dynamic>.from(env['result'] as Map))['path'];
    return value is String ? value : null;
  }

  static void _removePath(String path) {
    BusinessCore.instance.command('platform', 'fileRemove', {'path': path});
  }

  static Future<Map<String, dynamic>?> _fileSha256InfoAsync(String path) {
    return Isolate.run(() {
      final env = RustCore.coreCommand('storage', 'fileSha256', {'path': path});
      final result = env['result'];
      if (env['ok'] != true || result is! Map) return null;
      return {
        'sha256': result['sha256']?.toString() ?? '',
        'name': result['name']?.toString() ?? '',
      };
    });
  }

  static Future<String?> _fileSha256Async(String path) async {
    final info = await _fileSha256InfoAsync(path);
    return info?['sha256'] as String?;
  }
}
