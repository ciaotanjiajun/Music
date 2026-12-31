import 'package:flutter/foundation.dart';

import '../framework/source/music_source.dart';
import '../framework/source/song_source_router.dart';
import 'rust_core.dart';

/// 封面兜底解析适配层：缓存、探测中标记、失败 5 分钟冷却与清理全部由
/// Rust `media.cover*` 命令负责；Dart 只调用插件 `songsDetail` 并转发结果。
class CoverResolver {
  CoverResolver._();
  static final CoverResolver instance = CoverResolver._();

  MusicSource? _source;
  SongSourceRouter? _router;

  void attach(MusicSource source) => _source = source;
  void attachRouter(SongSourceRouter router) => _router = router;

  final ValueNotifier<int> resolver = ValueNotifier<int>(0);

  int get _nowMs => DateTime.now().millisecondsSinceEpoch;

  Map<String, dynamic> _status(int id, String sourceId) {
    final out = RustCore.coreCommand('media', 'coverStatus', {
      'id': id,
      'sourceId': sourceId,
      'nowMs': _nowMs,
    });
    final r = out['result'];
    return r is Map ? Map<String, dynamic>.from(r) : const {};
  }

  void _tried(int id, String sourceId, bool value) {
    RustCore.coreCommand(
        'media', 'coverTried', {'id': id, 'sourceId': sourceId, 'tried': value});
  }

  String? coverFor(int id, {String sourceId = ''}) {
    final r = _status(id, sourceId);
    final url = (r['url'] ?? '').toString();
    return r['cached'] == true && url.isNotEmpty ? url : null;
  }

  Future<void> ensureCover(int id, {String sourceId = ''}) async {
    if (id <= 0) return;
    final status = _status(id, sourceId);
    if (status['cached'] == true || status['tried'] == true || status['blocked'] == true) {
      return;
    }
    final src = _router?.resolveSourceId(
          songId: id,
          sourceId: sourceId,
          action: '封面',
        ) ??
        _source;
    if (src == null) return;
    _tried(id, sourceId, true);
    try {
      final songs = await src.songsDetail([id]);
      if (songs.isNotEmpty) {
        final pic = songs.first.coverUrl.trim();
        if (pic.isNotEmpty) {
          RustCore.coreCommand('media', 'coverRecord',
              {'id': id, 'sourceId': sourceId, 'url': pic});
          resolver.value++;
          return;
        }
      }
      RustCore.coreCommand('media', 'coverFail',
          {'id': id, 'sourceId': sourceId, 'nowMs': _nowMs});
    } catch (_) {
      RustCore.coreCommand('media', 'coverFail',
          {'id': id, 'sourceId': sourceId, 'nowMs': _nowMs});
    } finally {
      _tried(id, sourceId, false);
    }
  }
}
