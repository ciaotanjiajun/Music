import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;

import '../../app_version.dart';
import '../../services/app_settings.dart';
import '../../services/network_router.dart';
import '../../services/profile_store.dart';
import '../ipc/json_rpc.dart';
import '../platform/platform_facts.dart';
import '../source/plugin_music_source.dart';
import 'js_plugin_process.dart';
import 'official_plugin_catalog.dart';
import 'plugin_manifest.dart';
import 'plugin_process.dart';
import 'plugin_release.dart';
import 'plugin_sort.dart';
import 'plugin_update_center.dart';

export 'official_plugin_catalog.dart' show OfficialPluginInfo;

/// 一个已发现插件的宿主条目。
class PluginEntry {
  PluginEntry(this.manifest);

  final PluginManifest manifest;
  PluginProcessHandle? process;
  PluginMusicSource? source;
  PluginState state = PluginState.discovered;
  String? error;
  String? availableUpdate; // 远端最新版本（仅检查过才有）

  /// 检查更新时抓到的脚本文本，点「更新」时直接安装，避免重复下载。
  String? availableScript;

  /// 历史 exe 插件更新时选中的发布项。
  PluginRelease? availableRelease;

  /// 最近一次检查更新是否失败（网络 / 解析失败，无法判断是否有新版本）。
  /// 仅供「一键检查更新」汇总区分「已是最新」与「检查失败」，首次检查前为 false。
  bool updateCheckFailed = false;

  /// 最近一次检查 / 自动更新的时间与结果，供插件卡提示与详情弹窗查看。
  DateTime? lastUpdateCheckAt;
  String? lastUpdateError;
  String? lastUpdateResult;

  String get id => manifest.id;

  bool get enabled =>
      ProfileStore.instance.getBool('plugin.${manifest.id}.enabled') ?? true;

  /// 启动时是否自动更新（默认开启＝保持原有启动自动升级行为）。
  ///
  /// 关闭后启动同步会跳过该插件，只能到插件页「一键检查更新」后手动更新。
  bool get autoUpdate =>
      ProfileStore.instance.getBool('plugin.${manifest.id}.auto_update') ??
      true;
}

/// 插件条目是否处于运行中状态；未运行、已停用、异常条目都排在后面。
bool pluginEntryRunning(PluginEntry entry) =>
    entry.state == PluginState.ready && entry.enabled;

/// 使用统一比较器排序插件条目：稳定按显示名称排序，不随运行状态重排。
List<PluginEntry> sortPluginEntries(Iterable<PluginEntry> entries) {
  return sortPluginDisplayOrder(
    entries,
    runningOf: (_) => true,
    idOf: (e) => e.id,
    nameOf: (e) => e.manifest.name,
  );
}

/// 拉取 GitHub API 发布列表的结果：区分「成功但列表为空」与「请求失败」。
class _ReleasesFetchResult {
  const _ReleasesFetchResult(this.list, this.error);
  final List<dynamic>? list;
  final String? error;
  bool get ok => list != null;
}

/// 拉取 GitHub `releases.atom` 的结果（API 不可用时的降级路径）。
class _AtomFetchResult {
  const _AtomFetchResult(this.xml, this.error);
  final String? xml;
  final String? error;
  bool get ok => xml != null;
}

/// 官方插件安装目标：稳定版为 stableUrl，测试版命中的发布条目带 release。
class _OfficialInstallTarget {
  const _OfficialInstallTarget(this.url, {this.release});
  final String url;
  final PluginRelease? release;
}

/// 插件宿主：发现、安装、启停、更新。
///
/// 目录约定（全部位于用户数据根下，Windows / Android 同构，一个源一个独立文件夹）：
/// ```text
/// <数据根>/plugins/<id>/plugin.js        JavaScript 插件脚本（跨平台同一份）
/// <数据根>/plugins/<id>/manifest.json    由脚本头部元数据自动生成的清单
/// <数据根>/plugins/<id>/state.json       插件私有状态（登录态等）
/// <数据根>/plugins/.tmp_<ms>/            安装中的临时目录（成功后删除）
/// <数据根>/logs/plugins.log              插件运行日志
/// ```
/// 旧版把状态放在 `<数据根>/<id>/state.json`，扫描/安装时会自动迁移到插件文件夹内。
/// 禁用不搬目录：只写 `plugin.<id>.enabled=false` 并停止运行时。
class PluginHost {
  PluginHost._();
  static final PluginHost instance = PluginHost._();

  static const String _pluginsDirName = 'plugins';
  static const int maxScriptBytes = 2 * 1024 * 1024;
  static const int maxOfficialCatalogBytes = 128 * 1024;

  /// 官方插件远程目录：主仓库根目录的 `official_plugins.json`。
  ///
  /// 一个插件一个独立仓库，每个仓库只发自己的脚本资产；目录本身只放
  /// id / name / repo / asset。旧版主程序具备此能力后，后续新增官方源
  /// 只需要更新这份 JSON，不再需要为了“看见新插件”升主程序。
  static const String officialCatalogApiUrl =
      'https://api.github.com/repos/ciaotanjiajun/Music/contents/official_plugins.json';
  static const String officialCatalogRawUrl =
      'https://raw.githubusercontent.com/ciaotanjiajun/Music/main/official_plugins.json';

  static const String _catalogCacheKey = 'official_plugin_catalog_json';
  static const String _catalogFetchedAtKey = 'official_plugin_catalog_at';
  static const Duration _catalogRefreshInterval = Duration(minutes: 5);

  static List<OfficialPluginInfo> _officialPlugins = builtinOfficialPlugins;
  static bool _officialCatalogLoaded = false;
  static Future<bool>? _catalogRefresh;

  /// 当前官方插件目录（远程目录 > 本地缓存 > 内置兜底）。
  static List<OfficialPluginInfo> get officialPlugins {
    _ensureOfficialCatalogLoaded();
    return _officialPlugins;
  }

  /// 测试用：临时替换官方插件目录（传 null 恢复内置 / 缓存）。
  static void debugSetOfficialPluginsForTest(
      List<OfficialPluginInfo>? plugins) {
    _officialPlugins = plugins ?? builtinOfficialPlugins;
  }

  /// 测试用：注入任意状态的条目（不覆盖既有 state / process / source）。
  void debugSetEntriesForTest(
    List<PluginEntry> entries, {
    bool notify = false,
  }) {
    _entries
      ..clear()
      ..addEntries(entries.map((e) => MapEntry(e.id, e)));
    _order
      ..clear()
      ..addAll(entries);
    _order.sort(_compareEntries);
    if (notify) _emit();
  }

  /// 测试用：直接注入就绪插件条目，不扫描目录也不启动 JS 运行时。
  void debugSetReadyEntriesForTest(
    List<PluginEntry> entries, {
    bool notify = false,
  }) {
    _entries
      ..clear()
      ..addEntries(entries.map((e) => MapEntry(e.id, e)));
    _order
      ..clear()
      ..addAll(entries);
    for (final e in entries) {
      e.state = PluginState.ready;
    }
    _order.sort(_compareEntries);
    if (notify) _emit();
  }

  /// 测试用：修改已注入条目的运行状态并广播重排结果。
  void debugSetEntryStateForTest(
    String id,
    PluginState state, {
    bool notify = true,
  }) {
    final entry = _entries[id];
    if (entry == null) return;
    entry.state = state;
    if (notify) _emit();
  }

  static void _ensureOfficialCatalogLoaded() {
    if (_officialCatalogLoaded) return;
    _officialCatalogLoaded = true;
    final raw = ProfileStore.instance.getString(_catalogCacheKey);
    if (raw == null || raw.trim().isEmpty) return;
    final parsed = parseOfficialPluginCatalog(raw);
    if (parsed != null) _officialPlugins = parsed;
  }

  /// 拉取远程官方插件目录并更新本地缓存。
  ///
  /// [force] 为 true 时忽略 5 分钟节流（插件页打开 / 手动刷新时用）。
  /// 拉取失败返回 false，但不会清空当前目录，继续使用缓存或内置兜底。
  Future<bool> refreshOfficialCatalog({bool force = false}) {
    final debugRefresh = _debugRefreshCatalogForTest;
    if (debugRefresh != null) return debugRefresh(force);
    _ensureOfficialCatalogLoaded();
    final inflight = _catalogRefresh;
    if (inflight != null) return inflight;
    if (!force) {
      final fetchedAt = ProfileStore.instance.getInt(_catalogFetchedAtKey) ?? 0;
      final age = DateTime.now().millisecondsSinceEpoch - fetchedAt;
      if (fetchedAt > 0 &&
          age >= 0 &&
          age < _catalogRefreshInterval.inMilliseconds) {
        return Future<bool>.value(true);
      }
    }
    final future = _fetchOfficialCatalog().whenComplete(() {
      _catalogRefresh = null;
    });
    _catalogRefresh = future;
    return future;
  }

  Future<bool> _fetchOfficialCatalog() async {
    final headers = <String, String>{
      'User-Agent': 'Music/${AppVersion.full}',
      'Accept': 'application/vnd.github.raw+json, text/plain, */*',
      'Cache-Control': 'no-cache',
    };
    for (final url in const [officialCatalogApiUrl, officialCatalogRawUrl]) {
      try {
        final resp = await NetworkRouter.instance.get(
          Uri.parse(url),
          purpose: NetworkPurpose.github,
          headers: headers,
          timeout: const Duration(seconds: 8),
        );
        if (resp.statusCode != 200) {
          _log('拉取官方插件目录失败 $url: HTTP ${resp.statusCode}');
          continue;
        }
        if (resp.bodyBytes.length > maxOfficialCatalogBytes) {
          _log('拉取官方插件目录失败 $url: 超过大小限制');
          continue;
        }
        final text = utf8.decode(resp.bodyBytes);
        final parsed = parseOfficialPluginCatalog(text);
        if (parsed == null) {
          _log('拉取官方插件目录失败 $url: JSON 不合法');
          continue;
        }
        _officialPlugins = parsed;
        await ProfileStore.instance.setString(_catalogCacheKey, text);
        await ProfileStore.instance.setInt(
            _catalogFetchedAtKey, DateTime.now().millisecondsSinceEpoch);
        _order.sort(_compareEntries);
        _emit();
        _log('官方插件目录已更新：${parsed.map((p) => p.id).join(',')}');
        return true;
      } catch (e) {
        _log('拉取官方插件目录失败 $url: $e');
      }
    }
    return false;
  }

  /// 按插件 id 找官方插件条目；不是官方插件返回 null。
  static OfficialPluginInfo? officialPluginFor(String id) {
    for (final p in officialPlugins) {
      if (p.id == id) return p;
    }
    return null;
  }

  int _compareEntries(PluginEntry a, PluginEntry b) {
    // 稳定顺序：只按显示名称规则排序，运行状态变化不重排。
    return comparePluginDisplayOrder(
      runningA: true,
      idA: a.id,
      nameA: a.manifest.name,
      runningB: true,
      idB: b.id,
      nameB: b.manifest.name,
    );
  }

  /// 测试版渠道下取某个官方插件仓库的最新发布（含 Pre-release）。
  ///
  /// 优先 `api.github.com`；API 403 rate limit / 超时 / 非 200 时降级读取
  /// `releases.atom`（不依赖 api.github.com，同样能发现 Pre-release）。
  /// 两条路径都失败时抛出可读错误，不再返回 null 让调用方静默回退到
  /// `releases/latest` 报 404；列表成功但没有该插件的发布则返回 null，
  /// 由调用方按「找不到 Pre-release 再走正式版」回退 stableUrl。
  Future<PluginRelease?> _latestOfficialRelease(
      OfficialPluginInfo official) async {
    final api = await _fetchReleasesResult(official.repo);
    if (api.ok) {
      final releases = pluginReleasesFromJson(
        official.id,
        official.asset,
        api.list,
        includePrerelease: true,
      );
      return pickPluginUpdate(releases, '0');
    }
    final atom = await _fetchReleasesAtom(official.repo);
    if (atom.ok) {
      final release = latestPluginReleaseFromAtom(
        official.id,
        official.asset,
        official.repo,
        atom.xml!,
      );
      if (release != null) {
        _log('发布列表 API 失败：${api.error}，已从 releases.atom 回退：'
            '${official.id} -> ${release.tag}');
      }
      return release;
    }
    final apiErr = api.error ?? '未知错误';
    final atomErr = atom.error ?? '未知错误';
    final message = '获取${official.name}发布列表失败 · '
        '$apiErr；$atomErr · 请稍后重试或手动导入 .js';
    _log('$message [${official.repo}]');
    throw StateError(message);
  }

  final Map<String, PluginEntry> _entries = {};
  final StreamController<List<PluginEntry>> _changes =
      StreamController<List<PluginEntry>>.broadcast();
  final List<PluginEntry> _order = [];

  /// 自动同步（启动后 / 回到前台）的最小间隔。
  static const Duration autoSyncInterval = Duration(hours: 1);

  DateTime? _lastAutoSyncAt;
  DateTime Function() _autoSyncNow = DateTime.now;
  Future<bool>? _autoSyncInFlight;
  Future<PluginUpdateResult> Function(PluginEntry)? _debugAutoUpdateRunner;
  String? _debugPluginsDirForTest;
  Future<bool> Function(bool force)? _debugRefreshCatalogForTest;
  Future<void> Function()? _debugScanForTest;
  Future<PluginUpdateSummary> Function()? _debugCheckAllPluginUpdatesForTest;
  PluginProcessHandle Function(PluginManifest manifest)? _debugProcessFactory;

  /// 测试用：替换插件启动时创建的进程句柄（不启动真实 QuickJS / 子进程）。
  void debugSetProcessFactoryForTest(
    PluginProcessHandle Function(PluginManifest manifest)? factory,
  ) {
    _debugProcessFactory = factory;
  }

  /// 单次插件更新检查的总超时；网络异常时避免批量检查长期挂起。
  static const Duration pluginUpdateCheckTimeout = Duration(seconds: 15);

  /// 测试用：替换插件目录，避免扫描/写入真实用户数据目录。
  void debugSetPluginsDirForTest(String? path) {
    _debugPluginsDirForTest = path;
  }

  /// 测试用：替换目录刷新、扫描与批量更新检查，避免真实网络与磁盘。
  void debugSetRefreshHooksForTest({
    Future<bool> Function(bool force)? refreshCatalog,
    Future<void> Function()? scan,
    Future<PluginUpdateSummary> Function()? checkAllUpdates,
  }) {
    _debugRefreshCatalogForTest = refreshCatalog;
    _debugScanForTest = scan;
    _debugCheckAllPluginUpdatesForTest = checkAllUpdates;
  }

  /// 最近一次自动同步开始时间（含启动同步、前台恢复节流检查）。
  DateTime? get lastAutoSyncAt => _lastAutoSyncAt;

  /// 测试用：替换自动更新执行器，避免真实网络与磁盘安装。
  void debugSetAutoUpdateRunnerForTest(
      Future<PluginUpdateResult> Function(PluginEntry)? runner) {
    _debugAutoUpdateRunner = runner;
  }

  /// 测试用：注入自动同步时钟。
  void debugSetAutoSyncNowForTest(DateTime Function()? now) {
    _autoSyncNow = now ?? DateTime.now;
  }

  /// 测试用：清空自动同步节流状态与测试执行器。
  void debugResetAutoSyncForTest({DateTime? lastSyncAt}) {
    _lastAutoSyncAt = lastSyncAt;
    _autoSyncInFlight = null;
    _debugAutoUpdateRunner = null;
    _autoSyncNow = DateTime.now;
  }

  Stream<List<PluginEntry>> get changes => _changes.stream;

  List<PluginEntry> get entries => List.unmodifiable(_order);

  List<PluginEntry> get ready => [
        for (final e in _order)
          if (e.state == PluginState.ready) e
      ];

  /// 当前激活的在线源：优先官方目录顺序里第一个 ready 的插件（网易云音乐
  /// 继续承担全局账号 / 红心 / 歌单路由，后接入的哔哩哔哩不抢全局账号态），
  /// 否则取第一个 ready 插件；没有就是 null，界面走"未安装插件"分支。
  PluginMusicSource? get active {
    for (final official in officialPlugins) {
      final src = sourceById(official.id);
      if (src != null) return src;
    }
    return ready.isEmpty ? null : ready.first.source;
  }

  /// 按插件 id 取正在运行的源；用于多插件并存时路由曲目取流与歌词请求。
  PluginMusicSource? sourceById(String id) {
    for (final e in _order) {
      if (e.id == id && e.state == PluginState.ready) return e.source;
    }
    return null;
  }

  String get pluginsDir =>
      _debugPluginsDirForTest ??
      '${ProfileStore.instance.rootPath}${Platform.pathSeparator}$_pluginsDirName';

  File get _logFile {
    final dir = Directory(
        '${ProfileStore.instance.rootPath}${Platform.pathSeparator}logs');
    if (!dir.existsSync()) dir.createSync(recursive: true);
    return File('${dir.path}${Platform.pathSeparator}plugins.log');
  }

  void _log(String line) {
    try {
      if (ProfileStore.instance.rootPath.isEmpty) return;
      final ts = DateTime.now().toIso8601String();
      _logFile.writeAsStringSync('$ts\t$line\n',
          mode: FileMode.append, flush: false);
    } catch (_) {
      // 日志失败不影响主流程。
    }
  }

  /// 扫描插件目录，注册清单；不自动启动。
  ///
  /// 必须复用仍在运行的条目，避免刷新一次重复创建 JS 运行时；
  /// 旧的没有 process 的条目也会被新的清单替换。
  Future<void> scan() async {
    final debugScan = _debugScanForTest;
    if (debugScan != null) {
      await debugScan();
      return;
    }
    final previous = Map<String, PluginEntry>.from(_entries);
    _entries.clear();
    _order.clear();
    final dir = Directory(pluginsDir);
    if (!dir.existsSync()) {
      dir.createSync(recursive: true);
    } else {
      for (final sub in dir.listSync(followLinks: false)) {
        if (sub is! Directory) continue;
        final base = sub.path.split(Platform.pathSeparator).last;
        if (base.startsWith('.')) continue; // 跳过 .tmp_ 安装目录
        final manifestFile =
            File('${sub.path}${Platform.pathSeparator}manifest.json');
        if (!manifestFile.existsSync()) continue;
        final manifest = PluginManifest.parse(manifestFile.readAsStringSync());
        if (manifest == null) {
          _log('清单不合法：${manifestFile.path}');
          continue;
        }
        if (!manifest.isScript) {
          _log('忽略非 JavaScript 插件：${manifestFile.path}');
          continue;
        }
        if (manifest.isScript &&
            !File(manifest.copyWith(dir: sub).entryPath).existsSync()) {
          _log('脚本入口不存在：$base/${manifest.entry}');
          continue;
        }
        try {
          _migrateLegacyState(manifest.id, sub);
        } catch (e) {
          _log('迁移状态失败 ${manifest.id}: $e');
        }
        final old = previous[manifest.id];
        final PluginEntry entry;
        // 启动中（ready 之前）的条目也必须复用：此时进程已经创建、start 仍在
        // await，若扫描重建条目会把正在启动的旧条目从宿主表里挤掉，新条目停在
        // discovered，界面上就表现为插件偶发「掉运行」。
        if (old != null &&
            old.process != null &&
            old.manifest.version == manifest.version &&
            (old.state == PluginState.ready ||
                old.state == PluginState.starting)) {
          entry = old;
        } else {
          entry = PluginEntry(manifest.copyWith(dir: sub));
          if (old != null && old.manifest.version == manifest.version) {
            entry.lastUpdateCheckAt = old.lastUpdateCheckAt;
            entry.lastUpdateError = old.lastUpdateError;
            entry.lastUpdateResult = old.lastUpdateResult;
            entry.updateCheckFailed = old.updateCheckFailed;
          }
        }
        _entries[manifest.id] = entry;
        _order.add(entry);
      }
    }
    _order.sort(_compareEntries);
    _emit();
  }

  /// 并行启动所有已启用插件；单个失败/超时抛错不影响其它插件。
  ///
  /// 每个插件独立 Future，启动总耗时接近最慢插件而不是各插件耗时之和。
  Future<void> startEnabled() async {
    final targets = <PluginEntry>[
      for (final entry in _order)
        if (entry.enabled &&
            !(entry.state == PluginState.ready && entry.process != null))
          entry,
    ];
    if (targets.isEmpty) {
      _emit();
      return;
    }
    await Future.wait(targets.map((entry) async {
      try {
        await start(entry);
      } catch (e) {
        // start 内部已经标记 failed 并记录日志；这里再兜一层，防止
        // 单个插件异常（或协议不兼容等 start 前失败）中断其它插件的 Future。
        if (entry.state != PluginState.failed) {
          entry.state = PluginState.failed;
          entry.error = '$e';
          entry.process = null;
          _log('插件启动失败 ${entry.id}: $e');
          _emit();
        }
      }
    }));
    _emit();
  }

  Future<void> start(PluginEntry entry) async {
    if (entry.state == PluginState.ready && entry.process != null) return;
    final totalSw = Stopwatch()..start();
    final phases = <String, int>{};
    PluginProcessHandle? p;
    try {
      // 协议主版本必须一致，否则拒绝启动，避免新版协议把旧宿主带崩。
      if (entry.manifest.protocol != kPluginProtocolVersion) {
        throw StateError(
            '协议版本不兼容：插件 ${entry.manifest.protocol}，宿主 $kPluginProtocolVersion');
      }
      final factory = _debugProcessFactory;
      if (factory != null) {
        p = factory(entry.manifest);
      } else if (entry.manifest.isScript) {
        p = JsPluginProcess(
          entry.manifest,
          onLog: _log,
          onEvent: (method, params) => _log('event ${entry.id} $method'),
          onPhaseTiming: (phase, ms) => phases[phase] = ms,
        );
      } else {
        p = PluginProcess(
          entry.manifest,
          onLog: _log,
          onEvent: (method, params) => _log('event ${entry.id} $method'),
        );
      }
      entry.process = p;
      entry.state = PluginState.starting;
      entry.error = null;
      _emit();

      await p.start(dataDir: ProfileStore.instance.rootPath);
      final source = PluginMusicSource(
        manifestId: entry.manifest.id,
        displayName: entry.manifest.name,
        version: entry.manifest.version,
        capabilities: entry.manifest.capabilities,
        process: p,
      );
      // 就绪后立即发布可用源与 ready 状态，不等 syncSession。
      entry.source = source;
      entry.state = PluginState.ready;
      entry.error = null;
      final readyMs = totalSw.elapsedMilliseconds;
      _log('插件 ${entry.id} ready ${readyMs}ms '
          'read=${phases['read'] ?? '-'}ms '
          'runtime=${phases['runtime'] ?? '-'}ms '
          'script=${phases['script'] ?? '-'}ms '
          'handshake=${phases['handshake'] ?? '-'}ms');
      _emit();
      // 会话同步放到 ready 之后异步执行，短超时（≤2s），失败不影响插件 ready。
      unawaited(_syncSessionAfterReady(entry, source));
    } catch (e) {
      entry.state = PluginState.failed;
      entry.error = '$e';
      entry.process = null;
      entry.source = null;
      final failed = p;
      if (failed != null) {
        try {
          await failed.stop();
        } catch (_) {}
      }
      _log('插件启动失败 ${entry.id}: $e');
      _emit();
      rethrow;
    }
  }

  /// 插件 ready 后在后台同步一次本地会话状态；完成后通知界面刷新登录态。
  Future<void> _syncSessionAfterReady(
    PluginEntry entry,
    PluginMusicSource source,
  ) async {
    final sw = Stopwatch()..start();
    await source.syncSession();
    final ms = sw.elapsedMilliseconds;
    _log('插件 ${entry.id} syncSession ${ms}ms '
        'hasSession=${source.hasSession} timeout=${PluginMusicSource.syncSessionTimeout.inMilliseconds}ms');
    if (identical(entry.source, source) && entry.state == PluginState.ready) {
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

  /// 切换插件卡片上的「自动更新」开关（持久化到 `plugin.<id>.auto_update`）。
  ///
  /// 关闭只影响后续启动 / 前台同步；手动「一键检查更新」不受此开关限制。
  /// 打开后立即按当前更新渠道检查并安装该插件更新，返回本次结果供页面提示。
  Future<PluginUpdateResult?> setAutoUpdate(
      PluginEntry entry, bool value) async {
    await ProfileStore.instance
        .setBool('plugin.${entry.id}.auto_update', value);
    _log('插件 ${entry.id} 自动更新：${value ? '开启并立即检查' : '关闭'}');
    _emit();
    if (!value) return null;
    return autoUpdatePlugin(entry);
  }

  /// 卸载插件：停运行时 → 删插件目录 → 从登记表移除。
  ///
  /// [purgeData] 为 true 时一并删除插件私有数据目录 `<数据根>/<id>/`
  /// （登录态、缓存等）；默认保留，重装后仍可免登录。
  Future<void> uninstall(PluginEntry entry, {bool purgeData = false}) async {
    final id = entry.id;
    await stop(entry);
    if (!entry.manifest.isScript) {
      await _killStray(entry.manifest.entry);
    }

    final root = ProfileStore.instance.rootPath;
    final installDir = entry.manifest.dir ??
        Directory('$pluginsDir${Platform.pathSeparator}$id');
    // 只删插件目录之内的内容：清单里的 id 异常时也不会误删用户其它文件。
    // 默认卸载只删插件文件，保留状态；重装后仍在同一个源文件夹里恢复。
    final preservedState = purgeData ? null : _captureState(installDir, id);
    await _deleteInside(installDir, pluginsDir);
    if (preservedState != null) {
      try {
        if (!installDir.existsSync()) installDir.createSync(recursive: true);
        _stateIn(installDir).writeAsStringSync(preservedState, flush: true);
        _dropLegacyStateFile(id);
      } catch (e) {
        _log('保留状态失败 $id: $e');
      }
    }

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

  File _stateIn(Directory pluginDir) =>
      File('${pluginDir.path}${Platform.pathSeparator}state.json');

  /// 旧布局的状态文件：`<数据根>/<id>/state.json`。
  File _legacyStateFile(String id) =>
      File('${ProfileStore.instance.rootPath}${Platform.pathSeparator}$id'
          '${Platform.pathSeparator}state.json');

  /// 把旧布局的状态文件并入 `plugins/<id>/state.json`，并清理空的旧目录。
  /// 旧目录里若还有其它文件（例如历史 exe 插件留下的文件）保持不动。
  void _migrateLegacyState(String id, Directory pluginDir) {
    final legacy = _legacyStateFile(id);
    if (!legacy.existsSync()) return;
    final target = _stateIn(pluginDir);
    if (!target.existsSync()) {
      legacy.copySync(target.path);
      _log('迁移状态 $id -> plugins/$id/state.json');
    }
    try {
      legacy.deleteSync();
      final legacyDir = legacy.parent;
      if (legacyDir.existsSync() && legacyDir.listSync().isEmpty) {
        legacyDir.deleteSync();
      }
    } catch (_) {}
  }

  /// 停运行时保留状态：卸载或重装时从插件文件夹（或旧路径）读回 state.json。
  String? _captureState(Directory pluginDir, String id) {
    final current = _stateIn(pluginDir);
    final legacy = _legacyStateFile(id);
    final source =
        current.existsSync() ? current : (legacy.existsSync() ? legacy : null);
    if (source == null) return null;
    try {
      return source.readAsStringSync();
    } catch (_) {
      return null;
    }
  }

  void _dropLegacyStateFile(String id) {
    final legacy = _legacyStateFile(id);
    if (!legacy.existsSync()) return;
    try {
      legacy.deleteSync();
      final legacyDir = legacy.parent;
      if (legacyDir.existsSync() && legacyDir.listSync().isEmpty) {
        legacyDir.deleteSync();
      }
    } catch (_) {}
  }

  /// 按可执行文件名强杀残留进程（仅历史 exe 插件兜底）。
  Future<void> _killStray(String entryPath) async {
    final name = entryPath.split(RegExp(r'[\\/]')).last;
    if (name.isEmpty) return;
    final cmd = PlatformFacts.current().killByNameCommand(name);
    if (cmd == null) return;
    try {
      await Process.run(cmd.first, cmd.sublist(1));
    } catch (_) {}
    await Future<void>.delayed(const Duration(milliseconds: 250));
  }

  /// 删除 [dir]，但必须严格位于 [boundary] 之内。
  Future<void> _deleteInside(Directory dir, String boundary) async {
    if (!dir.existsSync()) return;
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

  /// 安装一个 `.js` 插件脚本：解析头部元数据 → 校验导出 → 写入插件目录并启动。
  ///
  /// 与落雪音乐 / MusicFree 的本地与在线导入一致：用户只需要一个可独立分发的
  /// 单文件脚本，目录结构与 manifest 由宿主自动生成，Windows 与 Android 通用。
  Future<PluginEntry> installScript(
    String script, {
    String? fileName,
    String? sourceUrl,
    String? expectVersion,
  }) async {
    if (script.length > maxScriptBytes) {
      throw StateError('脚本超过 ${maxScriptBytes ~/ 1024}KB 限制');
    }
    final meta =
        PluginManifest.parseScript(script, fileName: fileName ?? 'plugin.js');
    if (meta == null) {
      throw StateError(
          '不是有效的 JavaScript 插件：需要头部 @name/@version 元数据并导出 module.exports = { dispatch }');
    }
    if (expectVersion != null &&
        comparePluginVersions(meta.version, expectVersion) != 0) {
      throw StateError('插件脚本版本不符：期望 $expectVersion，脚本声明 ${meta.version}');
    }

    final id = meta.id;
    final target = Directory('$pluginsDir${Platform.pathSeparator}$id');
    final preservedState = _captureState(target, id);
    final old = _entries[id];
    if (old != null) await stop(old);
    if (target.existsSync()) target.deleteSync(recursive: true);
    Directory(pluginsDir).createSync(recursive: true);

    final tmp = Directory(
        '$pluginsDir${Platform.pathSeparator}.tmp_${DateTime.now().millisecondsSinceEpoch}');
    tmp.createSync(recursive: true);
    try {
      File('${tmp.path}${Platform.pathSeparator}plugin.js')
          .writeAsStringSync(script, flush: true);
      if (preservedState != null) {
        File('${tmp.path}${Platform.pathSeparator}state.json')
            .writeAsStringSync(preservedState, flush: true);
      }

      final fallbackUpdate = (sourceUrl ?? '').trim();
      final installed = PluginManifest(
        id: id,
        name: meta.name,
        version: meta.version,
        entry: 'plugin.js',
        kind: 'js',
        protocol: kPluginProtocolVersion,
        capabilities: meta.capabilities,
        description: meta.description,
        author: meta.author,
        homepage: meta.homepage,
        updateUrl: (meta.updateUrl ?? '').trim().isNotEmpty
            ? meta.updateUrl
            : (fallbackUpdate.isEmpty ? null : fallbackUpdate),
        minAppVersion: meta.minAppVersion,
        dir: target,
      );
      File('${tmp.path}${Platform.pathSeparator}manifest.json')
          .writeAsStringSync(
              const JsonEncoder.withIndent('  ').convert(installed.toJson()));
      tmp.renameSync(target.path);
      _dropLegacyStateFile(id);

      final entry = PluginEntry(installed);
      _entries[id] = entry;
      _order
        ..removeWhere((e) => e.id == id)
        ..add(entry);
      _order.sort(_compareEntries);
      _log(
          'install script $id@${installed.version} from ${sourceUrl ?? fileName ?? 'local'}');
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

  /// 从本地 `.js` 文件安装。
  Future<PluginEntry> installScriptFile(File file) async {
    final name = file.uri.pathSegments.isEmpty
        ? 'plugin.js'
        : file.uri.pathSegments.last;
    final text = await file.readAsString();
    return installScript(text, fileName: name);
  }

  /// 从网络地址安装 `.js` 插件（MusicFree / 落雪音乐的「在线导入」同款交互）。
  Future<PluginEntry> installScriptUrl(String url,
      {String? expectVersion,
      PluginRelease? release,
      String? expectedSha256,
      bool requireChecksum = false}) async {
    final trimmed = url.trim();
    final uri = Uri.tryParse(trimmed);
    if (uri == null || (uri.scheme != 'http' && uri.scheme != 'https')) {
      throw StateError('请输入 http/https 开头的插件脚本地址');
    }
    final text = await _fetchScriptText(
      trimmed,
      release: release,
      expectedSha256: expectedSha256,
      requireChecksum: requireChecksum,
    );
    final segs = uri.pathSegments;
    final rawName = segs.isEmpty ? '' : segs.last;
    final fileName =
        rawName.toLowerCase().endsWith('.js') ? rawName : 'plugin.js';
    return installScript(text,
        fileName: fileName, sourceUrl: trimmed, expectVersion: expectVersion);
  }

  Future<String> _fetchScriptText(
    String url, {
    PluginRelease? release,
    String? expectedSha256,
    bool requireChecksum = false,
  }) async {
    final expected =
        (expectedSha256 ?? sha256HexFromDigest(release?.digest))?.trim().toLowerCase();
    final expectedSize = release?.sizeBytes ?? 0;
    try {
      return await NetworkRouter.instance.runWithGitHubRoutes<String>(
        uri: Uri.parse(url),
        action: (client, routeUri) async {
          final resp = await client.get(
            routeUri,
            headers: {
              'User-Agent': 'Music/${AppVersion.full}',
              'Cache-Control': 'no-cache',
              'Accept': 'application/javascript, text/plain, */*',
            },
          ).timeout(const Duration(seconds: 30));
          if (resp.statusCode != 200) {
            throw RouteAttemptException(
              '下载失败：HTTP ${resp.statusCode}',
              statusCode: resp.statusCode,
              retryable: NetworkRouter.isRetryableStatus(resp.statusCode),
            );
          }
          final bytes = resp.bodyBytes;
          if (bytes.length > maxScriptBytes) {
            throw StateError('脚本超过 ${maxScriptBytes ~/ 1024}KB 限制');
          }
          if (expectedSize > 0 && bytes.length != expectedSize) {
            throw RouteAttemptException(
              '插件校验失败',
              retryable: true,
              checksumFailure: true,
            );
          }
          if (expected != null) {
            final actual = sha256HexOf(bytes);
            if (actual != expected) {
              throw RouteAttemptException(
                '插件校验失败',
                retryable: true,
                checksumFailure: true,
              );
            }
          } else if (requireChecksum) {
            throw StateError('缺少插件校验信息，无法验证插件');
          }
          try {
            return utf8.decode(bytes);
          } on FormatException {
            throw StateError('下载内容不是 UTF-8 文本');
          }
        },
      );
    } on RouteAttemptException catch (e) {
      if (e.checksumFailure) {
        throw StateError('插件校验失败，请稍后重试或手动导入 .js');
      }
      if (e.statusCode != null) {
        if (NetworkRouter.isRetryableStatus(e.statusCode!)) {
          throw StateError(NetworkRouter.networkErrorMessage);
        }
        throw StateError('下载失败：HTTP ${e.statusCode}');
      }
      throw StateError(NetworkRouter.networkErrorMessage);
    } catch (e) {
      if (NetworkRouter.isNetworkError(e)) {
        throw StateError(NetworkRouter.networkErrorMessage);
      }
      rethrow;
    }
  }

  Future<_OfficialInstallTarget> _resolveOfficialInstallUrl(
      OfficialPluginInfo official) async {
    if (!AppSettings.instance.isBetaUpdateChannel) {
      return _OfficialInstallTarget(official.stableUrl);
    }
    final latest = await _latestOfficialRelease(official);
    if (latest == null) return _OfficialInstallTarget(official.stableUrl);
    return _OfficialInstallTarget(latest.assetUrl, release: latest);
  }

  /// 稳定渠道官方插件发布（只取正式 Release，带 digest 供校验）。
  Future<PluginRelease?> _latestOfficialStableRelease(
      OfficialPluginInfo official) async {
    final api = await _fetchReleasesResult(official.repo);
    if (!api.ok) return null;
    final releases = pluginReleasesFromJson(
      official.id,
      official.asset,
      api.list,
      includePrerelease: false,
    );
    return pickPluginUpdate(releases, '0');
  }

  /// 测试/诊断用：返回当前渠道下官方插件一键安装将请求的下载地址（不下载、不落盘）。
  Future<String> debugResolveOfficialInstallUrl(String id) async {
    final official = officialPluginFor(id);
    if (official == null) throw StateError('未知官方插件：$id');
    return (await _resolveOfficialInstallUrl(official)).url;
  }

  /// 一键安装官方插件（按插件 id；缺省网易云音乐保持旧调用兼容）。
  /// 稳定版只装正式版；测试版优先含 Pre-release 的最新发布，找不到再走正式版。
  Future<PluginEntry> installOfficialPlugin([String id = 'netease']) async {
    final official = officialPluginFor(id);
    if (official == null) throw StateError('未知官方插件：$id');
    var target = await _resolveOfficialInstallUrl(official);
    var release = target.release;
    if (release == null) {
      release = await _latestOfficialStableRelease(official);
      if (release != null) {
        target = _OfficialInstallTarget(release.assetUrl, release: release);
      }
    }
    try {
      return await installScriptUrl(
        target.url,
        expectVersion: release?.version,
        release: release,
        requireChecksum: true,
      );
    } on StateError catch (e) {
      if (release != null && e.message.contains('HTTP 404')) {
        throw StateError('下载官方插件资产失败 · HTTP 404 · '
            '${release.tag}/${release.assetName} · 请稍后重试或手动导入 .js');
      }
      rethrow;
    }
  }

  /// 拉取仓库最近 50 条 Release（返回结果 + 失败原因，供测试版渠道区分失败原因）。
  Future<_ReleasesFetchResult> _fetchReleasesResult(String repo) async {
    final uri =
        Uri.parse('https://api.github.com/repos/$repo/releases?per_page=50');
    try {
      final resp = await NetworkRouter.instance.get(
        uri,
        purpose: NetworkPurpose.github,
        headers: {
          'Accept': 'application/vnd.github+json',
          'X-GitHub-Api-Version': '2022-11-28',
          'User-Agent': 'Music-Desktop/${AppVersion.full}',
        },
        timeout: const Duration(seconds: 10),
      );
      if (resp.statusCode != 200) {
        final error = 'GitHub API HTTP ${resp.statusCode}';
        _log('拉取发布列表失败 $repo: $error');
        return _ReleasesFetchResult(null, error);
      }
      final text = decodeUtf8Text(resp.bodyBytes);
      Object? decoded;
      try {
        decoded = jsonDecode(text);
      } catch (_) {
        _log('拉取发布列表失败 $repo: 返回 JSON 不合法');
        return const _ReleasesFetchResult(null, 'GitHub API 返回 JSON 不合法');
      }
      if (decoded is! List) {
        _log('拉取发布列表失败 $repo: 返回格式异常');
        return const _ReleasesFetchResult(null, 'GitHub API 返回格式异常');
      }
      return _ReleasesFetchResult(decoded, null);
    } on TimeoutException {
      _log('拉取发布列表失败 $repo: 超时');
      return const _ReleasesFetchResult(null, 'GitHub API 超时');
    } catch (e) {
      _log('拉取发布列表失败 $repo: $e');
      return _ReleasesFetchResult(
          null,
          NetworkRouter.isNetworkError(e)
              ? NetworkRouter.networkErrorMessage
              : 'GitHub API 网络异常');
    }
  }

  /// 拉取 GitHub `releases.atom`（API 不可用时的降级路径，不走 api.github.com）。
  Future<_AtomFetchResult> _fetchReleasesAtom(String repo) async {
    final uri = Uri.parse('https://github.com/$repo/releases.atom');
    try {
      final resp = await NetworkRouter.instance.get(
        uri,
        purpose: NetworkPurpose.github,
        headers: {
          'Accept': 'application/atom+xml, application/xml, text/xml, */*',
          'User-Agent': 'Music-Desktop/${AppVersion.full}',
          'Cache-Control': 'no-cache',
        },
        timeout: const Duration(seconds: 10),
      );
      if (resp.statusCode != 200) {
        final error = 'releases.atom HTTP ${resp.statusCode}';
        _log('拉取 releases.atom 失败 $repo: $error');
        return _AtomFetchResult(null, error);
      }
      return _AtomFetchResult(decodeUtf8Text(resp.bodyBytes), null);
    } on TimeoutException {
      _log('拉取 releases.atom 失败 $repo: 超时');
      return const _AtomFetchResult(null, 'releases.atom 超时');
    } catch (e) {
      _log('拉取 releases.atom 失败 $repo: $e');
      return _AtomFetchResult(
          null,
          NetworkRouter.isNetworkError(e)
              ? NetworkRouter.networkErrorMessage
              : 'releases.atom 网络异常');
    }
  }

  /// 检查插件更新：
  /// - JS 插件：拉取 `updateUrl` 返回的脚本，按 `@version` 比较；
  /// - 历史 exe 插件：按 GitHub Release tag 筛选。
  ///
  /// 返回远端最新版本；没有更新或检查失败返回 null。
  /// 是否失败记在 [PluginEntry.updateCheckFailed] 上供批量检查汇总区分，
  /// 具体失败原因记在 [PluginEntry.lastUpdateError] 供卡片提示与详情查看。
  /// 测试版渠道官方插件检查失败时不会静默回退到旧稳定版地址。
  Future<String?> checkUpdate(PluginEntry entry) async {
    final m = entry.manifest;
    entry.updateCheckFailed = false;
    entry.lastUpdateError = null;
    entry.lastUpdateResult = null;

    if (!m.canUpdate) {
      _emit();
      return null;
    }
    if (m.isScript) {
      // 官方插件始终以宿主内的独立插件仓库地址为准：旧版插件脚本里的
      // updateUrl 可能还指向主程序仓库，避免更新通道跟着旧清单走死。
      // 测试版渠道按 Release 列表挑（含 Pre-release）；稳定版仍走 latest 正式版。
      final official = officialPluginFor(m.id);
      String url;
      PluginRelease? release;
      if (official != null) {
        if (AppSettings.instance.isBetaUpdateChannel) {
          final PluginRelease? latest;
          try {
            latest = await _latestOfficialRelease(official);
          } catch (e) {
            final msg = _describeUpdateError(e);
            _log('检查更新失败 ${m.id}: $msg');
            entry.updateCheckFailed = true;
            entry.lastUpdateError = msg;
            _emit();
            return null;
          }
          if (latest == null) {
            // 发布列表成功但没有可用发布：不静默回退旧地址，直接视为无更新。
            entry.availableUpdate = null;
            entry.availableScript = null;
            entry.lastUpdateResult = '已是最新版本';
            _emit();
            return null;
          }
          url = latest.assetUrl;
          release = latest;
        } else {
          url = official.stableUrl;
          release = await _latestOfficialStableRelease(official);
          if (release != null) url = release.assetUrl;
        }
      } else {
        url = (m.updateUrl ?? '').trim();
      }
      if (url.isEmpty) return null;
      try {
        final text = await _fetchScriptText(
          url,
          release: release,
          requireChecksum: official != null,
        );
        final remote = PluginManifest.parseScript(text, fileName: 'plugin.js');
        if (remote == null) {
          throw StateError('远端不是有效插件脚本');
        }
        if (comparePluginVersions(remote.version, m.version) > 0) {
          entry.availableUpdate = remote.version;
          entry.availableScript = text;
          entry.lastUpdateResult = '发现新版本 ${remote.version}';
        } else {
          entry.availableUpdate = null;
          entry.availableScript = null;
          entry.lastUpdateResult = '已是最新版本';
        }
        _emit();
        return entry.availableUpdate;
      } catch (e) {
        final msg = _describeUpdateError(e);
        _log('检查更新失败 ${m.id}: $msg');
        entry.updateCheckFailed = true;
        entry.lastUpdateError = msg;
        _emit();
        return null;
      }
    }
    final fetch = await _fetchReleasesResult(m.updateRepo!);
    final list = fetch.list;
    if (list == null) {
      entry.updateCheckFailed = true;
      entry.lastUpdateError = fetch.error ?? 'GitHub API 请求失败';
      _emit();
      return null;
    }
    final releases = pluginReleasesFromJson(
      m.id,
      m.updateAsset!,
      list,
      includePrerelease: AppSettings.instance.isBetaUpdateChannel,
    );
    final pick = pickPluginUpdate(releases, m.version);
    entry.availableRelease = pick;
    entry.availableUpdate = pick?.version;
    entry.lastUpdateResult = pick == null ? '已是最新版本' : '发现新版本 ${pick.version}';
    _emit();
    return pick?.version;
  }

  /// 自动更新单个插件：立即按当前更新渠道检查、下载并安装。
  ///
  /// 检查失败、下载失败或校验失败都会记录最近失败原因，不抛出到调用方。
  Future<PluginUpdateResult> autoUpdatePlugin(PluginEntry entry) async {
    final runner = _debugAutoUpdateRunner;
    if (runner != null) {
      final result = await runner(entry);
      entry.lastUpdateCheckAt = _autoSyncNow();
      if (result.failed) {
        entry.lastUpdateError = result.error ?? result.message;
        entry.lastUpdateResult = null;
      } else {
        entry.lastUpdateError = null;
        entry.lastUpdateResult = result.message;
      }
      _emit();
      return result;
    }

    entry.lastUpdateCheckAt = _autoSyncNow();
    if (!entry.manifest.canUpdate) {
      const msg = '该插件没有在线更新地址';
      entry.lastUpdateError = msg;
      entry.lastUpdateResult = null;
      _emit();
      return PluginUpdateResult.failed(msg);
    }
    try {
      final remote = await checkUpdate(entry);
      if (entry.updateCheckFailed || entry.lastUpdateError != null) {
        final err = entry.lastUpdateError ?? '检查更新失败';
        entry.lastUpdateResult = null;
        _emit();
        return PluginUpdateResult.failed(err);
      }
      if (remote == null) {
        entry.lastUpdateError = null;
        entry.lastUpdateResult = '已是最新版本';
        _emit();
        return PluginUpdateResult.upToDate();
      }
      final updated = await updatePlugin(entry);
      if (updated == null) {
        final err = entry.lastUpdateError ?? '更新包下载或校验失败，已保持原版';
        entry.lastUpdateError = err;
        entry.lastUpdateResult = null;
        _emit();
        return PluginUpdateResult.failed(err);
      }
      final version = updated.manifest.version;
      final checkedAt = _autoSyncNow();
      updated.lastUpdateCheckAt = checkedAt;
      updated.lastUpdateError = null;
      updated.lastUpdateResult = '已更新到 $version';
      entry.lastUpdateCheckAt = checkedAt;
      entry.lastUpdateError = null;
      entry.lastUpdateResult = '已更新到 $version';
      _emit();
      return PluginUpdateResult.updated(version);
    } catch (e) {
      final msg = _describeUpdateError(e);
      entry.lastUpdateError = msg;
      entry.lastUpdateResult = null;
      _log('自动更新失败 ${entry.id}: $msg');
      _emit();
      return PluginUpdateResult.failed(msg);
    }
  }

  String _describeUpdateError(Object e) {
    var text = e.toString().trim();
    for (final prefix in const ['Bad state: ', 'Exception: ']) {
      if (text.startsWith(prefix)) text = text.substring(prefix.length).trim();
    }
    return text.isEmpty ? '未知错误' : text;
  }

  /// 插件宿主 ready 后立即静默执行一次自动同步（不等待固定 10 秒）。
  Future<void> onPluginsReady() async {
    await syncOfficialPlugin(force: true);
  }

  /// 自动同步全部已安装且可在线更新的插件：先按节流刷新远程官方目录，
  /// 再按当前更新渠道（稳定版只看正式发布，测试版含 Pre-release）逐个检查并安装新版。
  ///
  /// 默认受 [autoSyncInterval] 节流（应用从后台回到前台时调用）；启动同步与
  /// 手动触发可传 [force] 跳过节流。并发调用复用同一个进行中的 Future 防重入。
  /// 关闭了「自动更新」的插件跳过；失败原因记录在各自条目的最近状态中。
  /// 至少成功同步一个返回 true。
  Future<bool> syncOfficialPlugin({bool force = false}) {
    final inflight = _autoSyncInFlight;
    if (inflight != null) return inflight;
    final now = _autoSyncNow();
    if (!force) {
      final last = _lastAutoSyncAt;
      if (last != null && now.difference(last) < autoSyncInterval) {
        _log('自动同步跳过：距上次检查不足 ${autoSyncInterval.inHours} 小时');
        return Future<bool>.value(false);
      }
    }
    final future = _runAutoSync(now).whenComplete(() {
      _autoSyncInFlight = null;
    });
    _autoSyncInFlight = future;
    return future;
  }

  Future<bool> _runAutoSync(DateTime now) async {
    _lastAutoSyncAt = now;
    await refreshOfficialCatalog();
    var anyUpdated = false;
    for (final entry in List<PluginEntry>.from(_order)) {
      final m = entry.manifest;
      if (!m.isScript || !m.canUpdate) continue;
      if (!entry.autoUpdate) {
        _log('插件 ${entry.id} 已关闭自动更新，自动同步跳过');
        continue;
      }
      final before = m.version;
      try {
        final result = await autoUpdatePlugin(entry);
        if (result.action == PluginUpdateAction.updated) {
          anyUpdated = true;
          _log('插件 ${entry.id} 已自动同步 $before -> ${result.version} · 渠道 '
              '${AppSettings.instance.updateChannel}');
        } else if (result.failed) {
          _log('插件 ${entry.id} 自动同步失败：${result.message}');
        }
      } catch (e) {
        final msg = _describeUpdateError(e);
        entry.lastUpdateCheckAt = now;
        entry.lastUpdateError = msg;
        entry.lastUpdateResult = null;
        _log('插件 ${entry.id} 自动同步失败：$msg');
        _emit();
      }
    }
    return anyUpdated;
  }

  /// 「一键检查更新」：一次检查全部已装且具备在线更新能力的插件，只检查、不安装。
  ///
  /// 先按节流刷新远程官方插件目录（官方插件地址以目录为准），再逐个按当前
  /// 更新渠道检查：稳定版只看正式发布，测试版含 Pre-release；插件自身的
  /// 「自动更新」开关不影响这里的手动检查。结果同时写回每个条目的
  /// [PluginEntry.availableUpdate]，供「全部更新」和卡片上的「更新到」直接安装。
  /// 单个插件网络 / 解析失败记入 [PluginUpdateSummary.failedNames]，不影响其余插件；
  /// [perPluginTimeout] 限制单个插件的检查总耗时，超时记为失败并继续下一个。
  Future<PluginUpdateSummary> checkAllPluginUpdates({
    Duration perPluginTimeout = pluginUpdateCheckTimeout,
  }) async {
    final debugCheck = _debugCheckAllPluginUpdatesForTest;
    if (debugCheck != null) return debugCheck();
    await refreshOfficialCatalog();
    final updates = <PluginUpdateItem>[];
    final failed = <String>[];
    var checked = 0;
    for (final entry in List<PluginEntry>.from(_order)) {
      final m = entry.manifest;
      if (!m.canUpdate) continue;
      checked++;
      String? remote;
      try {
        remote = await checkUpdate(entry).timeout(perPluginTimeout);
      } on TimeoutException {
        _log('检查更新超时 ${m.id}');
        entry.updateCheckFailed = true;
        entry.lastUpdateError = '检查超时';
        entry.lastUpdateResult = null;
        _emit();
      }
      if (remote != null) {
        updates.add(PluginUpdateItem(
          id: m.id,
          name: m.name,
          currentVersion: m.version,
          newVersion: remote,
        ));
      } else if (entry.updateCheckFailed) {
        failed.add(m.name);
      }
    }
    return PluginUpdateSummary(
      checked: checked,
      updates: List<PluginUpdateItem>.unmodifiable(updates),
      failedNames: List<String>.unmodifiable(failed),
    );
  }

  /// 「全部更新」：把 [checkAllPluginUpdates] 查到的可用更新逐个装上新版
  /// （不重新检查，直接用检查时抓到的脚本 / 发布项）。只处理 `availableUpdate`
  /// 非空的条目，逐个安装、单个失败不影响其余，按条目顺序返回每项结果；
  /// 没装成的条目保留 `availableUpdate`，可在卡片上重试「更新到 x」。
  Future<List<PluginUpdateOutcome>> updateAllAvailablePlugins() async {
    final outcomes = <PluginUpdateOutcome>[];
    for (final entry in List<PluginEntry>.from(_order)) {
      final target = entry.availableUpdate;
      if (target == null) continue;
      final name = entry.manifest.name;
      final from = entry.manifest.version;
      String? to;
      try {
        final updated = await updatePlugin(entry);
        to = updated?.manifest.version;
        if (to == null) _log('全部更新：$name 更新没装成，已保持 $from');
      } catch (e) {
        _log('全部更新：$name 更新失败：$e');
      }
      outcomes.add(PluginUpdateOutcome(
        name: name,
        fromVersion: from,
        toVersion: to,
      ));
    }
    return outcomes;
  }

  /// 下载并安装插件更新（主程序不需要更新）。
  Future<PluginEntry?> updatePlugin(PluginEntry entry) async {
    final m = entry.manifest;
    if (!m.canUpdate) return null;
    if (m.isScript) {
      var version = entry.availableUpdate;
      var text = entry.availableScript;
      if (version == null || text == null) {
        final v = await checkUpdate(entry);
        if (v == null) return null;
        version = entry.availableUpdate;
        text = entry.availableScript;
      }
      if (version == null || text == null) return null;
      final updated = await installScript(
        text,
        fileName: 'plugin.js',
        sourceUrl: m.updateUrl,
        expectVersion: version,
      );
      entry.availableUpdate = null;
      entry.availableScript = null;
      _log('插件已更新 ${m.id}: ${m.version} -> ${updated.manifest.version}');
      return updated;
    }

    var rel = entry.availableRelease;
    if (rel == null) {
      final v = await checkUpdate(entry);
      if (v == null) return null;
      rel = entry.availableRelease;
    }
    if (rel == null) return null;
    final release = rel;

    final tmpDir = Directory('${pluginsDir}${Platform.pathSeparator}update');
    tmpDir.createSync(recursive: true);
    final file = File(
        '${tmpDir.path}${Platform.pathSeparator}${m.id}_${release.version}.zip');
    try {
      final downloaded = await NetworkRouter.instance.runWithGitHubRoutes<bool>(
        uri: Uri.parse(release.assetUrl),
        action: (client, routeUri) async {
          if (file.existsSync()) file.deleteSync();
          final req = http.Request('GET', routeUri);
          req.headers['User-Agent'] = 'Music-Desktop/${AppVersion.full}';
          final dl =
              await client.send(req).timeout(const Duration(seconds: 30));
          if (dl.statusCode != 200) {
            await dl.stream.drain<void>().catchError((_) {});
            throw RouteAttemptException(
              '更新包下载失败：HTTP ${dl.statusCode}',
              statusCode: dl.statusCode,
              retryable: NetworkRouter.isRetryableStatus(dl.statusCode),
            );
          }
          final sink = file.openWrite();
          try {
            await dl.stream.timeout(const Duration(minutes: 3)).pipe(sink);
          } catch (_) {
            try {
              await sink.close();
            } catch (_) {}
            if (file.existsSync()) {
              try {
                file.deleteSync();
              } catch (_) {}
            }
            rethrow;
          }
          final actualSha =
              (await sha256.bind(file.openRead()).first).toString().toLowerCase();
          final actualBytes = file.lengthSync();
          final digestHex = sha256HexFromDigest(release.digest);
          if (digestHex == null) {
            if (file.existsSync()) {
              try {
                file.deleteSync();
              } catch (_) {}
            }
            throw StateError('缺少插件校验信息，无法验证更新包');
          }
          if (!pluginArchiveOk(release,
              bytes: actualBytes, actualSha256: actualSha)) {
            if (file.existsSync()) {
              try {
                file.deleteSync();
              } catch (_) {}
            }
            _log(
                '更新包校验失败 ${m.id}: 期望 ${release.digest}'
                ' 实际 $actualSha / $actualBytes B');
            throw RouteAttemptException(
              '更新包校验失败',
              retryable: true,
              checksumFailure: true,
            );
          }
          return true;
        },
      );
      if (!downloaded) return null;
      final updated = await installZip(file, expectVersion: release.version);
      entry.availableRelease = null;
      entry.availableUpdate = null;
      _log('插件已更新 ${m.id}: ${m.version} -> ${updated.manifest.version}');
      return updated;
    } catch (e) {
      _log('更新包下载失败 ${m.id}: '
          '${NetworkRouter.isNetworkError(e) ? NetworkRouter.networkErrorMessage : e}');
      return null;
    } finally {
      if (file.existsSync()) {
        try {
          file.deleteSync();
        } catch (_) {}
      }
    }
  }

  /// 历史兼容：安装 `.plugin.zip`（仅桌面旧 exe 插件）。界面已不再提供该入口。
  Future<PluginEntry> installZip(File zip, {String? expectVersion}) async {
    final tmp = Directory(
        '${pluginsDir}${Platform.pathSeparator}.tmp_${DateTime.now().millisecondsSinceEpoch}');
    tmp.createSync(recursive: true);
    try {
      await _extract(zip, tmp);
      final manifestFile =
          File('${tmp.path}${Platform.pathSeparator}manifest.json');
      if (!manifestFile.existsSync()) {
        throw StateError('安装包缺少 manifest.json');
      }
      final manifest = PluginManifest.parse(manifestFile.readAsStringSync());
      if (manifest == null) throw StateError('manifest.json 不合法');
      if (manifest.isScript) {
        throw StateError('JavaScript 插件请直接导入 .js 脚本，不再使用 zip 包装');
      }
      if (expectVersion != null && manifest.version != expectVersion) {
        throw StateError('插件包版本不符：发布写 $expectVersion，清单写 ${manifest.version}');
      }

      final target =
          Directory('${pluginsDir}${Platform.pathSeparator}${manifest.id}');
      if (target.existsSync()) {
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
      _order.sort(_compareEntries);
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

  Future<void> _extract(File zip, Directory dest) async {
    final cmd = PlatformFacts.current().unzipCommand(zip.path, dest.path);
    if (cmd == null) {
      throw StateError('当前平台没有内置解压能力 | 需要系统 unzip，无法安装插件包');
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

  /// 插件包内容摘要，保留供历史测试使用。
  static Future<String> digestOf(File zip) async {
    final bytes = await zip.readAsBytes();
    final h = sha256.convert(bytes).toString().substring(0, 16);
    return '$h | ${(bytes.length / 1024).toStringAsFixed(0)} KB';
  }

  void _emit() {
    // 启动、停止、安装、卸载、更新都会走到这里：先按统一规则重排，
    // 再广播新顺序；界面按插件 id 保持当前选中的音源不受位置变化影响。
    _order.sort(_compareEntries);
    if (!_changes.isClosed) _changes.add(List.unmodifiable(_order));
  }
}
