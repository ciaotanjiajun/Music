import 'package:flutter/foundation.dart';

import '../framework/source/music_source.dart';
import '../framework/source/song_source_router.dart';

/// 封面兜底解析器。
///
/// 部分接口返回的曲目不带封面（`al.picUrl` 为空），播放页会「专辑图没了」。
/// 这里按 id 补一次 `songsDetail` 并缓存，`coverResolver` 自增供界面监听刷新。
///
/// 从在线源抽出来的原因：它是**缓存 + 通知**，不是网络客户端的一部分；
/// 换源后同样需要，但不应跟着某个源的实现类走。
class CoverResolver {
  CoverResolver._();
  static final CoverResolver instance = CoverResolver._();

  MusicSource? _source;
  SongSourceRouter? _router;

  /// 装配源（与 [SourceHub] 同步调用）。
  void attach(MusicSource source) => _source = source;

  /// 装配统一歌曲来源路由，按 `Song.sourceId` 补封面并隔离缓存键。
  void attachRouter(SongSourceRouter router) => _router = router;

  final Map<String, String> _byId = {};
  final Set<String> _tried = {};
  static String _key(int id, String sourceId) => '${sourceId.trim()}#$id';

  /// 上次失败时间：失败后 5 分钟内不再重试。
  ///
  /// `coverFor` 会在播放页每次 build 时被调用，以前失败就立刻从 `_tried` 里
  /// 移除，等于「每一帧都重新发一次 songsDetail」——封面区域反复在
  /// 「占位图 / 旧图」之间跳，既浪费请求也看着像在刷新。
  final Map<String, DateTime> _failedAt = {};
  static const Duration _retryAfter = Duration(minutes: 5);

  /// 每补全一张封面自增一次，供界面监听刷新。
  final ValueNotifier<int> resolver = ValueNotifier<int>(0);

  String? coverFor(int id, {String sourceId = ''}) =>
      _byId[_key(id, sourceId)];

  /// 幂等：拿到封面就缓存；失败进入冷却，不跟着界面重建反复重试。
  Future<void> ensureCover(int id, {String sourceId = ''}) async {
    final key = _key(id, sourceId);
    if (id <= 0 || _byId.containsKey(key) || _tried.contains(key)) return;
    final failed = _failedAt[key];
    if (failed != null && DateTime.now().difference(failed) < _retryAfter) {
      return;
    }
    final src = _router?.resolveSourceId(
          songId: id,
          sourceId: sourceId,
          action: '封面',
        ) ??
        _source;
    if (src == null) return;
    _tried.add(key);
    try {
      final songs = await src.songsDetail([id]);
      if (songs.isNotEmpty) {
        final pic = songs.first.coverUrl.trim();
        if (pic.isNotEmpty) {
          _byId[key] = pic;
          _failedAt.remove(key);
          resolver.value++;
          return;
        }
      }
      _failedAt[key] = DateTime.now();
    } catch (_) {
      _failedAt[key] = DateTime.now();
    } finally {
      _tried.remove(key);
    }
  }
}
