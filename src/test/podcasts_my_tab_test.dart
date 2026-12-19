// 播客页「我的播客」：登录后展示当前账号订阅的播客，未登录给出去登录入口。
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:music/src/framework/source/music_source.dart';
import 'package:music/src/models/models.dart';
import 'package:music/src/state/auth_controller.dart';
import 'package:music/src/state/player_controller.dart';
import 'package:music/src/ui/podcasts_page.dart';

class _PodcastSource implements MusicSource {
  bool loggedIn = false;
  int subscribedCalls = 0;
  int recentVoiceCalls = 0;

  @override
  bool get hasSession => loggedIn;

  @override
  String get id => 'podcast-fake';

  @override
  String get displayName => '网易云音乐';

  @override
  bool supports(String capability) => const {
        'recommend',
        'auth',
        'playlist',
        'podcast',
        'search'
      }.contains(capability);

  @override
  Future<List<SourcePodcastEpisode>> recommendPodcasts(
          {int limit = 20}) async =>
      const [];

  @override
  Future<SourcePage<SourcePodcastShow>> searchPodcastShows(
    String keyword, {
    int limit = 30,
    int offset = 0,
  }) async =>
      const SourcePage(items: []);

  @override
  Future<SourcePage<Playlist>> searchPlaylists(String keyword,
          {int limit = 30, int offset = 0}) async =>
      const SourcePage(items: []);

  @override
  Future<List<SourcePodcastShow>> subscribedPodcasts(
      {int limit = 30, int offset = 0}) async {
    subscribedCalls += 1;
    return const [
      SourcePodcastShow(
        id: 77,
        name: '订阅的播客A',
        coverUrl: '',
        description: '每周聊点好玩的',
      ),
    ];
  }

  @override
  Future<List<SourcePodcastEpisode>> recentPodcastVoices({int limit = 50}) async {
    recentVoiceCalls += 1;
    return const [
      SourcePodcastEpisode(
        song: Song(
          id: 2001,
          name: '第一章 听书继续',
          artists: ['某主播'],
          album: '我的听书A',
          coverUrl: '',
          durationMs: 1200000,
        ),
        showId: 88,
        showName: '我的听书A',
      ),
    ];
  }

  @override
  Future<List<SourcePodcastEpisode>> podcastEpisodes(
    int showId, {
    int limit = 50,
    int offset = 0,
    bool asc = true,
    String showName = '',
  }) async =>
      const [
        SourcePodcastEpisode(
          song: Song(
            id: 1001,
            name: '第一期节目',
            artists: ['主播'],
            album: '订阅的播客A',
            coverUrl: '',
            durationMs: 1800000,
          ),
          showId: 77,
          showName: '订阅的播客A',
        ),
      ];

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

void main() {
  testWidgets('我的播客：未登录提示去登录，登录后展示订阅播客并可打开节目单', (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 760));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final api = _PodcastSource();
    final auth = AuthController(api);
    final player = PlayerController(api);
    addTearDown(auth.dispose);
    addTearDown(player.dispose);

    Widget app() => MultiProvider(
          providers: [
            Provider<MusicSource>.value(value: api),
            ChangeNotifierProvider<AuthController>.value(value: auth),
            ChangeNotifierProvider<PlayerController>.value(value: player),
          ],
          child: const MaterialApp(
            home: Scaffold(body: PodcastsPage()),
          ),
        );

    await tester.pumpWidget(app());
    await tester.pumpAndSettle();
    await tester.tap(find.text('我的播客'));
    await tester.pumpAndSettle();
    expect(find.text('登录后查看订阅的播客'), findsOneWidget);
    expect(find.text('去登录'), findsOneWidget);
    expect(api.subscribedCalls, 0);

    // 登录后同一页自动加载订阅播客。
    api.loggedIn = true;
    auth.profile =
        const UserProfile(userId: 9, nickname: '我', avatarUrl: '', vipType: 0);
    auth.notifyListeners();
    await tester.pumpAndSettle();
    expect(find.text('订阅的播客A'), findsOneWidget);
    expect(find.text('每周聊点好玩的'), findsOneWidget);
    expect(api.subscribedCalls, greaterThanOrEqualTo(1));

    // 点卡片打开节目单底部弹层。
    await tester.tap(find.text('订阅的播客A'));
    await tester.pumpAndSettle();
    expect(find.text('第一期节目'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('我的听书：未登录提示去登录，登录后展示最近听过的声音', (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 760));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final api = _PodcastSource();
    final auth = AuthController(api);
    final player = PlayerController(api);
    addTearDown(auth.dispose);
    addTearDown(player.dispose);

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          Provider<MusicSource>.value(value: api),
          ChangeNotifierProvider<AuthController>.value(value: auth),
          ChangeNotifierProvider<PlayerController>.value(value: player),
        ],
        child: const MaterialApp(
          home: Scaffold(body: PodcastsPage()),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('我的听书'), findsOneWidget);
    await tester.tap(find.text('我的听书'));
    await tester.pumpAndSettle();
    expect(find.text('登录后查看我的听书'), findsOneWidget);
    expect(api.recentVoiceCalls, 0);

    api.loggedIn = true;
    auth.profile =
        const UserProfile(userId: 9, nickname: '我', avatarUrl: '', vipType: 0);
    auth.notifyListeners();
    await tester.pumpAndSettle();
    expect(find.text('第一章 听书继续'), findsOneWidget);
    expect(find.textContaining('我的听书A'), findsOneWidget);
    expect(api.recentVoiceCalls, greaterThanOrEqualTo(1));
    expect(tester.takeException(), isNull);
  });
}
