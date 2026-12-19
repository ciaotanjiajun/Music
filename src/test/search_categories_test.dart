import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:music/src/framework/source/music_source.dart';
import 'package:music/src/models/models.dart';
import 'package:music/src/state/mv_availability.dart';
import 'package:music/src/state/player_controller.dart';
import 'package:music/src/ui/search_page.dart';

class _SearchFake implements MusicSource {
  @override
  String get id => 'fake-search';

  @override
  String get displayName => '测试源';

  @override
  String get version => '1.0.0';

  @override
  Set<String> get capabilities => const {'search', 'mv'};

  @override
  bool supports(String capability) => capabilities.contains(capability);

  @override
  Future<SourceMv> mvDetail(int id) async {
    if (id == 5393150) {
      return const SourceMv(
        id: 5393150,
        name: '幹物女',
        artistName: '七里Smile',
        url: 'https://example.com/mv.mp4',
        urls: {'720': 'https://example.com/mv.mp4'},
      );
    }
    throw Exception('该歌曲暂无可用 MV');
  }

  @override
  Future<SourcePage<Song>> searchTracks(
    String keyword, {
    int limit = 30,
    int offset = 0,
  }) async {
    if (offset > 0) {
      return const SourcePage(
        items: [
          Song(
            id: 2,
            name: '第二页歌曲',
            artists: ['洛天依'],
            album: '',
            coverUrl: '',
            durationMs: 180000,
          ),
        ],
        total: 70,
        hasMore: false,
      );
    }
    return const SourcePage(
      items: [
        Song(
          id: 1,
          name: '第一页歌曲',
          artists: ['洛天依'],
          album: '',
          coverUrl: '',
          durationMs: 180000,
          mvId: 5393150,
        ),
        Song(
          id: 3,
          name: '无源MV歌曲',
          artists: ['洛天依'],
          album: '',
          coverUrl: '',
          durationMs: 180000,
          mvId: 14292027,
        ),
      ],
      total: 70,
      hasMore: true,
    );
  }

  @override
  Future<SourcePage<SourceArtist>> searchArtists(
    String keyword, {
    int limit = 30,
    int offset = 0,
  }) async =>
      const SourcePage(
        items: [
          SourceArtist(
            id: 906118,
            name: '洛天依Official',
            albumCount: 23,
            mvCount: 5,
          ),
        ],
        total: 1,
        hasMore: false,
      );

  @override
  Future<SourcePage<SourceUserInfo>> searchUsers(
    String keyword, {
    int limit = 30,
    int offset = 0,
  }) async {
    if (offset > 0) {
      return const SourcePage(
        items: [
          SourceUserInfo(userId: 2, nickname: '洛天依粉丝团'),
        ],
        total: 35,
        hasMore: false,
      );
    }
    return const SourcePage(
      items: [
        SourceUserInfo(userId: 1, nickname: '洛天依', signature: '听歌'),
      ],
      total: 35,
      hasMore: true,
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

void main() {
  test('Song.fromJson 解析 mvId；SourceMv 解析直链', () {
    final song = Song.fromJson(const {
      'id': 34775318,
      'name': '幹物女(WeiWei)',
      'artists': [
        {'id': 12194451, 'name': '七里Smile'}
      ],
      'albumId': 0,
      'albumName': '',
      'coverUrl': '',
      'durationMs': 243000,
      'mvId': 5393150,
    });
    expect(song.mvId, 5393150);
    expect(song.toSourceJson()['mvId'], 5393150);

    final mv = SourceMv.fromJson(const {
      'id': 5393150,
      'name': '幹物女',
      'artistName': '七里Smile',
      'coverUrl': 'https://example.com/c.jpg',
      'durationMs': 243530,
      'url': 'https://example.com/a.mp4',
      'urls': {'720': 'https://example.com/a.mp4'},
    });
    expect(mv.url, 'https://example.com/a.mp4');
    expect(mv.urls['720'], 'https://example.com/a.mp4');
  });

  testWidgets('搜索页：综合分区展示歌曲/歌手/用户，分类切换与分页加载更多', (tester) async {
    MvAvailability.instance.clear();
    await tester.binding.setSurfaceSize(const Size(390, 760));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final api = _SearchFake();
    final player = PlayerController(api);
    addTearDown(player.dispose);

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          Provider<MusicSource>.value(value: api),
          ChangeNotifierProvider<PlayerController>.value(value: player),
        ],
        child: const MaterialApp(home: Scaffold(body: SearchPage())),
      ),
    );
    await tester.pump();
    await tester.enterText(find.byType(TextField), '洛天依');
    await tester.pump();
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();

    // 分类与数量。
    expect(find.text('综合'), findsOneWidget);
    expect(find.text('歌曲 70'), findsOneWidget);
    expect(find.text('用户 35'), findsOneWidget);
    expect(find.text('歌手 1'), findsOneWidget);
    // 综合页三个分区都出现。
    expect(find.text('洛天依Official'), findsOneWidget);
    expect(find.text('23 张专辑 | 5 个 MV'), findsOneWidget);
    expect(find.text('洛天依'), findsWidgets);
    expect(find.text('第一页歌曲'), findsOneWidget);
    // 只有 mv.detail 真能拿到直链的《第一页歌曲》显示 MV 徽标；
    // 《无源MV歌曲》虽有 mvid，但详情里没有可用直链，徽标不能出现。
    expect(find.byKey(const ValueKey('mv-badge-5393150')), findsOneWidget);
    expect(find.byKey(const ValueKey('mv-badge-14292027')), findsNothing);
    expect(find.text('MV'), findsOneWidget);

    // 切到「用户」并加载第二页。
    await tester.tap(find.text('用户 35'));
    await tester.pumpAndSettle();
    expect(find.text('洛天依粉丝团'), findsNothing);
    await tester.tap(find.text('加载更多'));
    await tester.pumpAndSettle();
    expect(find.text('洛天依粉丝团'), findsOneWidget);
    expect(find.text('加载更多'), findsNothing);

    // 切到「歌曲」并加载第二页。
    await tester.tap(find.text('歌曲 70'));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.text('加载更多'),
      200,
      scrollable: find.byType(Scrollable).last,
    );
    await tester.tap(find.text('加载更多'));
    await tester.pumpAndSettle();
    expect(find.text('第二页歌曲'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}