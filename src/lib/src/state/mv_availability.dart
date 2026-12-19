import 'package:flutter/foundation.dart';

import '../framework/source/music_source.dart';

class _MvEntry {
  bool playable = false;
  SourceMv? detail;
  DateTime? checkedAt;
  Future<bool>? inFlight;
}

/// MV 可播性缓存：搜索里的 `mvid` 只表示「有 MV 记录」，不代表
/// `mv.detail` 真能拿到 mp4 直链。界面只在探测成功后展示 MV 徽标与菜单，
/// 避免出现「标了 MV、点开却说暂无可用」。
///
/// 探测按 `sourceId + mvId` 去重并缓存结果；同一会话里同一首 MV 只请求一次，
/// 登录 / 退出时清空，避免权限变化后沿用旧结论。
class MvAvailability extends ChangeNotifier {
  MvAvailability._();

  static final MvAvailability instance = MvAvailability._();

  static const Duration _positiveTtl = Duration(hours: 6);
  static const Duration _negativeTtl = Duration(minutes: 2);

  final Map<String, _MvEntry> _entries = {};

  String _key(String sourceId, int mvId) => '$sourceId#$mvId';

  bool _fresh(_MvEntry entry) {
    final at = entry.checkedAt;
    if (at == null) return false;
    final ttl = entry.playable ? _positiveTtl : _negativeTtl;
    return DateTime.now().difference(at) <= ttl;
  }

  /// 是否确认可播：未知、探测中、失败都按不可播处理，不提前显示徽标。
  bool isPlayable(String sourceId, int mvId) {
    if (sourceId.isEmpty || mvId <= 0) return false;
    final entry = _entries[_key(sourceId, mvId)];
    if (entry == null || !entry.playable || !_fresh(entry)) return false;
    return true;
  }

  /// 已探测成功的 MV 详情，点击徽标可直接打开，无需再等一次网络。
  SourceMv? cachedDetail(String sourceId, int mvId) {
    if (!isPlayable(sourceId, mvId)) return null;
    return _entries[_key(sourceId, mvId)]?.detail;
  }

  /// 确保探测过这首歌的 MV；同一 `sourceId + mvId` 并发调用共享一个请求。
  Future<bool> ensure(MusicSource source, int mvId) {
    if (source.id.isEmpty || mvId <= 0) return Future<bool>.value(false);
    final key = _key(source.id, mvId);
    final existing = _entries[key];
    if (existing != null) {
      if (existing.inFlight != null) return existing.inFlight!;
      if (_fresh(existing)) return Future<bool>.value(existing.playable);
    }
    final entry = _MvEntry();
    _entries[key] = entry;
    final future = _probe(source, mvId, entry);
    entry.inFlight = future;
    future.whenComplete(() {
      if (identical(entry.inFlight, future)) entry.inFlight = null;
    });
    return future;
  }

  Future<bool> _probe(MusicSource source, int mvId, _MvEntry entry) async {
    try {
      final mv = await source.mvDetail(mvId);
      if (mv.url.trim().isEmpty) throw StateError('MV 地址为空');
      entry.playable = true;
      entry.detail = mv;
      entry.checkedAt = DateTime.now();
      notifyListeners();
      return true;
    } catch (_) {
      entry.playable = false;
      entry.detail = null;
      entry.checkedAt = DateTime.now();
      notifyListeners();
      return false;
    }
  }

  /// 记录一次真实取到的 MV 详情，后续打开复用。
  void remember(String sourceId, int mvId, SourceMv mv) {
    if (sourceId.isEmpty || mvId <= 0 || mv.url.trim().isEmpty) return;
    final entry = _entries.putIfAbsent(_key(sourceId, mvId), _MvEntry.new);
    entry.playable = true;
    entry.detail = mv;
    entry.checkedAt = DateTime.now();
    notifyListeners();
  }

  /// 打开失败时作废缓存，让徽标重新探测，不保留过期直链。
  void invalidate(String sourceId, int mvId) {
    if (_entries.remove(_key(sourceId, mvId)) != null) notifyListeners();
  }

  /// 登录 / 退出后清空，权限变化会重新判断 MV 是否可播。
  void clear() {
    if (_entries.isEmpty) return;
    _entries.clear();
    notifyListeners();
  }
}