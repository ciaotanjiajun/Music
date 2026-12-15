import 'package:flutter/foundation.dart';

import '../framework/source/music_source.dart';

/// 「我喜欢的音乐」状态：维护已喜欢歌曲 id 集合，并提供喜欢/取消喜欢切换。
class LikedController extends ChangeNotifier {
  LikedController(this._api);

  final MusicSource _api;
  final Set<int> _ids = {};
  bool _loaded = false;

  bool get loaded => _loaded;
  Set<int> get ids => Set<int>.unmodifiable(_ids);
  bool isLiked(int id) => _ids.contains(id);

  /// 拉取当前账号已喜欢的歌曲 id（登录后调用一次）。
  Future<void> load(int uid) async {
    try {
      final list = await _api.likedSongIds(uid);
      _ids
        ..clear()
        ..addAll(list);
      _loaded = true;
      notifyListeners();
    } catch (_) {
      // 静默失败：未登录/网络异常不影响播放，等下次触发再试。
    }
  }

  /// 切换喜欢状态，返回切换后是否已喜欢。
  Future<bool> toggle(int id) async {
    final like = !_ids.contains(id);
    // 乐观更新，失败回滚。
    if (like) {
      _ids.add(id);
    } else {
      _ids.remove(id);
    }
    notifyListeners();
    try {
      await _api.likeSong(id, like: like);
    } catch (_) {
      if (like) {
        _ids.remove(id);
      } else {
        _ids.add(id);
      }
      notifyListeners();
      rethrow;
    }
    return like;
  }
}
