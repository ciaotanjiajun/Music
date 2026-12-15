import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;

import '../../app_version.dart';
import '../../services/profile_store.dart';
import '../ipc/json_rpc.dart';
import '../platform/platform_facts.dart';
import '../source/music_source.dart';
import 'plugin_manifest.dart';
import 'plugin_process.dart';

/// 一个已发现插件的宿主条目。
class PluginEntry {
  PluginEntry(this.manifest);

  final PluginManifest manifest;
  PluginProcess? process;
  PluginMusicSource? source;
  PluginState state = PluginState.discovered;
  String? error;
  String? availableUpdate; // 远端最新版本（仅检查过才有）

  String get id => manifest.id;

  bool get enabled =>
      ProfileStore.instance.getBool('plugin.${manifest.id}.enabled') ?? true;
}

/// 插件宿主：发现、安装、启停、更新。
///
/// 目录约定（全部位于用户数据根下，见 ProfileStore）：
/// ```text
/// <数据根>\plugins\<id>\manifest.json     已安装（解压后）
/// <数据根>\plugins\<id>.plugin.zip         安装包（放进来即可在插件页安装）
/// <数据根>\plugins\.tmp_<ms>\              安装中的临时解压目录（成功后删除）
/// <数据根>\<id>\                           插件私有数据（登录态等，卸载时可一并清除）
/// <数据根>\logs\plugins.log                所有插件 stderr
/// ```
/// 禁用不搬目录：只写 `plugin.<id>.enabled=false` 并停止进程，文件留在原处。
class PluginHost {
  PluginHost._();
  static final PluginHost instance = PluginHost._();

  static const String _pluginsDirName = 'plugins';

  final Map<String, PluginEntry> _entries = {};
  final StreamController<List<PluginEntry>> _changes =
      StreamController<List<PluginEntry>>.broadcast();
  final List<PluginEntry> _order = [];

  Stream<List<PluginEntry>> get changes => _changes.stream;

  List<PluginEntry> get entries => List.unmodifiable(_order);

  List<PluginEntry> get ready =>
      [for (final e in _order) if (e.state == PluginState.ready) e];

  /// 当前激活的在线源（第一个 ready 的插件）；没有就是 null，界面走"未安装插件"分支。
  PluginMusicSource? get active =>
      ready.isEmpty ? null : ready.first.source;

  /// 取指定 id 的已就绪插件进程。
  ///
  /// 主程序用它把「在线源」的业务请求整体转发给插件（见 NcmApi.attach），
  /// 插件缺席或未就绪时返回 null，调用方回退到内置实现。
  PluginProcess? processOf(String id) {
    final e = _entries[id];
    if (e == null || e.state != PluginState.ready) return null;
    return e.process;
  }

  String get pluginsDir =>
      '${ProfileStore.instance.rootPath}${Platform.pathSeparator}$_pluginsDirName';

  File get _logFile {
    final dir = Directory('${ProfileStore.instance.rootPath}${Platform.pathSeparator}logs');
    if (!dir.existsSync()) dir.createSync(recursive: true);
    return File('${dir.path}${Platform.pathSeparator}plugins.log');
  }

  void _log(String line) {
    try {
      final ts = DateTime.now().toIso8601String();
      _logFile.writeAsStringSync('$ts\t$line\n', mode: FileMode.append, flush: false);
    } catch (_) {
      // 日志失败不影响主流程。
    }
  }

  /// 扫描插件目录，注册清单；不自动启动。
  ///
  /// **必须复用仍在运行的条目**：早期实现无条件 `_entries.clear()`，
  /// 把 `PluginEntry.process` 句柄连同登记一起丢掉，插件进程却还在跑，
  /// 于是 ①再点刷新会重复拉起一份进程 ②卸载时拿不到句柄、文件被占用删不掉（errno=5）。
  Future<void> scan() async {
    final previous = Map<String, PluginEntry>.from(_entries);
    _entries.clear();
    _order.clear();
    final dir = Directory(pluginsDir);
    if (!dir.existsSync()) {
      dir.createSync(recursive: true);
      _emit();
      return;
    }

    for (final sub in dir.listSync(followLinks: false)) {
      if (sub is! Directory) continue;
      final manifestFile = File('${sub.path}${Platform.pathSeparator}manifest.json');
      if (!manifestFile.existsSync()) continue;
      final manifest = PluginManifest.parse(manifestFile.readAsStringSync());
      if (manifest == null) {
        _log('清单不合法：${manifestFile.path}');
        continue;
      }
      final old = previous[manifest.id];
      final PluginEntry entry;
      if (old != null && old.process != null && old.state == PluginState.ready) {
        // 进程还活着：沿用旧条目（句柄、source、状态一起保留），只更新目录指向。
        entry = old;
      } else {
        entry = PluginEntry(manifest.copyWith(dir: sub));
      }
      _entries[manifest.id] = entry;
      _order.add(entry);
    }

    _order.sort((a, b) => a.manifest.name.compareTo(b.manifest.name));
    _emit();
  }

  /// 启动所有已启用插件；单个失败不影响其它。
  /// 已有进程的条目会跳过（`start` 内部幂等），避免刷新一次多起一份进程。
  Future<void> startEnabled() async {
    for (final entry in _order) {
      if (!entry.enabled) continue;
      if (entry.state == PluginState.ready && entry.process != null) continue;
      try {
        await start(entry);
      } catch (e) {
        entry.state = PluginState.failed;
        entry.error = '$e';
        _log('启动失败 ${entry.id}: $e');
      }
    }
    _emit();
  }

  Future<void> start(PluginEntry entry) async {
    if (entry.state == PluginState.ready) return;
    // 协议主版本必须一致，否则拒绝启动，避免新版协议把旧宿主带崩。
    if (entry.manifest.protocol != kPluginProtocolVersion) {
      throw StateError(
          '协议版本不兼容：插件 ${entry.manifest.protocol}，宿主 $kPluginProtocolVersion');
    }
    final p = PluginProcess(
      entry.manifest,
      onLog: _log,
      onEvent: (method, params) => _log('event ${entry.id} $method'),
    );
    entry.process = p;
    entry.state = PluginState.starting;
    _emit();
    try {
      await p.start(dataDir: ProfileStore.instance.rootPath);
      entry.state = PluginState.ready;
      entry.error = null;
      entry.source = PluginMusicSource(
        manifestId: entry.manifest.id,
        displayName: entry.manifest.name,
        version: entry.manifest.version,
        capabilities: entry.manifest.capabilities,
        process: p,
      );
    } catch (e) {
      entry.state = PluginState.failed;
      entry.error = '$e';
      entry.process = null;
      rethrow;
    } finally {
      _emit();
    }
  }

  Future<void> stop(PluginEntry entry) async {
    await entry.process?.stop();
    entry.process = null;
    entry.source = null;
    entry.state = PluginState.stopped;
    _emit();
  }

  Future<void> setEnabled(PluginEntry entry, bool value) async {
    await ProfileStore.instance.setBool('plugin.${entry.id}.enabled', value);
    if (!value) {
      await stop(entry);
    } else {
      await start(entry);
    }
    _emit();
  }

  /// 卸载插件：停进程 → 删插件目录 → 从登记表移除。
  ///
  /// [purgeData] 为 true 时一并删除插件私有数据目录 `<数据根>\<id>\`
  /// （登录态、缓存等）；默认保留，重装后仍可免登录。
  ///
  /// 卸载当前承载在线源的插件后，[changes] 会通知订阅方（`NcmApi.attach`）
  /// 回退到内置直连实现，功能不丢。
  Future<void> uninstall(PluginEntry entry, {bool purgeData = false}) async {
    final id = entry.id;
    await stop(entry);
    // 兜底：句柄可能因历史 scan 丢失，磁盘上仍可能残留同名进程占用文件。
    await _killStray(entry.manifest.entry);

    final root = ProfileStore.instance.rootPath;
    final installDir = entry.manifest.dir ??
        Directory('$pluginsDir${Platform.pathSeparator}$id');
    // 只删插件目录之内的内容：清单里的 id 异常时也不会误删用户其它文件。
    await _deleteInside(installDir, pluginsDir);

    if (purgeData && id.trim().isNotEmpty) {
      await _deleteInside(Directory('$root${Platform.pathSeparator}$id'), root);
    }

    _entries.remove(id);
    _order.removeWhere((e) => e.id == id);
    // 清掉启用偏好，重装后回到默认启用，不会被旧状态静默禁用。
    await ProfileStore.instance.remove('plugin.$id.enabled');
    _log('uninstall $id purgeData=$purgeData');
    _emit();
  }

  /// 按可执行文件名强杀残留进程。
  ///
  /// 历史上 `scan()` 会丢句柄，导致插件进程变孤儿；孤儿进程握着 exe 映像锁，
  /// 删除/覆盖安装都会得到 errno=5。这里按 manifest 的入口文件名兜底清一遍。
  Future<void> _killStray(String entryPath) async {
    final name = entryPath.split(RegExp(r'[\\/]')).last;
    if (name.isEmpty) return;
    final cmd = PlatformFacts.current().killByNameCommand(name);
    if (cmd == null) return; // 平台没有这个能力：静默跳过，别让卸载失败
    try {
      await Process.run(cmd.first, cmd.sublist(1));
    } catch (_) {
      // 没有残留进程时 taskkill/pkill 返回非 0，属正常情况。
    }
    // 给系统一点时间回收映像锁。
    await Future<void>.delayed(const Duration(milliseconds: 250));
  }

  /// 删除 [dir]，但必须严格位于 [boundary] 之内；进程刚停时文件句柄可能延迟释放，重试几次。
  Future<void> _deleteInside(Directory dir, String boundary) async {    if (!dir.existsSync()) return;
    final base = boundary.endsWith(Platform.pathSeparator)
        ? boundary
        : '$boundary${Platform.pathSeparator}';
    final target = dir.absolute.path;
    if (!target.startsWith(base)) {
      throw StateError('拒绝删除插件目录之外的路径：$target');
    }
    for (var i = 0; i < 5; i++) {
      try {
        dir.deleteSync(recursive: true);
        return;
      } on FileSystemException {
        if (i == 4) rethrow;
        await Future<void>.delayed(const Duration(milliseconds: 200));
      }
    }
  }

  /// 安装一个 `.plugin.zip`：解压到插件目录，校验清单，覆盖旧版本。
  ///
  /// zip 内部必须直接包含 `manifest.json`（不允许多套一层目录）。
  Future<PluginEntry> installZip(File zip) async {
    final tmp = Directory('${pluginsDir}${Platform.pathSeparator}.tmp_${DateTime.now().millisecondsSinceEpoch}');
    tmp.createSync(recursive: true);
    try {
      await _extract(zip, tmp);
      final manifestFile = File('${tmp.path}${Platform.pathSeparator}manifest.json');
      if (!manifestFile.existsSync()) {
        throw StateError('安装包缺少 manifest.json');
      }
      final manifest = PluginManifest.parse(manifestFile.readAsStringSync());
      if (manifest == null) throw StateError('manifest.json 不合法');

      final target =
          Directory('${pluginsDir}${Platform.pathSeparator}${manifest.id}');
      if (target.existsSync()) {
        // 覆盖安装：先停进程，再兜底清孤儿，最后整目录替换。
        final old = _entries[manifest.id];
        if (old != null) await stop(old);
        await _killStray(manifest.entry);
        target.deleteSync(recursive: true);
      }
      await _copyDir(tmp, target);

      final entry = PluginEntry(manifest.copyWith(dir: target));
      _entries[manifest.id] = entry;
      _order
        ..removeWhere((e) => e.id == manifest.id)
        ..add(entry);
      _order.sort((a, b) => a.manifest.name.compareTo(b.manifest.name));
      if (entry.enabled) await start(entry);
      _emit();
      return entry;
    } finally {
      if (tmp.existsSync()) {
        try {
          tmp.deleteSync(recursive: true);
        } catch (_) {}
      }
    }
  }

  /// 检查插件更新：读 manifest.update 指向的 GitHub Release，比对版本号。
  ///
  /// 返回远端最新版本；没有更新或检查失败返回 null。
  Future<String?> checkUpdate(PluginEntry entry) async {
    final m = entry.manifest;
    if (!m.canUpdate) return null;
    final repo = m.updateRepo!;
    final uri = Uri.parse('https://api.github.com/repos/$repo/releases/latest');
    try {
      final resp = await http.get(uri, headers: {
        'Accept': 'application/vnd.github+json',
        'User-Agent': 'Music-Desktop/${AppVersion.full}',
      }).timeout(const Duration(seconds: 10));
      if (resp.statusCode != 200) return null;
      final map = jsonDecode(utf8.decode(resp.bodyBytes)) as Map<String, dynamic>;
      final tag = (map['tag_name'] as String? ?? '').replaceFirst(RegExp(r'^[vV]'), '');
      if (tag.isEmpty) return null;
      if (!_isNewer(tag, m.version)) return null;
      entry.availableUpdate = tag;
      _emit();
      return tag;
    } catch (e) {
      _log('检查插件更新失败 ${entry.id}: $e');
      return null;
    }
  }

  /// 下载并安装插件更新（zip 资产名支持 `{version}` 占位）。
  Future<PluginEntry?> updatePlugin(PluginEntry entry) async {
    final m = entry.manifest;
    if (!m.canUpdate) return null;
    final version = entry.availableUpdate ?? await checkUpdate(entry);
    if (version == null) return null;

    final assetName =
        m.updateAsset!.replaceAll('{version}', version);
    final api = Uri.parse(
        'https://api.github.com/repos/${m.updateRepo}/releases/latest');
    final resp = await http.get(api, headers: {
      'Accept': 'application/vnd.github+json',
      'User-Agent': 'Music-Desktop/${AppVersion.full}',
    }).timeout(const Duration(seconds: 10));
    if (resp.statusCode != 200) return null;
    final map = jsonDecode(utf8.decode(resp.bodyBytes)) as Map<String, dynamic>;
    String? url;
    for (final a in (map['assets'] as List<dynamic>? ?? const [])) {
      final am = a as Map<String, dynamic>;
      if ((am['name'] as String?) == assetName) {
        url = am['browser_download_url'] as String?;
        break;
      }
    }
    if (url == null) {
      _log('更新资产缺失 ${m.id}: $assetName');
      return null;
    }

    final tmpDir = Directory('${pluginsDir}${Platform.pathSeparator}update');
    tmpDir.createSync(recursive: true);
    final file = File('${tmpDir.path}${Platform.pathSeparator}${m.id}_$version.zip');
    final client = http.Client();
    try {
      final dl = await client.send(http.Request('GET', Uri.parse(url))
        ..headers['User-Agent'] = 'Music-Desktop/${AppVersion.full}');
      if (dl.statusCode != 200) return null;
      final sink = file.openWrite();
      await dl.stream.pipe(sink);
      return await installZip(file);
    } finally {
      client.close();
      if (file.existsSync()) {
        try {
          file.deleteSync();
        } catch (_) {}
      }
    }
  }

  static bool _isNewer(String remote, String local) {
    List<int> seg(String v) {
      final out = <int>[];
      for (final p in v.split(RegExp(r'[.\-+_]'))) {
        final m = RegExp(r'^\d+').firstMatch(p);
        if (m == null) break;
        out.add(int.parse(m.group(0)!));
      }
      while (out.length < 4) {
        out.add(0);
      }
      return out;
    }

    final a = seg(remote);
    final b = seg(local);
    for (var i = 0; i < 4; i++) {
      if (a[i] != b[i]) return a[i] > b[i];
    }
    return false;
  }

  Future<void> _extract(File zip, Directory dest) async {
    // 解压命令按平台从事实层取：Windows 走 PowerShell Expand-Archive，其它桌面平台走 unzip。
    final cmd = PlatformFacts.current().unzipCommand(zip.path, dest.path);
    if (cmd == null) {
      throw StateError('当前平台没有内置解压能力（需要系统 unzip），无法安装插件包');
    }
    final r = await Process.run(cmd.first, cmd.sublist(1));
    if (r.exitCode != 0) throw StateError('解压失败：${r.stderr}');
  }

  Future<void> _copyDir(Directory from, Directory to) async {
    to.createSync(recursive: true);
    await for (final e in from.list(recursive: true, followLinks: false)) {
      final rel = e.path.substring(from.path.length + 1);
      final target = '${to.path}${Platform.pathSeparator}$rel';
      if (e is Directory) {
        Directory(target).createSync(recursive: true);
      } else if (e is File) {
        File(e.path).copySync(target);
      }
    }
  }

  /// 插件包内容摘要，用于安装前展示体积与文件数。
  static Future<String> digestOf(File zip) async {
    final bytes = await zip.readAsBytes();
    final h = sha256.convert(bytes).toString().substring(0, 16);
    return '$h · ${(bytes.length / 1024).toStringAsFixed(0)} KB';
  }

  void _emit() {
    if (!_changes.isClosed) _changes.add(List.unmodifiable(_order));
  }
}
