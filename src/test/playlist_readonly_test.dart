import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:music/src/framework/platform/noop_shell.dart';
import 'package:music/src/framework/platform/platform_shell.dart';
import 'package:music/src/framework/source/music_source.dart';
import 'package:music/src/models/models.dart';
import 'package:music/src/state/auth_controller.dart';
import 'package:music/src/state/liked_controller.dart';
import 'package:music/src/state/player_controller.dart';
import 'package:music/src/ui/like_button.dart';
import 'package:music/src/ui/playlist_detail_page.dart';
import 'package:music/src/ui/playlists_page.dart';

class _CapabilitySource implements MusicSource {
  _CapabilitySource({
    required this.capabilities,
    this.playlists = const [],
    this.tracks = const [],
    this.likedIds = const [],
  });

  @override
  final Set<String> capabilities;

  final List<Playlist> playlists;
  final List<Song> tracks;
  final List<int> likedIds;

  @override
  String get id => 'netease';

  @override
  String get displayName => '测试音源';

  @override
  String get version => '1.0.0';

  @override
  bool get hasSession => true;

  @override
  bool supports(String capability) => capabilities.contains(capability);

  @override
  Future<List<Playlist>> userPlaylists(int uid,
          {int limit = 30, int offset = 0}) async =>
      playlists;

  @override
  Future<SourcePlaylistDetail> playlistDetail(int id) async =>
      SourcePlaylistDetail(
        info: playlists.firstWhere((p) => p.id == id,
            orElse: () => playlists.first),
        tracks: tracks,
      );

  @override
  Future<List<int>> likedSongIds(int uid) async => likedIds;

  @override
  Future<List<Song>> songsDetail(List<int> ids) async => tracks;

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

const _createdPlaylist = Playlist(
  id: 11,
  name: '我的第一张歌单',
  coverUrl: '',
  trackCount: 2,
  creatorName: '测试账号',
  subscribed: false,
);

const _likedPlaylist = Playlist(
  id: 12,
  name: '测试账号喜欢的音乐',
  coverUrl: '',
  trackCount: 1,
  creatorName: '测试账号',
  subscribed: false,
);

const _songs = [
  Song(
    id: 101,
    name: '测试歌曲一',
    artists: ['测试歌手'],
    album: '测试专辑',
    coverUrl: '',
    durationMs: 200000,
    sourceId: 'netease',
  ),
  Song(
    id: 102,
    name: '测试歌曲二',
    artists: ['测试歌手'],
    album: '测试专辑',
    coverUrl: '',
    durationMs: 180000,
    sourceId: 'netease',
  ),
];

Future<void> _pumpPlaylists(
  WidgetTester tester,
  _CapabilitySource api,
) async {
  tester.view.physicalSize = const Size(392, 873);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final auth = AuthController(api)
    ..profile = const UserProfile(
        userId: 7, nickname: '测试账号', avatarUrl: '', vipType: 0);
  final player = PlayerController(api);
  final liked = LikedController(api);
  await liked.load(7);
  addTearDown(auth.dispose);
  addTearDown(player.dispose);
  addTearDown(liked.dispose);
  await tester.pumpWidget(MultiProvider(
    providers: [
      Provider<MusicSource>.value(value: api),
      ChangeNotifierProvider<AuthController>.value(value: auth),
      ChangeNotifierProvider<PlayerController>.value(value: player),
      ChangeNotifierProvider<LikedController>.value(value: liked),
    ],
    child: const MaterialApp(home: Scaffold(body: PlaylistsPage())),
  ));
  await tester.pump(const Duration(milliseconds: 200));
}

Future<void> _pumpDetail(
  WidgetTester tester,
  _CapabilitySource api,
  Playlist playlist,
) async {
  tester.view.physicalSize = const Size(392, 873);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final auth = AuthController(api)
    ..profile = const UserProfile(
        userId: 7, nickname: '测试账号', avatarUrl: '', vipType: 0);
  final player = PlayerController(api);
  final liked = LikedController(api);
  await liked.load(7);
  addTearDown(auth.dispose);
  addTearDown(player.dispose);
  addTearDown(liked.dispose);
  await tester.pumpWidget(MultiProvider(
    providers: [
      Provider<MusicSource>.value(value: api),
      ChangeNotifierProvider<AuthController>.value(value: auth),
      ChangeNotifierProvider<PlayerController>.value(value: player),
      ChangeNotifierProvider<LikedController>.value(value: liked),
    ],
    child: MaterialApp(home: PlaylistDetailPage(playlist: playlist)),
  ));
  await tester.pumpAndSettle();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => PlatformShell.debugOverride(NoopShell()));

  testWidgets('声明 playlist.readOnly 时歌单页只读且保留浏览', (tester) async {
    final api = _CapabilitySource(
      capabilities: const {'auth', 'playlist', 'playlist.readOnly'},
      playlists: const [_createdPlaylist, _likedPlaylist],
      tracks: _songs,
      likedIds: const [101],
    );
    await _pumpPlaylists(tester, api);

    expect(find.text('当前音源仅支持浏览歌单'), findsOneWidget);

    await tester.tap(find.text('创建的歌单'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('create-playlist-row')), findsNothing);
    expect(find.text('新建歌单'), findsNothing);
    expect(find.byType(PopupMenuButton<String>), findsNothing);
    // 只读仍能浏览歌单列表与其详情入口。
    expect(find.text('我的第一张歌单'), findsWidgets);

    await tester.tap(find.text('我喜欢的'));
    await tester.pumpAndSettle();
    expect(find.text('测试歌曲一'), findsWidgets);
    expect(find.byType(LikeButton), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('声明 playlist.readOnly 时歌单详情隐藏写入口但保留播放', (tester) async {
    final api = _CapabilitySource(
      capabilities: const {'auth', 'playlist', 'playlist.readOnly'},
      playlists: const [_createdPlaylist],
      tracks: _songs,
      likedIds: const [101],
    );
    await _pumpDetail(tester, api, _createdPlaylist);

    expect(find.text('播放全部'), findsOneWidget);
    expect(find.text('测试歌曲一'), findsOneWidget);
    expect(find.byIcon(Icons.swap_vert_rounded), findsNothing);
    expect(find.byIcon(Icons.checklist_rounded), findsNothing);
    expect(find.byType(PopupMenuButton<String>), findsNothing);
    expect(find.byType(LikeButton), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('未声明 playlist.readOnly 的可写插件保持原有写入口', (tester) async {
    final api = _CapabilitySource(
      capabilities: const {'auth', 'playlist'},
      playlists: const [_createdPlaylist, _likedPlaylist],
      tracks: _songs,
      likedIds: const [101],
    );
    await _pumpPlaylists(tester, api);

    expect(find.text('当前音源仅支持浏览歌单'), findsNothing);
    await tester.tap(find.text('创建的歌单'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('create-playlist-row')), findsOneWidget);
    expect(find.byType(PopupMenuButton<String>), findsOneWidget);

    await tester.tap(find.text('我喜欢的'));
    await tester.pumpAndSettle();
    expect(find.byType(LikeButton), findsOneWidget);

    await _pumpDetail(tester, api, _createdPlaylist);
    expect(find.byIcon(Icons.swap_vert_rounded), findsOneWidget);
    expect(find.byIcon(Icons.checklist_rounded), findsOneWidget);
    expect(find.byType(PopupMenuButton<String>), findsOneWidget);
    expect(find.byType(LikeButton), findsWidgets);
  });

  test('喜欢能力组合：旧插件兼容、可写、只读无 like、只读且声明 like', () {
    final legacy = _CapabilitySource(capabilities: const {'auth'});
    final writable =
        _CapabilitySource(capabilities: const {'auth', 'playlist'});
    final readonly = _CapabilitySource(
        capabilities: const {'auth', 'playlist', 'playlist.readOnly'});
    final readonlyLike = _CapabilitySource(
      capabilities: const {'auth', 'playlist', 'playlist.readOnly', 'like'},
    );
    expect(legacy.canLikeSongs, isFalse);
    expect(writable.canLikeSongs, isTrue);
    expect(readonly.canLikeSongs, isFalse);
    expect(readonlyLike.canLikeSongs, isTrue);
    // 声明 like 只放开喜欢，不放宽歌单写入。
    expect(readonlyLike.canWritePlaylists, isFalse);
    expect(readonlyLike.isPlaylistReadOnly, isTrue);
  });

  testWidgets('只读插件声明 like 后仍显示浏览提示但红心可用且无歌单写入口', (tester) async {
    final api = _CapabilitySource(
      capabilities: const {'auth', 'playlist', 'playlist.readOnly', 'like'},
      playlists: const [_createdPlaylist, _likedPlaylist],
      tracks: _songs,
      likedIds: const [101],
    );
    await _pumpPlaylists(tester, api);

    expect(find.text('当前音源仅支持浏览歌单'), findsOneWidget);
    await tester.tap(find.text('创建的歌单'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('create-playlist-row')), findsNothing);
    expect(find.byType(PopupMenuButton<String>), findsNothing);

    await tester.tap(find.text('我喜欢的'));
    await tester.pumpAndSettle();
    expect(find.byType(LikeButton), findsOneWidget);

    await _pumpDetail(tester, api, _createdPlaylist);
    expect(find.byType(LikeButton), findsWidgets);
    expect(find.byIcon(Icons.swap_vert_rounded), findsNothing);
    expect(find.byIcon(Icons.checklist_rounded), findsNothing);
    expect(find.byType(PopupMenuButton<String>), findsNothing);
    expect(tester.takeException(), isNull);
  });

  test('只读判断仅对显式声明 playlist.readOnly 生效', () {
    final readonly = _CapabilitySource(
      capabilities: const {'auth', 'playlist', 'playlist.readOnly'},
    );
    final writable = _CapabilitySource(
      capabilities: const {'auth', 'playlist'},
    );
    final legacy = _CapabilitySource(capabilities: const {'auth'});
    expect(readonly.isPlaylistReadOnly, isTrue);
    expect(readonly.canWritePlaylists, isFalse);
    expect(writable.isPlaylistReadOnly, isFalse);
    expect(writable.canWritePlaylists, isTrue);
    expect(legacy.isPlaylistReadOnly, isFalse);
    expect(legacy.canWritePlaylists, isFalse);
  });
}
