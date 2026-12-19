import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../framework/source/music_source.dart';
import '../library/download_http.dart';
import '../library/download_rules.dart';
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

/// 下载管理：把在线歌曲保存到本地目录（默认「用户\音乐\音乐下载」，
/// 该目录在本地曲库默认扫描范围内，下载完成自动出现在本地曲库）。
///
/// 续91：底层走 [HttpFileDownloader]（`.part` 原子落盘、四道超时、取消、
/// 长度校验、失败清理）；本类只负责队列、状态与 UI 通知。不兜底、不兼容。
class DownloadManager extends ChangeNotifier {
  DownloadManager._();
  static final DownloadManager instance = DownloadManager._();

  static const _prefsKey = 'app_download_dir';
  static const Duration _urlResolveTimeout = Duration(seconds: 20);

  final List<DownloadTask> tasks = [];
  String _dir = defaultDir();
  bool _working = false;

  String get dir => _dir;

  /// 当前正在排队或下载的任务数。
  int get activeCount => tasks.where((t) => t.isActive).length;

  static String defaultDir() {
    final env = Platform.environment;
    final home = env['USERPROFILE'] ?? env['HOME'] ?? Directory.current.path;
    final sep = Platform.pathSeparator;
    return [home, 'Music', '音乐下载'].join(sep);
  }

  Future<void> init() async {
    final prefs = ProfileStore.instance;
    _dir = prefs.getString(_prefsKey) ?? defaultDir();
    notifyListeners();
  }

  /// 修改下载目录（把 / 与 \ 统一成当前平台分隔符）。
  Future<void> setDir(String v) async {
    final sep = Platform.pathSeparator;
    var p = v.trim();
    if (p.isEmpty) return;
    p = p.replaceAll(RegExp(r'[\\/]+'), sep);
    if (p.length > 1 && p.endsWith(sep)) {
      p = p.substring(0, p.length - 1);
    }
    _dir = p;
    final prefs = ProfileStore.instance;
    await prefs.setString(_prefsKey, p);
    notifyListeners();
  }

  /// 加入下载队列（重复任务忽略；失败/取消任务可 [retry] 重试）。
  void enqueue(Song song, MusicSource api) {
    if (song.filePath != null) return; // 本地歌无需下载
    if (tasks.any((t) =>
        t.song.id == song.id &&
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
      final urls = await api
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
      t
        ..path = outcome.path
        ..progress = 1
        ..status = DownloadStatus.done
        ..error = null;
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
