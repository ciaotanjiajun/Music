import 'package:flutter/foundation.dart';

import '../framework/source/music_source.dart';

/// 「我喜欢的音乐」状态：维护已喜欢歌曲 id 集合，并提供喜欢/取消喜欢切换。
class LikedController extends ChangeNotifier {
  LikedController(this._api,
      {MusicSource Function(String sourceId)? sourceFor})
      : _sourceResolver = sourceFor;

  final MusicSource _api;
  final MusicSource Function(String sourceId)? _sourceResolver;
  final Set<int> _ids = {};
  bool _loaded = false;

  bool get loaded => _loaded;
  Set<int> get ids => Set<int>.unmodifiable(_ids);
  bool isLiked(int id) => _ids.contains(id);

  String _idOfSource(MusicSource source) {
    try {
      return source.id;
    } catch (_) {
      return '';
    }
  }

  MusicSource _sourceFor(int songId, String sourceId) {
    final id = sourceId.trim();
    if (id.isEmpty) {
      debugPrint('[song-route] 喜欢 sourceId 为空，回退当前音源 '
          'songId=$songId routed=${_idOfSource(_api)}');
      return _api;
    }
    final resolved = _sourceResolver?.call(id) ?? _api;
    if (_idOfSource(resolved) != id) {
      debugPrint('[song-route] 喜欢 未找到来源插件，回退当前音源 '
          'songId=$songId sourceId=$id active=${_idOfSource(_api)} '
          'routed=${_idOfSource(resolved)}');
    }
    return resolved;
  }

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
  ///
  /// 多插件并存时按 [sourceId] 把喜欢请求路由到歌曲所属插件。
  Future<bool> toggle(int id, {String sourceId = ''}) async {
    final api = _sourceFor(id, sourceId);
    final like = !_ids.contains(id);
    // 乐观更新，失败回滚。
    if (like) {
      _ids.add(id);
    } else {
      _ids.remove(id);
    }
    notifyListeners();
    try {
      await api.likeSong(id, like: like);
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
