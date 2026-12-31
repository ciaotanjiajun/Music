/// 本地曲库服务：扫描、索引、聚合、搜索。
///
/// 定位（产品口径 S1）：**这是播放器的「主体」**。任何在线源缺席、断网、插件被
/// 卸载，本地曲库都必须完整可用。因此本文件不 import 任何在线源、不 import
/// `MusicSource`，只认磁盘与 [ProfileStore] 的数据根。
///
/// 扫描在独立 isolate 里跑：几千个文件的标签解析不能让 UI 掉帧，也不能让
/// 主 isolate 的播放器时钟被拖慢。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter/foundation.dart';

import '../framework/platform/platform_facts.dart';
import '../services/profile_store.dart';
import 'encrypted_audio.dart';
import 'library_index.dart';
import 'local_search.dart';
import 'local_tag_writer.dart';
import 'local_track.dart';
import 'play_stats_service.dart';
import 'resume_service.dart';
import 'tag_reader.dart';

/// 删除本地曲目的结果：哪些路径已从磁盘与曲库移除，哪些删除失败。
class LocalDeleteOutcome {
  const LocalDeleteOutcome({required this.deleted, required this.failed});
  final List<String> deleted;
  final List<String> failed;

  bool get ok => failed.isEmpty;
}

class LibraryService extends ChangeNotifier {
  LibraryService._();

  static final LibraryService instance = LibraryService._();

  static const _rootsPrefKey = 'local_scan_paths';
  static const _coverBindingsPrefKey = 'app_local_cover_files';

  /// 在线匹配下载的封面缓存目录：与扫描自动清理的 `covers` 分开，扫描不会误删。
  String get matchedCoverDir => '$dir${Platform.pathSeparator}covers_matched';

  /// 在线匹配歌词保存目录（应用数据，不写原音频目录）。
  String get lyricsDir => '$dir${Platform.pathSeparator}lyrics';

  /// 标签编辑前完整备份目录。
  String get backupDir => '$dir${Platform.pathSeparator}backups';

  final Map<String, String> _coverBindings = <String, String>{};

  /// 是否已有本地封面绑定（手动匹配或之前匹配流程写入），用于覆盖前确认。
  bool hasCoverBinding(String audioPath) =>
      _coverBindings.containsKey(audioPath.trim().toLowerCase());

  String coverBindingFor(String audioPath) =>
      _coverBindings[audioPath.trim().toLowerCase()] ?? '';

  void _loadCoverBindings() {
    try {
      final raw = ProfileStore.instance.getString(_coverBindingsPrefKey);
      final decoded = decodeCoverBindings(raw);
      _coverBindings
        ..clear()
        ..addAll(decoded);
    } catch (_) {}
  }

  Future<void> _saveCoverBindings() async {
    try {
      await ProfileStore.instance.setString(
        _coverBindingsPrefKey,
        encodeCoverBindings(_coverBindings),
      );
    } catch (_) {}
  }

  static String encodeCoverBindings(Map<String, String> bindings) {
    final normalized = <String, String>{};
    bindings.forEach((key, value) {
      final k = key.trim().toLowerCase();
      final v = value.trim();
      if (k.isNotEmpty && v.isNotEmpty) normalized[k] = v;
    });
    final keys = normalized.keys.toList()..sort();
    return jsonEncode({for (final k in keys) k: normalized[k]});
  }

  static Map<String, String> decodeCoverBindings(String? raw) {
    final out = <String, String>{};
    if (raw == null || raw.trim().isEmpty) return out;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return out;
      decoded.forEach((k, v) {
        if (k is String &&
            v is String &&
            k.trim().isNotEmpty &&
            v.trim().isNotEmpty) {
          out[k.trim().toLowerCase()] = v.trim();
        }
      });
    } catch (_) {}
    return out;
  }

  LocalTrack _applyCoverBinding(LocalTrack t) {
    final bound = _coverBindings[t.key];
    if (bound == null || bound.trim().isEmpty) return t;
    try {
      if (!File(bound).existsSync()) return t;
    } catch (_) {
      return t;
    }
    return t.copyWith(coverPath: bound);
  }

  /// 把匹配封面写入宿主封面缓存并持久化本地曲目绑定，不修改原音频文件。
  Future<String> setMatchedCover(
    String audioPath,
    List<int> bytes,
    String mimeOrPath,
  ) async {
    final key = audioPath.trim().toLowerCase();
    if (key.isEmpty || bytes.isEmpty) return '';
    final lower = mimeOrPath.toLowerCase();
    final ext = lower.contains('png')
        ? '.png'
        : (lower.contains('webp') ? '.webp' : '.jpg');
    final dir = Directory(matchedCoverDir);
    await dir.create(recursive: true);
    final out = File(
      '${dir.path}${Platform.pathSeparator}${fnv1a(key).toRadixString(16)}$ext',
    );
    await out.writeAsBytes(bytes, flush: true);
    final old = _coverBindings[key];
    if (old != null && old != out.path) {
      try {
        final f = File(old);
        if (f.parent.path.toLowerCase() == dir.path.toLowerCase() &&
            await f.exists()) {
          await f.delete();
        }
      } catch (_) {}
    }
    _coverBindings[key] = out.path;
    await _saveCoverBindings();
    final cur = _tracks[key];
    if (cur != null) {
      _tracks[key] = cur.copyWith(coverPath: out.path);
      _rev++;
      await _saveIndex();
      notifyListeners();
    }
    return out.path;
  }

  /// 批量匹配结束后的统一刷新入口：只触发一次索引落盘与列表通知。
  Future<void> refreshAfterBatchMatch() async {
    _rev++;
    try {
      await _saveIndex();
    } catch (_) {}
    notifyListeners();
  }

  /// 写入标签后刷新索引，保留曲目路径身份与在线来源标记，并应用封面绑定。
  Future<LocalTrack?> updateTrackTags(
    LocalTrack track,
    LocalTagEdit edit, {
    required String backupDir,
  }) async {
    final result = await AudioTagWriter.write(
      track.path,
      edit,
      backupDir: backupDir,
    );
    final json = await _buildTrack(
      track.path,
      result.sizeBytes,
      result.modifiedMs,
      coverDir,
      <String>{},
      decodeDir: decodeCacheDir,
      kgmMaskPath: kgmMaskPath,
    );
    final refreshed = LocalTrack.fromJson(json);
    if (refreshed == null) return null;
    final bound = _coverBindings[track.key] ?? '';
    final next = mergeRefreshedTrack(
      previous: track,
      refreshed: refreshed,
      coverBinding: bound,
    );
    _tracks[next.key] = next;
    _rev++;
    await _saveIndex();
    notifyListeners();
    return next;
  }

  /// 标签写回后合并索引记录：曲目主键仍由路径决定，保留来源标记与有效封面绑定。
  static LocalTrack mergeRefreshedTrack({
    required LocalTrack previous,
    required LocalTrack refreshed,
    String coverBinding = '',
  }) {
    final hasBound = coverBinding.trim().isNotEmpty &&
        File(coverBinding.trim()).existsSync();
    return refreshed.copyWith(
      sourceId: previous.sourceId,
      coverPath: hasBound ? coverBinding.trim() : refreshed.coverPath,
    );
  }

  /// 加密格式解码缓存目录（扫描读标签与播放共用，同一文件只解一次）。
  String get decodeCacheDir =>
      '${ProfileStore.instance.rootPath}${Platform.pathSeparator}cache${Platform.pathSeparator}decoded';

  /// 酷狗 KGM 的 4 MB mask 资源（启动时从 assets 落到数据目录）。
  String get kgmMaskPath =>
      '${ProfileStore.instance.rootPath}${Platform.pathSeparator}cache${Platform.pathSeparator}kgm.mask';

  final Map<String, LocalTrack> _tracks = <String, LocalTrack>{};
  final List<String> _customRoots = <String>[];
  final List<String> _platformRoots = <String>[];

  bool _loaded = false;
  bool _scanning = false;
  Future<void>? _activeScan;
  bool _showProgress = false;
  bool _enriching = false;
  bool _enrichQueued = false;
  int _done = 0;
  int _total = 0;
  int _errors = 0;
  String? _error;
  int _rev = 0;
  Future<void> _indexSaveChain = Future<void>.value();

  bool get loaded => _loaded;
  bool get scanning => _scanning;

  /// 只有用户主动触发的扫描才显示进度浮条；后台监听重扫保持安静。
  bool get showScanProgress => _scanning && _showProgress;
  int get scannedCount => _done;
  int get scanTotal => _total;
  int get scanErrors => _errors;
  String? get error => _error;

  /// 曲目总数。
  int get count => _tracks.length;

  /// 用户自定义根目录（持久化）。
  List<String> get customRoots => List.unmodifiable(_customRoots);

  /// 数据根下的曲库目录。
  String get dir =>
      '${ProfileStore.instance.rootPath}${Platform.pathSeparator}library';

  String get coverDir => '$dir${Platform.pathSeparator}covers';

  /// 双击 / 文件关联 / 拖放等「曲库外单文件」的封面目录。
  ///
  /// 曲库扫描结束会清理 `covers\` 里未被曲库引用的封面；外部单文件不在扫描
  /// 根目录里，若共用 `covers\` 会被下次扫描误删（封面/SMTC 缩略图随之失效），
  /// 所以单独落一个目录，扫描清理不碰它。
  String get openCoverDir => '$dir${Platform.pathSeparator}covers_open';

  // ------------------------------------------------------------ 加载

  /// 首次进页面调用：立刻用磁盘索引上屏 → 再后台增量扫描。
  ///
  /// 旧实现 `await scan()` 会把调用方（曲库页全屏转圈）卡到整个目录扫描结束；
  /// 现在只等索引（毫秒级）就通知界面，扫描交给后台 isolate，扫完再
  /// `notifyListeners()` 刷新——这就是本地播放器「秒进」的关键。
  Future<void> ensureLoaded() async {
    if (_loaded) return;
    _loaded = true;
    final idx = LibraryIndex(dir);
    final data = await idx.load();
    _tracks.clear();
    data.tracks.forEach((k, v) {
      _tracks[k] = _applyCoverBinding(v);
    });
    // 旧索引可能含已从白名单移除的扩展名（如 .mp4），加载时先剪掉。
    _tracks.removeWhere(
        (_, t) => !AudioTagReader.extensions.contains(t.extension));
    _loadCustomRoots();
    _loadCoverBindings();
    data.tracks.forEach((k, v) {
      if (_tracks.containsKey(k)) _tracks[k] = _applyCoverBinding(v);
    });
    // 统计文件与曲库同目录；这里绑一次，播放统计服务才知道往哪写。
    PlayStatsService.instance.bindDir(dir);
    ResumeService.instance.bindDir(dir);
    _rev++;
    notifyListeners();
    // 后台增量扫描（不阻塞首屏）；扫完自己 notifyListeners。
    unawaited(scan());
    startWatching();
  }

  void _loadCustomRoots() {
    try {
      final raw = ProfileStore.instance.getString(_rootsPrefKey);
      if (raw == null || raw.isEmpty) return;
      final facts = PlatformFacts.current();
      final seen = <String>{};
      final list = raw.split('\u0001');
      for (final p in list) {
        final s = facts.canonicalStoragePath(p.trim());
        if (s.isNotEmpty && seen.add(facts.storageKey(s))) {
          _customRoots.add(s);
        }
      }
    } catch (_) {}
  }

  Future<void> _saveCustomRoots() async {
    await ProfileStore.instance
        .setString(_rootsPrefKey, _customRoots.join('\u0001'));
  }

  Future<void> addRoot(String path) async {
    final facts = PlatformFacts.current();
    final p = facts.canonicalStoragePath(path.trim());
    if (p.isEmpty) return;
    final key = facts.storageKey(p);
    if (_customRoots.any((e) => facts.storageKey(e) == key)) return;
    _customRoots.add(p);
    await _saveCustomRoots();
    notifyListeners();
    await scan();
    startWatching();
  }

  Future<void> removeRoot(String path) async {
    final facts = PlatformFacts.current();
    final key = facts.storageKey(path.trim());
    _customRoots.removeWhere((e) => facts.storageKey(e) == key);
    await _saveCustomRoots();
    notifyListeners();
    await scan();
    startWatching();
  }

  /// 平台内部扫描根（如 Android 下载目录）：只参与扫描，不写入用户自定义列表。
  void addPlatformRoot(String path) {
    final facts = PlatformFacts.current();
    final p = facts.canonicalStoragePath(path.trim());
    if (p.isEmpty) return;
    final key = facts.storageKey(p);
    if (_platformRoots.any((e) => facts.storageKey(e) == key)) return;
    _platformRoots.add(p);
    if (_loaded) {
      unawaited(scan());
      startWatching();
    } else {
      notifyListeners();
    }
  }

  /// 参与扫描的根目录：自定义优先，其后是平台内部目录与各平台默认目录。
  List<String> get roots {
    final facts = PlatformFacts.current();
    final out = <String>[];
    final seen = <String>{};
    void add(String p) {
      if (p.isEmpty) return;
      final canonical = facts.canonicalStoragePath(p);
      final key = facts.storageKey(canonical);
      if (!seen.add(key)) return;
      out.add(canonical);
    }

    for (final p in _customRoots) {
      add(p);
    }
    for (final p in _platformRoots) {
      add(p);
    }
    for (final p in defaultRoots()) {
      add(p);
    }
    return out;
  }

  /// 平台默认目录。
  ///
  /// 口径：**只扫「音乐」语义的目录**——用户主目录下的 `Music` / `音乐`，以及
  /// Windows 各盘的 `Music` / `音乐` / `歌曲`。规则本体在
  /// `PlatformFacts.defaultMusicRoots()`（S2.3 提出来是为了能对 macOS/Linux
  /// 分支跑断言，不用真有一台那样的机器）。
  ///
  /// 为什么不把「下载 / 桌面 / 文档」纳入默认：那三个目录是杂货铺，递归扫描会把
  /// 聊天软件缓存、录屏、语音消息整片吞进曲库（实测把腾讯的天气视频缓存扫成了
  /// 4 首歌）。需要就手动添加，别替用户做决定。
  static List<String> defaultRoots() =>
      PlatformFacts.current().defaultMusicRoots();

  // ------------------------------------------------------------ 文件监听（S1.3）

  /// 递归监听扫描根：外部新增 / 删除 / 改名不必等重启，也不用点刷新。
  ///
  /// 为什么用 `Directory.watch` 而不是定时轮询：轮询几千个目录要么很贵、要么很慢；
  /// `ReadDirectoryChangesW`（Linux 是 inotify，macOS 是 FSEvents）是内核推送，
  /// 空转成本接近 0。代价是「递归」在各平台实现不一致，所以逐根 try：递归建不起来
  /// 就退化成只监听根目录本身——至少「把歌丢进根目录」能立刻看到。
  final List<StreamSubscription<FileSystemEvent>> _watchSubs = [];
  Timer? _watchTimer;
  bool _rescanQueued = false;
  int _watchEventCount = 0;

  /// 当前是否在监听（至少一个根挂上了）。
  bool get watching => _watchSubs.isNotEmpty;

  /// 累计收到的文件事件数：能直接看出监听是不是真的活着。
  int get watchEventCount => _watchEventCount;

  void startWatching() {
    stopWatching();
    for (final root in roots) {
      if (!PlatformFacts.current().dirExists(root)) continue;
      void onEvent(FileSystemEvent e) => _onFsEvent(e);
      try {
        _watchSubs.add(Directory(root)
            .watch(recursive: true, events: FileSystemEvent.all)
            .listen(onEvent, onError: (Object _) {}, cancelOnError: true));
        continue;
      } catch (_) {
        // 落下去试「只监听根目录」。
      }
      try {
        _watchSubs.add(Directory(root)
            .watch(events: FileSystemEvent.all)
            .listen(onEvent, onError: (Object _) {}, cancelOnError: true));
      } catch (_) {
        // 这个根就是不支持监听（网络盘 / 特殊文件系统）：跳过，不影响其它根。
      }
    }
    notifyListeners();
    _watchLog('watch start roots=${roots.length} subs=${_watchSubs.length}'
        '${_watchSubs.isEmpty ? ' (没有可监听的根)' : ''}');
  }

  void stopWatching() {
    for (final s in _watchSubs) {
      s.cancel();
    }
    _watchSubs.clear();
    _watchTimer?.cancel();
    _watchTimer = null;
  }

  /// 事件过滤：**只认音频文件与目录本身**。
  ///
  /// 不这么收口会被自己刷屏：把封面/索引写进曲库目录、或者用户在里面放张图片，
  /// 都会触发事件，白扫一遍。目录事件要留——删掉一张专辑时，文件夹页签跟着变。
  void _onFsEvent(FileSystemEvent e) {
    _watchEventCount++;
    final audio = AudioTagReader.extensions.contains(_extOf(e.path));
    if (!audio && !e.isDirectory) return;
    _scheduleRescan();
  }

  /// 合并抖动：拖一批文件进去会连着来几十个事件，等安静 1.2 s 再扫一次。
  void _scheduleRescan() {
    _watchTimer?.cancel();
    _watchTimer = Timer(const Duration(milliseconds: 1200), () {
      unawaited(_rescanQuietly());
    });
  }

  /// 监听诊断日志：`%TEMP%\音乐_watch.log`。
  ///
  /// 只在「建监听 / 合并后真正重扫 / 重扫完成」三处写，量很小，但排障时是唯一
  /// 能证明「监听活着且真的扫了」的东西（release 里 `debugPrint` 什么都不输出）。
  void _watchLog(String msg) {
    try {
      final line = '${DateTime.now().toIso8601String()}\t$msg\n';
      File(watchLogPath)
          .writeAsStringSync(line, mode: FileMode.append, flush: true);
    } catch (_) {}
  }

  String get watchLogPath =>
      '${Directory.systemTemp.path}${Platform.pathSeparator}音乐_watch.log';

  Future<void> _rescanQuietly() async {
    if (_scanning) {
      // 扫描途中来的事件：等这一轮结束再补一次，不要丢。
      _rescanQueued = true;
      return;
    }
    _watchLog('rescan begin events=$_watchEventCount roots=${roots.length}');
    await scan(silent: true);
    _watchLog('rescan done tracks=${_tracks.length} errors=$_errors'
        '${_error == null ? '' : ' error=$_error'}');
    if (_rescanQueued) {
      _rescanQueued = false;
      _scheduleRescan();
    }
  }

  @override
  void dispose() {
    stopWatching();
    super.dispose();
  }

  /// 外部（如下载管理器写完旁挂封面/歌词后）请求一次安静重扫。
  /// 走与文件监听相同的 1.2s 合并计时器：正在扫描时不会丢事件。
  void scheduleRefresh() {
    _scheduleRescan();
  }

  // ------------------------------------------------------------ 扫描

  /// 全量扫描（增量复用未变化的条目）。
  ///
  /// [silent] 为 true 时不报进度（后台监听触发的重扫）：曲库页靠 `scanTotal`
  /// 判断要不要画进度条，静默重扫不会让进度条在丢文件时闪一下。
  Future<void> scan({bool silent = false}) {
    if (_scanning) return _activeScan ?? Future<void>.value();
    final future = _runScan(silent: silent);
    _activeScan = future;
    return future.whenComplete(() {
      if (identical(_activeScan, future)) _activeScan = null;
    });
  }

  Future<void> _runScan({required bool silent}) async {
    if (_scanning) return;
    _scanning = true;
    _showProgress = !silent;
    _done = 0;
    _total = 0;
    _errors = 0;
    _error = null;
    notifyListeners();

    final existing = <String, Map<String, Object?>>{
      for (final t in _tracks.values) t.key: t.toJson(),
    };

    ReceivePort? port;
    Isolate? isolate;
    try {
      port = ReceivePort();
      final scanRoots = roots;
      if (scanRoots.isEmpty) {
        _scanning = false;
        _showProgress = false;
        _error = '没有可扫描的目录，请先添加一个音乐文件夹';
        notifyListeners();
        return;
      }
      isolate = await Isolate.spawn(
        _scanWorker,
        <String, Object?>{
          'roots': scanRoots,
          'existing': existing,
          'coverDir': coverDir,
          'decodeDir': decodeCacheDir,
          'kgmMaskPath': kgmMaskPath,
          'reply': port.sendPort,
        },
        debugName: 'library-scan',
      );

      final done = Completer<Map<String, Object?>>();
      var lastNotifyMs = 0;
      final sub = port.listen((msg) {
        if (msg is! Map) return;
        if (msg['type'] == 'progress') {
          if (silent) return;
          _done = (msg['done'] as num?)?.toInt() ?? _done;
          _total = (msg['total'] as num?)?.toInt() ?? _total;
          // 进度回传按 80ms 节流：扫几千首时每个文件都整页重建会掉帧。
          final now = DateTime.now().millisecondsSinceEpoch;
          if (now - lastNotifyMs >= 80) {
            lastNotifyMs = now;
            notifyListeners();
          }
        } else if (msg['type'] == 'done') {
          if (!done.isCompleted) done.complete(msg.cast<String, Object?>());
        } else if (msg['type'] == 'error') {
          if (!done.isCompleted) {
            done.completeError(msg['message']?.toString() ?? '扫描失败');
          }
        }
      });

      final result = await done.future;
      await sub.cancel();

      final list = result['tracks'];
      final next = <String, LocalTrack>{};
      if (list is List) {
        for (final e in list) {
          final t = LocalTrack.fromJson(e);
          if (t != null) next[t.key] = _applyCoverBinding(t);
        }
      }
      _tracks
        ..clear()
        ..addAll(next);
      _errors = (result['errors'] as num?)?.toInt() ?? 0;
      _rev++;
      await _saveIndex();
      // 扫完顺手剪掉「这次扫过、但文件已经不在」的播放统计（S1.7）。
      // roots 传的是本次真实扫的根：外置盘没插时它不在列表里，统计不会被误删。
      unawaited(PlayStatsService.instance
          .pruneToScanned(_tracks.keys, roots)
          .catchError((Object _) => 0));
    } catch (e) {
      _error = '扫描失败：$e';
    } finally {
      port?.close();
      isolate?.kill(priority: Isolate.immediate);
      _scanning = false;
      _showProgress = false;
      notifyListeners();
      // 扫描阶段只做 stat + 明文标签，遇到加密音频先按文件名落占位条目；
      // 这里在扫描结束后另起 isolate 后台补齐加密音频标签，曲库立即显示不转圈。
      _scheduleTagEnrichment();
    }
  }

  // ------------------------------------------------------------ 索引 / 标签补齐

  Future<void> _saveIndex() {
    final task = _indexSaveChain.then((_) => LibraryIndex(dir).save(
          LibraryIndexData(
            roots: roots,
            tracks: Map<String, LocalTrack>.from(_tracks),
            lastScanMs: DateTime.now().millisecondsSinceEpoch,
          ),
        ));
    _indexSaveChain = task.catchError((Object _) {});
    return task;
  }

  void _scheduleTagEnrichment() {
    if (_enriching) {
      _enrichQueued = true;
      return;
    }
    if (!_tracks.values.any((t) => t.tagPending)) return;
    unawaited(_enrichPendingTags());
  }

  Future<void> _enrichPendingTags() async {
    if (_enriching) return;
    final pending = _tracks.values.where((t) => t.tagPending).toList();
    if (pending.isEmpty) return;
    _enriching = true;
    ReceivePort? port;
    Isolate? isolate;
    var applied = 0;
    try {
      port = ReceivePort();
      final done = Completer<void>();
      final sub = port.listen((msg) {
        if (msg is! Map) return;
        final type = msg['type'];
        if (type == 'track') {
          final t = LocalTrack.fromJson(msg['track']);
          if (t != null) {
            final cur = _tracks[t.key];
            // 文件在后台补齐期间被改动/删除：丢弃这份过期结果，等下一轮扫描。
            if (cur != null &&
                cur.sizeBytes == t.sizeBytes &&
                cur.modifiedMs == t.modifiedMs) {
              _tracks[t.key] = t;
              _rev++;
              applied++;
              if (applied % 8 == 0) notifyListeners();
            }
          }
        } else if (type == 'failed') {
          final key = msg['key']?.toString().toLowerCase() ?? '';
          final cur = _tracks[key];
          if (cur != null && cur.tagPending) {
            _tracks[key] = cur.copyWith(tagPending: false);
            _rev++;
            applied++;
          }
        } else if (type == 'done' || type == 'error') {
          if (!done.isCompleted) done.complete();
        }
      });
      isolate = await Isolate.spawn(
        _enrichWorker,
        <String, Object?>{
          'tracks': [for (final t in pending) t.toJson()],
          'coverDir': coverDir,
          'decodeDir': decodeCacheDir,
          'kgmMaskPath': kgmMaskPath,
          'reply': port.sendPort,
        },
        debugName: 'library-tag-enrich',
      );
      await done.future;
      await sub.cancel();
      if (applied > 0) {
        _rev++;
        notifyListeners();
        await _saveIndex();
      }
    } catch (_) {
      // 后台补齐失败不影响曲库展示；pending 标记仍在索引里，下次启动再试。
    } finally {
      port?.close();
      isolate?.kill(priority: Isolate.immediate);
      _enriching = false;
      if (_enrichQueued) {
        _enrichQueued = false;
        _scheduleTagEnrichment();
      }
    }
  }

  // ------------------------------------------------------------ 查询

  /// 全部曲目，按 专辑 → 碟号 → 音轨号 → 标题 排序。
  ///
  /// 结果按 [revision] 缓存：扫描过程中每 40 个文件就会 notify 一次，
  /// 每次都重排几千条会把 UI 拖垮。
  List<LocalTrack> get tracks {
    if (_tracksRev == _rev && _tracksCache != null) return _tracksCache!;
    final list = _tracks.values.toList();
    list.sort((a, b) {
      final byAlbum =
          a.albumKey.toLowerCase().compareTo(b.albumKey.toLowerCase());
      if (byAlbum != 0) return byAlbum;
      if (a.discNo != b.discNo) return a.discNo.compareTo(b.discNo);
      if (a.trackNo != b.trackNo) return a.trackNo.compareTo(b.trackNo);
      return a.title.toLowerCase().compareTo(b.title.toLowerCase());
    });
    _tracksCache = list;
    _tracksRev = _rev;
    return list;
  }

  int _tracksRev = -1;
  List<LocalTrack>? _tracksCache;

  /// 搜索本地曲库；空关键词返回全部。
  ///
  /// 普通关键词口径不变（标题 / 歌手 / 专辑 / 艺术家 / 文件名）；续84 起另支持
  /// `歌手:`、`专辑:`、`格式:` 等字段筛选与 `-` 排除，语法见 [local_search.dart]。
  List<LocalTrack> search(String keyword) {
    final query = parseLocalSearchQuery(keyword);
    final all = tracks;
    if (query.isEmpty) return all;
    return [
      for (final t in all)
        if (matchesLocalSearchQuery(t, query)) t,
    ];
  }

  List<AlbumBucket> get albums {
    if (_albumsRev == _rev && _albumsCache != null) return _albumsCache!;
    final map = <String, List<LocalTrack>>{};
    for (final t in _tracks.values) {
      map.putIfAbsent(t.albumKey, () => <LocalTrack>[]).add(t);
    }
    final list = <AlbumBucket>[];
    map.forEach((_, tracks) {
      tracks.sort((a, b) {
        if (a.discNo != b.discNo) return a.discNo.compareTo(b.discNo);
        if (a.trackNo != b.trackNo) return a.trackNo.compareTo(b.trackNo);
        return a.title.toLowerCase().compareTo(b.title.toLowerCase());
      });
      final first = tracks.first;
      list.add(AlbumBucket(
        name: first.album.isEmpty ? '未知专辑' : first.album,
        artist: first.sortArtist.isEmpty ? '未知歌手' : first.sortArtist,
        tracks: tracks,
      ));
    });
    list.sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    _albumsCache = list;
    _albumsRev = _rev;
    return list;
  }

  int _albumsRev = -1;
  List<AlbumBucket>? _albumsCache;

  List<ArtistBucket> get artists {
    if (_artistsRev == _rev && _artistsCache != null) return _artistsCache!;
    final map = <String, List<LocalTrack>>{};
    for (final t in _tracks.values) {
      final names = t.artists.isEmpty ? <String>['未知歌手'] : t.artists;
      for (final n in names) {
        map.putIfAbsent(n, () => <LocalTrack>[]).add(t);
      }
    }
    final list = [
      for (final e in map.entries) ArtistBucket(name: e.key, tracks: e.value),
    ];
    list.sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    _artistsCache = list;
    _artistsRev = _rev;
    return list;
  }

  int _artistsRev = -1;
  List<ArtistBucket>? _artistsCache;

  List<FolderBucket> get folders {
    if (_foldersRev == _rev && _foldersCache != null) return _foldersCache!;
    final map = <String, List<LocalTrack>>{};
    for (final t in _tracks.values) {
      map.putIfAbsent(t.folder, () => <LocalTrack>[]).add(t);
    }
    final list = [
      for (final e in map.entries) FolderBucket(path: e.key, tracks: e.value),
    ];
    list.sort((a, b) => a.path.toLowerCase().compareTo(b.path.toLowerCase()));
    _foldersCache = list;
    _foldersRev = _rev;
    return list;
  }

  int _foldersRev = -1;
  List<FolderBucket>? _foldersCache;

  /// 数据版本号：曲目集合变动即自增，页面据此决定要不要重建聚合结果。
  int get revision => _rev;

  /// 取某首歌的当前记录（扫描后对象会换新，按 key 取）。
  LocalTrack? trackOf(String path) {
    final facts = PlatformFacts.current();
    final canonical = facts.canonicalStoragePath(path);
    return _tracks[
        facts.isAndroid ? canonical.toLowerCase() : path.toLowerCase()];
  }

  /// 删除本地歌曲：删磁盘上的音频 + 同名歌词/译文/封面 + 索引里的记录。
  ///
  /// 删除失败（无权限/被占用）的文件保留在曲库里，交给调用方提示用户；
  /// 成功后立即更新索引并通知界面，不等文件监听防抖 1.2s。
  Future<LocalDeleteOutcome> deleteTracks(Iterable<LocalTrack> input) async {
    final seen = <String>{};
    final targets = <LocalTrack>[];
    for (final raw in input) {
      final t = _tracks[raw.key] ?? raw;
      if (seen.add(t.key)) targets.add(t);
    }
    if (targets.isEmpty) {
      return const LocalDeleteOutcome(deleted: [], failed: []);
    }
    final targetKeys = targets.map((t) => t.key).toSet();
    final keepStems = <String>{
      for (final t in _tracks.values)
        if (!targetKeys.contains(t.key) && _pathStem(t.path) != null)
          _pathStem(t.path)!.toLowerCase(),
    };
    final deleted = <String>[];
    final failed = <String>[];
    for (final t in targets) {
      try {
        final audio = File(t.path);
        if (await audio.exists()) await audio.delete();
      } catch (_) {
        failed.add(t.path);
        continue;
      }
      final stem = _pathStem(t.path);
      if (stem != null && !keepStems.contains(stem.toLowerCase())) {
        for (final suffix in const [
          '.lrc',
          '.t.lrc',
          '.r.lrc',
          '.jpg',
          '.jpeg',
          '.png',
          '.webp',
          '.music.json',
        ]) {
          try {
            final side = File('$stem$suffix');
            if (await side.exists()) await side.delete();
          } catch (_) {}
        }
      }
      final cover = t.coverPath.trim();
      if (cover.isNotEmpty) {
        try {
          final f = File(cover);
          final parent = f.parent.path.toLowerCase();
          if (parent == coverDir.toLowerCase() && await f.exists()) {
            await f.delete();
          }
        } catch (_) {}
      }
      _tracks.remove(t.key);
      deleted.add(t.path);
    }
    if (deleted.isNotEmpty) {
      _rev++;
      await _saveIndex();
      notifyListeners();
    }
    return LocalDeleteOutcome(deleted: deleted, failed: failed);
  }

  /// 解析**单个文件**（文件关联 / 双击打开 / 拖放用）。
  ///
  /// 与扫描同一套规则，所以打开进来的歌与曲库里的那一条完全一致：同样的
  /// 标题优先级、同样的封面落地目录、同样的稳定 id。
  ///
  /// 顺序：索引命中且磁盘状态未变 → 直接用（零 IO）；否则现场解析一次。
  /// 返回 null 表示文件不存在或读不出来，调用方负责退回「按文件名拆」。
  Future<LocalTrack?> readOne(String path) async {
    final facts = PlatformFacts.current();
    final canonical = facts.canonicalStoragePath(path);
    final f = File(canonical);
    if (!f.existsSync()) return null;
    final hit = trackOf(canonical);
    if (hit != null) {
      try {
        final st = f.statSync();
        if (st.size == hit.sizeBytes &&
            st.modified.millisecondsSinceEpoch == hit.modifiedMs) {
          return _applyCoverBinding(hit);
        }
      } catch (_) {}
    }
    Directory(openCoverDir).createSync(recursive: true);
    final st = f.statSync();
    final json = await _buildTrack(canonical, st.size,
        st.modified.millisecondsSinceEpoch, openCoverDir, <String>{},
        decodeDir: decodeCacheDir, kgmMaskPath: kgmMaskPath);
    final built = LocalTrack.fromJson(json);
    return built == null ? null : _applyCoverBinding(built);
  }

  /// 把一批本地曲目转成播放器认识的 `Song`。
  List<T> mapSongs<T>(
          Iterable<LocalTrack> list, T Function(LocalTrack) build) =>
      [for (final t in list) build(t)];
}

// ============================================================ isolate 侧

/// 扫描工作线程。
///
/// 只做三件事：枚举文件 → 复用未变化条目 / 解析新条目 → 落地封面。
/// 与主线程只通过可序列化的 Map 通信（原生对象不能跨 isolate 传）。
Future<void> _scanWorker(Map<String, Object?> msg) async {
  final reply = msg['reply'] as SendPort;
  try {
    final roots = (msg['roots'] as List).cast<String>();
    final existing = (msg['existing'] as Map).cast<String, Object?>();
    final coverDir = msg['coverDir'] as String;
    final decodeDir = msg['decodeDir'] as String? ?? '';
    final kgmMaskPath = msg['kgmMaskPath'] as String? ?? '';

    final files = <String, List<int>>{}; // path key -> [size, mtimeMs]
    final facts = PlatformFacts.current();
    for (final root in roots) {
      final dir = Directory(root);
      if (!dir.existsSync()) continue;
      try {
        await for (final entity
            in dir.list(recursive: true, followLinks: false)) {
          if (entity is! File) continue;
          final ext = _extOf(entity.path);
          if (!AudioTagReader.extensions.contains(ext)) continue;
          // Android 的 /sdcard 与 /storage/emulated/0 指向同一物理目录；
          // 先归一别名再转小写做 key，避免同一文件被两个根各记一条。
          final canonical = facts.canonicalStoragePath(entity.path);
          final key = canonical.toLowerCase();
          if (files.containsKey(key)) continue;
          try {
            final st = entity.statSync();
            files[key] = [st.size, st.modified.millisecondsSinceEpoch];
          } catch (_) {}
        }
      } catch (_) {
        // 单个目录无权限 / 被占用：跳过，不让整盘扫描失败。
      }
    }

    final total = files.length;
    reply.send({'type': 'progress', 'done': 0, 'total': total});

    Directory(coverDir).createSync(recursive: true);
    final usedCovers = <String>{};
    final out = <Map<String, Object?>>[];
    var errors = 0;
    var done = 0;

    for (final entry in files.entries) {
      final key = entry.key;
      final size = entry.value[0];
      final mtime = entry.value[1];
      var track = _reuse(existing[key], key, size, mtime, usedCovers);
      if (track == null) {
        try {
          track = await _buildTrack(key, size, mtime, coverDir, usedCovers,
              decodeDir: decodeDir,
              kgmMaskPath: kgmMaskPath,
              decodeEncrypted: false);
        } catch (_) {
          errors++;
        }
      }
      if (track != null) out.add(track);
      done++;
      if (done % 40 == 0) {
        reply.send({'type': 'progress', 'done': done, 'total': total});
      }
    }

    // 清掉不再被引用的封面缓存。
    try {
      for (final f in Directory(coverDir).listSync()) {
        if (f is File && !usedCovers.contains(f.uri.pathSegments.last)) {
          try {
            f.deleteSync();
          } catch (_) {}
        }
      }
    } catch (_) {}

    reply.send({
      'type': 'done',
      'tracks': out,
      'errors': errors,
      'total': total,
    });
  } catch (e) {
    reply.send({'type': 'error', 'message': '$e'});
  }
}

/// 后台补齐加密音频标签的工作线程。
///
/// 只处理扫描阶段留下的 `tagPending` 占位条目：逐首解码到缓存读真实标签与封面，
/// 每完成一首就回传一条，主线程增量更新曲库（不阻塞首页渲染）。
Future<void> _enrichWorker(Map<String, Object?> msg) async {
  final reply = msg['reply'] as SendPort;
  try {
    final rawTracks = (msg['tracks'] as List).whereType<Map>().toList();
    final coverDir = msg['coverDir'] as String;
    final decodeDir = msg['decodeDir'] as String? ?? '';
    final kgmMaskPath = msg['kgmMaskPath'] as String? ?? '';
    try {
      Directory(coverDir).createSync(recursive: true);
    } catch (_) {}
    final usedCovers = <String>{};
    for (final raw in rawTracks) {
      final track = LocalTrack.fromJson(raw);
      if (track == null) continue;
      try {
        final built = await _buildTrack(
          track.path,
          track.sizeBytes,
          track.modifiedMs,
          coverDir,
          usedCovers,
          decodeDir: decodeDir,
          kgmMaskPath: kgmMaskPath,
          decodeEncrypted: true,
        );
        reply.send({'type': 'track', 'track': built});
      } catch (_) {
        reply.send({'type': 'failed', 'key': track.key});
      }
    }
    reply.send({'type': 'done'});
  } catch (e) {
    reply.send({'type': 'error', 'message': '$e'});
  }
}

Map<String, Object?>? _reuse(
  Object? old,
  String key,
  int size,
  int mtime,
  Set<String> usedCovers,
) {
  if (old is! Map) return null;
  final s = (old['sizeBytes'] as num?)?.toInt() ?? -1;
  final m = (old['modifiedMs'] as num?)?.toInt() ?? -1;
  if (s != size || m != mtime) return null;
  final cover = old['coverPath']?.toString() ?? '';
  if (cover.isNotEmpty) {
    if (!File(cover).existsSync()) return null; // 缓存被清过，重解析
    usedCovers.add(cover.split(RegExp(r'[\\/]')).last);
  } else if (_sidecarCoverPath(old['path']?.toString() ?? key) != null) {
    // 下载完成后补写了同名封面：文件本身没变，也要重新解析一次把封面带出来。
    return null;
  }
  if (old['hasLyrics'] != true &&
      _hasSidecarLrc(old['path']?.toString() ?? key)) {
    return null;
  }
  if ((old['album']?.toString().trim() ?? '').isEmpty &&
      _readSidecarMeta(old['path']?.toString() ?? key) != null) {
    // 下载完成后补写了同名元数据：旧索引缺少专辑/歌手时重新解析补全。
    return null;
  }
  final t = LocalTrack.fromJson(old);
  if (t == null) return null;
  return t.toJson();
}

Future<Map<String, Object?>> _buildTrack(
  String path,
  int size,
  int mtime,
  String coverDir,
  Set<String> usedCovers, {
  String decodeDir = '',
  String kgmMaskPath = '',
  bool decodeEncrypted = true,
}) async {
  final tag = await AudioTagReader.read(
    path,
    decodeCacheDir: decodeDir.isEmpty ? null : decodeDir,
    kgmMaskPath: kgmMaskPath.isEmpty ? null : kgmMaskPath,
    allowEncryptedDecode: decodeEncrypted,
  );
  final encrypted = EncryptedAudio.isEncryptedExtension(path);
  final tagPending = encrypted &&
      !decodeEncrypted &&
      tag.title.trim().isEmpty &&
      tag.artists.isEmpty;

  var title = tag.title.trim();
  var artists = List<String>.from(tag.artists);
  var album = tag.album.trim();
  var albumArtist = tag.albumArtist.trim();
  var sourceId = '';
  final sideMeta = _readSidecarMeta(path);
  if (sideMeta != null) {
    final t = sideMeta['title']?.toString().trim() ?? '';
    if (t.isNotEmpty) title = t;
    final rawArtists = sideMeta['artists'];
    if (rawArtists is List) {
      final parsed = [
        for (final a in rawArtists)
          if (a.toString().trim().isNotEmpty) a.toString().trim(),
      ];
      if (parsed.isNotEmpty) artists = parsed;
    }
    final al = sideMeta['album']?.toString().trim() ?? '';
    if (al.isNotEmpty) album = al;
    final aa = sideMeta['albumArtist']?.toString().trim() ?? '';
    if (aa.isNotEmpty) albumArtist = aa;
    final sid = sideMeta['sourceId']?.toString().trim() ?? '';
    if (sid.isNotEmpty) sourceId = sid;
  }
  if (title.isEmpty) {
    final base = _baseName(path);
    final parts = base.split(' - ');
    if (parts.length > 1) {
      if (artists.isEmpty) artists = [parts.first.trim()];
      title = parts.sublist(1).join(' - ').trim();
    } else {
      title = base.trim();
    }
  }
  if (title.isEmpty) title = _baseName(path);

  var coverPath = '';
  final cover = tag.cover;
  if (cover != null && cover.isNotEmpty) {
    final ext = tag.coverMime.contains('png')
        ? '.png'
        : (tag.coverMime.contains('webp') ? '.webp' : '.jpg');
    final name = '${fnv1a(path.toLowerCase()).toRadixString(16)}$ext';
    final out = File('$coverDir${Platform.pathSeparator}$name');
    try {
      out.writeAsBytesSync(cover, flush: true);
      coverPath = out.path;
      usedCovers.add(name);
    } catch (_) {
      coverPath = '';
    }
  }
  // 无内嵌封面时，认同名旁挂封面（下载时写入的 `<歌名>.jpg`，或用户自备）。
  if (coverPath.isEmpty) {
    final side = _sidecarCoverPath(path);
    if (side != null) coverPath = side;
  }

  var durationMs = tag.durationMs;
  var bitrate = tag.bitrate;
  // FLAC / MP4 没给码率时按大小与时长估算（界面上够用，且不谎报精确值）。
  if (bitrate == 0 && durationMs > 0 && size > 0) {
    bitrate = (size * 8 * 1000 / durationMs).round();
  }

  final track = LocalTrack(
    path: path,
    title: title,
    artists: artists,
    album: album,
    albumArtist: albumArtist,
    genre: tag.genre.trim(),
    trackNo: tag.trackNo,
    discNo: tag.discNo,
    year: tag.year,
    durationMs: durationMs,
    bitrate: bitrate,
    sampleRate: tag.sampleRate,
    channels: tag.channels,
    sizeBytes: size,
    modifiedMs: mtime,
    coverPath: coverPath,
    hasLyrics: tag.lyrics.trim().isNotEmpty || _hasSidecarLrc(path),
    tagPending: tagPending,
    sourceId: sourceId,
  );
  return track.toJson();
}

/// 下载时写入的同名元数据（`<歌名>.music.json`），解析失败按无处理。
Map<String, dynamic>? _readSidecarMeta(String path) {
  final stem = _pathStem(path);
  if (stem == null) return null;
  try {
    final f = File('$stem.music.json');
    if (!f.existsSync()) return null;
    final decoded = jsonDecode(f.readAsStringSync());
    return decoded is Map ? Map<String, dynamic>.from(decoded) : null;
  } catch (_) {
    return null;
  }
}

/// 同名 `.lrc` 是否存在（只 stat，不读内容）。
bool _hasSidecarLrc(String path) {
  final stem = _pathStem(path);
  if (stem == null) return false;
  try {
    return File('$stem.lrc').existsSync();
  } catch (_) {
    return false;
  }
}

/// 与音频同名的旁挂封面：`<stem>.jpg/.jpeg/.png/.webp`。
String? _sidecarCoverPath(String path) {
  final stem = _pathStem(path);
  if (stem == null) return null;
  for (final ext in const ['.jpg', '.jpeg', '.png', '.webp']) {
    final p = '$stem$ext';
    try {
      if (File(p).existsSync()) return p;
    } catch (_) {}
  }
  return null;
}

/// 去掉扩展名的完整路径；没有扩展名或隐藏文件返回 null。
String? _pathStem(String path) {
  final name = path.split(RegExp(r'[\\/]')).last;
  final dot = name.lastIndexOf('.');
  if (dot <= 0) return null;
  return path.substring(0, path.length - (name.length - dot));
}

String _extOf(String path) {
  final dot = path.lastIndexOf('.');
  return dot < 0 ? '' : path.substring(dot).toLowerCase();
}

String _baseName(String path) {
  final i = path.lastIndexOf(RegExp(r'[\\/]'));
  final name = i < 0 ? path : path.substring(i + 1);
  final dot = name.lastIndexOf('.');
  return dot <= 0 ? name : name.substring(0, dot);
}
