import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:music/src/framework/platform/noop_shell.dart';
import 'package:music/src/framework/platform/platform_shell.dart';
import 'package:music/src/framework/source/music_source.dart';
import 'package:music/src/models/models.dart';
import 'package:music/src/state/auth_controller.dart';
import 'package:music/src/state/liked_controller.dart';
import 'package:music/src/ui/plugin_page.dart';

class _SearchRefreshSource implements MusicSource {
  @override
  Set<String> get capabilities => const {'search'};

  @override
  String get id => 'search-source';

  @override
  String get displayName => '搜索测试源';

  @override
  String get version => '1.0.0';

  @override
  bool get hasSession => false;

  @override
  bool supports(String capability) => capabilities.contains(capability);

  int trackCalls = 0;
  int artistCalls = 0;
  int userCalls = 0;

  Completer<SourcePage<Song>>? pendingTracks;
  Completer<SourcePage<SourceArtist>>? pendingArtists;
  Completer<SourcePage<SourceUserInfo>>? pendingUsers;

  @override
  Future<SourcePage<Song>> searchTracks(
    String keyword, {
    int limit = 30,
    int offset = 0,
  }) {
    trackCalls++;
    return pendingTracks?.future ??
        Future.value(const SourcePage<Song>(items: []));
  }

  @override
  Future<SourcePage<SourceArtist>> searchArtists(
    String keyword, {
    int limit = 30,
    int offset = 0,
  }) {
    artistCalls++;
    return pendingArtists?.future ??
        Future.value(const SourcePage<SourceArtist>(items: []));
  }

  @override
  Future<SourcePage<SourceUserInfo>> searchUsers(
    String keyword, {
    int limit = 30,
    int offset = 0,
  }) {
    userCalls++;
    return pendingUsers?.future ??
        Future.value(const SourcePage<SourceUserInfo>(items: []));
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _PlaylistRefreshSource implements MusicSource {
  @override
  Set<String> get capabilities => const {'auth', 'playlist'};

  @override
  String get id => 'playlist-source';

  @override
  String get displayName => '歌单测试源';

  @override
  String get version => '1.0.0';

  @override
  bool get hasSession => true;

  @override
  bool supports(String capability) => capabilities.contains(capability);

  int playlistCalls = 0;
  int likedIdCalls = 0;
  Completer<List<Playlist>>? pendingPlaylists;

  @override
  Future<List<Playlist>> userPlaylists(
    int uid, {
    int limit = 30,
    int offset = 0,
  }) {
    playlistCalls++;
    return pendingPlaylists?.future ?? Future.value(const []);
  }

  @override
  Future<List<int>> likedSongIds(int uid) {
    likedIdCalls++;
    return Future.value(const []);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _PodcastRefreshSource implements MusicSource {
  @override
  Set<String> get capabilities => const {'podcast'};

  @override
  String get id => 'podcast-source';

  @override
  String get displayName => '播客测试源';

  @override
  String get version => '1.0.0';

  @override
  bool get hasSession => false;

  @override
  bool supports(String capability) => capabilities.contains(capability);

  int recommendCalls = 0;
  Completer<List<SourcePodcastEpisode>>? pendingPodcasts;

  @override
  Future<List<SourcePodcastEpisode>> recommendPodcasts({int limit = 20}) {
    recommendCalls++;
    return pendingPodcasts?.future ?? Future.value(const []);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

Future<void> _flingDown(WidgetTester tester) async {
  final target = find.byType(CustomScrollView).evaluate().isNotEmpty
      ? find.byType(CustomScrollView).first
      : find.byType(ListView).first;
  await tester.fling(target, const Offset(0, 360), 1100);
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 250));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => PlatformShell.debugOverride(NoopShell()));
  tearDown(() => PlatformShell.debugOverride(null));

  testWidgets('插件搜索页下拉只有一个指示器，回调只执行一次，空关键词不发请求',
      (tester) async {
    tester.view.physicalSize = const Size(390, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final api = _SearchRefreshSource();
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(body: PluginPage(source: api)),
    ));
    await tester.pump();
    await tester.pump();
    expect(find.text('搜索歌曲'), findsOneWidget);
    expect(find.byType(RefreshIndicator), findsOneWidget);

    // 未输入关键词时下拉安全返回，不发任何搜索请求。
    await _flingDown(tester);
    await tester.pumpAndSettle();
    expect(api.trackCalls, 0);
    expect(api.artistCalls, 0);
    expect(api.userCalls, 0);
    expect(tester.takeException(), isNull);

    await tester.enterText(find.byType(TextField).first, '测试关键词');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pump();
    await tester.pump();
    expect(api.trackCalls, 1);
    expect(api.artistCalls, 1);
    expect(api.userCalls, 1);

    final tracks = Completer<SourcePage<Song>>();
    final artists = Completer<SourcePage<SourceArtist>>();
    final users = Completer<SourcePage<SourceUserInfo>>();
    api
      ..pendingTracks = tracks
      ..pendingArtists = artists
      ..pendingUsers = users;
    await _flingDown(tester);
    expect(api.trackCalls, 2);
    expect(api.artistCalls, 2);
    expect(api.userCalls, 2);
    expect(find.byType(RefreshIndicator), findsOneWidget);
    expect(find.byType(RefreshProgressIndicator), findsOneWidget);
    expect(
      find.ancestor(
        of: find.byType(RefreshIndicator),
        matching: find.byType(RefreshIndicator),
      ),
      findsNothing,
    );

    tracks.complete(const SourcePage<Song>(items: []));
    artists.complete(const SourcePage<SourceArtist>(items: []));
    users.complete(const SourcePage<SourceUserInfo>(items: []));
    await tester.pumpAndSettle();
    expect(find.byType(RefreshProgressIndicator), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('插件歌单页下拉只有一个指示器，刷新回调只执行一次', (tester) async {
    tester.view.physicalSize = const Size(390, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final api = _PlaylistRefreshSource();
    final auth = AuthController(api)
      ..profile = const UserProfile(
        userId: 7,
        nickname: '测试账号',
        avatarUrl: '',
        vipType: 0,
      );
    final liked = LikedController(api);
    addTearDown(auth.dispose);
    addTearDown(liked.dispose);
    await tester.pumpWidget(MultiProvider(
      providers: [
        Provider<MusicSource>.value(value: api),
        ChangeNotifierProvider<AuthController>.value(value: auth),
        ChangeNotifierProvider<LikedController>.value(value: liked),
      ],
      child: MaterialApp(
        home: Scaffold(body: PluginPage(source: api, auth: auth)),
      ),
    ));
    await tester.pump();
    await tester.pump();
    await tester.pump();
    // 没有喜欢歌单时按新规则显示错误与重试，不再用普通歌单或空态冒充。
    expect(find.textContaining('未找到我喜欢的歌单'), findsOneWidget);
    expect(find.text('还没有喜欢的歌曲'), findsNothing);
    expect(find.byType(RefreshIndicator), findsOneWidget);
    final initialCalls = api.playlistCalls;

    final pending = Completer<List<Playlist>>();
    api.pendingPlaylists = pending;
    await _flingDown(tester);
    expect(api.playlistCalls, initialCalls + 1);
    expect(find.byType(RefreshIndicator), findsOneWidget);
    expect(find.byType(RefreshProgressIndicator), findsOneWidget);
    expect(
      find.ancestor(
        of: find.byType(RefreshIndicator),
        matching: find.byType(RefreshIndicator),
      ),
      findsNothing,
    );

    pending.complete(const []);
    await tester.pumpAndSettle();
    // 下拉刷新同样报错：页面错误态 + 刷新失败提示，不退回空态。
    expect(find.textContaining('未找到我喜欢的歌单'), findsWidgets);
    expect(find.text('还没有喜欢的歌曲'), findsNothing);
    expect(find.byType(RefreshProgressIndicator), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('插件播客页下拉只有一个指示器，子页刷新只执行一次', (tester) async {
    tester.view.physicalSize = const Size(390, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final api = _PodcastRefreshSource();
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(body: PluginPage(source: api)),
    ));
    await tester.pump();
    await tester.pump();
    await tester.pump();
    expect(find.text('暂无推荐播客'), findsOneWidget);
    expect(find.byType(RefreshIndicator), findsOneWidget);
    final initialCalls = api.recommendCalls;

    final pending = Completer<List<SourcePodcastEpisode>>();
    api.pendingPodcasts = pending;
    await _flingDown(tester);
    expect(api.recommendCalls, initialCalls + 1);
    expect(find.byType(RefreshIndicator), findsOneWidget);
    expect(find.byType(RefreshProgressIndicator), findsOneWidget);
    expect(
      find.ancestor(
        of: find.byType(RefreshIndicator),
        matching: find.byType(RefreshIndicator),
      ),
      findsNothing,
    );

    pending.complete(const []);
    await tester.pumpAndSettle();
    expect(find.text('暂无推荐播客'), findsOneWidget);
    expect(find.byType(RefreshProgressIndicator), findsNothing);
    expect(tester.takeException(), isNull);
  });
}