import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../framework/platform/platform_shell.dart';
import '../framework/source/music_source.dart';
import '../framework/source/song_source_router.dart';
import '../library/download_http.dart';
import '../library/download_metadata.dart';
import '../library/download_rules.dart';
import '../library/library_service.dart';
import '../models/models.dart';
import 'app_settings.dart';
import 'profile_store.dart';

/// 下载任务状态。
enum DownloadStatus { waiting, downloading, done, error, canceled }

/// 单个下载任务（进度随下载推进刷新）。
class DownloadTask {
  DownloadTask(this.song);

  final Song song;
  double progress = 0;
  DownloadStatus status = DownloadStatus.waiting;

  /// 最终文件路径；下载开始后即记录目标路径，失败时同时用于定位 `.part`。
  String? path;
  String? error;

  /// 本次入队 / 重试时显式传入的音源（仅当前进程有效，不持久化）。
  MusicSource? _submitApi;

  /// 正在进行的下载令牌与完成信号（仅下载中有效）。
  DownloadCancelToken? _token;
  Completer<void>? _done;

  /// 最终文件对应的 `.part` 路径（用于清理与持久化定位）。
  String? get partialPath {
    final p = path;
    if (p == null || p.isEmpty) return null;
    return partialPathFor(p);
  }

  /// 是否属于「排队中 / 下载中」的活动任务。
  bool get isActive =>
      status == DownloadStatus.waiting || status == DownloadStatus.downloading;

  /// 是否可重试（失败或被取消）。
  bool get canRetry =>
      status == DownloadStatus.error || status == DownloadStatus.canceled;
}

/// 下载管理：把在线歌曲保存到本地目录（桌面默认「系统用户\Music」，
/// Android 默认公共存储 `/storage/emulated/0/Music`），
/// 该目录在本地曲库默认扫描范围内，下载完成自动出现在本地曲库）。
///
/// 底层走 [HttpFileDownloader]（`.part` 原子落盘、断点续传、四道超时、取消、
/// 长度校验）；任务列表持久化到 [ProfileStore]，重启后恢复等待 / 可重试记录。
class DownloadManager extends ChangeNotifier {
  DownloadManager._();
  static final DownloadManager instance = DownloadManager._();

  SongSourceRouter? _sourceRouter;

  /// 装配统一歌曲来源路由；下载请求按 `Song.sourceId` 发给所属插件。
  void attachSourceRouter(SongSourceRouter router) {
    _sourceRouter = router;
    if (_initialized) resumePending();
  }

  /// 来源插件就绪 / 变化后调用：重新扫描等待任务，不依赖页面传入的音源。
  void resumePending() {
    if (!_initialized) return;
    unawaited(_pump());
  }

  void _log(String message) => debugPrint('[download] $message');

  MusicSource? _safeLookup(String sourceId) {
    try {
      return _sourceRouter?.lookup?.call(sourceId);
    } catch (_) {
      return null;
    }
  }

  String _sourceIdOf(MusicSource source) {
    try {
      return source.id;
    } catch (_) {
      return '';
    }
  }

  /// 找出任务应使用的来源插件。
  ///
  /// 优先按歌曲 `sourceId` 通过 [SongSourceRouter.lookup] 解析；恢复任务没有
  /// 页面临时传入的 api，插件尚未就绪时返回 null，由调用方保持等待状态。
  MusicSource? _resolveForTask(DownloadTask t) {
    final router = _sourceRouter;
    final id = t.song.sourceId.trim();
    if (router != null) {
      if (id.isNotEmpty) {
        final hit = _safeLookup(id);
        if (hit != null) return hit;
        final submit = t._submitApi;
        if (submit != null) {
          if (_sourceIdOf(submit) == id) return submit;
          // 单源测试或没有 lookup 回调时允许沿用显式提交的音源。
          if (router.lookup == null) return submit;
        }
        return null;
      }
      return t._submitApi ?? router.active;
    }
    if (id.isNotEmpty) {
      final submit = t._submitApi;
      if (submit != null && _sourceIdOf(submit) == id) return submit;
      return null;
    }
    return t._submitApi;
  }

  static const _prefsKey = 'app_download_dir';
  static const _tasksKey = 'app_download_tasks';
  static const Duration _urlResolveTimeout = Duration(seconds: 20);
  static const Duration _progressPersistInterval = Duration(seconds: 1);

  final List<DownloadTask> tasks = [];
  String _dir = defaultDir();
  bool _working = false;
  bool _initialized = false;
  bool _restored = false;
  DateTime? _lastProgressPersistAt;

  String get dir => _dir;

  /// 当前正在排队或下载的任务数。
  int get activeCount => tasks.where((t) => t.isActive).length;

  /// 当前平台默认下载目录：系统用户的 Music 文件夹。
  static String defaultDir() {
    if (Platform.isAndroid) return '/storage/emulated/0/Music';
    final env = Platform.environment;
    final home = env['USERPROFILE'] ?? env['HOME'] ?? Directory.current.path;
    return [home, 'Music'].join(Platform.pathSeparator);
  }

  /// 历史默认目录（桌面 `用户\Music\音乐下载`；Android 旧版还有应用专属
  /// 外部目录与 `/Music/音乐下载`）。仅用于把未自定义过的旧默认值迁移到
  /// 新的系统 Music 目录，用户手动选过的自定义目录不受影响。
  static String legacyDefaultDir() {
    final env = Platform.environment;
    final home = env['USERPROFILE'] ?? env['HOME'] ?? Directory.current.path;
    return [home, 'Music', '音乐下载'].join(Platform.pathSeparator);
  }

  static bool isLegacyDefaultPath(String saved) {
    if (saved == legacyDefaultDir()) return true;
    if (!Platform.isAndroid) return false;
    final s = saved.replaceAll('\\', '/').toLowerCase();
    return s.endsWith('/android/data/com.rinagi.music/files/music/音乐下载') ||
        s == '/music/音乐下载';
  }

  /// 当前平台默认下载目录（Android 为公共 Music 文件夹）。
  static Future<String> resolveDefaultDir() async => defaultDir();

  /// Android 写公共 Music 目录前确认「所有文件访问权限」；需要时拉起系统
  /// 授权页并返回最终结果。其它平台或应用专属目录直接放行。
  Future<bool> ensureWritableAccess() async {
    if (!Platform.isAndroid) return true;
    final lower = _dir.replaceAll('\\', '/').toLowerCase();
    final needsAllFiles = lower.startsWith('/storage/') &&
        !lower.contains('/android/data/') &&
        !lower.contains('/android/obb/');
    if (!needsAllFiles) return true;
    try {
      final shell = PlatformShell.instance;
      if (await shell.hasAllFilesAccess()) return true;
      return await shell.requestAllFilesAccess();
    } catch (_) {
      return false;
    }
  }

  Future<void> init() async {
    final prefs = ProfileStore.instance;
    final saved = prefs.getString(_prefsKey)?.trim();
    if (saved != null && saved.isNotEmpty && !isLegacyDefaultPath(saved)) {
      _dir = saved;
    } else {
      final target = await resolveDefaultDir();
      _dir = target;
      if (saved != target) {
        await prefs.setString(_prefsKey, target);
      }
    }
    if (!_restored) {
      _restored = true;
      _restoreTasks();
    }
    _initialized = true;
    notifyListeners();
    // 启动后自动继续等待中的任务；来源插件还没就绪的任务会在
    // resumePending() 时再次被拉起，不会直接判失败。
    unawaited(_pump());
  }

  /// 仅测试使用：清空内存任务与恢复标记（不改持久化键，便于测试预置数据）。
  @visibleForTesting
  void debugResetForTesting() {
    _working = false;
    _initialized = false;
    _restored = false;
    _lastProgressPersistAt = null;
    tasks.clear();
  }

  /// 修改下载保存目录：校验绝对路径、创建目录并做一次真实写入探测。
  ///
  /// 校验失败抛 [DownloadException]（消息可直接展示），不改动当前设置。
  Future<void> setDir(String v) async {
    final sep = Platform.pathSeparator;
    var p = v.trim();
    if (p.isEmpty) throw const DownloadException('保存位置不能为空');
    p = p.replaceAll(RegExp(r'[\\/]+'), sep);
    if (p.length > 1 && p.endsWith(sep)) {
      p = p.substring(0, p.length - 1);
    }
    final absolute = Platform.isWindows
        ? RegExp(r'^([a-zA-Z]:\\|\\\\)').hasMatch(p)
        : p.startsWith('/');
    if (!absolute) {
      throw const DownloadException(
          '请输入完整路径 | 例如 D:\\音乐 或 /storage/emulated/0/Music');
    }
    final dir = Directory(p);
    try {
      await dir.create(recursive: true);
      if (!await dir.exists()) {
        throw const DownloadException('无法创建保存目录');
      }
      final probe = File(
          '$p$sep.doubao_write_probe_${DateTime.now().microsecondsSinceEpoch}');
      await probe.writeAsString('ok', flush: true);
      await probe.delete();
    } on DownloadException {
      rethrow;
    } on FileSystemException catch (e) {
      throw DownloadException('目录不可写 | ${e.osError?.message ?? e.message}');
    } catch (e) {
      throw DownloadException('目录不可写 | $e');
    }
    // 目录变更不迁移旧 `.part`：之后按新目录重新计算目标路径从头下载。
    _dir = p;
    final prefs = ProfileStore.instance;
    await prefs.setString(_prefsKey, p);
    LibraryService.instance.addPlatformRoot(p);
    notifyListeners();
  }

  /// 加入下载队列（同一 `sourceId + id` 去重；失败 / 取消任务用 [retry]）。
  void enqueue(Song song, MusicSource api) {
    if (song.filePath != null) return; // 本地歌无需下载
    if (tasks
        .any((t) => t.song.id == song.id && t.song.sourceId == song.sourceId)) {
      return;
    }
    final task = DownloadTask(song).._submitApi = api;
    tasks.insert(0, task);
    notifyListeners();
    _persistNow();
    unawaited(_pump());
  }

  /// 重试失败或被取消的任务；复用已有 `.part` 续传。
  void retry(DownloadTask t, MusicSource api) {
    if (!t.canRetry) return;
    t
      .._submitApi = api
      ..status = DownloadStatus.waiting
      ..error = null;
    notifyListeners();
    _persistNow();
    unawaited(_pump());
  }

  /// 取消等待中或下载中的任务；用户主动取消会清理 `.part` 与元信息。
  Future<void> cancel(DownloadTask t) async {
    if (t.status == DownloadStatus.waiting) {
      await _cleanupPartial(t);
      t
        ..status = DownloadStatus.canceled
        ..error = null
        ..path = null
        ..progress = 0;
      notifyListeners();
      _persistNow();
      return;
    }
    if (t.status != DownloadStatus.downloading) return;
    final token = t._token;
    final done = t._done;
    if (token == null || done == null) return;
    token.cancel();
    await done.future;
  }

  /// 移除一条任务记录（不删已下载成品；清理该任务的 `.part` 与元信息）。
  void remove(DownloadTask t) {
    final path = t.path;
    if (t.status == DownloadStatus.downloading) {
      unawaited(cancel(t));
    } else {
      unawaited(_cleanupPartialPath(path));
    }
    tasks.remove(t);
    notifyListeners();
    _persistNow();
  }

  /// 清空已完成记录。
  void clearDone() {
    tasks.removeWhere((t) => t.status == DownloadStatus.done);
    notifyListeners();
    _persistNow();
  }

  // ------------------------------------------------------------ 持久化

  String _encodeTasks() {
    final list = <Map<String, Object?>>[];
    for (final t in tasks) {
      // 已完成任务不需要恢复，也不写入持久化列表。
      if (t.status == DownloadStatus.done) continue;
      list.add({
        'song': t.song.toSourceJson(),
        'status': t.status.name,
        'progress': t.progress,
        'error': t.error,
        'path': t.path,
        'partialPath': t.partialPath,
      });
    }
    return jsonEncode({'version': 1, 'tasks': list});
  }

  void _persistNow() {
    _lastProgressPersistAt = DateTime.now();
    unawaited(ProfileStore.instance.setString(_tasksKey, _encodeTasks()));
  }

  void _persistProgress() {
    final now = DateTime.now();
    final last = _lastProgressPersistAt;
    if (last != null && now.difference(last) < _progressPersistInterval) {
      return;
    }
    _persistNow();
  }

  void _restoreTasks() {
    final raw = ProfileStore.instance.getString(_tasksKey);
    if (raw == null || raw.trim().isEmpty) return;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return;
      final list = decoded['tasks'];
      if (list is! List) return;
      final seen = <String>{};
      final restored = <DownloadTask>[];
      for (final item in list) {
        if (item is! Map) continue;
        final songMap = item['song'];
        if (songMap is! Map) continue;
        final song = Song.fromJson(Map<String, dynamic>.from(songMap));
        if (song.filePath != null) continue;
        if (song.id == 0 && song.name.trim().isEmpty) continue;
        final key = _taskKey(song);
        if (!seen.add(key)) continue;
        final statusName = (item['status'] ?? '').toString();
        DownloadStatus status;
        switch (statusName) {
          case 'waiting':
          case 'downloading':
            status = DownloadStatus.waiting;
            break;
          case 'error':
            status = DownloadStatus.error;
            break;
          case 'canceled':
            status = DownloadStatus.canceled;
            break;
          default:
            // done 或未知状态：不恢复。
            continue;
        }
        final t = DownloadTask(song)
          ..status = status
          ..progress =
              ((item['progress'] as num?)?.toDouble() ?? 0).clamp(0.0, 1.0)
          ..error = item['error'] is String ? item['error'] as String : null
          ..path = item['path'] is String ? item['path'] as String : null;
        restored.add(t);
      }
      if (restored.isNotEmpty) tasks.addAll(restored);
    } catch (e) {
      _log('restore tasks failed: $e');
    }
  }

  String _taskKey(Song song) => '${song.sourceId}\u0000${song.id}';

  Future<void> _cleanupPartial(DownloadTask t) => _cleanupPartialPath(t.path);

  Future<void> _cleanupPartialPath(String? finalPath) async {
    if (finalPath == null || finalPath.isEmpty) return;
    for (final p in [
      partialPathFor(finalPath),
      partialMetaPathFor(finalPath)
    ]) {
      try {
        final f = File(p);
        if (await f.exists()) await f.delete();
      } catch (_) {}
    }
  }

  // ------------------------------------------------------------ 下载队列

  Future<void> _pump() async {
    if (_working) return;
    _working = true;
    try {
      while (true) {
        DownloadTask? next;
        MusicSource? source;
        for (final t in List<DownloadTask>.of(tasks)) {
          if (t.status != DownloadStatus.waiting) continue;
          final resolved = _resolveForTask(t);
          if (resolved == null) {
            // 来源插件尚未就绪：保持等待，等 resumePending() 再试。
            continue;
          }
          next = t;
          source = resolved;
          break;
        }
        if (next == null || source == null) break;
        await _download(next, source);
      }
    } finally {
      _working = false;
    }
  }

  Future<void> _download(DownloadTask t, MusicSource routedApi) async {
    final token = DownloadCancelToken();
    final done = Completer<void>();
    t._token = token;
    t._done = done;
    t
      ..status = DownloadStatus.downloading
      ..error = null;
    notifyListeners();
    _persistNow();
    try {
      final urls = await routedApi
          .songUrls([t.song.id], br: AppSettings.instance.qualityBr).timeout(
        _urlResolveTimeout,
        onTimeout: () => throw const DownloadException('获取下载地址超时 | 20 秒'),
      );
      if (token.isCanceled) throw const DownloadCanceled();
      final stream = urls[t.song.id];
      if (stream == null || stream.url.isEmpty) {
        throw const DownloadException('无可用音源 | 无版权或需要会员');
      }
      final ext = audioExtensionFromUrl(stream.url);
      if (ext != null) {
        final sep = Platform.pathSeparator;
        final dir = _dir.replaceAll(RegExp(r'[\\/]+$'), '');
        final fileName = downloadFileName(
          stem: '${t.song.artistText} - ${t.song.name}',
          extension: ext,
        );
        final finalPath = dir.isEmpty ? fileName : '$dir$sep$fileName';
        if (t.path != finalPath) {
          // 目录变化不迁移旧 `.part`，按新目录重新开始。
          t.path = finalPath;
          t.progress = 0;
        }
      }
      final outcome = await const HttpFileDownloader().download(
        url: stream.url,
        headers: stream.headers,
        sourceId: t.song.sourceId,
        directory: _dir,
        stem: '${t.song.artistText} - ${t.song.name}',
        cancelToken: token,
        onProgress: (received, total) {
          if (total <= 0) return;
          final p = downloadProgress(received, total);
          if (p - t.progress >= 0.01 && p < 1.0) {
            t.progress = p;
            notifyListeners();
            _persistProgress();
          }
        },
      );
      if (token.isCanceled) throw const DownloadCanceled();
      // 旁挂封面 / 歌词 / 元数据：失败不阻断音频下载成功，任意一项成功都
      // 触发一次安静重扫把封面与歌词带进索引。
      final meta = await const DownloadMetadataWriter().write(
        audioPath: outcome.path,
        song: t.song,
        api: routedApi,
      );
      if (token.isCanceled) throw const DownloadCanceled();
      t
        ..path = outcome.path
        ..progress = 1
        ..status = DownloadStatus.done
        ..error = null;
      if (meta.anySaved || outcome.skippedExisting) {
        LibraryService.instance.scheduleRefresh();
      }
    } on DownloadCanceled {
      await _cleanupPartial(t);
      t
        ..status = DownloadStatus.canceled
        ..error = null
        ..path = null
        ..progress = 0;
    } on DownloadException catch (e) {
      t
        ..status = DownloadStatus.error
        ..error = e.message;
    } on TimeoutException {
      t
        ..status = DownloadStatus.error
        ..error = '获取下载地址超时 | 20 秒';
    } catch (e) {
      t
        ..status = DownloadStatus.error
        ..error = '$e';
    } finally {
      t._token = null;
      t._done = null;
      if (!done.isCompleted) done.complete();
      notifyListeners();
      _persistNow();
    }
  }
}
