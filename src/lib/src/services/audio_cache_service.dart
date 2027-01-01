/// 在线歌曲自动缓存（边播边存，LRU 容量上限）。
///
/// - 播放在线歌曲时若命中缓存直接本地秒开；未命中则正常在线播放，同时在后台
///   把音频流写进缓存目录（带 .part 原子落盘 + 读取空闲超时）。
/// - 缓存按 `sourceId|songId|br` 建索引，索引落盘在 `<数据根>/cache/audio/index.json`；
///   启动时清理丢失文件，超出容量按最近最少使用淘汰。
/// - 关闭开关后不再命中也不下载；已有缓存保留，可在设置页手动清除。
library;

import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';

import '../models/models.dart';
import 'app_settings.dart';
import 'business_core.dart';
import 'network_router.dart';
import 'profile_store.dart';
import 'rust_http.dart';

Map<String, dynamic> _storage(String action, Map<String, dynamic> payload) {
  final env = BusinessCore.instance.command('storage', action, payload);
  if (env['ok'] != true) {
    throw StateError('storage.$action 失败：${env['error']}');
  }
  return Map<String, dynamic>.from(env['result'] as Map);
}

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
  final Map<String, int> _jobs = <String, int>{};
  int _active = 0;
  bool _loaded = false;
  int _generation = 0;
  Timer? _persistTimer;
  Future<void> _persistChain = Future<void>.value();

  String get cacheDir =>
      '${ProfileStore.instance.rootPath}${Platform.pathSeparator}cache${Platform.pathSeparator}audio';

  String get decodedCacheDir =>
      '${ProfileStore.instance.rootPath}${Platform.pathSeparator}cache${Platform.pathSeparator}decoded';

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
      final r = _storage('audioCacheLoad', {
        'cacheDir': cacheDir,
        'limitBytes': limitBytes,
        'canCleanOrphans': _inflight.isEmpty && _active == 0,
      });
      _entries.clear();
      for (final raw in r['entries'] as List) {
        final entry = AudioCacheEntry.fromJson(raw);
        if (entry != null) _entries[entry.key] = entry;
      }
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
    final ok = _storage('audioCacheCheckFile', {
      'cacheDir': cacheDir,
      'file': entry.file,
    })['ok'] == true;
    if (!ok) {
      _entries.remove(key);
      _schedulePersist();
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
        _jobs.remove(job.key);
        _pump();
      }));
    }
  }

  Future<void> _runJob(_CacheJob job) async {
    final gen = _generation;
    try {
      await NetworkRouter.instance.ensureDetected();
      final uri = Uri.tryParse(job.url.trim());
      final purpose = NetworkRouter.instance.purposeForSource(
        job.song.sourceId,
        url: uri,
      );
      final decision =
          NetworkRouter.instance.resolveRoute(purpose, sourceId: job.song.sourceId);
      var proxy = '';
      if (decision.usesProxy && uri != null && !NetworkRouter.isDirectUri(uri)) {
        proxy = rustProxyUrlFromFindProxy(decision.findProxy, uri);
      }
      final old = _entries[job.key];
      final id = await rustHttpSubmitAudioCache({
        'key': job.key,
        'cacheDir': cacheDir,
        'url': job.url.trim(),
        'headers': job.headers,
        'userAgent': _defaultUserAgent,
        'maxBytes': limitBytes > 0 ? limitBytes : 2 * 1024 * 1024 * 1024,
        if (old != null) 'oldFile': old.file,
        if (job.song.coverUrl.isNotEmpty) 'coverUrl': job.song.coverUrl,
        if (proxy.isNotEmpty) 'proxy': proxy,
        'connectMs': 10000,
        'responseMs': 20000,
        'readMs': 25000,
        'timeoutMs': 600000,
      });
      _jobs[job.key] = id;
      if (gen != _generation) {
        rustHttpCancel(id);
        return;
      }
      final result = await rustHttpWaitJob(id);
      if (gen != _generation) {
        final path = result['path']?.toString() ?? '';
        if (path.isNotEmpty) {
          BusinessCore.instance
              .command('platform', 'fileRemove', {'path': path});
        }
        return;
      }
      if (result['ok'] != true) {
        debugPrint(
            '[audio-cache] download failed ${job.song.name}: ${result['message']}');
        return;
      }
      final now = DateTime.now().millisecondsSinceEpoch;
      _entries[job.key] = AudioCacheEntry(
        key: job.key,
        file: result['file'].toString(),
        size: (result['size'] as num?)?.toInt() ?? 0,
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
    }
  }

  /// 删掉一条缓存（例如缓存文件损坏播放失败时）。
  void removeByKey(String key) {
    final entry = _entries.remove(key);
    if (entry == null) return;
    _storage('audioCacheRemoveFile', {
      'cacheDir': cacheDir,
      'file': entry.file,
    });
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
    final r = _storage('audioCacheTrim', {
      'cacheDir': cacheDir,
      'limitBytes': limit,
      'entries': [for (final e in _entries.values) e.toJson()],
    });
    _entries.clear();
    for (final raw in r['entries'] as List) {
      final e = AudioCacheEntry.fromJson(raw);
      if (e != null) _entries[e.key] = e;
    }
  }

  /// 清空在线歌曲缓存。
  Future<void> clearAll() async {
    _generation++;
    _queue.clear();
    for (final id in _jobs.values) {
      rustHttpCancel(id);
    }
    _jobs.clear();
    _entries.clear();
    _storage('clearFilesInDir', {'dir': cacheDir});
    await _persistNow();
    notifyListeners();
  }

  /// 清空本地加密格式解码缓存（下次播放/扫描时按需重解）。
  Future<void> clearDecodedCache() async {
    _storage('clearFilesInDir', {'dir': decodedCacheDir});
    notifyListeners();
  }

  void _schedulePersist() {
    _persistTimer?.cancel();
    _persistTimer = Timer(const Duration(milliseconds: 800), () {
      unawaited(_persistNow());
    });
  }

  Future<void> _persistNow() {
    final entries = [for (final e in _entries.values) e.toJson()];
    _persistChain = _persistChain.then((_) async {
      try {
        _storage('audioCachePersist', {
          'cacheDir': cacheDir,
          'entries': entries,
        });
      } catch (_) {}
    });
    return _persistChain;
  }
}
