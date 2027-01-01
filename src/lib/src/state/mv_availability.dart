import 'package:flutter/foundation.dart';

import '../framework/source/music_source.dart';

/// MV 可播性适配层：可播判定、TTL 缓存、失效与清空保存在 Dart 内存镜像，
/// 界面构建与标签/操作面板读取不触发 Rust FFI；插件 `mv.detail` 调用保持异步。
class MvAvailability extends ChangeNotifier {
  MvAvailability._();

  static final MvAvailability instance = MvAvailability._();

  final Map<String, Future<bool>> _inFlight = {};
  final Map<String, _MvEntry> _entries = {};

  String _key(String sourceId, int mvId) => '$sourceId#$mvId';

  int get _nowMs => DateTime.now().millisecondsSinceEpoch;

  _MvEntry? _entry(String sourceId, int mvId) => _entries[_key(sourceId, mvId)];

  bool _isFresh(_MvEntry e, int now) {
    final ttl = e.playable ? 6 * 60 * 60 * 1000 : 2 * 60 * 1000;
    return now > 0 && e.checkedAtMs > 0 && now - e.checkedAtMs <= ttl;
  }

  bool isPlayable(String sourceId, int mvId) {
    if (sourceId.isEmpty || mvId <= 0) return false;
    final e = _entry(sourceId, mvId);
    if (e == null) return false;
    return e.playable && _isFresh(e, _nowMs);
  }

  SourceMv? cachedDetail(String sourceId, int mvId) {
    if (sourceId.isEmpty || mvId <= 0) return null;
    final e = _entry(sourceId, mvId);
    if (e == null || !e.playable || !_isFresh(e, _nowMs)) return null;
    return e.detail;
  }

  Future<bool> ensure(MusicSource source, int mvId) {
    if (source.id.isEmpty || mvId <= 0) return Future<bool>.value(false);
    final key = _key(source.id, mvId);
    final pending = _inFlight[key];
    if (pending != null) return pending;
    final e = _entry(source.id, mvId);
    if (e != null && _isFresh(e, _nowMs)) {
      return Future<bool>.value(e.playable);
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
      _entries[_key(source.id, mvId)] = _MvEntry(
        playable: true,
        detail: mv,
        checkedAtMs: _nowMs,
      );
      notifyListeners();
      return true;
    } catch (_) {
      _entries[_key(source.id, mvId)] = _MvEntry(
        playable: false,
        detail: null,
        checkedAtMs: _nowMs,
      );
      notifyListeners();
      return false;
    }
  }

  void remember(String sourceId, int mvId, SourceMv mv) {
    if (sourceId.isEmpty || mvId <= 0 || mv.url.trim().isEmpty) return;
    _entries[_key(sourceId, mvId)] = _MvEntry(
      playable: true,
      detail: mv,
      checkedAtMs: _nowMs,
    );
    notifyListeners();
  }

  void invalidate(String sourceId, int mvId) {
    _entries.remove(_key(sourceId, mvId));
    notifyListeners();
  }

  void clear() {
    _entries.clear();
    _inFlight.clear();
    notifyListeners();
  }
}

class _MvEntry {
  _MvEntry({
    required this.playable,
    required this.detail,
    required this.checkedAtMs,
  });

  final bool playable;
  final SourceMv? detail;
  final int checkedAtMs;
}
