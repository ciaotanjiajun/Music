import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;

import '../../app_version.dart';
import '../../plugins/builtin_plugins.dart';
import '../../services/profile_store.dart';
import '../ipc/json_rpc.dart';
import '../platform/platform_facts.dart';
import '../source/plugin_music_source.dart';
import 'plugin_manifest.dart';
import 'plugin_process.dart';
import 'plugin_release.dart';

/// 一个已发现插件的宿主条目。
class PluginEntry {
  PluginEntry(this.manifest, {this.builtin = false});

  final PluginManifest manifest;
  /// 是否为主程序内置的跨平台插件（不走外部 exe 进程）。
  final bool builtin;
  PluginProcessHandle? process;
  PluginMusicSource? source;
  PluginState state = PluginState.discovered;
  String? error;
  String? availableUpdate; // 远端最新版本（仅检查过才有）

  /// 续67：检查更新时选中的那条插件发布（带资产地址 / 体积 / 摘要），
  /// `updatePlugin` 直接用它下载；没有可用更新时为 null。
  PluginRelease? availableRelease;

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
    } else {
      for (final sub in dir.listSync(followLinks: false)) {
        if (sub is! Directory) continue;
        final manifestFile = File('${sub.path}${Platform.pathSeparator}manifest.json');
        if (!manifestFile.existsSync()) continue;
        final manifest = PluginManifest.parse(manifestFile.readAsStringSync());
        if (manifest == null) {
          _log('清单不合法：${manifestFile.path}');
          continue;
        }
        // 同 id 的内置插件优先；旧的平台专属 exe 包不再覆盖跨平台内置模块。
        if (isBuiltinPluginId(manifest.id)) continue;
        final old = previous[manifest.id];
        final PluginEntry entry;
        if (old != null && old.process != null && old.state == PluginState.ready) {
          entry = old;
        } else {
          entry = PluginEntry(manifest.copyWith(dir: sub));
        }
        _entries[manifest.id] = entry;
        _order.add(entry);
      }
    }

    // 跨平台内置插件在所有平台统一登记，不依赖下载 exe / zip。
    for (final builtin in builtinPlugins) {
      final id = builtin.manifest.id;
      final old = previous[id];
      final PluginEntry entry;
      if (old != null && old.process != null && old.state == PluginState.ready) {
        entry = old;
      } else {
        entry = PluginEntry(builtin.manifest, builtin: true);
      }
      _entries[id] = entry;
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
    final PluginProcessHandle p;
    if (entry.builtin) {
      final builtin = builtinPluginById(entry.id);
      if (builtin == null) {
        throw StateError('内置插件注册缺失：${entry.id}');
      }
      p = builtin.createProcess();
    } else {
      p = PluginProcess(
        entry.manifest,
        onLog: _log,
        onEvent: (method, params) => _log('event ${entry.id} $method'),
      );
    }
    entry.process = p;
    entry.state = PluginState.starting;
    _emit();
    try {
      await p.start(dataDir: ProfileStore.instance.rootPath);
      final source = PluginMusicSource(
        manifestId: entry.manifest.id,
        displayName: entry.manifest.name,
        version: entry.manifest.version,
        capabilities: entry.manifest.capabilities,
        process: p,
      );
      await source.syncSession();
      entry.source = source;
      entry.state = PluginState.ready;
      entry.error = null;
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
  /// 卸载当前承载在线源的插件后，[changes] 会通知订阅方；
  /// 没有其它就绪插件时在线能力随之消失（主程序不内置任何在线实现）。
  Future<void> uninstall(PluginEntry entry, {bool purgeData = false}) async {
    if (entry.builtin) {
      throw StateError('内置插件随主程序提供，不能卸载；可在插件页关闭开关');
    }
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
  /// [expectVersion] 非空时要求包内清单的版本号与它一致（续67：自动更新用发布
  /// 版本核对包内容，避免挂错资产），不一致在动旧目录之前就抛错。
  Future<PluginEntry> installZip(File zip, {String? expectVersion}) async {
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
      if (isBuiltinPluginId(manifest.id)) {
        throw StateError('${manifest.name} 已内置并支持当前平台，无需安装插件包');
      }
      if (expectVersion != null && manifest.version != expectVersion) {
        throw StateError(
            '插件包版本不符：发布写 $expectVersion，清单写 ${manifest.version}');
      }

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

  /// 拉取仓库最近 50 条 Release（GitHub 按创建时间倒序）。
  ///
  /// 失败返回 null 并记日志（不抛：检查更新失败不该把插件页打断）。
  Future<List<dynamic>?> _fetchReleases(String repo) async {
    final uri =
        Uri.parse('https://api.github.com/repos/$repo/releases?per_page=50');
    try {
      final resp = await http.get(uri, headers: {
        'Accept': 'application/vnd.github+json',
        'X-GitHub-Api-Version': '2022-11-28',
        'User-Agent': 'Music-Desktop/${AppVersion.full}',
      }).timeout(const Duration(seconds: 10));
      if (resp.statusCode != 200) {
        _log('拉取发布列表失败 $repo: HTTP ${resp.statusCode}');
        return null;
      }
      final decoded = jsonDecode(utf8.decode(resp.bodyBytes));
      return decoded is List ? decoded : null;
    } catch (e) {
      _log('拉取发布列表失败 $repo: $e');
      return null;
    }
  }

  /// 检查插件更新：读 manifest.update 指向的 GitHub 仓库里的 Release，比对版本号。
  ///
  /// **续67**：不再读 `/releases/latest`——同一仓库里主程序发布（`v2026.12.14.32`）
  /// 与插件发布（如 `demo-v2026.01.01`）混在一起，`latest` 会把主程序的 CalVer 当插件版本。
  /// 改为读列表、只认本插件自己的 tag 前缀（纯规则在 `plugin_release.dart`）。
  ///
  /// 返回远端最新版本；没有更新或检查失败返回 null。
  Future<String?> checkUpdate(PluginEntry entry) async {
    final m = entry.manifest;
    if (!m.canUpdate) return null;
    final list = await _fetchReleases(m.updateRepo!);
    if (list == null) return null;
    final releases = pluginReleasesFromJson(m.id, m.updateAsset!, list);
    final pick = pickPluginUpdate(releases, m.version);
    entry.availableRelease = pick;
    entry.availableUpdate = pick?.version;
    _emit();
    return pick?.version;
  }

  /// 下载并安装插件更新（zip 资产名支持 `{version}` 占位）。
  ///
  /// **续67**：用 `availableRelease` 里选好的那条资产地址；下完先核对体积与
  /// GitHub 给的 sha256 摘要（`digest`），解压后还要求包内 manifest 版本等于发布
  /// 版本（`installZip(expectVersion:)`）——三道闸门任一不过都不动已装目录。
  Future<PluginEntry?> updatePlugin(PluginEntry entry) async {
    final m = entry.manifest;
    if (!m.canUpdate) return null;
    var rel = entry.availableRelease;
    if (rel == null) {
      final v = await checkUpdate(entry);
      if (v == null) return null;
      rel = entry.availableRelease;
    }
    if (rel == null) return null;

    final tmpDir = Directory('${pluginsDir}${Platform.pathSeparator}update');
    tmpDir.createSync(recursive: true);
    final file =
        File('${tmpDir.path}${Platform.pathSeparator}${m.id}_${rel.version}.zip');
    final client = http.Client();
    try {
      final req = http.Request('GET', Uri.parse(rel.assetUrl));
      req.headers['User-Agent'] = 'Music-Desktop/${AppVersion.full}';
      final dl = await client.send(req).timeout(const Duration(seconds: 30));
      if (dl.statusCode != 200) {
        _log('更新包下载失败 ${m.id}: HTTP ${dl.statusCode}');
        return null;
      }
      final sink = file.openWrite();
      await dl.stream.timeout(const Duration(minutes: 3)).pipe(sink);
      final actualSha = (await sha256.bind(file.openRead()).first).toString();
      final actualBytes = file.lengthSync();
      if (!pluginArchiveOk(rel, bytes: actualBytes, actualSha256: actualSha)) {
        _log('更新包校验失败 ${m.id}: 期望 ${rel.digest ?? '大小 ${rel.sizeBytes}'}'
            ' 实际 $actualSha / $actualBytes B');
        return null;
      }
      final updated = await installZip(file, expectVersion: rel.version);
      entry.availableRelease = null;
      entry.availableUpdate = null;
      _log('插件已更新 ${m.id}: ${m.version} -> ${updated.manifest.version}');
      return updated;
    } finally {
      client.close();
      if (file.existsSync()) {
        try {
          file.deleteSync();
        } catch (_) {}
      }
    }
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
