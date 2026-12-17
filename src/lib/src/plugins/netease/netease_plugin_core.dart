import 'dart:async';
import 'dart:io';

import 'dto.dart' as dto;
import 'errors.dart';
import 'ncm.dart';

/// 网易云音乐在线源（跨平台内置插件核心）。
///
/// 同一份逻辑既可以被 Android / Windows 主程序进程内调用，
/// 也可以编译成独立进程插件（见 `sources/netease`）。
class NeteasePluginCore {
  NeteasePluginCore();

  static const String id = 'netease';
  static const String name = '网易云音乐';
  static const String version = '2026.12.18.4';
  static const int protocol = 1;

  static const List<String> capabilities = [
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

  static const String _ua =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/122.0.0.0 Safari/537.36';

  NcmClient? _ncm;

  bool get hasLoginCookie => _ncm?.hasLoginCookie ?? false;

  Future<void> init(String dataDir) async {
    final ncm = NcmClient(dataDir);
    await ncm.loadCookies();
    _ncm = ncm;
  }

  Future<Object?> dispatch(String method, Map<String, dynamic> p) async {
    final ncm = _ncm;
    if (ncm == null) throw StateError('netease plugin 尚未初始化');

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
          'hasMore':
              total > 0 ? offset + items.length < total : items.length >= limit,
        };

    switch (method) {
      case 'handshake':
        final proto = (p['protocol'] as num?)?.toInt() ?? protocol;
        if (proto != protocol) {
          throw NcmException(1002, '协议版本不匹配：插件 $protocol / 宿主 $proto');
        }
        return <String, Object?>{
          'protocol': protocol,
          'plugin': {
            'id': id,
            'name': name,
            'version': version,
          },
          'capabilities': capabilities,
        };

      case 'shutdown':
        return <String, Object?>{'ok': true};

      // ------------------------------------------------------------ 账号
      case 'auth.state':
        return <String, Object?>{
          'hasSession': ncm.hasLoginCookie,
          'loggedIn': ncm.hasLoginCookie,
        };

      case 'auth.account':
        final profile = await ncm.account();
        return dto.accountDto(profile);

      case 'auth.qr.create':
        final key = await ncm.qrKey();
        return <String, Object?>{'key': key, 'url': ncm.qrUrl(key)};

      case 'auth.qr.poll':
        final key = s('key');
        final res = await ncm.qrCheck(key);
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
            final profile = await ncm.account();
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
        ncm.loginWithCookie(s('raw'));
        return <String, Object?>{'ok': ncm.hasLoginCookie};

      case 'auth.login.phone':
        await ncm.phoneLogin(s('phone'), s('password'));
        return <String, Object?>{'ok': ncm.hasLoginCookie};

      case 'auth.sms.send':
        await ncm.smsCaptchaSent(s('phone'));
        return <String, Object?>{'ok': true};

      case 'auth.login.sms':
        await ncm.phoneLoginCaptcha(s('phone'), s('captcha'));
        return <String, Object?>{'ok': ncm.hasLoginCookie};

      case 'auth.logout':
        await ncm.logout();
        return <String, Object?>{'ok': true};

      // ------------------------------------------------------------ 曲目
      case 'search.tracks':
        final raw = await ncm.search(s('q'),
            type: 1, limit: i('limit', 30), offset: i('offset'));
        final r = raw['result'] is Map
            ? Map<String, dynamic>.from(raw['result'] as Map)
            : raw;
        final items = dto.tracks(r['songs']);
        return page(items, (r['songCount'] as num?)?.toInt() ?? 0, i('offset'),
            i('limit', 30));

      case 'track.detail':
        return dto.tracks(await ncm.songsDetail(ints('ids')));

      case 'stream.resolve':
        final urls = await ncm.songUrls(ints('ids'), br: i('br', 320000));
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
        final r = await ncm.lyric(i('id'));
        return <String, Object?>{
          'lrc': r['lrc'] ?? '',
          'translated': r['tlyric'] ?? '',
        };

      case 'fm.trash':
        await ncm.fmTrash(i('id'));
        return <String, Object?>{'ok': true};

      // ------------------------------------------------------------ 歌单
      case 'playlist.user':
        return dto.playlists(await ncm.userPlaylists(i('uid'),
            limit: i('limit', 100), offset: i('offset')));

      case 'playlist.get':
        final raw = await ncm.playlistDetail(i('id'));
        final info = dto.playlist(raw);
        return <String, Object?>{
          'info': info,
          'tracks': dto.tracks(raw['tracks'],
              fallbackCover: info['coverUrl']?.toString() ?? ''),
        };

      case 'recommend.playlists':
        return dto.playlists(await ncm.recommendPlaylists());

      case 'playlist.hot':
        return dto.playlists(
            await ncm.hotPlaylists(limit: i('limit', 30), offset: i('offset')));

      case 'search.playlists':
        final raw = await ncm.search(s('q'),
            type: 1000, limit: i('limit', 30), offset: i('offset'));
        final r = raw['result'] is Map
            ? Map<String, dynamic>.from(raw['result'] as Map)
            : raw;
        final items = dto.playlists(r['playlists']);
        return page(items, (r['playlistCount'] as num?)?.toInt() ?? 0,
            i('offset'), i('limit', 30));

      case 'playlist.likedIds':
        return ncm.likedSongIds(i('uid'));

      case 'like.set':
        await ncm.likeSong(i('id'), like: b('like', true));
        return <String, Object?>{'ok': true};

      case 'playlist.tracks':
        await ncm.playlistTracks(i('pid'), ints('ids'), add: b('add', true));
        return <String, Object?>{'ok': true};

      case 'playlist.create':
        return ncm.playlistCreate(s('name'));

      case 'playlist.subscribe':
        await ncm.playlistSubscribe(i('id'), t: i('t'));
        return <String, Object?>{'ok': true};

      case 'playlist.update':
        await ncm.playlistUpdate(i('id'),
            name: p['name']?.toString(),
            description: p['description']?.toString());
        return <String, Object?>{'ok': true};

      case 'playlist.delete':
        await ncm.playlistDelete(i('id'));
        return <String, Object?>{'ok': true};

      case 'playlist.reorder':
        await ncm.playlistReorder(i('pid'), ints('ids'));
        return <String, Object?>{'ok': true};

      // ------------------------------------------------------------ 内容发现
      case 'charts.list':
        final list = await ncm.toplists();
        return [
          for (final e in list)
            if (e is Map)
              {
                'playlist': dto.playlist(e),
                'updateFrequency': (e['updateFrequency'] ?? '').toString(),
              },
        ];

      case 'artist.detail':
        final raw = await ncm.artistDetail(i('id'));
        return <String, Object?>{
          'artist': dto.artist(raw['artist']),
          'hotSongs': dto.tracks(raw['hotSongs']),
        };

      case 'artist.songs':
        final raw = await ncm.artistSongs(i('id'),
            offset: i('offset'), limit: i('limit', 100));
        final items = dto.tracks(raw['songs']);
        return page(items, (raw['total'] as num?)?.toInt() ?? items.length,
            i('offset'), i('limit', 100))
          ..['hasMore'] = raw['more'] == true;

      case 'album.detail':
        final raw = await ncm.albumDetail(i('id'));
        final info = dto.album(raw['album']);
        return <String, Object?>{
          'album': info,
          'tracks': dto.tracks(raw['songs'],
              fallbackCover: info['coverUrl']?.toString() ?? ''),
        };

      case 'comments.get':
        final raw =
            await ncm.songComments(i('id'), limit: i('limit', 20), offset: i('offset'));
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
        final list = await ncm.djProgramRecommend(limit: i('limit', 20));
        return [
          for (final e in list)
            if (e is Map) dto.podcastEpisodeFromRecommend(e),
        ];

      case 'podcast.episodes':
        final showId = i('showId');
        final showName = s('showName');
        final list = await ncm.djPrograms(showId,
            limit: i('limit', 50), offset: i('offset'), asc: b('asc', true));
        return [
          for (final e in list)
            if (e is Map)
              dto.podcastEpisode(e, showId: showId, showName: showName),
        ];

      case 'search.podcastShows':
        final raw = await ncm.search(s('q'),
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
        final raw = await ncm.userDetail(i('uid'));
        return dto.userInfo(raw, recentSongs: raw['listenedSongs'] as List?);

      case 'user.level':
        return dto.userLevel(await ncm.userLevel());

      case 'user.follows':
        final list =
            await ncm.userFollows(i('uid'), limit: i('limit', 30), offset: i('offset'));
        return [
          for (final e in list)
            if (e is Map) dto.userInfo(e),
        ];

      case 'user.subscribedArtists':
        final list = await ncm.artistSublist(
            limit: i('limit', 30), offset: i('offset'));
        return [
          for (final e in list)
            if (e is Map) dto.artist(e),
        ];

      case 'user.subscribedAlbums':
        final list =
            await ncm.albumSublist(limit: i('limit', 30), offset: i('offset'));
        return [
          for (final e in list)
            if (e is Map) dto.album(e),
        ];
    }
    throw RpcUnknownMethod(method);
  }
}

class RpcUnknownMethod implements Exception {
  RpcUnknownMethod(this.name);
  final String name;
}

/// 供内置插件进程适配器复用的数据目录约定。
String defaultPluginDataDir() =>
    Platform.environment['MUSIC_DATA_DIR'] ?? Directory.current.path;