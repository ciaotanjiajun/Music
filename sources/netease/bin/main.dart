import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:netease_source/errors.dart';
import 'package:netease_source/ncm.dart';

/// 网易云在线源插件入口。
///
/// 协议：stdin/stdout 上的 NDJSON JSON-RPC 2.0（见 docs/PLUGIN_PROTOCOL.md）。
/// stdout 只写协议，日志一律走 stderr —— 宿主会带 `[netease]` 前缀转发。
///
/// 主程序通过 `api.call {method, params}` 透传业务调用，
/// 因此新增/修正接口只需本插件发版，主程序版本号不变。
late final NcmClient _ncm;

const _pluginId = 'netease';
const _pluginName = '网易云音乐';
const _pluginVersion = '2026.12.16';
const _protocol = 1;

/// 未知方法：映射成 JSON-RPC -32601。
class _UnknownMethod implements Exception {
  _UnknownMethod(this.name);
  final String name;
}

Future<void> main(List<String> args) async {
  final dataDir =
      Platform.environment['MUSIC_DATA_DIR'] ?? Directory.current.path;
  _ncm = NcmClient(dataDir);
  await _ncm.loadCookies();
  stderr.writeln('netease plugin ready · dataDir=$dataDir · '
      'protocol=$_protocol · v$_pluginVersion · '
      'loggedIn=${_ncm.hasLoginCookie}');

  await for (final line
      in stdin.transform(utf8.decoder).transform(const LineSplitter())) {
    if (line.trim().isEmpty) continue;
    _handle(line);
  }
}

void _handle(String line) {
  Map<String, dynamic> req;
  try {
    final raw = jsonDecode(line);
    if (raw is! Map) return;
    req = Map<String, dynamic>.from(raw);
  } catch (_) {
    return;
  }

  final id = req['id'];
  final method = req['method']?.toString();
  if (method == null) return;
  final params = req['params'] is Map
      ? Map<String, dynamic>.from(req['params'] as Map)
      : <String, dynamic>{};

  Future<void>(() async {
    try {
      final result = await _dispatch(method, params);
      _reply(id, result);
    } on _UnknownMethod catch (e) {
      _error(id, -32601, 'method not found: ${e.name}');
    } on NcmException catch (e) {
      _error(id, 1004, e.message, {
        'ncmCode': e.code,
        if (e.payload != null) 'payload': e.payload,
      });
    } catch (e) {
      _error(id, -32603, '$e');
    }
  });
}

Future<Object?> _dispatch(String method, Map<String, dynamic> p) async {
  switch (method) {
    case 'handshake':
      final proto = (p['protocol'] as num?)?.toInt() ?? _protocol;
      if (proto != _protocol) {
        throw NcmException(1002, '协议版本不匹配：插件 $_protocol / 宿主 $proto');
      }
      return <String, Object?>{
        'protocol': _protocol,
        'plugin': {
          'id': _pluginId,
          'name': _pluginName,
          'version': _pluginVersion,
        },
        'capabilities': const ['api', 'auth'],
      };

    case 'shutdown':
      Future<void>.delayed(const Duration(milliseconds: 60), () => exit(0));
      return <String, Object?>{'ok': true};

    case 'auth.state':
      return <String, Object?>{
        'loggedIn': _ncm.hasLoginCookie,
        'csrf': _ncm.csrf,
        'uid': _ncm.cookies['__uid'] ?? '',
      };

    case 'auth.logout':
      await _ncm.logout();
      return <String, Object?>{'ok': true};

    case 'api.call':
      final inner = p['method']?.toString() ?? '';
      final args = p['params'] is Map
          ? Map<String, dynamic>.from(p['params'] as Map)
          : <String, dynamic>{};
      return _api(inner, args);

    default:
      throw _UnknownMethod(method);
  }
}

/// 业务方法表。返回值一律是可直接 JSON 序列化的原始结构（与线上接口同形）。
Future<Object?> _api(String m, Map<String, dynamic> p) async {
  int i(String k, [int d = 0]) => (p[k] as num?)?.toInt() ?? d;
  String s(String k, [String d = '']) => p[k]?.toString() ?? d;
  bool b(String k, [bool d = false]) => p[k] is bool ? p[k] as bool : d;
  List<int> ints(String k) =>
      (p[k] as List?)?.map((e) => (e as num).toInt()).toList() ?? const [];

  switch (m) {
    // —— 登录 ——
    case 'qrKey':
      return _ncm.qrKey();
    case 'qrCheck':
      final res = await _ncm.qrCheck(s('key'));
      if (res['code'] == 803) await _ncm.account();
      return res;
    case 'phoneLogin':
      return _ncm.phoneLogin(s('phone'), s('password'));
    case 'smsCaptchaSent':
      await _ncm.smsCaptchaSent(s('phone'));
      return <String, Object?>{'ok': true};
    case 'phoneLoginCaptcha':
      return _ncm.phoneLoginCaptcha(s('phone'), s('captcha'));
    case 'account':
      return _ncm.account();
    case 'logout':
      await _ncm.logout();
      return <String, Object?>{'ok': true};
    case 'loginWithCookie':
      _ncm.loginWithCookie(s('raw'));
      return <String, Object?>{'ok': _ncm.hasLoginCookie};

    // —— 内容 ——
    case 'userPlaylists':
      return _ncm.userPlaylists(i('uid'), limit: i('limit', 100), offset: i('offset'));
    case 'playlistDetail':
      return _ncm.playlistDetail(i('id'));
    case 'dailySongs':
      return _ncm.dailySongs();
    case 'recommendPlaylists':
      return _ncm.recommendPlaylists();
    case 'hotPlaylists':
      return _ncm.hotPlaylists(limit: i('limit', 30), offset: i('offset'));
    case 'songUrls':
      final urls = await _ncm.songUrls(ints('ids'), br: i('br', 320000));
      return urls.map((k, v) => MapEntry('$k', v));
    case 'songComments':
      return _ncm.songComments(i('id'), limit: i('limit', 20), offset: i('offset'));
    case 'lyric':
      return _ncm.lyric(i('id'));
    case 'search':
      return _ncm.search(s('keyword'),
          type: i('type', 1), limit: i('limit', 30), offset: i('offset'));

    // —— 账号 / 社交 ——
    case 'userDetail':
      return _ncm.userDetail(i('uid'));
    case 'userLevel':
      return _ncm.userLevel();
    case 'userFollows':
      return _ncm.userFollows(i('uid'), limit: i('limit', 30), offset: i('offset'));
    case 'artistSublist':
      return _ncm.artistSublist(limit: i('limit', 30), offset: i('offset'));
    case 'albumSublist':
      return _ncm.albumSublist(limit: i('limit', 30), offset: i('offset'));
    case 'likedSongIds':
      return _ncm.likedSongIds(i('uid'));
    case 'likeSong':
      await _ncm.likeSong(i('id'), like: b('like', true));
      return <String, Object?>{'ok': true};
    case 'songsDetail':
      return _ncm.songsDetail(ints('ids'));

    // —— 歌单管理 ——
    case 'playlistTracks':
      await _ncm.playlistTracks(i('pid'), ints('ids'), add: b('add', true));
      return <String, Object?>{'ok': true};
    case 'playlistCreate':
      return _ncm.playlistCreate(s('name'));
    case 'playlistSubscribe':
      await _ncm.playlistSubscribe(i('id'), t: i('t'));
      return <String, Object?>{'ok': true};
    case 'playlistUpdate':
      await _ncm.playlistUpdate(i('id'),
          name: p['name']?.toString(), description: p['description']?.toString());
      return <String, Object?>{'ok': true};
    case 'playlistDelete':
      await _ncm.playlistDelete(i('id'));
      return <String, Object?>{'ok': true};
    case 'playlistReorder':
      await _ncm.playlistReorder(i('pid'), ints('ids'));
      return <String, Object?>{'ok': true};

    // —— 歌手 / 专辑 / 榜单 / FM / 播客 ——
    case 'artistDetail':
      return _ncm.artistDetail(i('id'));
    case 'artistSongs':
      return _ncm.artistSongs(i('id'),
          order: s('order', 'hot'), offset: i('offset'), limit: i('limit', 100));
    case 'albumDetail':
      return _ncm.albumDetail(i('id'));
    case 'toplists':
      return _ncm.toplists();
    case 'personalFm':
      return _ncm.personalFm();
    case 'fmTrash':
      await _ncm.fmTrash(i('id'));
      return <String, Object?>{'ok': true};
    case 'djProgramRecommend':
      return _ncm.djProgramRecommend(limit: i('limit', 20));
    case 'djPrograms':
      return _ncm.djPrograms(i('radioId'),
          limit: i('limit', 30), offset: i('offset'), asc: b('asc'));
  }
  throw _UnknownMethod(m);
}

void _reply(Object? id, Object? result) {
  try {
    stdout.writeln(jsonEncode({'jsonrpc': '2.0', 'id': id, 'result': result}));
  } catch (e) {
    _error(id, -32603, '结果序列化失败：$e');
  }
}

void _error(Object? id, int code, String message, [Object? data]) {
  try {
    stdout.writeln(jsonEncode({
      'jsonrpc': '2.0',
      'id': id,
      'error': {
        'code': code,
        'message': message,
        if (data != null) 'data': data,
      },
    }));
  } catch (_) {}
}
