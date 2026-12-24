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
import 'package:music/src/ui/playlists_page.dart';

class _PlaylistSource implements MusicSource {
  _PlaylistSource(this.playlists);
  List<Playlist> playlists;
  int playlistCalls = 0;

  @override
  String get id => 'netease';
  @override
  String get displayName => '网易云音乐';
  @override
  String get version => '1.0.0';
  @override
  Set<String> get capabilities => const {'auth', 'playlist'};
  @override
  bool get hasSession => true;
  @override
  bool supports(String capability) => capabilities.contains(capability);

  @override
  Future<List<Playlist>> userPlaylists(int uid, {int limit = 30, int offset = 0}) async {
    playlistCalls++;
    return playlists;
  }

  @override
  Future<List<int>> likedSongIds(int uid) async => const [];

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

Future<_PlaylistSource> _pumpPlaylists(
  WidgetTester tester,
  List<Playlist> playlists,
) async {
  tester.view.physicalSize = const Size(392, 873);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final api = _PlaylistSource(playlists);
  final auth = AuthController(api)
    ..profile = const UserProfile(
        userId: 7, nickname: '测试账号', avatarUrl: '', vipType: 0);
  final player = PlayerController(api);
  final liked = LikedController(api);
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
  return api;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => PlatformShell.debugOverride(NoopShell()));

  const playlists = [
    Playlist(
      id: 11,
      name: '我的第一张歌单',
      coverUrl: '',
      trackCount: 8,
      creatorName: '测试账号',
      subscribed: false,
    ),
    Playlist(
      id: 22,
      name: '收藏的歌单',
      coverUrl: '',
      trackCount: 5,
      creatorName: '其他作者',
      subscribed: true,
    ),
  ];

  testWidgets('创建的歌单 Tab：首行为新建歌单行，与歌单行共用边线和 56dp 封面列',
      (tester) async {
    await _pumpPlaylists(tester, playlists);
    await tester.tap(find.text('创建的歌单'));
    await tester.pumpAndSettle();

    expect(find.byType(OutlinedButton), findsNothing);
    expect(find.byKey(const ValueKey('create-playlist-row')), findsOneWidget);
    expect(find.text('新建歌单'), findsOneWidget);
    expect(find.text('创建空白歌单'), findsOneWidget);
    expect(find.byIcon(Icons.add_rounded), findsOneWidget);

    final tiles = tester
        .widgetList<ListTile>(find.descendant(
          of: find.byType(ListView),
          matching: find.byType(ListTile),
        ))
        .toList();
    expect(tiles.length, 2);
    expect(tiles[0], tester.widget<ListTile>(
        find.byKey(const ValueKey('create-playlist-row'))));
    expect(tiles[0].contentPadding, tiles[1].contentPadding);
    expect(tiles[0].contentPadding,
        const EdgeInsets.symmetric(horizontal: 4));

    final createBox = tester.getSize(find.ancestor(
      of: find.byIcon(Icons.add_rounded),
      matching: find.byType(Container),
    ).first);
    expect(createBox.width, 56);
    expect(createBox.height, 56);

    final secondTile = find.byType(ListTile).at(1);
    final coverBox = tester.getSize(find.descendant(
      of: secondTile,
      matching: find.byType(ClipRRect),
    ).first);
    expect(coverBox.width, 56);
    expect(coverBox.height, 56);
    // 封面列左侧与新建行同样落在列表内容起点。
    final createLeadLeft = tester.getTopLeft(find.ancestor(
      of: find.byIcon(Icons.add_rounded),
      matching: find.byType(Container),
    ).first).dx;
    final coverLeft = tester.getTopLeft(find.descendant(
      of: secondTile,
      matching: find.byType(ClipRRect),
    ).first).dx;
    expect(createLeadLeft, closeTo(coverLeft, 0.01));

    // 整行可点，沿用新建歌单弹窗。
    await tester.tap(find.byKey(const ValueKey('create-playlist-row')));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsOneWidget);
    expect(find.text('新建歌单'), findsWidgets);
    expect(tester.takeException(), isNull);
  });

  testWidgets('收藏的歌单 Tab 不显示新建歌单行', (tester) async {
    await _pumpPlaylists(tester, playlists);
    await tester.tap(find.text('收藏的歌单'));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('create-playlist-row')), findsNothing);
    expect(find.text('新建歌单'), findsNothing);
    expect(find.text('收藏的歌单'), findsWidgets);
    expect(find.byType(OutlinedButton), findsNothing);
  });

  testWidgets('空列表与下拉刷新后仍保留新建歌单首行', (tester) async {
    final api = await _pumpPlaylists(tester, const []);
    await tester.tap(find.text('创建的歌单'));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('create-playlist-row')), findsOneWidget);
    expect(find.text('还没有歌单'), findsNothing);
    final before = api.playlistCalls;
    await tester.fling(
      find.byKey(const ValueKey('create-playlist-row')),
      const Offset(0, 320),
      1000,
    );
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    expect(api.playlistCalls, greaterThan(before));
    expect(find.byKey(const ValueKey('create-playlist-row')), findsOneWidget);
    expect(find.byIcon(Icons.add_rounded), findsOneWidget);
    expect(find.byType(OutlinedButton), findsNothing);
    expect(tester.takeException(), isNull);
  });
}