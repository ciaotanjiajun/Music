import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:netease_source/dto.dart' as dto;
import 'package:netease_source/errors.dart';
import 'package:netease_source/ncm.dart';

/// 网易云音乐在线源插件入口。
///
/// 只实现 docs/PLUGIN_PROTOCOL.md 定义的**通用协议**（search.tracks /
/// playlist.get / stream.resolve / auth.qr.* …），所有网易云路由、加密、
/// 字段映射都在本插件内完成；宿主不认识网易云。
late final NcmClient _ncm;

const _pluginId = 'netease';
const _pluginName = '网易云音乐';
const _pluginVersion = '2026.12.18';
const _protocol = 1;
const _ua =
    'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
    '(KHTML, like Gecko) Chrome/122.0.0.0 Safari/537.36';

const _capabilities = [
  'search',
  'track',
  'stream',
  'lyric',
  'playlist',
  'recommend',
  'podcast',
  'auth',
  'comment',
  'artist',
  'album',
  'chart',
  'user',
];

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
      final payload = e.payload;
      final redirect =
          (payload?['redirectUrl'] ?? payload?['url'])?.toString();
      if (redirect != null && redirect.isNotEmpty) {
        _error(id, 1005, e.message, {
          'redirectUrl': redirect,
          'sourceCode': e.code,
        });
      } else if (e.code == 301) {
        _error(id, 1001, '需要登录', {'sourceCode': e.code});
      } else {
        _error(id, 1004, e.message, {'sourceCode': e.code});
      }
    } catch (e) {
      _error(id, -32603, '$e');
    }
  });
}

Future<Object?> _dispatch(String method, Map<String, dynamic> p) async {
  int i(String k, [int d = 0]) => (p[k] as num?)?.toInt() ?? d;
  String s(String k, [String d = '']) => p[k]?.toString() ?? d;
  bool b(String k, [bool d = false]) => p[k] is bool ? p[k] as bool : d;
  List<int> ints(String k) =>
      (p[k] as List?)?.map((e) => (e as num).toInt()).toList() ?? const [];

  Map<String, dynamic> page(List<Map<String, dynamic>> items, int total,
          int offset, int limit) =>
      {
        'items': items,
        'total': total,
        'hasMore': total > 0 ? offset + items.length < total : items.length >= limit,
      };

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
        'capabilities': _capabilities,
      };

    case 'shutdown':
      Future<void>.delayed(const Duration(milliseconds: 60), () => exit(0));
      return <String, Object?>{'ok': true};

    // ------------------------------------------------------------ 账号
    case 'auth.state':
      return <String, Object?>{
        'hasSession': _ncm.hasLoginCookie,
        'loggedIn': _ncm.hasLoginCookie,
      };

    case 'auth.account':
      final profile = await _ncm.account();
      return dto.accountDto(profile);

    case 'auth.qr.create':
      final key = await _ncm.qrKey();
      return <String, Object?>{'key': key, 'url': _ncm.qrUrl(key)};

    case 'auth.qr.poll':
      final key = s('key');
      final res = await _ncm.qrCheck(key);
      final code = (res['code'] as num?)?.toInt() ?? -1;
      switch (code) {
        case 800:
          return <String, Object?>{'status': 'expired'};
        case 801:
          return <String, Object?>{'status': 'waiting'};
        case 802:
          return <String, Object?>{
            'status': 'scanned',
            'message': (res['message'] ?? res['msg'] ?? '').toString(),
          };
        case 803:
          final profile = await _ncm.account();
          return <String, Object?>{
            'status': 'authorized',
            'account': dto.accountDto(profile),
          };
        default:
          return <String, Object?>{
            'status': 'failed',
            'message': (res['message'] ?? res['msg'] ?? '二维码状态异常($code)')
                .toString(),
          };
      }

    case 'auth.login.cookie':
      _ncm.loginWithCookie(s('raw'));
      return <String, Object?>{'ok': _ncm.hasLoginCookie};

    case 'auth.login.phone':
      await _ncm.phoneLogin(s('phone'), s('password'));
      return <String, Object?>{'ok': _ncm.hasLoginCookie};

    case 'auth.sms.send':
      await _ncm.smsCaptchaSent(s('phone'));
      return <String, Object?>{'ok': true};

    case 'auth.login.sms':
      await _ncm.phoneLoginCaptcha(s('phone'), s('captcha'));
      return <String, Object?>{'ok': _ncm.hasLoginCookie};

    case 'auth.logout':
      await _ncm.logout();
      return <String, Object?>{'ok': true};

    // ------------------------------------------------------------ 曲目
    case 'search.tracks':
      final raw = await _ncm.search(s('q'),
          type: 1, limit: i('limit', 30), offset: i('offset'));
      final r = raw['result'] is Map
          ? Map<String, dynamic>.from(raw['result'] as Map)
          : raw;
      final items = dto.tracks(r['songs']);
      return page(items, (r['songCount'] as num?)?.toInt() ?? 0, i('offset'),
          i('limit', 30));

    case 'track.detail':
      return dto.tracks(await _ncm.songsDetail(ints('ids')));

    case 'stream.resolve':
      final urls =
          await _ncm.songUrls(ints('ids'), br: i('br', 320000));
      return {
        for (final e in urls.entries)
          '${e.key}': {
            'url': e.value,
            'headers': {
              'User-Agent': _ua,
              'Referer': 'https://music.163.com/',
            },
          },
      };

    case 'lyric.get':
      final r = await _ncm.lyric(i('id'));
      return <String, Object?>{
        'lrc': r['lrc'] ?? '',
        'translated': r['tlyric'] ?? '',
      };

    case 'fm.trash':
      await _ncm.fmTrash(i('id'));
      return <String, Object?>{'ok': true};

    // ------------------------------------------------------------ 歌单
    case 'playlist.user':
      return dto.playlists(await _ncm.userPlaylists(i('uid'),
          limit: i('limit', 100), offset: i('offset')));

    case 'playlist.get':
      final raw = await _ncm.playlistDetail(i('id'));
      final info = dto.playlist(raw);
      return <String, Object?>{
        'info': info,
        'tracks': dto.tracks(raw['tracks'],
            fallbackCover: info['coverUrl']?.toString() ?? ''),
      };

    case 'recommend.playlists':
      return dto.playlists(await _ncm.recommendPlaylists());

    case 'playlist.hot':
      return dto.playlists(await _ncm.hotPlaylists(
          limit: i('limit', 30), offset: i('offset')));

    case 'search.playlists':
      final raw = await _ncm.search(s('q'),
          type: 1000, limit: i('limit', 30), offset: i('offset'));
      final r = raw['result'] is Map
          ? Map<String, dynamic>.from(raw['result'] as Map)
          : raw;
      final items = dto.playlists(r['playlists']);
      return page(items, (r['playlistCount'] as num?)?.toInt() ?? 0,
          i('offset'), i('limit', 30));

    case 'playlist.likedIds':
      return _ncm.likedSongIds(i('uid'));

    case 'like.set':
      await _ncm.likeSong(i('id'), like: b('like', true));
      return <String, Object?>{'ok': true};

    case 'playlist.tracks':
      await _ncm.playlistTracks(i('pid'), ints('ids'), add: b('add', true));
      return <String, Object?>{'ok': true};

    case 'playlist.create':
      return _ncm.playlistCreate(s('name'));

    case 'playlist.subscribe':
      await _ncm.playlistSubscribe(i('id'), t: i('t'));
      return <String, Object?>{'ok': true};

    case 'playlist.update':
      await _ncm.playlistUpdate(i('id'),
          name: p['name']?.toString(), description: p['description']?.toString());
      return <String, Object?>{'ok': true};

    case 'playlist.delete':
      await _ncm.playlistDelete(i('id'));
      return <String, Object?>{'ok': true};

    case 'playlist.reorder':
      await _ncm.playlistReorder(i('pid'), ints('ids'));
      return <String, Object?>{'ok': true};

    // ------------------------------------------------------------ 内容发现
    case 'charts.list':
      final list = await _ncm.toplists();
      return [
        for (final e in list)
          if (e is Map)
            {
              'playlist': dto.playlist(e),
              'updateFrequency': (e['updateFrequency'] ?? '').toString(),
            },
      ];

    case 'artist.detail':
      final raw = await _ncm.artistDetail(i('id'));
      return <String, Object?>{
        'artist': dto.artist(raw['artist']),
        'hotSongs': dto.tracks(raw['hotSongs']),
      };

    case 'artist.songs':
      final raw = await _ncm.artistSongs(i('id'),
          offset: i('offset'), limit: i('limit', 100));
      final items = dto.tracks(raw['songs']);
      return page(items, (raw['total'] as num?)?.toInt() ?? items.length,
          i('offset'), i('limit', 100))
        ..['hasMore'] = raw['more'] == true;

    case 'album.detail':
      final raw = await _ncm.albumDetail(i('id'));
      final info = dto.album(raw['album']);
      return <String, Object?>{
        'album': info,
        'tracks': dto.tracks(raw['songs'],
            fallbackCover: info['coverUrl']?.toString() ?? ''),
      };

    case 'comments.get':
      final raw = await _ncm.songComments(i('id'),
          limit: i('limit', 20), offset: i('offset'));
      List<Map<String, dynamic>> comments(Object? list) => [
            for (final e in (list is List ? list : const []))
              if (e is Map) dto.comment(e),
          ];
      return <String, Object?>{
        'hot': comments(raw['hotComments']),
        'items': comments(raw['comments']),
        'total': (raw['total'] as num?)?.toInt() ?? 0,
      };

    // ------------------------------------------------------------ 播客
    case 'podcast.recommend':
      final list = await _ncm.djProgramRecommend(limit: i('limit', 20));
      return [
        for (final e in list)
          if (e is Map) dto.podcastEpisodeFromRecommend(e),
      ];

    case 'podcast.episodes':
      final showId = i('showId');
      final showName = s('showName');
      final list = await _ncm.djPrograms(showId,
          limit: i('limit', 50), offset: i('offset'), asc: b('asc', true));
      return [
        for (final e in list)
          if (e is Map)
            dto.podcastEpisode(e, showId: showId, showName: showName),
      ];

    case 'search.podcastShows':
      final raw = await _ncm.search(s('q'),
          type: 1009, limit: i('limit', 30), offset: i('offset'));
      final r = raw['result'] is Map
          ? Map<String, dynamic>.from(raw['result'] as Map)
          : raw;
      final list = (r['djRadios'] ?? r['djprograms'] ?? const []) as List;
      final items = [
        for (final e in list)
          if (e is Map) dto.podcastShow(e),
      ];
      return page(
          items,
          ((r['djRadiosCount'] ?? r['djProgramCount']) as num?)?.toInt() ??
              items.length,
          i('offset'),
          i('limit', 30));

    // ------------------------------------------------------------ 账号 / 社交
    case 'user.detail':
      final raw = await _ncm.userDetail(i('uid'));
      return dto.userInfo(raw, recentSongs: raw['listenedSongs'] as List?);

    case 'user.level':
      return dto.userLevel(await _ncm.userLevel());

    case 'user.follows':
      final list = await _ncm.userFollows(i('uid'),
          limit: i('limit', 30), offset: i('offset'));
      return [
        for (final e in list)
          if (e is Map) dto.userInfo(e),
      ];

    case 'user.subscribedArtists':
      final list = await _ncm.artistSublist(
          limit: i('limit', 30), offset: i('offset'));
      return [
        for (final e in list)
          if (e is Map) dto.artist(e),
      ];

    case 'user.subscribedAlbums':
      final list =
          await _ncm.albumSublist(limit: i('limit', 30), offset: i('offset'));
      return [
        for (final e in list)
          if (e is Map) dto.album(e),
      ];
  }
  throw _UnknownMethod(method);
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