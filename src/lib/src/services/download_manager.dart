import 'dart:async';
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
  String? path;
  String? error;

  /// 正在进行的下载令牌与完成信号（仅下载中有效）。
  DownloadCancelToken? _token;
  Completer<void>? _done;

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
/// 续91：底层走 [HttpFileDownloader]（`.part` 原子落盘、四道超时、取消、
/// 长度校验、失败清理）；本类只负责队列、状态与 UI 通知。不兜底、不兼容。
class DownloadManager extends ChangeNotifier {
  DownloadManager._();
  static final DownloadManager instance = DownloadManager._();

  SongSourceRouter? _sourceRouter;

  /// 装配统一歌曲来源路由；下载请求按 `Song.sourceId` 发给所属插件。
  void attachSourceRouter(SongSourceRouter router) => _sourceRouter = router;

  MusicSource _apiForSong(Song song, MusicSource fallback) {
    final router = _sourceRouter;
    if (router != null) {
      return router.resolve(song, preferred: fallback, action: '下载');
    }
    final id = song.sourceId.trim();
    if (id.isEmpty) return fallback;
    String fallbackId = '';
    try {
      fallbackId = fallback.id;
    } catch (_) {}
    if (fallbackId != id) {
      debugPrint('[song-route] 下载 未找到来源插件，回退当前音源 '
          'songId=${song.id} sourceId=$id active=$fallbackId');
    }
    return fallback;
  }

  static const _prefsKey = 'app_download_dir';
  static const Duration _urlResolveTimeout = Duration(seconds: 20);

  final List<DownloadTask> tasks = [];
  String _dir = defaultDir();
  bool _working = false;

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
    // 已保存且不是历史默认值：零等待直接使用（保留用户手动选过的目录）。
    if (saved != null && saved.isNotEmpty && !isLegacyDefaultPath(saved)) {
      _dir = saved;
      notifyListeners();
      return;
    }
    final target = await resolveDefaultDir();
    _dir = target;
    if (saved != target) {
      await prefs.setString(_prefsKey, target);
    }
    notifyListeners();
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
    _dir = p;
    final prefs = ProfileStore.instance;
    await prefs.setString(_prefsKey, p);
    LibraryService.instance.addPlatformRoot(p);
    notifyListeners();
  }

  /// 加入下载队列（重复任务忽略；失败/取消任务可 [retry] 重试）。
  void enqueue(Song song, MusicSource api) {
    if (song.filePath != null) return; // 本地歌无需下载
    if (tasks.any((t) =>
        t.song.id == song.id &&
        t.song.sourceId == song.sourceId &&
        t.status != DownloadStatus.error &&
        t.status != DownloadStatus.canceled)) {
      return;
    }
    tasks.insert(0, DownloadTask(song));
    notifyListeners();
    unawaited(_pump(api));
  }

  /// 重试失败或被取消的任务。
  void retry(DownloadTask t, MusicSource api) {
    if (!t.canRetry) return;
    t
      ..status = DownloadStatus.waiting
      ..error = null
      ..path = null
      ..progress = 0;
    notifyListeners();
    unawaited(_pump(api));
  }

  /// 取消等待中或下载中的任务；等 `.part` 清理完才返回。
  Future<void> cancel(DownloadTask t) async {
    if (t.status == DownloadStatus.waiting) {
      t
        ..status = DownloadStatus.canceled
        ..error = null
        ..path = null
        ..progress = 0;
      notifyListeners();
      return;
    }
    if (t.status != DownloadStatus.downloading) return;
    final token = t._token;
    final done = t._done;
    if (token == null || done == null) return;
    token.cancel();
    await done.future;
  }

  /// 移除一条任务记录（不删已下载文件；活动任务先取消并清理 `.part`）。
  void remove(DownloadTask t) {
    if (t.status == DownloadStatus.downloading) {
      unawaited(cancel(t));
    }
    tasks.remove(t);
    notifyListeners();
  }

  /// 清空已完成记录。
  void clearDone() {
    tasks.removeWhere((t) => t.status == DownloadStatus.done);
    notifyListeners();
  }

  Future<void> _pump(MusicSource api) async {
    if (_working) return;
    _working = true;
    try {
      while (true) {
        DownloadTask? next;
        for (final t in tasks) {
          if (t.status == DownloadStatus.waiting) {
            next = t;
            break;
          }
        }
        if (next == null) break;
        await _download(next, api);
      }
    } finally {
      _working = false;
    }
  }

  Future<void> _download(DownloadTask t, MusicSource api) async {
    final token = DownloadCancelToken();
    final done = Completer<void>();
    t._token = token;
    t._done = done;
    t
      ..status = DownloadStatus.downloading
      ..error = null
      ..path = null
      ..progress = 0;
    notifyListeners();
    try {
      final routedApi = _apiForSong(t.song, api);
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
      t
        ..status = DownloadStatus.canceled
        ..error = null
        ..path = null
        ..progress = 0;
    } on DownloadException catch (e) {
      t
        ..status = DownloadStatus.error
        ..error = e.message
        ..path = null
        ..progress = 0;
    } on TimeoutException {
      t
        ..status = DownloadStatus.error
        ..error = '获取下载地址超时 | 20 秒'
        ..path = null
        ..progress = 0;
    } catch (e) {
      t
        ..status = DownloadStatus.error
        ..error = '$e'
        ..path = null
        ..progress = 0;
    } finally {
      t._token = null;
      t._done = null;
      if (!done.isCompleted) done.complete();
      notifyListeners();
    }
  }
}
