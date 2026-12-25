import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:music/src/framework/platform/noop_shell.dart';
import 'package:music/src/framework/platform/platform_shell.dart';
import 'package:music/src/framework/source/music_source.dart';
import 'package:music/src/framework/source/source_exception.dart';
import 'package:music/src/models/models.dart';
import 'package:music/src/services/app_settings.dart';
import 'package:music/src/state/auth_controller.dart';
import 'package:music/src/state/liked_controller.dart';
import 'package:music/src/state/lyric_controller.dart';
import 'package:music/src/state/player_controller.dart';
import 'package:music/src/state/sleep_timer_controller.dart';
import 'package:music/src/ui/album_page.dart';
import 'package:music/src/ui/artist_page.dart';
import 'package:music/src/ui/mini_player.dart';
import 'package:music/src/ui/player_page.dart';
import 'package:music/src/ui/playlist_detail_page.dart';
import 'package:music/src/ui/playlists_page.dart';

Song _song(int id, String name, {String sourceId = 'demo'}) => Song(
      id: id,
      name: name,
      artists: const ['测试歌手'],
      album: '测试专辑',
      coverUrl: '',
      durationMs: 200000,
      sourceId: sourceId,
    );

Playlist _playlist() => const Playlist(
      id: 1,
      name: '测试歌单',
      coverUrl: '',
      trackCount: 2,
      creatorName: '测试账号',
      subscribed: false,
    );

class _DetailSource implements MusicSource {
  _DetailSource({
    this.id = 'demo',
    this.tracks = const [],
    this.artists = const [],
    this.albums = const [],
    this.hotSongs = const [],
    this.albumTracks = const [],
  });

  @override
  final String id;
  final List<Song> tracks;
  final List<SourceArtist> artists;
  final List<SourceAlbum> albums;
  final List<Song> hotSongs;
  final List<Song> albumTracks;

  @override
  String get displayName => '测试源$id';
  @override
  String get version => '1.0.0';
  @override
  Set<String> get capabilities => const {
        'playlist',
        'auth',
        'lyric',
        'user.subscribedArtists',
        'user.subscribedAlbums',
      };
  @override
  bool get hasSession => true;
  @override
  bool supports(String capability) => capabilities.contains(capability);

  @override
  Future<List<Playlist>> userPlaylists(int uid,
          {int limit = 30, int offset = 0}) async =>
      [_playlist()];

  @override
  Future<SourcePlaylistDetail> playlistDetail(int id) async =>
      SourcePlaylistDetail(info: _playlist(), tracks: tracks);

  @override
  Future<List<int>> likedSongIds(int uid) async => const [];
  @override
  Future<List<Song>> songsDetail(List<int> ids) async => const [];

  @override
  Future<List<SourceArtist>> subscribedArtists(
          {int limit = 50, int offset = 0}) async =>
      artists;
  @override
  Future<List<SourceAlbum>> subscribedAlbums(
          {int limit = 50, int offset = 0}) async =>
      albums;

  @override
  Future<SourceArtistDetail> artistDetail(int id) async => SourceArtistDetail(
        artist: artists.firstWhere((a) => a.id == id,
            orElse: () => SourceArtist(id: id, name: '$id')),
        hotSongs: hotSongs,
      );

  @override
  Future<SourcePage<Song>> artistSongs(int id,
          {int offset = 0, int limit = 30}) async =>
      SourcePage(items: hotSongs, total: hotSongs.length);

  @override
  Future<SourceAlbumDetail> albumDetail(int id) async => SourceAlbumDetail(
        album: albums.firstWhere((a) => a.id == id,
            orElse: () => SourceAlbum(id: id, name: '$id')),
        tracks: albumTracks,
      );

  @override
  Future<Map<int, SourceStream>> songUrls(List<int> ids,
          {int br = 320000}) async =>
      throw const SourceException('模拟该歌曲暂不可播');

  @override
  Future<SourceLyric> lyric(int id, {bool withRomaji = false}) async =>
      const SourceLyric(lrc: '[00:00.00] 占位');

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

Future<PlayerController> _pumpPushed(
  WidgetTester tester,
  Widget child, {
  required MusicSource api,
}) async {
  tester.view.physicalSize = const Size(430, 900);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);

  final player = PlayerController(api);
  final lyric = LyricController(api, player);
  final timer = SleepTimerController(player);
  final auth = AuthController(api)
    ..profile = const UserProfile(
        userId: 7, nickname: '测试账号', avatarUrl: '', vipType: 0);
  final liked = LikedController(api);
  addTearDown(player.dispose);
  addTearDown(lyric.dispose);
  addTearDown(timer.dispose);
  addTearDown(auth.dispose);
  addTearDown(liked.dispose);

  await tester.pumpWidget(MultiProvider(
    providers: [
      Provider<MusicSource>.value(value: api),
      ChangeNotifierProvider<PlayerController>.value(value: player),
      ChangeNotifierProvider<LyricController>.value(value: lyric),
      ChangeNotifierProvider<SleepTimerController>.value(value: timer),
      ChangeNotifierProvider<AuthController>.value(value: auth),
      ChangeNotifierProvider<LikedController>.value(value: liked),
      ChangeNotifierProvider<AppSettings>.value(value: AppSettings.instance),
    ],
    child: MaterialApp(home: child),
  ));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 80));
  return player;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => PlatformShell.debugOverride(NoopShell()));
  tearDown(() => PlatformShell.debugOverride(null));

  testWidgets('歌单详情：播放前无播放条，点歌/播放全部后出现并显示正确歌曲，可进播放页', (tester) async {
    final api = _DetailSource(
      tracks: [_song(1, '第一首歌'), _song(2, '第二首歌')],
    );
    final player = await _pumpPushed(
      tester,
      PlaylistDetailPage(playlist: _playlist()),
      api: api,
    );
    await tester.pump(const Duration(milliseconds: 60));

    expect(find.byType(MiniPlayer), findsNothing, reason: '还没有当前歌曲时歌单详情不显示播放条');

    await tester.tap(find.text('播放全部'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    expect(find.byType(MiniPlayer), findsOneWidget);
    expect(player.current?.name, '第一首歌');
    expect(
      find.descendant(of: find.byType(MiniPlayer), matching: find.text('第一首歌')),
      findsOneWidget,
    );

    // 点击歌曲行切到第二首，播放条立即跟随。
    await tester.tap(find.text('第二首歌'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    expect(player.current?.name, '第二首歌');
    expect(
      find.descendant(of: find.byType(MiniPlayer), matching: find.text('第二首歌')),
      findsOneWidget,
    );

    // 点播放条进入全屏播放页。
    await tester.tap(find.byType(MiniPlayer));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byType(PlayerPage), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('歌单详情批量模式：播放条在上、批量操作条在下且列表不被遮挡', (tester) async {
    final api = _DetailSource(
      tracks: [_song(1, '第一首歌'), _song(2, '第二首歌')],
    );
    await _pumpPushed(
      tester,
      PlaylistDetailPage(playlist: _playlist()),
      api: api,
    );
    await tester.pump(const Duration(milliseconds: 60));
    await tester.tap(find.text('播放全部'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));

    await tester.tap(find.byTooltip('批量管理'));
    await tester.pump();
    expect(find.byType(MiniPlayer), findsOneWidget);
    expect(find.text('加入歌单'), findsOneWidget);
    final miniRect = tester.getRect(find.byType(MiniPlayer));
    final batchRect = tester.getRect(find.text('加入歌单'));
    expect(miniRect.bottom, lessThanOrEqualTo(batchRect.top),
        reason: '播放条应在批量操作条上方，不能互相遮挡');
    final listRect = tester.getRect(find.byType(ListView).last);
    expect(listRect.bottom, lessThanOrEqualTo(miniRect.top),
        reason: '列表底部要给播放条和批量条让出空间');
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('收藏的歌手与收藏的专辑卡片可分别进入详情，并统一使用当前插件来源不串源', (tester) async {
    tester.view.physicalSize = const Size(430, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final sourceA = _DetailSource(
      id: 'srcA',
      artists: const [
        SourceArtist(id: 11, name: 'A源歌手', albumCount: 1, mvCount: 2),
      ],
      albums: const [
        SourceAlbum(id: 21, name: 'A源专辑', artistName: 'A源歌手'),
      ],
      hotSongs: [_song(101, 'A源歌手热歌', sourceId: 'srcA')],
      albumTracks: [_song(102, 'A源专辑曲目', sourceId: 'srcA')],
    );
    final sourceB = _DetailSource(
      id: 'srcB',
      artists: const [SourceArtist(id: 11, name: 'B源歌手')],
      albums: const [SourceAlbum(id: 21, name: 'B源专辑')],
      hotSongs: [_song(201, 'B源串源热歌', sourceId: 'srcB')],
      albumTracks: [_song(202, 'B源串源专辑曲目', sourceId: 'srcB')],
    );
    final auth = AuthController(sourceA)
      ..profile = const UserProfile(
          userId: 7, nickname: '测试账号', avatarUrl: '', vipType: 0);
    final liked = LikedController(sourceA);
    final player = PlayerController(sourceA);
    addTearDown(auth.dispose);
    addTearDown(liked.dispose);
    addTearDown(player.dispose);

    await tester.pumpWidget(MultiProvider(
      providers: [
        // 路由栈外层只有“别的插件”来源；页面内才提供当前插件 sourceA。
        Provider<MusicSource>.value(value: sourceB),
        ChangeNotifierProvider<PlayerController>.value(value: player),
        ChangeNotifierProvider<AuthController>.value(value: auth),
        ChangeNotifierProvider<LikedController>.value(value: liked),
      ],
      child: MaterialApp(
        home: Builder(
          builder: (_) => Provider<MusicSource>.value(
            value: sourceA,
            child: const Scaffold(body: PlaylistsPage()),
          ),
        ),
      ),
    ));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 80));

    await tester.tap(find.text('收藏的歌手'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump();

    await tester.tap(find.byKey(const ValueKey('sub-artist-11')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byType(ArtistPage), findsOneWidget);
    expect(find.text('A源歌手热歌'), findsWidgets);
    expect(find.text('B源串源热歌'), findsNothing);

    Navigator.of(tester.element(find.byType(ArtistPage))).pop();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pump(const Duration(milliseconds: 100));

    await tester.tap(find.text('收藏的专辑'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump();

    await tester.tap(find.byKey(const ValueKey('sub-album-21')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byType(AlbumPage), findsOneWidget);
    expect(find.text('A源专辑曲目'), findsWidgets);
    expect(find.text('B源串源专辑曲目'), findsNothing);
  });
}
