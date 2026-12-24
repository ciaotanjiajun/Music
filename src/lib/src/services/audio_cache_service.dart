/// 在线歌曲自动缓存（边播边存，LRU 容量上限）。
///
/// - 播放在线歌曲时若命中缓存直接本地秒开；未命中则正常在线播放，同时在后台
///   把音频流写进缓存目录（带 .part 原子落盘 + 读取空闲超时）。
/// - 缓存按 `sourceId|songId|br` 建索引，索引落盘在 `<数据根>/cache/audio/index.json`；
///   启动时清理丢失文件，超出容量按最近最少使用淘汰。
/// - 关闭开关后不再命中也不下载；已有缓存保留，可在设置页手动清除。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';

import '../library/encrypted_audio.dart';
import '../library/local_track.dart' show fnv1a;
import '../models/models.dart';
import 'app_settings.dart';
import 'network_router.dart';
import 'profile_store.dart';

class AudioCacheHit {
  const AudioCacheHit(this.key, this.path);
  final String key;
  final String path;
}

class AudioCacheEntry {
  AudioCacheEntry({
    required this.key,
    required this.file,
    required this.size,
    required this.br,
    required this.savedAt,
    required this.lastAccess,
    this.title = '',
    this.artist = '',
  });

  final String key;
  String file;
  int size;
  final int br;
  final int savedAt;
  int lastAccess;
  final String title;
  final String artist;

  Map<String, Object?> toJson() => <String, Object?>{
        'key': key,
        'file': file,
        'size': size,
        'br': br,
        'savedAt': savedAt,
        'lastAccess': lastAccess,
        if (title.isNotEmpty) 'title': title,
        if (artist.isNotEmpty) 'artist': artist,
      };

  static AudioCacheEntry? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final key = raw['key']?.toString() ?? '';
    final file = raw['file']?.toString() ?? '';
    if (key.isEmpty || file.isEmpty) return null;
    int intOf(Object? v) => v is num ? v.toInt() : 0;
    return AudioCacheEntry(
      key: key,
      file: file,
      size: intOf(raw['size']),
      br: intOf(raw['br']),
      savedAt: intOf(raw['savedAt']),
      lastAccess: intOf(raw['lastAccess']),
      title: raw['title']?.toString() ?? '',
      artist: raw['artist']?.toString() ?? '',
    );
  }
}

class _CacheJob {
  const _CacheJob(this.key, this.song, this.br, this.url, this.headers);
  final String key;
  final Song song;
  final int br;
  final String url;
  final Map<String, String> headers;
}

class AudioCacheService extends ChangeNotifier {
  AudioCacheService._();
  static final AudioCacheService instance = AudioCacheService._();

  static const String _defaultUserAgent =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/122.0.0.0 Safari/537.36';

  final Map<String, AudioCacheEntry> _entries = <String, AudioCacheEntry>{};
  final Set<String> _inflight = <String>{};
  final List<_CacheJob> _queue = <_CacheJob>[];
  final Map<String, HttpClient> _clients = <String, HttpClient>{};
  int _active = 0;
  bool _loaded = false;
  int _generation = 0;
  Timer? _persistTimer;
  Future<void> _persistChain = Future<void>.value();

  String get cacheDir =>
      '${ProfileStore.instance.rootPath}${Platform.pathSeparator}cache${Platform.pathSeparator}audio';

  String get decodedCacheDir =>
      '${ProfileStore.instance.rootPath}${Platform.pathSeparator}cache${Platform.pathSeparator}decoded';

  String get _indexPath => '$cacheDir${Platform.pathSeparator}index.json';

  bool get enabled => AppSettings.instance.audioCacheEnabled;
  int get limitBytes => AppSettings.instance.audioCacheLimitMb * 1024 * 1024;
  int get limitMb => AppSettings.instance.audioCacheLimitMb;
  int get count => _entries.length;
  int get activeDownloads => _inflight.length;
  int get totalBytes => _entries.values.fold<int>(0, (sum, e) => sum + e.size);
  bool get loaded => _loaded;

  static String keyFor(Song song, int br) => '${song.sourceId}|${song.id}|$br';

  Future<void> init() async {
    if (_loaded) return;
    _loaded = true;
    try {
      final dir = Directory(cacheDir);
      if (!await dir.exists()) await dir.create(recursive: true);
      final indexFile = File(_indexPath);
      if (await indexFile.exists()) {
        final raw = jsonDecode(await indexFile.readAsString());
        if (raw is Map && raw['entries'] is List) {
          for (final e in raw['entries'] as List) {
            final entry = AudioCacheEntry.fromJson(e);
            if (entry == null) continue;
            final f = File('$cacheDir${Platform.pathSeparator}${entry.file}');
            try {
              if (!await f.exists()) continue;
              final len = await f.length();
              if (len <= 0) continue;
              entry.size = len;
              _entries[entry.key] = entry;
            } catch (_) {}
          }
        }
      }
      // 清理缓存目录里无主残留（.part / 索引里没有的旧文件）。
      try {
        final referenced = _entries.values.map((e) => e.file).toSet();
        await for (final entity in dir.list(followLinks: false)) {
          if (entity is! File) continue;
          final name = entity.uri.pathSegments.last;
          if (name == 'index.json') continue;
          if (name.endsWith('.part')) continue;
          if (_inflight.isNotEmpty || _active > 0) break;
          if (!referenced.contains(name)) {
            try {
              await entity.delete();
            } catch (_) {}
          }
        }
      } catch (_) {}
      await _trim();
      await _persistNow();
    } catch (e) {
      debugPrint('[audio-cache] init failed: $e');
    }
    notifyListeners();
  }

  /// 查缓存（会刷新最近使用时间）；未命中返回 null。
  AudioCacheHit? lookup(Song song, int br) {
    if (!enabled || song.filePath != null) return null;
    final key = keyFor(song, br);
    final entry = _entries[key];
    if (entry == null) return null;
    final path = '$cacheDir${Platform.pathSeparator}${entry.file}';
    try {
      final f = File(path);
      if (!f.existsSync() || f.lengthSync() <= 0) {
        _entries.remove(key);
        _schedulePersist();
        return null;
      }
    } catch (_) {
      return null;
    }
    entry.lastAccess = DateTime.now().millisecondsSinceEpoch;
    _schedulePersist();
    return AudioCacheHit(key, path);
  }

  /// 播放成功后调用：后台缓存该在线歌曲（同一 key 只下一次）。
  void cacheSong({
    required Song song,
    required int br,
    required String url,
    required Map<String, String> headers,
  }) {
    if (!enabled) return;
    if (song.filePath != null || url.trim().isEmpty) return;
    final key = keyFor(song, br);
    if (_entries.containsKey(key)) return;
    if (_inflight.contains(key)) return;
    if (_queue.any((j) => j.key == key)) return;
    _queue
        .add(_CacheJob(key, song, br, url, Map<String, String>.from(headers)));
    _pump();
  }

  void _pump() {
    while (_active < 2 && _queue.isNotEmpty) {
      final job = _queue.removeAt(0);
      if (_entries.containsKey(job.key) || _inflight.contains(job.key)) {
        continue;
      }
      _active++;
      _inflight.add(job.key);
      unawaited(_runJob(job).whenComplete(() {
        _active--;
        _inflight.remove(job.key);
        _clients.remove(job.key);
        _pump();
      }));
    }
  }

  Future<void> _runJob(_CacheJob job) async {
    final gen = _generation;
    await NetworkRouter.instance.ensureDetected();
    final dir = Directory(cacheDir);
    try {
      if (!await dir.exists()) await dir.create(recursive: true);
    } catch (_) {}
    final hash = fnv1a(job.key).toRadixString(16).padLeft(8, '0');
    final tmpPath =
        '$cacheDir${Platform.pathSeparator}$hash.${DateTime.now().microsecondsSinceEpoch}.part';
    final tmp = File(tmpPath);
    HttpClient? client;
    IOSink? sink;
    try {
      client = NetworkRouter.instance.createHttpClient(
        NetworkRouter.instance.purposeForSource(
          job.song.sourceId,
          url: Uri.tryParse(job.url),
        ),
        sourceId: job.song.sourceId,
      )..connectionTimeout = const Duration(seconds: 10);
      if (gen == _generation) _clients[job.key] = client;
      final uri = Uri.tryParse(job.url.trim());
      if (uri == null) throw const FormatException('缓存地址无效');
      final req = await client.getUrl(uri).timeout(const Duration(seconds: 20));
      req.followRedirects = true;
      req.maxRedirects = 6;
      req.headers.set(HttpHeaders.userAgentHeader, _defaultUserAgent);
      job.headers.forEach((k, v) {
        if (v.isNotEmpty) req.headers.set(k, v);
      });
      final resp = await req.close().timeout(const Duration(seconds: 20));
      if (resp.statusCode < 200 || resp.statusCode >= 300) {
        await resp.drain<void>().catchError((_) {});
        throw HttpException('HTTP ${resp.statusCode}');
      }
      final contentType = resp.headers.contentType?.mimeType ?? '';
      if (contentType.startsWith('text/') || contentType.contains('json')) {
        await resp.drain<void>().catchError((_) {});
        throw const HttpException('缓存响应不是音频');
      }
      sink = tmp.openWrite();
      var total = 0;
      final maxBytes = limitBytes > 0 ? limitBytes : 2 * 1024 * 1024 * 1024;
      await for (final chunk in resp.timeout(const Duration(seconds: 25))) {
        total += chunk.length;
        if (total > maxBytes) {
          throw const HttpException('音频超过缓存容量上限');
        }
        sink.add(chunk);
      }
      await sink.flush();
      await sink.close();
      sink = null;
      if (total <= 0) throw const HttpException('缓存内容为空');
      if (gen != _generation) return;

      final first = await _readHead(tmpPath, 16);
      final fallback = _extFromContentType(contentType) ??
          _extFromUrl(job.url) ??
          _guessExtFromSong(job.song);
      final ext = EncryptedAudio.sniffExtension(first, fallback: fallback);
      final finalName = '$hash.${ext.isEmpty ? 'mp3' : ext}';
      final finalFile = File('$cacheDir${Platform.pathSeparator}$finalName');
      final old = _entries[job.key];
      if (old != null && old.file != finalName) {
        try {
          await File('$cacheDir${Platform.pathSeparator}${old.file}').delete();
        } catch (_) {}
      }
      try {
        if (await finalFile.exists()) await finalFile.delete();
        await tmp.rename(finalFile.path);
      } catch (_) {
        // Windows 文件被占用时退回复制写入。
        await finalFile.writeAsBytes(await tmp.readAsBytes(), flush: true);
        try {
          await tmp.delete();
        } catch (_) {}
      }
      if (gen != _generation) {
        try {
          await finalFile.delete();
        } catch (_) {}
        return;
      }
      final now = DateTime.now().millisecondsSinceEpoch;
      _entries[job.key] = AudioCacheEntry(
        key: job.key,
        file: finalName,
        size: total,
        br: job.br,
        savedAt: now,
        lastAccess: now,
        title: job.song.name,
        artist: job.song.artists.join(' / '),
      );
      await _trim();
      _schedulePersist();
      notifyListeners();
    } catch (e) {
      debugPrint('[audio-cache] download failed ${job.song.name}: $e');
    } finally {
      try {
        await sink?.close();
      } catch (_) {}
      try {
        if (await tmp.exists()) await tmp.delete();
      } catch (_) {}
      try {
        client?.close(force: true);
      } catch (_) {}
    }
  }

  Future<Uint8List> _readHead(String path, int n) async {
    RandomAccessFile? raf;
    try {
      raf = await File(path).open();
      return await raf.read(n);
    } catch (_) {
      return Uint8List(0);
    } finally {
      try {
        await raf?.close();
      } catch (_) {}
    }
  }

  static String? _extFromContentType(String mime) {
    final m = mime.toLowerCase();
    if (m.contains('flac')) return 'flac';
    if (m.contains('mpeg') || m.contains('mp3')) return 'mp3';
    if (m.contains('mp4') || m.contains('m4a')) return 'm4a';
    if (m.contains('ogg') || m.contains('opus')) return 'ogg';
    if (m.contains('wav')) return 'wav';
    if (m.contains('aac')) return 'aac';
    return null;
  }

  static String? _extFromUrl(String url) {
    try {
      final uri = Uri.parse(url);
      if (uri.pathSegments.isEmpty) return null;
      final seg = uri.pathSegments.last;
      final dot = seg.lastIndexOf('.');
      if (dot < 0) return null;
      final ext = seg.substring(dot + 1).toLowerCase();
      const allowed = <String>{
        'mp3',
        'flac',
        'm4a',
        'aac',
        'ogg',
        'oga',
        'opus',
        'wav',
      };
      return allowed.contains(ext) ? ext : null;
    } catch (_) {
      return null;
    }
  }

  static String _guessExtFromSong(Song song) {
    final u = song.coverUrl.toLowerCase();
    if (u.endsWith('.flac')) return 'flac';
    return 'mp3';
  }

  /// 删掉一条缓存（例如缓存文件损坏播放失败时）。
  void removeByKey(String key) {
    final entry = _entries.remove(key);
    if (entry == null) return;
    try {
      File('$cacheDir${Platform.pathSeparator}${entry.file}').deleteSync();
    } catch (_) {}
    _schedulePersist();
    notifyListeners();
  }

  /// 修改容量上限后调用：立即按 LRU 淘汰到新上限内。
  Future<void> applyLimitChange() async {
    await _trim();
    _schedulePersist();
    notifyListeners();
  }

  Future<void> _trim() async {
    final limit = limitBytes;
    if (limit <= 0) return;
    final list = _entries.values.toList()
      ..sort((a, b) => a.lastAccess.compareTo(b.lastAccess));
    var total = list.fold<int>(0, (s, e) => s + e.size);
    var idx = 0;
    while (total > limit && idx < list.length) {
      final e = list[idx++];
      try {
        await File('$cacheDir${Platform.pathSeparator}${e.file}').delete();
      } catch (_) {}
      _entries.remove(e.key);
      total -= e.size;
    }
  }

  /// 清空在线歌曲缓存。
  Future<void> clearAll() async {
    _generation++;
    _queue.clear();
    for (final c in _clients.values) {
      try {
        c.close(force: true);
      } catch (_) {}
    }
    _clients.clear();
    final files = _entries.values.map((e) => e.file).toList();
    _entries.clear();
    for (final name in files) {
      try {
        await File('$cacheDir${Platform.pathSeparator}$name').delete();
      } catch (_) {}
    }
    try {
      final dir = Directory(cacheDir);
      if (await dir.exists()) {
        await for (final entity in dir.list(followLinks: false)) {
          if (entity is File) {
            try {
              await entity.delete();
            } catch (_) {}
          }
        }
      }
    } catch (_) {}
    await _persistNow();
    notifyListeners();
  }

  /// 清空本地加密格式解码缓存（下次播放/扫描时按需重解）。
  Future<void> clearDecodedCache() async {
    try {
      final dir = Directory(decodedCacheDir);
      if (await dir.exists()) {
        await for (final entity in dir.list(followLinks: false)) {
          if (entity is File) {
            try {
              await entity.delete();
            } catch (_) {}
          }
        }
      }
    } catch (_) {}
    notifyListeners();
  }

  void _schedulePersist() {
    _persistTimer?.cancel();
    _persistTimer = Timer(const Duration(milliseconds: 800), () {
      unawaited(_persistNow());
    });
  }

  Future<void> _persistNow() {
    final payload = jsonEncode(<String, Object?>{
      'version': 1,
      'entries': [for (final e in _entries.values) e.toJson()],
    });
    _persistChain = _persistChain.then((_) async {
      try {
        final dir = Directory(cacheDir);
        if (!await dir.exists()) await dir.create(recursive: true);
        final tmp =
            File('$_indexPath.${DateTime.now().microsecondsSinceEpoch}.part');
        await tmp.writeAsString(payload, flush: true);
        try {
          await tmp.rename(_indexPath);
        } catch (_) {
          await File(_indexPath).writeAsString(payload, flush: true);
          try {
            await tmp.delete();
          } catch (_) {}
        }
      } catch (_) {}
    });
    return _persistChain;
  }
}
