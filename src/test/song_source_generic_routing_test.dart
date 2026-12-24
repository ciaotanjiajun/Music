// 通用歌曲来源路由回归：新增一个 id=newplugin 的假插件，不改主程序代码，
// 验证宿主通过统一 sourceId 路由把歌曲级请求发给真正产出歌曲的插件。
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:music/src/framework/platform/noop_shell.dart';
import 'package:music/src/framework/platform/platform_shell.dart';
import 'package:music/src/framework/plugin/plugin_process.dart';
import 'package:music/src/framework/source/music_source.dart';
import 'package:music/src/framework/source/plugin_music_source.dart';
import 'package:music/src/framework/source/song_source_router.dart';
import 'package:music/src/library/download_metadata.dart';
import 'package:music/src/library/local_track.dart';
import 'package:music/src/models/models.dart';
import 'package:music/src/state/auth_controller.dart';
import 'package:music/src/state/liked_controller.dart';
import 'package:music/src/state/lyric_controller.dart';
import 'package:music/src/state/player_controller.dart';
import 'package:music/src/ui/comments_sheet.dart';
import 'package:music/src/ui/song_tags.dart';

class _FakePluginProcess implements PluginProcessHandle {
  final List<(String, Map<String, Object?>?)> calls = [];

  @override
  Future<Object?> call(
    String method, [
    Map<String, Object?>? params,
    Duration timeout = const Duration(seconds: 30),
  ]) async {
    calls.add((method, params));
    switch (method) {
      case 'search.tracks':
        return {
          'items': [
            _trackJson(601, '新插件歌曲', mvId: 6010),
          ],
          'total': 1,
        };
      case 'track.detail':
        return [_trackJson(601, '新插件歌曲', mvId: 6010)];
      case 'stream.resolve':
        return <String, Object?>{};
      case 'lyric.get':
        return {
          'lrc': '[00:00.00] 来自新插件的歌词',
          'translated': '',
          'romaji': '',
          'yrc': '',
        };
      case 'comments.get':
        return {
          'hot': const [],
          'items': [
            {
              'commentId': 'c1',
              'userId': 1,
              'nickname': '新用户',
              'content': '来自新插件的评论',
              'likedCount': 0,
            },
          ],
          'total': 1,
        };
      case 'mv.detail':
        return {
          'id': params?['id'],
          'name': '新插件 MV',
          'artistName': '新人',
          'url': 'https://example.com/newplugin-mv.mp4',
        };
      case 'artist.detail':
        return {
          'artist': {'id': 8, 'name': '新歌手', 'avatarUrl': '', 'brief': ''},
          'hotSongs': [_trackJson(602, '歌手热歌')],
        };
      case 'album.detail':
        return {
          'album': {
            'id': 9,
            'name': '新专辑',
            'coverUrl': '',
            'artistName': '新歌手',
          },
          'tracks': [_trackJson(603, '专辑曲目')],
        };
      case 'user.detail':
        return {
          'userId': 77,
          'nickname': '新用户',
          'recentSongs': [_trackJson(604, '最近播放')],
        };
      case 'user.follows':
        return [
          {
            'userId': 78,
            'nickname': '关注用户',
            'recentSongs': [_trackJson(605, '关注用户最近播放')],
          },
        ];
      case 'search.users':
        return {
          'items': [
            {
              'userId': 79,
              'nickname': '搜索用户',
              'recentSongs': [_trackJson(606, '搜索用户最近播放')],
            },
          ],
          'total': 1,
        };
      case 'podcast.recommend':
        return [
          {
            'showId': 3,
            'showName': '新播客',
            'song': _trackJson(607, '播客节目'),
          },
        ];
    }
    return null;
  }

  Map<String, Object?> _trackJson(int id, String name, {int mvId = 0}) => {
        'id': id,
        'name': name,
        'artists': [
          {'id': 8, 'name': '新歌手'},
        ],
        'albumId': 9,
        'albumName': '新专辑',
        'coverUrl': 'https://example.com/cover.jpg',
        'durationMs': 120000,
        'mvId': mvId,
      };

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _ActiveSource implements MusicSource {
  final List<String> calls = [];

  @override
  String get id => 'netease';

  @override
  String get displayName => '网易云音乐';

  @override
  String get version => '1.0.0';

  @override
  Set<String> get capabilities => const {
        'search',
        'stream',
        'lyric',
        'comments',
        'comment',
        'mv',
        'auth',
        'playlist',
      };

  @override
  bool get hasSession => false;

  @override
  bool supports(String capability) => capabilities.contains(capability);

  @override
  Future<Map<int, SourceStream>> songUrls(List<int> ids,
      {int br = 320000}) async {
    calls.add('stream.resolve');
    return const {};
  }

  @override
  Future<SourceLyric> lyric(int id, {bool withRomaji = false}) async {
    calls.add('lyric.get');
    return const SourceLyric(lrc: '[00:00.00] 网易云歌词');
  }

  @override
  Future<SourceCommentsPage> comments(int songId,
      {int limit = 20, int offset = 0}) async {
    calls.add('comments.get');
    return const SourceCommentsPage();
  }

  @override
  Future<SourceMv> mvDetail(int id) async {
    calls.add('mv.detail');
    return const SourceMv(id: 1, url: 'https://example.com/active-mv.mp4');
  }

  @override
  Future<void> likeSong(int id, {bool like = true}) async {
    calls.add('likeSong');
  }

  @override
  Future<List<Song>> songsDetail(List<int> ids) async {
    calls.add('track.detail');
    return const [];
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

PluginMusicSource _newPlugin(_FakePluginProcess process) => PluginMusicSource(
      manifestId: 'newplugin',
      displayName: '新插件音乐',
      version: '1.0.0',
      capabilities: const {
        'search',
        'stream',
        'lyric',
        'comments',
        'comment',
        'mv',
        'artist',
        'album',
        'user',
        'podcast',
      },
      process: process,
    );

Song _song(int id, {String sourceId = ''}) => Song(
      id: id,
      name: '新插件歌曲',
      artists: const ['新歌手'],
      album: '新专辑',
      coverUrl: '',
      durationMs: 120000,
      sourceId: sourceId,
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() {
    PlatformShell.debugOverride(NoopShell());
  });

  test('新插件 search 返回的歌曲写入 sourceId=newplugin，无需改主程序', () async {
    final process = _FakePluginProcess();
    final plugin = _newPlugin(process);
    final page = await plugin.searchTracks('新');
    expect(page.items.single.sourceId, 'newplugin');
    expect(process.calls.map((e) => e.$1), contains('search.tracks'));
  });

  test('新插件 artistDetail/userDetail/albumDetail/searchUsers/userFollows/podcast 均写入 sourceId',
      () async {
    final process = _FakePluginProcess();
    final plugin = _newPlugin(process);

    final artist = await plugin.artistDetail(8);
    expect(artist.hotSongs.single.sourceId, 'newplugin');

    final user = await plugin.userDetail(77);
    expect(user.recentSongs.single.sourceId, 'newplugin');

    final album = await plugin.albumDetail(9);
    expect(album.tracks.single.sourceId, 'newplugin');

    final follows = await plugin.userFollows(77);
    expect(follows.single.recentSongs.single.sourceId, 'newplugin');

    final users = await plugin.searchUsers('新');
    expect(users.items.single.recentSongs.single.sourceId, 'newplugin');

    final podcasts = await plugin.recommendPodcasts();
    expect(podcasts.single.song.sourceId, 'newplugin');
  });

  test('取流、歌词、喜欢只路由到 newplugin，不发往 active 网易云', () async {
    final process = _FakePluginProcess();
    final plugin = _newPlugin(process);
    final active = _ActiveSource();
    final song = _song(601, sourceId: 'newplugin');

    MusicSource resolve(String id) => id == 'newplugin' ? plugin : active;
    final router = SongSourceRouter(
      active: active,
      lookup: (id) => resolve(id),
    );
    expect(router.resolve(song, action: '取流').id, 'newplugin');

    final player = PlayerController(active, sourceFor: resolve);
    unawaited(player.playQueue([song], 0));
    final lyric = LyricController(active, player, sourceFor: resolve);
    await Future<void>.delayed(const Duration(milliseconds: 80));

    expect(
      process.calls.where((e) => e.$1 == 'stream.resolve'),
      isNotEmpty,
      reason: '取流必须发给 newplugin',
    );
    expect(
      process.calls.where((e) => e.$1 == 'lyric.get'),
      isNotEmpty,
      reason: '歌词必须发给 newplugin',
    );
    expect(active.calls, isEmpty, reason: '歌曲级请求不能发给 active 网易云');

    final liked = LikedController(active, sourceFor: resolve);
    await liked.toggle(song.id, sourceId: song.sourceId);
    expect(process.calls.where((e) => e.$1 == 'like.set'), isNotEmpty,
        reason: '喜欢必须发给 newplugin');
    expect(active.calls, isEmpty);

    liked.dispose();
    lyric.dispose();
    player.dispose();
  });

  testWidgets('评论面板按 newplugin 路由，不请求 active 网易云', (tester) async {
    final process = _FakePluginProcess();
    final plugin = _newPlugin(process);
    final active = _ActiveSource();
    final router = SongSourceRouter(
      active: active,
      lookup: (id) => id == 'newplugin' ? plugin : null,
    );
    final auth = AuthController(active);
    addTearDown(auth.dispose);

    await tester.pumpWidget(MultiProvider(
      providers: [
        Provider<MusicSource>.value(value: active),
        Provider<SongSourceRouter>.value(value: router),
        ChangeNotifierProvider<AuthController>.value(value: auth),
      ],
      child: const MaterialApp(
        home: Scaffold(
          body: CommentsSheet(
            songId: 601,
            title: '新插件歌曲',
            sourceId: 'newplugin',
          ),
        ),
      ),
    ));
    await tester.pumpAndSettle();

    expect(find.text('来自新插件的评论'), findsOneWidget);
    expect(process.calls.where((e) => e.$1 == 'comments.get'), isNotEmpty);
    expect(active.calls, isEmpty, reason: '评论请求不能发给 active 网易云');
  });

  testWidgets('MV 徽标探测按 newplugin 路由，不请求 active 网易云', (tester) async {
    final process = _FakePluginProcess();
    final plugin = _newPlugin(process);
    final active = _ActiveSource();
    final router = SongSourceRouter(
      active: active,
      lookup: (id) => id == 'newplugin' ? plugin : null,
    );
    final song = _song(601, sourceId: 'newplugin').withSource('newplugin');
    // 确保带 mvId。
    final mvSong = Song(
      id: song.id,
      name: song.name,
      artists: song.artists,
      album: song.album,
      coverUrl: song.coverUrl,
      durationMs: song.durationMs,
      mvId: 6010,
      sourceId: 'newplugin',
    );

    await tester.pumpWidget(MultiProvider(
      providers: [
        Provider<MusicSource>.value(value: active),
        Provider<SongSourceRouter>.value(value: router),
      ],
      child: MaterialApp(
        home: Scaffold(body: Center(child: MvBadge(song: mvSong))),
      ),
    ));
    await tester.pump(const Duration(milliseconds: 50));
    await tester.pumpAndSettle();

    expect(process.calls.where((e) => e.$1 == 'mv.detail'), isNotEmpty);
    expect(active.calls, isEmpty, reason: 'MV 请求不能发给 active 网易云');
  });

  test('Song 序列化与下载旁挂元数据保留 sourceId，重启读回不丢', () async {
    final song = _song(601, sourceId: 'newplugin');
    final encoded = song.toSourceJson();
    expect(encoded['sourceId'], 'newplugin');
    expect(Song.fromJson(encoded).sourceId, 'newplugin');

    final track = LocalTrack.fromJson({
      'path': '/tmp/a.mp3',
      'title': '本地曲目',
      'sourceId': 'newplugin',
    });
    expect(track!.sourceId, 'newplugin');
    expect(track.toSong().sourceId, 'newplugin');

    final dir = await Directory.systemTemp.createTemp('music_source_route_');
    addTearDown(() async {
      try {
        await dir.delete(recursive: true);
      } catch (_) {}
    });
    final audio = File('${dir.path}${Platform.pathSeparator}a.mp3');
    await audio.writeAsBytes(const [1, 2, 3]);
    final process = _FakePluginProcess();
    final plugin = _newPlugin(process);
    await const DownloadMetadataWriter(timeout: Duration(milliseconds: 200))
        .write(audioPath: audio.path, song: song, api: plugin);
    final metaFile = File(
        '${dir.path}${Platform.pathSeparator}a.music.json');
    expect(metaFile.existsSync(), isTrue);
    final meta = jsonDecode(metaFile.readAsStringSync()) as Map<String, dynamic>;
    expect(meta['sourceId'], 'newplugin');
  });

  test('旧数据 sourceId 为空或找不到插件时回退 active 并记录日志', () {
    final active = _ActiveSource();
    final plugin = _newPlugin(_FakePluginProcess());
    final logs = <String>[];
    final router = SongSourceRouter(
      active: active,
      lookup: (id) => id == 'newplugin' ? plugin : null,
      logger: logs.add,
    );

    final oldSong = _song(701);
    expect(router.resolve(oldSong, action: '评论'), same(active));
    expect(logs.last, contains('sourceId 为空'));
    expect(logs.last, contains('active=netease'));

    final missing = _song(702, sourceId: 'removed_plugin');
    expect(router.resolve(missing, action: '取流'), same(active));
    expect(logs.last, contains('未找到来源插件'));
    expect(logs.last, contains('sourceId=removed_plugin'));
    expect(logs.join('\n'), isNot(contains('cookie')));
    expect(logs.join('\n'), isNot(contains('Cookie')));
  });
}