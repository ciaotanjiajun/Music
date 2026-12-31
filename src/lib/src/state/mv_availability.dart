import 'package:flutter/foundation.dart';

import '../framework/source/music_source.dart';
import '../services/rust_core.dart';

/// MV 可播性适配层：可播判定、TTL 缓存、失效与清空全部由 Rust `media.mv*`
/// 命令负责；Dart 只保留并发请求合并与插件 `mv.detail` 调用。
class MvAvailability extends ChangeNotifier {
  MvAvailability._();

  static final MvAvailability instance = MvAvailability._();

  final Map<String, Future<bool>> _inFlight = {};

  String _key(String sourceId, int mvId) => '$sourceId#$mvId';

  int get _nowMs => DateTime.now().millisecondsSinceEpoch;

  Map<String, dynamic> _query(String sourceId, int mvId) {
    final out = RustCore.coreCommand('media', 'mvQuery', {
      'sourceId': sourceId,
      'mvId': mvId,
      'nowMs': _nowMs,
    });
    final r = out['result'];
    return r is Map ? Map<String, dynamic>.from(r) : const {};
  }

  bool isPlayable(String sourceId, int mvId) {
    if (sourceId.isEmpty || mvId <= 0) return false;
    return _query(sourceId, mvId)['playable'] == true;
  }

  SourceMv? cachedDetail(String sourceId, int mvId) {
    if (sourceId.isEmpty || mvId <= 0) return null;
    final r = _query(sourceId, mvId);
    if (r['playable'] != true) return null;
    final d = r['detail'];
    if (d is! Map) return null;
    return SourceMv.fromJson(Map<String, dynamic>.from(d));
  }

  Future<bool> ensure(MusicSource source, int mvId) {
    if (source.id.isEmpty || mvId <= 0) return Future<bool>.value(false);
    final key = _key(source.id, mvId);
    final pending = _inFlight[key];
    if (pending != null) return pending;
    final q = _query(source.id, mvId);
    if (q['known'] == true) {
      return Future<bool>.value(q['playable'] == true);
    }
    final future = _probe(source, mvId);
    _inFlight[key] = future;
    future.whenComplete(() {
      if (identical(_inFlight[key], future)) _inFlight.remove(key);
    });
    return future;
  }

  Future<bool> _probe(MusicSource source, int mvId) async {
    try {
      final mv = await source.mvDetail(mvId);
      if (mv.url.trim().isEmpty) throw StateError('MV 地址为空');
      RustCore.coreCommand('media', 'mvRecord', {
        'sourceId': source.id,
        'mvId': mvId,
        'playable': true,
        'detail': _detailToJson(mv),
        'nowMs': _nowMs,
      });
      notifyListeners();
      return true;
    } catch (_) {
      RustCore.coreCommand('media', 'mvRecord', {
        'sourceId': source.id,
        'mvId': mvId,
        'playable': false,
        'detail': null,
        'nowMs': _nowMs,
      });
      notifyListeners();
      return false;
    }
  }

  Map<String, dynamic> _detailToJson(SourceMv mv) => {
        'id': mv.id,
        'name': mv.name,
        'artistName': mv.artistName,
        'artistId': mv.artistId,
        'coverUrl': mv.coverUrl,
        'durationMs': mv.durationMs,
        'playCount': mv.playCount,
        'publishTime': mv.publishTime,
        'url': mv.url,
        'urls': mv.urls,
        'headers': mv.headers,
      };

  void remember(String sourceId, int mvId, SourceMv mv) {
    if (sourceId.isEmpty || mvId <= 0 || mv.url.trim().isEmpty) return;
    RustCore.coreCommand('media', 'mvRecord', {
      'sourceId': sourceId,
      'mvId': mvId,
      'playable': true,
      'detail': _detailToJson(mv),
      'nowMs': _nowMs,
    });
    notifyListeners();
  }

  void invalidate(String sourceId, int mvId) {
    RustCore.coreCommand(
        'media', 'mvInvalidate', {'sourceId': sourceId, 'mvId': mvId});
    notifyListeners();
  }

  void clear() {
    RustCore.coreCommand('media', 'mvClear');
    _inFlight.clear();
    notifyListeners();
  }
}
