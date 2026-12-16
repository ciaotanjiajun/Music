import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import '../services/profile_store.dart';

import 'weapi.dart';

import 'ncm_exception.dart';

/// 网易云 Web API 的本地直连实现（插件不可用时的兜底，业务与线上一致）。
///
/// 覆盖：二维码/手机号登录、账号信息、用户歌单、歌单详情、
/// 每日推荐、推荐歌单、歌曲播放地址、歌词、搜索、退出登录。
class NcmApiLocal {
  static const _host = 'https://music.163.com';
  static const _ua =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/122.0.0.0 Safari/537.36';
  static const _cookieKey = 'ncm_cookies';

  final http.Client _client = http.Client();
  final Map<String, String> cookies = {};

  String get csrf => cookies['__csrf'] ?? '';
  bool get hasLoginCookie => cookies.containsKey('MUSIC_U');

  // ---------------------------------------------------------------- 存取

  Future<void> loadCookies() async {
    final prefs = ProfileStore.instance;
    final raw = prefs.getString(_cookieKey);
    if (raw != null && raw.isNotEmpty) {
      cookies
        ..clear()
        ..addAll(Map<String, String>.from(jsonDecode(raw) as Map));
    }
  }

  Future<void> _saveCookies() async {
    final prefs = ProfileStore.instance;
    await prefs.setString(_cookieKey, jsonEncode(cookies));
  }

  Future<void> clearCookies() async {
    cookies.clear();
    final prefs = ProfileStore.instance;
    await prefs.remove(_cookieKey);
  }

  // ---------------------------------------------------------------- 设置

  int _qualityBr = 320000;
  bool _smartFade = true;
  bool _showTranslation = true;
  bool _floatLyric = false;
  int _floatStyle = 1;
  double _floatFontSize = 22;
  bool _floatShowSub = true;
  double _floatOpacity = 1.0;
  bool _floatOnTop = true;
  int _floatWeight = 2;
  int? _floatPosX;
  int? _floatPosY;
  bool _monet = true;
  String _coverStyle = 'square';
  bool _coverSpin = true;

  /// 播放音质（码率上限，无损 = 999000）。
  int get qualityBr => _qualityBr;

  /// 智能过渡：切歌时自动淡入淡出。
  bool get smartFade => _smartFade;

  /// 歌词译文显示。
  bool get showTranslation => _showTranslation;

  /// 桌面悬浮歌词窗。
  bool get floatLyric => _floatLyric;

  /// 悬浮歌词样式：0 简约单行 / 1 双行 / 2 大字醒目。
  int get floatStyle => _floatStyle;

  /// 悬浮歌词字号。
  double get floatFontSize => _floatFontSize;

  /// 悬浮歌词是否显示副行（译文/歌手）。
  bool get floatShowSub => _floatShowSub;

  /// 悬浮歌词透明度 0~1。
  double get floatOpacity => _floatOpacity;

  /// 悬浮歌词是否置顶。
  bool get floatOnTop => _floatOnTop;

  /// 悬浮歌词字粗细（0 细 ~ 4 粗）。
  int get floatWeight => _floatWeight;

  /// 悬浮歌词窗口位置（歌词卡片左上角屏幕坐标；null = 未保存过，居中开）。
  int? get floatPosX => _floatPosX;
  int? get floatPosY => _floatPosY;

  /// 莫奈取色：主题色随封面动态变化（全局默认开启，可在设置关闭）。
  bool get monet => _monet;

  /// 专辑封面样式：'square' 方形静止 / 'round' 圆形唱片。
  String get coverStyle => _coverStyle;

  /// 圆形唱片是否旋转（仅 coverStyle='round' 时生效）。
  bool get coverSpin => _coverSpin;

  Future<void> loadSettings() async {
    final prefs = ProfileStore.instance;
    _qualityBr = prefs.getInt('ncm_quality_br') ?? 320000;
    _smartFade = prefs.getBool('ncm_smart_fade') ?? true;
    _showTranslation = prefs.getBool('ncm_show_translation') ?? true;
    _floatLyric = prefs.getBool('ncm_float_lyric') ?? false;
    _floatStyle = prefs.getInt('ncm_float_style') ?? 1;
    _floatFontSize = prefs.getDouble('ncm_float_font_size') ?? 22;
    _floatShowSub = prefs.getBool('ncm_float_show_sub') ?? true;
    _floatOpacity = prefs.getDouble('ncm_float_opacity') ?? 1.0;
    _floatOnTop = prefs.getBool('ncm_float_on_top') ?? true;
    _floatWeight = prefs.getInt('ncm_float_weight') ?? 2;
    _floatPosX = prefs.getInt('ncm_float_x');
    _floatPosY = prefs.getInt('ncm_float_y');
    _monet = prefs.getBool('ncm_monet') ?? true;
    _coverStyle = prefs.getString('ncm_cover_style') ?? 'square';
    _coverSpin = prefs.getBool('ncm_cover_spin') ?? true;
    _closeToTray = prefs.getBool('ncm_close_to_tray') ?? true;
  }

  /// 关闭窗口时最小化到托盘（音乐继续播放），默认开启。
  bool get closeToTray => _closeToTray;
  bool _closeToTray = true;

  Future<void> setCloseToTray(bool v) async {
    _closeToTray = v;
    final prefs = ProfileStore.instance;
    await prefs.setBool('ncm_close_to_tray', v);
  }

  Future<void> setQualityBr(int br) async {
    _qualityBr = br;
    final prefs = ProfileStore.instance;
    await prefs.setInt('ncm_quality_br', br);
  }

  Future<void> setSmartFade(bool v) async {
    _smartFade = v;
    final prefs = ProfileStore.instance;
    await prefs.setBool('ncm_smart_fade', v);
  }

  Future<void> setShowTranslation(bool v) async {
    _showTranslation = v;
    final prefs = ProfileStore.instance;
    await prefs.setBool('ncm_show_translation', v);
  }

  Future<void> setFloatLyric(bool v) async {
    _floatLyric = v;
    final prefs = ProfileStore.instance;
    await prefs.setBool('ncm_float_lyric', v);
  }

  Future<void> setFloatStyle(int v) async {
    _floatStyle = v.clamp(0, 2);
    final prefs = ProfileStore.instance;
    await prefs.setInt('ncm_float_style', _floatStyle);
  }

  Future<void> setFloatFontSize(double v) async {
    _floatFontSize = v.clamp(12, 72);
    final prefs = ProfileStore.instance;
    await prefs.setDouble('ncm_float_font_size', _floatFontSize);
  }

  Future<void> setFloatShowSub(bool v) async {
    _floatShowSub = v;
    final prefs = ProfileStore.instance;
    await prefs.setBool('ncm_float_show_sub', v);
  }

  Future<void> setFloatOpacity(double v) async {
    _floatOpacity = v.clamp(0.10, 1.0);
    final prefs = ProfileStore.instance;
    await prefs.setDouble('ncm_float_opacity', _floatOpacity);
  }

  Future<void> setFloatWeight(int v) async {
    _floatWeight = v.clamp(0, 4);
    final prefs = ProfileStore.instance;
    await prefs.setInt('ncm_float_weight', _floatWeight);
  }

  /// 保存悬浮歌词窗口位置（拖动后回写，重启时恢复）。
  Future<void> setFloatPos(int x, int y) async {
    _floatPosX = x;
    _floatPosY = y;
    final prefs = ProfileStore.instance;
    await prefs.setInt('ncm_float_x', x);
    await prefs.setInt('ncm_float_y', y);
  }

  Future<void> setFloatOnTop(bool v) async {
    _floatOnTop = v;
    final prefs = ProfileStore.instance;
    await prefs.setBool('ncm_float_on_top', v);
  }

  Future<void> setMonet(bool v) async {
    _monet = v;
    final prefs = ProfileStore.instance;
    await prefs.setBool('ncm_monet', v);
  }

  Future<void> setCoverStyle(String v) async {
    _coverStyle = v == 'round' ? 'round' : 'square';
    final prefs = ProfileStore.instance;
    await prefs.setString('ncm_cover_style', _coverStyle);
  }

  Future<void> setCoverSpin(bool v) async {
    _coverSpin = v;
    final prefs = ProfileStore.instance;
    await prefs.setBool('ncm_cover_spin', v);
  }

  String _cookieHeader() =>
      cookies.entries.map((e) => '${e.key}=${e.value}').join('; ');

  /// 二维码登录成功（803）后，把响应体里的 cookie 字段并入本地会话
  ///（MUSIC_U 等登录态在 body.cookie 里，不在 Set-Cookie 头里）。
  void captureQrCookies(Map<String, dynamic> qrResponse) {
    final raw = qrResponse['cookie'];
    if (raw is String && raw.isNotEmpty) {
      _mergeCookieString(raw);
      _saveCookies();
    }
  }

  static const _cookieAttrs = {
    'max-age', 'expires', 'path', 'domain', 'secure', 'httponly',
    'samesite', 'priority', 'version',
  };

  /// 合并一段 Cookie 串（自动丢弃 Max-Age/Path 等属性片段）。
  void _mergeCookieString(String raw) {
    for (final part in raw.split(';')) {
      final eq = part.indexOf('=');
      if (eq <= 0) continue;
      final name = part.substring(0, eq).trim();
      final value = part.substring(eq + 1).trim();
      if (name.isEmpty || value.isEmpty || value == 'deleted') continue;
      if (_cookieAttrs.contains(name.toLowerCase())) continue;
      cookies[name] = value;
    }
    _saveCookies();
  }

  /// Cookie 登录：粘贴 MUSIC_U 的值（或完整 Cookie 串）。
  void loginWithCookie(String raw) {
    final text = raw.trim();
    if (text.isEmpty) return;
    if (!text.contains('=')) {
      cookies['MUSIC_U'] = text;
      _saveCookies();
    } else {
      _mergeCookieString(text);
    }
  }

  /// 诊断日志（%TEMP%\music_ncm.log），超 512KB 自动停写。
  static final File _logFile = File(
      '${Directory.systemTemp.path}${Platform.pathSeparator}music_ncm.log');

  void _log(String line) {
    try {
      if (_logFile.existsSync() && _logFile.lengthSync() > 512 * 1024) return;
      _logFile.writeAsStringSync('${DateTime.now().toIso8601String()} $line\n',
          mode: FileMode.append);
    } catch (_) {}
  }

  void _captureCookies(String? setCookie) {
    if (setCookie == null || setCookie.isEmpty) return;
    // 多条 Set-Cookie 会合并进一个 header；用“逗号后跟 name=value”切分，
    // 避免 Expires=Sun, 05 Dec ... 日期里的逗号被误切。
    final parts = setCookie.split(RegExp(r',(?=\s*[A-Za-z_][A-Za-z0-9_]*=)'));
    final nameRe = RegExp(r'^[A-Za-z_][A-Za-z0-9_]*$');
    var changed = false;
    for (final part in parts) {
      final first = part.trim().split(';').first.trim();
      final eq = first.indexOf('=');
      if (eq <= 0) continue;
      final name = first.substring(0, eq);
      final value = first.substring(eq + 1);
      if (!nameRe.hasMatch(name) || value.isEmpty || value == 'deleted') {
        continue;
      }
      if (cookies[name] != value) {
        cookies[name] = value;
        changed = true;
      }
    }
    if (changed) _saveCookies();
  }

  // ---------------------------------------------------------------- 请求

  Future<Map<String, dynamic>> _weapi(String path,
      [Map<String, dynamic>? payload]) async {
    final body = WeapiCrypto.encrypt(payload ?? const {});
    final uri = Uri.parse('$_host/weapi/$path?csrf_token=$csrf');
    final resp = await _client.post(
      uri,
      headers: {
        'User-Agent': _ua,
        'Referer': '$_host/',
        'Origin': _host,
        'Content-Type': 'application/x-www-form-urlencoded',
        'Cookie': _cookieHeader(),
      },
      body: {'params': body['params']!, 'encSecKey': body['encSecKey']!},
    );
    _captureCookies(resp.headers['set-cookie']);
    final String text;
    try {
      text = utf8.decode(resp.bodyBytes);
    } catch (_) {
      _log('$path DECODE_FAIL status=${resp.statusCode}');
      rethrow;
    }
    final json = jsonDecode(text) as Map<String, dynamic>;
    final code = json['code'] as int? ?? -1;
    // 登录类接口会在响应体 cookie 字段里返回登录态（如 803 的 MUSIC_U）。
    final bodyCookie = json['cookie'];
    if (bodyCookie is String && bodyCookie.isNotEmpty) {
      _mergeCookieString(bodyCookie);
    }
    _log('$path code=$code msg=${json['msg'] ?? json['message'] ?? '-'}'
        ' body=${text.length > 120 ? text.substring(0, 120) : text}');
    // 800/801/802/803 为二维码登录轮询的正常状态码。
    const allowed = {200, 800, 801, 802, 803};
    if (!allowed.contains(code)) {
      throw NcmException(
        code,
        (json['msg'] ?? json['message'] ?? '接口请求失败(code=$code)').toString(),
        json,
      );
    }
    return json;
  }

  // ---------------------------------------------------------------- 登录

  /// 申请二维码 unikey。
  ///
  /// type=3 走 PC 客户端扫码（手机上显示“登录PC客户端”）；
  /// type=1 是网页版扫码，会触发 8821 人机验证。
  Future<String> qrKey() async {
    final json =
        await _weapi('login/qrcode/unikey', {'type': '3', 'noCheckToken': 'true'});
    final key = json['unikey'] as String?;
    if (key == null || key.isEmpty) {
      throw NcmException(-1, '获取二维码失败');
    }
    return key;
  }

  /// 二维码内容（扫码后跳转的地址）。
  String qrUrl(String key) => '$_host/login?codekey=$key';

  /// 轮询扫码状态：800 过期 / 801 待扫描 / 802 已扫描待确认 / 803 成功。
  Future<Map<String, dynamic>> qrCheck(String key) => _weapi(
      'login/qrcode/client/login', {'key': key, 'type': '3', 'noCheckToken': 'true'});

  /// 手机号 + 密码登录（密码本地 MD5 后提交）。
  Future<Map<String, dynamic>> phoneLogin(
      String phone, String password) async {
    final pwd = md5.convert(utf8.encode(password)).toString();
    return _weapi('login/cellphone', {
      'phone': phone,
      'password': pwd,
      'rememberLogin': 'true',
      'countrycode': '86',
    });
  }

  /// 发送短信验证码。
  Future<void> smsCaptchaSent(String phone) async {
    await _weapi('sms/captcha/sent', {
      'ctcode': '86',
      'cellphone': phone,
    });
  }

  /// 手机号 + 短信验证码登录（扫码被风控时的推荐方式）。
  Future<Map<String, dynamic>> phoneLoginCaptcha(
      String phone, String captcha) {
    return _weapi('login/cellphone', {
      'phone': phone,
      'captcha': captcha,
      'rememberLogin': 'true',
      'countrycode': '86',
    });
  }

  /// 当前登录账号资料；未登录返回 null。
  Future<Map<String, dynamic>?> account() async {
    final json = await _weapi('nuser/account/get');
    final profile = json['profile'];
    return profile is Map<String, dynamic> ? profile : null;
  }

  Future<void> logout() async {
    try {
      await _weapi('logout');
    } catch (_) {}
    await clearCookies();
  }

  // ---------------------------------------------------------------- 内容

  /// 用户歌单（含“我喜欢的音乐”与收藏的歌单）。
  Future<List<dynamic>> userPlaylists(int uid,
      {int limit = 100, int offset = 0}) async {
    final json = await _weapi('user/playlist', {
      'uid': '$uid',
      'limit': '$limit',
      'offset': '$offset',
      'includeVideo': 'true',
    });
    return (json['playlist'] as List?) ?? const [];
  }

  /// 歌单详情（tracks 为完整曲目列表）。
  Future<Map<String, dynamic>> playlistDetail(int id) async {
    final json = await _weapi('v6/playlist/detail', {
      'id': '$id',
      'n': '100000',
      's': '8',
    });
    final playlist = json['playlist'];
    if (playlist is! Map<String, dynamic>) {
      throw NcmException(-1, '获取歌单详情失败');
    }
    return playlist;
  }

  /// 每日推荐歌曲。
  Future<List<dynamic>> dailySongs() async {
    final json = await _weapi('v3/discovery/recommend/songs');
    final data = json['data'];
    final daily = data is Map ? data['dailySongs'] : null;
    if (daily is List) return daily;
    final fallback = json['recommend'];
    return fallback is List ? fallback : const [];
  }

  /// 推荐歌单。
  Future<List<dynamic>> recommendPlaylists() async {
    final json = await _weapi('v1/discovery/recommend/resource');
    return (json['recommend'] as List?) ?? const [];
  }

  /// 热门歌单（无需登录，游客模式可用）。
  Future<List<dynamic>> hotPlaylists({int limit = 30, int offset = 0}) async {
    final json = await _weapi('playlist/list', {
      'cat': '全部',
      'order': 'hot',
      'limit': '$limit',
      'offset': '$offset',
      'total': 'true',
    });
    return (json['playlists'] as List?) ?? const [];
  }

  /// 批量取歌曲播放地址；key 为歌曲 id，取不到（无版权/VIP）的不出现。
  Future<Map<int, String>> songUrls(List<int> ids, {int br = 320000}) async {
    final json = await _weapi('song/enhance/player/url', {
      'ids': jsonEncode(ids),
      'br': '$br',
    });
    final map = <int, String>{};
    for (final item in (json['data'] as List? ?? const [])) {
      if (item is! Map) continue;
      final id = item['id'] as int?;
      final url = item['url'] as String?;
      if (id != null && url != null && url.isNotEmpty) map[id] = url;
    }
    return map;
  }

  /// 快速探测播放地址是否可拉流（部分 CDN 节点会直接断连，需要换地址重试）。
  Future<bool> probeStream(String url) async {
    try {
      final resp = await http.get(
        Uri.parse(url),
        headers: {
          'Range': 'bytes=0-1023',
          'User-Agent': _ua,
        },
      ).timeout(const Duration(milliseconds: 1500));
      return resp.statusCode == 200 || resp.statusCode == 206;
    } catch (_) {
      return false;
    }
  }

  /// 歌曲评论（热门 + 最新）。
  Future<Map<String, dynamic>> songComments(int id,
      {int limit = 20, int offset = 0}) {
    return _weapi('v1/resource/comments/R_SO_4_$id', {
      'rid': '$id',
      'type': '0',
      'limit': '$limit',
      'offset': '$offset',
      'beforeTime': '0',
    });
  }

  /// 歌词（原文 + 翻译）。
  Future<Map<String, String>> lyric(int id) async {
    final json = await _weapi('song/lyric', {
      'id': '$id',
      'lv': '-1',
      'kv': '-1',
      'tv': '-1',
    });
    String pick(String key) {
      final node = json[key];
      return node is Map ? (node['lyric'] as String? ?? '') : '';
    }

    return {'lrc': pick('lrc'), 'tlyric': pick('tlyric')};
  }

  /// 搜索。type: 1 单曲 / 10 专辑 / 100 歌手 / 1000 歌单 / 1009 电台。
  /// cloudsearch/pc/search 已停用（404），改走 search/get，失败再兜底旧路由。
  Future<Map<String, dynamic>> search(String keyword,
      {int type = 1, int limit = 30, int offset = 0}) async {
    final payload = {
      's': keyword,
      'type': '$type',
      'limit': '$limit',
      'offset': '$offset',
      'total': 'true',
    };
    try {
      final json = await _weapi('search/get', payload);
      if (json['code'] == 200) return json;
    } catch (_) {}
    return _weapi('cloudsearch/pc/search', payload);
  }

  // ---------------------------------------------------------------- 账号 / 社交 / 播客

  /// 用户详情。返回 { profile, listenedSongs, code }。
  /// 注意：这里的 listenedSongs 是“最近在听”的歌曲列表（不是听歌量数字），
  /// 真正的等级/听歌量请走 [userLevel]。
  Future<Map<String, dynamic>> userDetail(int uid) async {
    final json = await _weapi('user/detail/$uid');
    return json;
  }

  /// 用户等级（含听歌量 nowPlayCount、进度 progress、等级 level）。
  Future<Map<String, dynamic>> userLevel() async {
    final json = await _weapi('user/level');
    return json;
  }

  /// 关注列表（注意路由是 user/getfollows，不是 user/follows）。
  Future<List<dynamic>> userFollows(int uid,
      {int limit = 30, int offset = 0}) async {
    final json = await _weapi('user/getfollows/$uid', {
      'limit': '$limit',
      'offset': '$offset',
    });
    return (json['follow'] as List?) ?? const [];
  }

  /// 收藏的歌手。
  Future<List<dynamic>> artistSublist({int limit = 30, int offset = 0}) async {
    final json = await _weapi('artist/sublist', {
      'limit': '$limit',
      'offset': '$offset',
    });
    return (json['data'] as List?) ?? const [];
  }

  /// 收藏的专辑。
  Future<List<dynamic>> albumSublist({int limit = 30, int offset = 0}) async {
    final json = await _weapi('album/sublist', {
      'limit': '$limit',
      'offset': '$offset',
    });
    return (json['data'] as List?) ?? const [];
  }

  /// 我喜欢的歌曲 id 列表。
  Future<List<int>> likedSongIds(int uid) async {
    final json = await _weapi('song/like/get', {'uid': '$uid'});
    final ids = json['ids'];
    return ids is List
        ? ids.map((e) => (e as num).toInt()).toList()
        : const [];
  }

  /// 喜欢 / 取消喜欢某首歌（加入 / 移出「我喜欢的音乐」歌单）。
  Future<void> likeSong(int id, {bool like = true}) async {
    // 同时带上 trackId 与 id，兼容不同版本的 song/like 参数名。
    await _weapi('song/like', {'trackId': id, 'id': id, 'like': like});
  }

  /// 按 id 批量获取歌曲详情（song/like/get 只回 id，用它补全曲目信息）。
  ///
  /// 服务端新版只认 `ids`（旧 `c` 参数会回 400 参数错误），这里两个都带。
  Future<List<dynamic>> songsDetail(List<int> ids) async {
    if (ids.isEmpty) return const [];
    final c = ids.map((id) => '{"id":$id}').join(',');
    final json = await _weapi('song/detail', {
      'ids': '[${ids.join(',')}]',
      'c': '[$c]',
    });
    final songs = json['songs'];
    return songs is List ? songs : const [];
  }

  // —— 封面兜底：部分接口的曲目不带封面（al.picUrl 为空），
  //    用 song/detail 按 id 补全并缓存，避免播放页「专辑图没了」。——
  final _coverById = <int, String>{};
  final _coverTried = <int>{};

  /// 每补全一张封面自增一次，供界面监听刷新。
  final coverResolver = ValueNotifier<int>(0);

  String? coverFor(int id) => _coverById[id];

  /// 幂等：拿到封面就缓存；没拿到允许下次再试。
  Future<void> ensureCover(int id) async {
    if (id <= 0 || _coverById.containsKey(id) || _coverTried.contains(id)) {
      return;
    }
    _coverTried.add(id);
    try {
      final songs = await songsDetail([id]);
      if (songs.isNotEmpty) {
        final m = Map<String, dynamic>.from(songs.first as Map);
        final al = m['al'];
        final pic = ((al is Map ? al['picUrl'] : null) ?? m['picUrl'] ?? '')
            .toString()
            .trim();
        if (pic.isNotEmpty) {
          _coverById[id] = pic;
          coverResolver.value++;
          return;
        }
      }
      _coverTried.remove(id);
    } catch (_) {
      _coverTried.remove(id);
    }
  }

  // —— 歌单管理（收藏歌曲到歌单 / 新建 / 收藏 / 改名 / 删除）——

  /// 往歌单添加（add）或移除（del）歌曲。tracks 为歌曲 id 列表。
  Future<void> playlistTracks(int pid, List<int> trackIds,
      {required bool add}) async {
    if (trackIds.isEmpty) return;
    await _weapi('playlist/manipulate/tracks', {
      'op': add ? 'add' : 'del',
      'pid': pid,
      'trackIds': '[${trackIds.join(',')}]',
      'ime': 'true',
    });
  }

  /// 新建歌单，返回新歌单 id（失败返回 0）。
  Future<int> playlistCreate(String name) async {
    final json = await _weapi('playlist/create', {'name': name, 'privacy': '0'});
    return (json['id'] as num?)?.toInt() ?? 0;
  }

  /// 收藏 / 取消收藏 / 删除歌单。t: 1=收藏, 0=取消收藏, 2=删除自己的歌单。
  Future<void> playlistSubscribe(int id, {required int t}) async {
    await _weapi('playlist/$id/subscribe', {'t': t});
  }

  /// 歌单改名（也可带描述）。
  ///
  /// 续70 真机实测（`sources\netease\tool\probe_rename_live.dart`）：
  /// `playlist/name/update` 返回 `code=404 接口未找到！`；
  /// `playlist/update/name` 返回 `code=200` 且详情名字已变。与插件 `ncm.dart` 同步。
  Future<void> playlistUpdate(int id,
      {String? name, String? description}) async {
    if (name != null) {
      await _weapiFirstOk(
        const ['playlist/update/name', 'playlist/name/update'],
        {'id': '$id', 'name': name},
      );
    }
    if (description != null) {
      await _weapi('playlist/desc/update', {'id': '$id', 'desc': description});
    }
  }

  /// 依次尝试多个端点路径：只有 404/400（端点或参数不认）才换下一条，
  /// 其它错误（未登录、风控、无权限等）原样抛出。
  Future<Map<String, dynamic>> _weapiFirstOk(
      List<String> paths, Map<String, dynamic> payload) async {
    NcmException? last;
    for (final path in paths) {
      try {
        return await _weapi(path, payload);
      } on NcmException catch (e) {
        last = e;
        if (e.code != 404 && e.code != 400) rethrow;
      }
    }
    throw last!;
  }

  /// 删除自己的歌单。对齐官方 playlist_delete.js 真实请求形态：
  /// 走 weapi/playlist/remove，参数 ids 为 JSON 数组字符串（可放多个 id）。
  /// （旧版 playlist/delete 传 id 已被服务端下线，返回 400 请求参数错误。）
  Future<void> playlistDelete(int id) async {
    await _weapi('playlist/remove', {'ids': '[$id]'});
  }

  // —— 歌手 / 专辑详情（供歌曲信息跳转）——

  /// 歌手详情 + 热门歌曲（v1/artist/{id} 返回 {artist, hotSongs}）。
  Future<Map<String, dynamic>> artistDetail(int id) async {
    return _weapi('v1/artist/$id');
  }

  /// 歌手全部歌曲（分页）。对齐官方 artist_songs.js → weapi/v1/artist/songs。
  /// order: 'hot' 热度排序 / 'time' 发行时间排序。
  /// 返回 {songs: [...], more: bool, total: int}。
  Future<Map<String, dynamic>> artistSongs(int id,
      {String order = 'hot', int offset = 0, int limit = 100}) async {
    return _weapi('v1/artist/songs', {
      'id': '$id',
      'private_cloud': 'true',
      'work_type': '1',
      'order': order,
      'offset': '$offset',
      'limit': '$limit',
    });
  }

  /// 专辑详情 + 曲目（v1/album/{id} 返回 {album, songs}）。
  Future<Map<String, dynamic>> albumDetail(int id) async {
    return _weapi('v1/album/$id');
  }


  /// 所有榜单（weapi/toplist：返回官方榜/特色榜等，每项是歌单形态，
  /// 含 id/name/coverImgUrl/updateFrequency，可直接进歌单详情页）。
  Future<List<dynamic>> toplists() async {
    final json = await _weapi('toplist');
    return (json['list'] as List?) ?? const [];
  }

  /// 私人FM（每次约 3 首，多次调用攒一批；无需登录也返回）。
  Future<List<dynamic>> personalFm() async {
    final json = await _weapi('v1/radio/get');
    return (json['data'] as List?) ?? const [];
  }

  /// 私人FM「不感兴趣」（垃圾桶，之后少推类似歌曲）。
  Future<void> fmTrash(int id) async {
    await _weapi('radio/trash/add', {
      'songId': id,
      'alg': 'RT',
      'time': '25',
    });
  }

  /// 更新歌单内歌曲顺序（trackIds 传完整新顺序）。
  /// 对齐官方 song_order_update.js → playlist/manipulate/tracks op:'update'。
  Future<void> playlistReorder(int pid, List<int> orderedIds) async {
    if (orderedIds.isEmpty) return;
    await _weapi('playlist/manipulate/tracks', {
      'op': 'update',
      'pid': pid,
      'trackIds': '[${orderedIds.join(',')}]',
      'ime': 'true',
    });
  }

  /// 播客推荐节目（personalized/djprogram）。
  Future<List<dynamic>> djProgramRecommend({int limit = 20}) async {
    final json = await _weapi('personalized/djprogram', {'limit': '$limit'});
    return (json['result'] as List?) ?? const [];
  }

  /// 某电台（播客）的节目列表。
  Future<List<dynamic>> djPrograms(int radioId,
      {int limit = 30, int offset = 0, bool asc = false}) async {
    final json = await _weapi('dj/program/$radioId', {
      'limit': '$limit',
      'offset': '$offset',
      'asc': '$asc',
    });
    return (json['programs'] as List?) ?? const [];
  }
}
