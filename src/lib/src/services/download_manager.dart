import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'profile_store.dart';

import '../models/models.dart';
import '../framework/source/music_source.dart';
import 'app_settings.dart';

/// 下载任务状态。
enum DownloadStatus { waiting, downloading, done, error }

/// 单个下载任务（进度随下载推进刷新）。
class DownloadTask {
  DownloadTask(this.song);
  final Song song;
  double progress = 0;
  DownloadStatus status = DownloadStatus.waiting;
  String? path;
  String? error;
}

/// 下载管理：把在线歌曲保存到本地目录（默认「用户\音乐\音乐下载」，
/// 该目录在本地曲库默认扫描范围内，下载完成自动出现在本地曲库）。
class DownloadManager extends ChangeNotifier {
  DownloadManager._();
  static final DownloadManager instance = DownloadManager._();

  static const _prefsKey = 'ncm_download_dir';

  final List<DownloadTask> tasks = [];
  String _dir = defaultDir();
  bool _working = false;

  String get dir => _dir;

  static String defaultDir() {
    final home = Platform.environment['USERPROFILE'] ?? 'C:\\Users\\Admin';
    return '$home\\Music\\音乐下载';
  }

  Future<void> init() async {
    final prefs = ProfileStore.instance;
    _dir = prefs.getString(_prefsKey) ?? defaultDir();
    notifyListeners();
  }

  /// 修改下载目录（自动把 / 转 \）。
  Future<void> setDir(String v) async {
    final p = v.trim().replaceAll('/', '\\');
    if (p.isEmpty) return;
    _dir = p;
    final prefs = ProfileStore.instance;
    await prefs.setString(_prefsKey, p);
    notifyListeners();
  }

  /// 加入下载队列（重复任务忽略；失败任务可 [retry] 重试）。
  void enqueue(Song song, MusicSource api) {
    if (song.filePath != null) return; // 本地歌无需下载
    if (tasks.any((t) =>
        t.song.id == song.id && t.status != DownloadStatus.error)) {
      return;
    }
    tasks.insert(0, DownloadTask(song));
    notifyListeners();
    _pump(api);
  }

  /// 重试失败任务。
  void retry(DownloadTask t, MusicSource api) {
    if (t.status != DownloadStatus.error) return;
    t
      ..status = DownloadStatus.waiting
      ..error = null
      ..progress = 0;
    notifyListeners();
    _pump(api);
  }

  /// 移除一条任务记录（不删已下载文件）。
  void remove(DownloadTask t) {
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

  static const _ua =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/122.0.0.0 Safari/537.36';

  Future<void> _download(DownloadTask t, MusicSource api) async {
    t.status = DownloadStatus.downloading;
    notifyListeners();
    try {
      final urls = await api.songUrls([t.song.id], br: AppSettings.instance.qualityBr);
      final url = urls[t.song.id];
      if (url == null || url.isEmpty) {
        throw Exception('无可用音源（无版权或需要会员）');
      }
      // 扩展名跟真实文件走，取不到默认 .mp3。
      String ext = '.mp3';
      try {
        final seg = Uri.parse(url).path;
        final dot = seg.lastIndexOf('.');
        if (dot > 0) {
          final e = seg.substring(dot).toLowerCase();
          if (const ['.mp3', '.flac', '.m4a', '.aac', '.ogg', '.wav', '.opus']
              .contains(e)) {
            ext = e;
          }
        }
      } catch (_) {}
      final name = _safeName('${t.song.artistText} - ${t.song.name}') + ext;
      Directory(_dir).createSync(recursive: true);
      final file = File('$_dir\\$name');
      final req = http.Request('GET', Uri.parse(url))
        ..headers['User-Agent'] = _ua
        ..headers['Referer'] = 'https://music.163.com';
      final resp = await http.Client().send(req);
      if (resp.statusCode != 200) {
        throw Exception('下载失败（HTTP ${resp.statusCode}）');
      }
      final total = resp.contentLength ?? 0;
      final sink = file.openWrite();
      var received = 0;
      await for (final chunk in resp.stream) {
        sink.add(chunk);
        received += chunk.length;
        if (total > 0) {
          final p = received / total;
          if (p - t.progress > 0.01) {
            t.progress = p;
            notifyListeners();
          }
        }
      }
      await sink.flush();
      await sink.close();
      t
        ..path = file.path
        ..progress = 1
        ..status = DownloadStatus.done;
    } catch (e) {
      t
        ..status = DownloadStatus.error
        ..error = '$e';
    }
    notifyListeners();
  }

  static String _safeName(String name) {
    var s = name.replaceAll(RegExp(r'[\\/:*?"<>|]'), '_').trim();
    while (s.endsWith('.') || s.endsWith(' ')) {
      s = s.substring(0, s.length - 1);
    }
    return s.isEmpty ? '未命名' : s;
  }
}
