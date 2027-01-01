import 'package:flutter/foundation.dart';

import '../framework/source/music_source.dart';
import '../framework/source/song_source_router.dart';

/// 封面兜底解析适配层：缓存、探测中标记与失败冷却保存在 Dart 内存镜像，
/// 界面构建与播放页高频读取不触发 Rust FFI；插件 `songsDetail` 调用仍为异步。
class CoverResolver {
  CoverResolver._();
  static final CoverResolver instance = CoverResolver._();

  MusicSource? _source;
  SongSourceRouter? _router;

  void attach(MusicSource source) => _source = source;
  void attachRouter(SongSourceRouter router) => _router = router;

  final ValueNotifier<int> resolver = ValueNotifier<int>(0);

  int get _nowMs => DateTime.now().millisecondsSinceEpoch;

  static const int _failCooldownMs = 5 * 60 * 1000;
  final Map<String, _CoverEntry> _entries = <String, _CoverEntry>{};

  String _key(int id, String sourceId) => '${sourceId.trim()}#$id';

  _CoverEntry? _entry(int id, String sourceId) => _entries[_key(id, sourceId)];

  bool _blocked(_CoverEntry? e, int now) =>
      e != null &&
      e.failedAtMs > 0 &&
      now > 0 &&
      now - e.failedAtMs < _failCooldownMs;

  String? coverFor(int id, {String sourceId = ''}) {
    final e = _entry(id, sourceId);
    final url = e?.url ?? '';
    return url.isNotEmpty ? url : null;
  }

  Future<void> ensureCover(int id, {String sourceId = ''}) async {
    if (id <= 0) return;
    final now = _nowMs;
    final existing = _entry(id, sourceId);
    if (existing != null) {
      if (existing.url.isNotEmpty || existing.tried || _blocked(existing, now)) {
        return;
      }
    }
    final src = _router?.resolveSourceId(
          songId: id,
          sourceId: sourceId,
          action: '封面',
        ) ??
        _source;
    if (src == null) return;
    final key = _key(id, sourceId);
    final entry = _entries.putIfAbsent(key, _CoverEntry.new);
    entry.tried = true;
    try {
      final songs = await src.songsDetail([id]);
      if (songs.isNotEmpty) {
        final pic = songs.first.coverUrl.trim();
        if (pic.isNotEmpty) {
          entry
            ..url = pic
            ..failedAtMs = 0
            ..tried = false;
          resolver.value++;
          return;
        }
      }
      entry
        ..failedAtMs = _nowMs
        ..tried = false;
    } catch (_) {
      entry
        ..failedAtMs = _nowMs
        ..tried = false;
    }
  }
}

class _CoverEntry {
  String url = '';
  bool tried = false;
  int failedAtMs = 0;
}
