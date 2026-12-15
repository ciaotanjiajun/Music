import '../framework/ipc/json_rpc.dart';
import '../framework/plugin/plugin_process.dart';
import '../services/app_settings.dart';
import '../services/cover_resolver.dart';
import 'ncm_api_local.dart';
import 'ncm_exception.dart';
import 'weapi.dart';

export 'ncm_exception.dart';

/// 网易云音乐门面。
///
/// 界面与业务层只认识这个类：所有网络能力优先转给「网易云插件」
/// （独立进程，可单独升级），插件缺席或调用失败时回退到本地直连实现。
/// 设置、悬浮歌词、封面样式等纯本地状态一律留在主程序，不下发到插件。
class NcmApi {
  final NcmApiLocal _local = NcmApiLocal();
  PluginProcess? _rpc;
  bool _remoteLoggedIn = false;

  /// 仅插件模式：在线能力只能由插件提供，插件缺席或调用失败时**不回退**内置直连。
  ///
  /// v2026.12.13.9 起由装配层置 true。语义参照落雪音乐等播放器的「音源」模型：
  /// 音源不存在就报错并引导安装，而不是偷偷用程序自带实现顶上——否则用户
  /// 卸载插件后功能照旧，无法判断插件是否真的生效。
  bool requireRemote = false;

  /// 当前是否由插件承载网络请求。
  bool get remoteMode => _rpc != null;

  /// 在线能力当前是否可用（仅插件模式下等于 [remoteMode]）。
  bool get onlineAvailable => _rpc != null || !requireRemote;

  /// 绑定插件进程；[rpc] 为 null 表示继续本地直连。
  Future<void> attach(PluginProcess? rpc) async {
    _rpc = null;
    _remoteLoggedIn = false;
    if (rpc == null) return;
    try {
      var st = await rpc.call('auth.state');
      var logged = (st is Map) && st['loggedIn'] == true;

      // 插件首次接管：把内置实现里已有的登录态搬过去。
      // 不迁这一步，换成插件就等于"每次升级都要重新扫码"，用户最不能接受的那种退化。
      if (!logged && _local.cookies.isNotEmpty) {
        final header = _local.cookies.entries
            .map((e) => '${e.key}=${e.value}')
            .join('; ');
        try {
          await rpc.call('api.call', {
            'method': 'loginWithCookie',
            'params': {'raw': header},
          });
          st = await rpc.call('auth.state');
          logged = (st is Map) && st['loggedIn'] == true;
        } catch (_) {}
      }

      _remoteLoggedIn = logged;
      _rpc = rpc;
    } catch (_) {
      _rpc = null;
    }
  }

  Future<dynamic> _remote(String method, [Map<String, dynamic>? params]) async {
    final res = await _rpc!.call('api.call', {
      'method': method,
      'params': params ?? const <String, dynamic>{},
    });
    return res;
  }

  /// 有插件走插件；仅插件模式下不回退（见 [requireRemote]）。
  Future<T> _net<T>(
    String method,
    Map<String, dynamic> params,
    Future<T> Function() local,
  ) async {
    final rpc = _rpc;
    if (rpc == null) {
      if (requireRemote) throw NcmException(-1, '未安装在线源插件');
      return local();
    }
    try {
      final res = await _remote(method, params);
      if (res is T) return res;
      if (requireRemote) throw NcmException(-1, '插件返回结构异常（$method）');
      return await local();
    } on RpcException catch (e) {
      final d = e.data;
      if (d is Map && d['ncmCode'] != null) {
        throw NcmException(
          (d['ncmCode'] as num).toInt(),
          e.message,
          d['payload'] is Map
              ? Map<String, dynamic>.from(d['payload'] as Map)
              : null,
        );
      }
      if (requireRemote) rethrow;
      return local();
    } catch (_) {
      if (requireRemote) rethrow;
      return local();
    }
  }

  /// 无返回值的写操作（喜欢、歌单增删、退出登录等）。
  Future<void> _netVoid(
    String method,
    Map<String, dynamic> params,
    Future<void> Function() local,
  ) async {
    final rpc = _rpc;
    if (rpc == null) {
      if (requireRemote) throw NcmException(-1, '未安装在线源插件');
      return local();
    }
    try {
      await _remote(method, params);
    } on RpcException catch (e) {
      final d = e.data;
      if (d is Map && d['ncmCode'] != null) {
        throw NcmException(
          (d['ncmCode'] as num).toInt(),
          e.message,
          d['payload'] is Map
              ? Map<String, dynamic>.from(d['payload'] as Map)
              : null,
        );
      }
      if (requireRemote) rethrow;
      return local();
    } catch (_) {
      if (requireRemote) rethrow;
      return local();
    }
  }

  // ------------------------------------------------------------ 会话

  Map<String, String> get cookies => _local.cookies;

  String get csrf => _local.csrf;

  bool get hasLoginCookie =>
      _rpc != null ? _remoteLoggedIn : (requireRemote ? false : _local.hasLoginCookie);

  Future<void> loadCookies() async {
    await _local.loadCookies();
    final rpc = _rpc;
    if (rpc == null) return;
    try {
      final st = await rpc.call('auth.state');
      _remoteLoggedIn = (st is Map) && st['loggedIn'] == true;
    } catch (_) {}
  }

  Future<void> clearCookies() async {
    _remoteLoggedIn = false;
    await _local.clearCookies();
  }

  /// 二维码登录成功后主程序不再解析 cookie —— 插件在轮询时已经落盘。
  void captureQrCookies(Map<String, dynamic> qrResponse) {
    if (_rpc == null) _local.captureQrCookies(qrResponse);
  }

  void loginWithCookie(String raw) {
    _local.loginWithCookie(raw);
    final rpc = _rpc;
    if (rpc == null) return;
    _remoteLoggedIn = raw.trim().isNotEmpty;
    rpc.call('api.call', {
      'method': 'loginWithCookie',
      'params': {'raw': raw},
    }).catchError((Object e) {
      _remoteLoggedIn = false;
      return null;
    });
  }

  AppSettings get settings => AppSettings.instance;

  Future<void> setQualityBr(int br) => settings.setQualityBr(br);
  Future<void> setSmartFade(bool v) => settings.setSmartFade(v);
  Future<void> setShowTranslation(bool v) => settings.setShowTranslation(v);
  Future<void> setFloatLyric(bool v) => settings.setFloatLyric(v);
  Future<void> setFloatStyle(int v) => settings.setFloatStyle(v);
  Future<void> setFloatFontSize(double v) => settings.setFloatFontSize(v);
  Future<void> setFloatShowSub(bool v) => settings.setFloatShowSub(v);
  Future<void> setFloatOpacity(double v) => settings.setFloatOpacity(v);
  Future<void> setFloatWeight(int v) => settings.setFloatWeight(v);
  Future<void> setFloatPos(int x, int y) => settings.setFloatPos(x, y);
  Future<void> setFloatOnTop(bool v) => settings.setFloatOnTop(v);
  Future<void> setMonet(bool v) => settings.setMonet(v);
  Future<void> setCoverStyle(String v) => settings.setCoverStyle(v);
  Future<void> setCoverSpin(bool v) => settings.setCoverSpin(v);
  Future<void> setCloseToTray(bool v) => settings.setCloseToTray(v);

  int get qualityBr => settings.qualityBr;
  bool get smartFade => settings.smartFade;
  bool get showTranslation => settings.showTranslation;
  bool get floatLyric => settings.floatLyric;
  int get floatStyle => settings.floatStyle;
  double get floatFontSize => settings.floatFontSize;
  bool get floatShowSub => settings.floatShowSub;
  double get floatOpacity => settings.floatOpacity;
  bool get floatOnTop => settings.floatOnTop;
  int get floatWeight => settings.floatWeight;
  int? get floatPosX => settings.floatPosX;
  int? get floatPosY => settings.floatPosY;
  bool get monet => settings.monet;
  String get coverStyle => settings.coverStyle;
  bool get coverSpin => settings.coverSpin;
  bool get closeToTray => settings.closeToTray;

  Future<void> loadSettings() async {
    // 偏好归 AppSettings；这里只顺手把本地 cookie 读进来（插件缺席时可直接用）。
    await settings.load();
    await _local.loadCookies();
  }

  // ------------------------------------------------------------ 登录

  Future<String> qrKey() => _net<String>(
        'qrKey',
        const {},
        _local.qrKey,
      );

  String qrUrl(String key) => _local.qrUrl(key);

  Future<Map<String, dynamic>> qrCheck(String key) => _net(
        'qrCheck',
        {'key': key},
        () => _local.qrCheck(key),
      );

  Future<Map<String, dynamic>> phoneLogin(String phone, String password) => _net(
        'phoneLogin',
        {'phone': phone, 'password': password},
        () => _local.phoneLogin(phone, password),
      );

  Future<void> smsCaptchaSent(String phone) => _netVoid(
        'smsCaptchaSent',
        {'phone': phone},
        () => _local.smsCaptchaSent(phone),
      );

  Future<Map<String, dynamic>> phoneLoginCaptcha(
          String phone, String captcha) =>
      _net(
        'phoneLoginCaptcha',
        {'phone': phone, 'captcha': captcha},
        () => _local.phoneLoginCaptcha(phone, captcha),
      );

  Future<Map<String, dynamic>?> account() async {
    final rpc = _rpc;
    if (rpc == null) return _local.account();
    try {
      final res = await _remote('account');
      if (res is Map<String, dynamic>) {
        _remoteLoggedIn = true;
        return res;
      }
      if (res is Map) {
        _remoteLoggedIn = true;
        return Map<String, dynamic>.from(res);
      }
      _remoteLoggedIn = false;
      return null;
    } catch (_) {
      return _local.account();
    }
  }

  Future<void> logout() async {
    final rpc = _rpc;
    if (rpc != null) {
      try {
        await _remote('logout');
      } catch (_) {}
    }
    _remoteLoggedIn = false;
    await _local.logout();
  }

  // ------------------------------------------------------------ 内容

  Future<List<dynamic>> userPlaylists(int uid,
          {int limit = 100, int offset = 0}) =>
      _net(
        'userPlaylists',
        {'uid': uid, 'limit': limit, 'offset': offset},
        () => _local.userPlaylists(uid, limit: limit, offset: offset),
      );

  Future<Map<String, dynamic>> playlistDetail(int id) => _net(
        'playlistDetail',
        {'id': id},
        () => _local.playlistDetail(id),
      );

  Future<List<dynamic>> dailySongs() => _net(
        'dailySongs',
        const {},
        _local.dailySongs,
      );

  Future<List<dynamic>> recommendPlaylists() => _net(
        'recommendPlaylists',
        const {},
        _local.recommendPlaylists,
      );

  Future<List<dynamic>> hotPlaylists({int limit = 30, int offset = 0}) => _net(
        'hotPlaylists',
        {'limit': limit, 'offset': offset},
        () => _local.hotPlaylists(limit: limit, offset: offset),
      );

  Future<Map<int, String>> songUrls(List<int> ids, {int br = 320000}) async {
    final rpc = _rpc;
    if (rpc != null) {
      try {
        final res = await _remote('songUrls', {'ids': ids, 'br': br});
        if (res is Map) {
          return res.map((k, v) => MapEntry(int.parse('$k'), '$v'));
        }
      } catch (_) {}
    }
    return _local.songUrls(ids, br: br);
  }

  Future<bool> probeStream(String url) => _local.probeStream(url);

  Future<Map<String, dynamic>> songComments(int id,
          {int limit = 20, int offset = 0}) =>
      _net(
        'songComments',
        {'id': id, 'limit': limit, 'offset': offset},
        () => _local.songComments(id, limit: limit, offset: offset),
      );

  Future<Map<String, String>> lyric(int id) async {
    final rpc = _rpc;
    if (rpc != null) {
      try {
        final res = await _remote('lyric', {'id': id});
        if (res is Map) {
          return res.map((k, v) => MapEntry('$k', '$v'));
        }
      } catch (_) {}
    }
    return _local.lyric(id);
  }

  Future<Map<String, dynamic>> search(String keyword,
          {int type = 1, int limit = 30, int offset = 0}) =>
      _net(
        'search',
        {'keyword': keyword, 'type': type, 'limit': limit, 'offset': offset},
        () => _local.search(keyword, type: type, limit: limit, offset: offset),
      );

  Future<Map<String, dynamic>> userDetail(int uid) => _net(
        'userDetail',
        {'uid': uid},
        () => _local.userDetail(uid),
      );

  Future<Map<String, dynamic>> userLevel() => _net(
        'userLevel',
        const {},
        _local.userLevel,
      );

  Future<List<dynamic>> userFollows(int uid, {int limit = 30, int offset = 0}) =>
      _net(
        'userFollows',
        {'uid': uid, 'limit': limit, 'offset': offset},
        () => _local.userFollows(uid, limit: limit, offset: offset),
      );

  Future<List<dynamic>> artistSublist({int limit = 30, int offset = 0}) => _net(
        'artistSublist',
        {'limit': limit, 'offset': offset},
        () => _local.artistSublist(limit: limit, offset: offset),
      );

  Future<List<dynamic>> albumSublist({int limit = 30, int offset = 0}) => _net(
        'albumSublist',
        {'limit': limit, 'offset': offset},
        () => _local.albumSublist(limit: limit, offset: offset),
      );

  Future<List<int>> likedSongIds(int uid) async {
    final rpc = _rpc;
    if (rpc != null) {
      try {
        final res = await _remote('likedSongIds', {'uid': uid});
        if (res is List) return res.map((e) => (e as num).toInt()).toList();
      } catch (_) {}
    }
    return _local.likedSongIds(uid);
  }

  Future<void> likeSong(int id, {bool like = true}) => _netVoid(
        'likeSong',
        {'id': id, 'like': like},
        () => _local.likeSong(id, like: like),
      );

  Future<List<dynamic>> songsDetail(List<int> ids) => _net(
        'songsDetail',
        {'ids': ids},
        () => _local.songsDetail(ids),
      );

  Future<void> playlistTracks(int pid, List<int> trackIds,
          {required bool add}) =>
      _netVoid(
        'playlistTracks',
        {'pid': pid, 'ids': trackIds, 'add': add},
        () => _local.playlistTracks(pid, trackIds, add: add),
      );

  Future<int> playlistCreate(String name) => _net(
        'playlistCreate',
        {'name': name},
        () => _local.playlistCreate(name),
      );

  Future<void> playlistSubscribe(int id, {required int t}) => _netVoid(
        'playlistSubscribe',
        {'id': id, 't': t},
        () => _local.playlistSubscribe(id, t: t),
      );

  Future<void> playlistUpdate(int id, {String? name, String? description}) =>
      _netVoid(
        'playlistUpdate',
        {'id': id, 'name': name, 'description': description},
        () => _local.playlistUpdate(id, name: name, description: description),
      );

  Future<void> playlistDelete(int id) => _netVoid(
        'playlistDelete',
        {'id': id},
        () => _local.playlistDelete(id),
      );

  Future<Map<String, dynamic>> artistDetail(int id) => _net(
        'artistDetail',
        {'id': id},
        () => _local.artistDetail(id),
      );

  Future<Map<String, dynamic>> artistSongs(int id,
          {String order = 'hot', int offset = 0, int limit = 100}) =>
      _net(
        'artistSongs',
        {'id': id, 'order': order, 'offset': offset, 'limit': limit},
        () => _local.artistSongs(id, order: order, offset: offset, limit: limit),
      );

  Future<Map<String, dynamic>> albumDetail(int id) => _net(
        'albumDetail',
        {'id': id},
        () => _local.albumDetail(id),
      );

  Future<List<dynamic>> toplists() => _net(
        'toplists',
        const {},
        _local.toplists,
      );

  Future<List<dynamic>> personalFm() => _net(
        'personalFm',
        const {},
        _local.personalFm,
      );

  Future<void> fmTrash(int id) => _netVoid(
        'fmTrash',
        {'id': id},
        () => _local.fmTrash(id),
      );

  Future<void> playlistReorder(int pid, List<int> orderedIds) => _netVoid(
        'playlistReorder',
        {'pid': pid, 'ids': orderedIds},
        () => _local.playlistReorder(pid, orderedIds),
      );

  Future<List<dynamic>> djProgramRecommend({int limit = 20}) => _net(
        'djProgramRecommend',
        {'limit': limit},
        () => _local.djProgramRecommend(limit: limit),
      );

  Future<List<dynamic>> djPrograms(int radioId,
          {int limit = 30, int offset = 0, bool asc = false}) =>
      _net(
        'djPrograms',
        {'radioId': radioId, 'limit': limit, 'offset': offset, 'asc': asc},
        () => _local.djPrograms(radioId, limit: limit, offset: offset, asc: asc),
      );

  // ------------------------------------------------------------ 封面兜底

  // 注意：`CoverResolver.instance.resolver`（ValueNotifier）不在这里转发。
  // 领域层不暴露 UI 类型，否则 ncm_api 会连带依赖 flutter/foundation，
  // 纯 Dart 自检脚本（tool/verify_online_gate.dart）就跑不起来。

  String? coverFor(int id) => CoverResolver.instance.coverFor(id);

  Future<void> ensureCover(int id) => CoverResolver.instance.ensureCover(id);

  /// 通用业务调用：按方法名转发到具体实现（插件优先，缺失回退本地）。
  ///
  /// 这是 [MusicSource.raw] 的落地通道，让"还没模型化的边角能力"也能享受
  /// 插件承载，而不是绕过接口直连网络。
  Future<Object?> rawCall(String method, [Map<String, dynamic>? p]) async {
    final a = p ?? const <String, dynamic>{};
    int i(String k, [int d = 0]) => (a[k] as num?)?.toInt() ?? d;
    String s(String k, [String d = '']) => a[k]?.toString() ?? d;
    bool b(String k, [bool d = false]) => a[k] is bool ? a[k] as bool : d;
    List<int> ints(String k) =>
        (a[k] as List?)?.map((e) => (e as num).toInt()).toList() ?? const [];

    switch (method) {
      case 'userDetail':
        return _net('userDetail', {'uid': i('uid')}, () => _local.userDetail(i('uid')));
      case 'userLevel':
        return _net('userLevel', const {}, _local.userLevel);
      case 'userFollows':
        return _net('userFollows',
            {'uid': i('uid'), 'limit': i('limit', 30), 'offset': i('offset')},
            () => _local.userFollows(i('uid'), limit: i('limit', 30), offset: i('offset')));
      case 'artistSublist':
        return _net('artistSublist',
            {'limit': i('limit', 30), 'offset': i('offset')},
            () => _local.artistSublist(limit: i('limit', 30), offset: i('offset')));
      case 'albumSublist':
        return _net('albumSublist',
            {'limit': i('limit', 30), 'offset': i('offset')},
            () => _local.albumSublist(limit: i('limit', 30), offset: i('offset')));
      case 'songComments':
        return _net('songComments',
            {'id': i('id'), 'limit': i('limit', 20), 'offset': i('offset')},
            () => _local.songComments(i('id'), limit: i('limit', 20), offset: i('offset')));
      case 'artistDetail':
        return _net('artistDetail', {'id': i('id')}, () => _local.artistDetail(i('id')));
      case 'artistSongs':
        return _net('artistSongs', {
          'id': i('id'),
          'order': s('order', 'hot'),
          'offset': i('offset'),
          'limit': i('limit', 100),
        }, () => _local.artistSongs(i('id'),
            order: s('order', 'hot'),
            offset: i('offset'),
            limit: i('limit', 100)));
      case 'albumDetail':
        return _net('albumDetail', {'id': i('id')}, () => _local.albumDetail(i('id')));
      case 'toplists':
        return _net('toplists', const {}, _local.toplists);
      case 'djProgramRecommend':
        return _net('djProgramRecommend', {'limit': i('limit', 20)},
            () => _local.djProgramRecommend(limit: i('limit', 20)));
      case 'djPrograms':
        return _net('djPrograms', {
          'radioId': i('radioId'),
          'limit': i('limit', 30),
          'offset': i('offset'),
          'asc': b('asc'),
        }, () => _local.djPrograms(i('radioId'),
            limit: i('limit', 30), offset: i('offset'), asc: b('asc')));
      case 'search':
        return search(s('keyword'),
            type: i('type', 1), limit: i('limit', 30), offset: i('offset'));
      case 'playlistTracks':
        await _netVoid(
            'playlistTracks',
            {'pid': i('pid'), 'ids': ints('ids'), 'add': b('add', true)},
            () => _local.playlistTracks(i('pid'), ints('ids'),
                add: b('add', true)));
        return null;
    }
    throw NcmException(-32601, 'method not found: $method');
  }
}

/// 兼容旧引用：部分文件直接 `package:music/src/netease/ncm_api.dart` 取 NcmApi。
typedef NcmApiFacade = NcmApi;

/// 保持对加密工具的可达性（插件模式下主程序不再直接加密，但导出避免破坏引用）。
typedef WeapiCryptoRef = WeapiCrypto;
