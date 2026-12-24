import 'package:flutter/foundation.dart';

import '../framework/source/music_source.dart';

/// 单个来源 + 账号的喜欢集合状态。
class _LikedBucket {
  _LikedBucket(this.sourceId, this.uid);

  final String sourceId;
  final int uid;
  final Set<int> ids = {};
  bool loaded = false;
  bool loading = false;
  String? error;
  Future<void>? inFlight;
}

/// 「我喜欢的音乐」状态：按 `sourceId + uid` 隔离维护喜欢歌曲 id 集合。
///
/// 多个插件可能使用相同的歌曲 id，不能共用同一个全局集合；同一插件的不同
/// 账号也必须各自隔离。加载失败时不会标成 loaded，而是暴露 [errorFor] 供
/// 页面展示并重试。
class LikedController extends ChangeNotifier {
  LikedController(this._api, {MusicSource Function(String sourceId)? sourceFor})
      : _sourceResolver = sourceFor;

  final MusicSource _api;
  final MusicSource Function(String sourceId)? _sourceResolver;
  final Map<String, _LikedBucket> _buckets = {};
  final Map<String, int> _activeUidBySource = {};

  String _idOfSource(MusicSource source) {
    try {
      return source.id.trim();
    } catch (_) {
      return '';
    }
  }

  String _sourceIdOf(String sourceId) {
    final id = sourceId.trim();
    if (id.isNotEmpty) return id;
    return _idOfSource(_api);
  }

  String _keyOf(String sourceId, int uid) => '$sourceId\u0000$uid';

  MusicSource _apiForSourceId(int songId, String sourceId) {
    final id = sourceId.trim();
    if (id.isEmpty) {
      debugPrint('[song-route] 喜欢 sourceId 为空，回退当前音源 '
          'songId=$songId routed=${_idOfSource(_api)}');
      return _api;
    }
    if (id == _idOfSource(_api)) return _api;
    final resolved = _sourceResolver?.call(id) ?? _api;
    if (_idOfSource(resolved) != id) {
      debugPrint('[song-route] 喜欢 未找到来源插件，回退当前音源 '
          'songId=$songId sourceId=$id active=${_idOfSource(_api)} '
          'routed=${_idOfSource(resolved)}');
    }
    return resolved;
  }

  int _resolveUid(String sourceId, int uid) {
    if (uid > 0) return uid;
    final active = _activeUidBySource[sourceId];
    if (active != null && active > 0) return active;
    return 0;
  }

  _LikedBucket? _bucketOf(
    String sourceId,
    int uid, {
    bool create = false,
  }) {
    final key = _keyOf(sourceId, uid);
    final existing = _buckets[key];
    if (existing != null || !create) return existing;
    final created = _LikedBucket(sourceId, uid);
    _buckets[key] = created;
    return created;
  }

  /// 兼容旧调用：默认来源最近一次加载成功的集合是否已就绪。
  bool get loaded => loadedFor();

  /// 兼容旧调用：默认来源最近使用账号的喜欢集合（不可变视图）。
  Set<int> get ids => Set<int>.unmodifiable(
        _bucketOf(_sourceIdOf(''), _resolveUid(_sourceIdOf(''), 0))?.ids ??
            const <int>{},
      );

  /// 指定来源是否已经加载成功（失败不会标成 true）。
  bool loadedFor({String sourceId = '', int uid = 0}) {
    final sid = _sourceIdOf(sourceId);
    final bucket = _bucketOf(sid, _resolveUid(sid, uid));
    return bucket?.loaded ?? false;
  }

  /// 指定来源是否正在加载。
  bool loadingFor({String sourceId = '', int uid = 0}) {
    final sid = _sourceIdOf(sourceId);
    final bucket = _bucketOf(sid, _resolveUid(sid, uid));
    return bucket?.loading ?? false;
  }

  /// 指定来源最近一次加载失败的原因；成功后为 null。
  String? errorFor({String sourceId = '', int uid = 0}) {
    final sid = _sourceIdOf(sourceId);
    final bucket = _bucketOf(sid, _resolveUid(sid, uid));
    return bucket?.error;
  }

  /// 指定来源最近活跃账号的 uid，供红心按钮在仅知道 sourceId 时定位集合。
  int activeUidForSource(String sourceId, {int fallback = 0}) {
    final sid = _sourceIdOf(sourceId);
    final uid = _activeUidBySource[sid];
    return uid != null && uid > 0 ? uid : fallback;
  }

  /// 指定来源的喜欢 id 集合（不可变视图）；未加载时为空集合。
  Set<int> idsFor({String sourceId = '', int uid = 0}) {
    final sid = _sourceIdOf(sourceId);
    final bucket = _bucketOf(sid, _resolveUid(sid, uid));
    if (bucket == null) return const <int>{};
    return Set<int>.unmodifiable(bucket.ids);
  }

  /// 按来源与账号读取喜欢集合；默认来源兼容旧的无 sourceId 调用。
  bool isLiked(int id, {String sourceId = '', int uid = 0}) {
    final sid = _sourceIdOf(sourceId);
    final bucket = _bucketOf(sid, _resolveUid(sid, uid));
    return bucket?.ids.contains(id) ?? false;
  }

  /// 加载指定来源 + 账号的喜欢集合。
  ///
  /// 失败不会把集合标记为 loaded，错误保存在 [errorFor] 中供 UI 展示与重试。
  /// [force] 为 true 时忽略已有成功缓存重新请求。
  Future<void> load(int uid, {String sourceId = '', bool force = false}) {
    final sid = _sourceIdOf(sourceId);
    if (uid <= 0) return Future<void>.value();
    _activeUidBySource[sid] = uid;
    final key = _keyOf(sid, uid);
    final bucket = _bucketOf(sid, uid, create: true)!;
    if (bucket.loading && bucket.inFlight != null) return bucket.inFlight!;
    if (bucket.loaded && !force) return Future<void>.value();
    bucket.loading = true;
    if (force) bucket.loaded = false;
    bucket.error = null;
    notifyListeners();

    final api = _apiForSourceId(0, sid);
    Future<void> run() async {
      try {
        final list = await api.likedSongIds(uid);
        if (!identical(_buckets[key], bucket)) return;
        bucket.ids
          ..clear()
          ..addAll(list);
        bucket.loaded = true;
        bucket.error = null;
      } catch (e) {
        if (!identical(_buckets[key], bucket)) return;
        bucket.loaded = false;
        bucket.error = '加载喜欢歌曲失败：$e';
        debugPrint('[liked] load failed source=$sid uid=$uid err=$e');
      } finally {
        if (identical(_buckets[key], bucket)) {
          bucket.loading = false;
          bucket.inFlight = null;
          notifyListeners();
        }
      }
    }

    final future = run();
    bucket.inFlight = future;
    return future;
  }

  /// 用已拉取到的喜欢歌曲列表回填指定来源 + 账号的集合。
  ///
  /// 页面拿到完整「我喜欢的音乐」曲目后调用，避免独立喜欢 id 接口失败时
  /// 页面把已拉到的歌曲过滤为空。替换 bucket 可让仍在途的旧请求结果失效。
  void seed(int uid, Iterable<int> ids, {String sourceId = ''}) {
    final sid = _sourceIdOf(sourceId);
    if (uid <= 0) return;
    _activeUidBySource[sid] = uid;
    final key = _keyOf(sid, uid);
    final bucket = _LikedBucket(sid, uid)
      ..ids.addAll(ids)
      ..loaded = true;
    _buckets[key] = bucket;
    notifyListeners();
  }

  /// 账号同步入口：登录时加载；退出登录或切换账号时清掉对应来源旧缓存。
  Future<void> syncAccount(
    String sourceId, int? uid, {bool force = false}) async {
    final sid = _sourceIdOf(sourceId);
    final target = uid ?? 0;
    if (target <= 0) {
      clearSource(sid);
      return;
    }
    final previous = _activeUidBySource[sid];
    if (previous != null && previous > 0 && previous != target) {
      clearSource(sid);
    }
    _activeUidBySource[sid] = target;
    await load(target, sourceId: sid, force: force);
  }

  /// 退出登录或切换账号时清空该来源下所有账号的喜欢缓存。
  void clearSource(String sourceId) {
    final sid = _sourceIdOf(sourceId);
    var changed = false;
    final before = _buckets.length;
    _buckets.removeWhere((_, bucket) => bucket.sourceId == sid);
    if (_buckets.length != before) changed = true;
    if (_activeUidBySource.remove(sid) != null) changed = true;
    if (changed) notifyListeners();
  }

  /// 清空指定来源 + 账号的喜欢缓存；uid 为 0/空时清空整个来源。
  void clearAccount(String sourceId, {int uid = 0}) {
    final sid = _sourceIdOf(sourceId);
    if (uid <= 0) {
      clearSource(sid);
      return;
    }
    var changed = false;
    if (_buckets.remove(_keyOf(sid, uid)) != null) changed = true;
    if (_activeUidBySource[sid] == uid) {
      _activeUidBySource.remove(sid);
      changed = true;
    }
    if (changed) notifyListeners();
  }

  /// 切换喜欢状态，返回切换后是否已喜欢。
  ///
  /// 乐观更新目标 `sourceId + uid` 的集合，失败只回滚该集合。
  Future<bool> toggle(int id, {String sourceId = '', int uid = 0}) async {
    final sid = _sourceIdOf(sourceId);
    final targetUid = _resolveUid(sid, uid);
    if (uid > 0 && (_activeUidBySource[sid] == null || _activeUidBySource[sid] == 0)) {
      _activeUidBySource[sid] = uid;
    }
    final api = _apiForSourceId(id, sourceId);
    final key = _keyOf(sid, targetUid);
    final bucket = _bucketOf(sid, targetUid, create: true)!;
    final like = !bucket.ids.contains(id);
    if (like) {
      bucket.ids.add(id);
    } else {
      bucket.ids.remove(id);
    }
    notifyListeners();
    try {
      await api.likeSong(id, like: like);
    } catch (_) {
      if (identical(_buckets[key], bucket)) {
        if (like) {
          bucket.ids.remove(id);
        } else {
          bucket.ids.add(id);
        }
        notifyListeners();
      }
      rethrow;
    }
    return like;
  }
}