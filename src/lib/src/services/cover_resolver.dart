import 'package:flutter/foundation.dart';

import '../framework/source/music_source.dart';

/// 封面兜底解析器。
///
/// 部分接口返回的曲目不带封面（`al.picUrl` 为空），播放页会「专辑图没了」。
/// 这里按 id 补一次 `songsDetail` 并缓存，`coverResolver` 自增供界面监听刷新。
///
/// 从 `NcmApi` 抽出来的原因：它是**缓存 + 通知**，不是网络客户端的一部分；
/// 换源后同样需要，但不应跟着某个源的实现类走。
class CoverResolver {
  CoverResolver._();
  static final CoverResolver instance = CoverResolver._();

  MusicSource? _source;

  /// 装配源（与 [SourceHub] 同步调用）。
  void attach(MusicSource source) => _source = source;

  final Map<int, String> _byId = {};
  final Set<int> _tried = {};

  /// 每补全一张封面自增一次，供界面监听刷新。
  final ValueNotifier<int> resolver = ValueNotifier<int>(0);

  String? coverFor(int id) => _byId[id];

  /// 幂等：拿到封面就缓存；没拿到允许下次再试。
  Future<void> ensureCover(int id) async {
    if (id <= 0 || _byId.containsKey(id) || _tried.contains(id)) return;
    final src = _source;
    if (src == null) return;
    _tried.add(id);
    try {
      final songs = await src.songsDetail([id]);
      if (songs.isNotEmpty) {
        final pic = songs.first.coverUrl.trim();
        if (pic.isNotEmpty) {
          _byId[id] = pic;
          resolver.value++;
          return;
        }
      }
      _tried.remove(id);
    } catch (_) {
      _tried.remove(id);
    }
  }
}
