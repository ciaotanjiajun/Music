import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:music/src/framework/platform/noop_shell.dart';
import 'package:music/src/framework/platform/platform_shell.dart';
import 'package:music/src/framework/source/music_source.dart';
import 'package:music/src/models/models.dart';
import 'package:music/src/state/auth_controller.dart';
import 'package:music/src/state/liked_controller.dart';
import 'package:music/src/state/player_controller.dart';
import 'package:music/src/ui/page_chrome.dart';
import 'package:music/src/ui/playlists_page.dart';

class _SubSource implements MusicSource {
  _SubSource({
    required this.capabilities,
    this.artists = const [],
    this.albums = const [],
    this.failArtists = false,
    this.failAlbums = false,
  });

  @override
  final Set<String> capabilities;
  final List<SourceArtist> artists;
  final List<SourceAlbum> albums;
  final bool failArtists;
  final bool failAlbums;
  int artistCalls = 0;
  int albumCalls = 0;

  @override
  String get id => 'sub-test';
  @override
  String get displayName => '歌单收藏测试源';
  @override
  String get version => '1.0.0';
  @override
  bool get hasSession => true;

  @override
  bool supports(String capability) => capabilities.contains(capability);

  @override
  Future<List<Playlist>> userPlaylists(int uid,
          {int limit = 30, int offset = 0}) async =>
      const [];

  @override
  Future<List<int>> likedSongIds(int uid) async => const [];

  @override
  Future<List<SourceArtist>> subscribedArtists(
      {int limit = 30, int offset = 0}) async {
    artistCalls++;
    if (failArtists) throw Exception('歌手接口失败');
    return artists;
  }

  @override
  Future<List<SourceAlbum>> subscribedAlbums(
      {int limit = 30, int offset = 0}) async {
    albumCalls++;
    if (failAlbums) throw Exception('专辑接口失败');
    return albums;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

void _setView(WidgetTester tester, {Size size = const Size(360, 800)}) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
}

Future<void> _pumpPlaylists(WidgetTester tester, _SubSource api) async {
  final auth = AuthController(api)
    ..profile = const UserProfile(
        userId: 7, nickname: '测试账号', avatarUrl: '', vipType: 0);
  final liked = LikedController(api);
  final player = PlayerController(api);
  addTearDown(auth.dispose);
  addTearDown(liked.dispose);
  addTearDown(player.dispose);
  await tester.pumpWidget(MultiProvider(
    providers: [
      Provider<MusicSource>.value(value: api),
      ChangeNotifierProvider<AuthController>.value(value: auth),
      ChangeNotifierProvider<PlayerController>.value(value: player),
      ChangeNotifierProvider<LikedController>.value(value: liked),
    ],
    child: const MaterialApp(home: Scaffold(body: PlaylistsPage())),
  ));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 80));
  await tester.pump();
}

Future<void> _disposePlaylists(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox());
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 20));
}

Finder _subTabText(String label) => find.descendant(
      of: find.byType(PageSubTabs),
      matching: find.text(label),
    );

Future<void> _tapSubTab(WidgetTester tester, String label) async {
  await tester.tap(_subTabText(label));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 260));
  await tester.pump();
}

List<String> _subTabLabels(WidgetTester tester) =>
    tester.widget<PageSubTabs>(find.byType(PageSubTabs)).labels;

const _qqCapabilities = {
  'auth',
  'playlist',
  'playlist.sections',
  'playlist.liked',
  'playlist.created',
  'user.subscribedArtists',
  'user.subscribedAlbums',
};

const _legacyFiveCapabilities = {
  'auth',
  'playlist',
  'user.subscribedArtists',
  'user.subscribedAlbums',
};

const _allTabLabels = [
  '我喜欢的',
  '创建的歌单',
  '收藏的歌单',
  '收藏的歌手',
  '收藏的专辑',
];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => PlatformShell.debugOverride(NoopShell()));
  tearDown(() => PlatformShell.debugOverride(null));

  testWidgets('能力组合生成独立收藏页签，数量与顺序正确且无合并标签', (tester) async {
    _setView(tester);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final cases = <(String, Set<String>, List<String>)>[
      (
        'QQ 音乐显式四分区',
        _qqCapabilities,
        ['我喜欢的', '创建的歌单', '收藏的歌手', '收藏的专辑'],
      ),
      (
        '网易云/酷狗旧插件含收藏歌单与双收藏能力',
        _legacyFiveCapabilities,
        _allTabLabels,
      ),
      (
        '显式声明收藏歌单与双收藏能力',
        {
          'auth',
          'playlist',
          'playlist.sections',
          'playlist.liked',
          'playlist.created',
          'playlist.collected',
          'user.subscribedArtists',
          'user.subscribedAlbums',
        },
        _allTabLabels,
      ),
      (
        '仅支持收藏的歌手',
        {
          'auth',
          'playlist',
          'playlist.sections',
          'playlist.liked',
          'playlist.created',
          'user.subscribedArtists',
        },
        ['我喜欢的', '创建的歌单', '收藏的歌手'],
      ),
      (
        '仅支持收藏的专辑',
        {
          'auth',
          'playlist',
          'playlist.sections',
          'playlist.liked',
          'playlist.created',
          'user.subscribedAlbums',
        },
        ['我喜欢的', '创建的歌单', '收藏的专辑'],
      ),
      (
        '显式声明无收藏能力',
        {
          'auth',
          'playlist',
          'playlist.sections',
          'playlist.liked',
          'playlist.created',
        },
        ['我喜欢的', '创建的歌单'],
      ),
      (
        '旧插件兼容分支仅支持收藏的歌手',
        {
          'auth',
          'playlist',
          'user.subscribedArtists',
        },
        ['我喜欢的', '创建的歌单', '收藏的歌单', '收藏的歌手'],
      ),
      (
        '旧插件兼容分支仅支持收藏的专辑',
        {
          'auth',
          'playlist',
          'user.subscribedAlbums',
        },
        ['我喜欢的', '创建的歌单', '收藏的歌单', '收藏的专辑'],
      ),
      (
        '旧插件兼容分支无收藏能力',
        {'auth', 'playlist'},
        ['我喜欢的', '创建的歌单', '收藏的歌单'],
      ),
    ];

    for (final item in cases) {
      final api = _SubSource(capabilities: item.$2);
      await _pumpPlaylists(tester, api);
      expect(_subTabLabels(tester), item.$3, reason: item.$1);
      expect(find.text('收藏的歌手/专辑'), findsNothing, reason: item.$1);
      for (final label in _subTabLabels(tester)) {
        expect(label.contains('/'), isFalse,
            reason: '${item.$1} 出现合并标签 $label');
      }
      await _disposePlaylists(tester);
    }
  });

  for (final entry in <(String, Set<String>, List<String>)>[
    (
      'QQ 四页签',
      _qqCapabilities,
      ['我喜欢的', '创建的歌单', '收藏的歌手', '收藏的专辑'],
    ),
    (
      '网易云/酷狗五页签',
      _legacyFiveCapabilities,
      _allTabLabels,
    ),
  ]) {
    testWidgets('360dp 下${entry.$1}使用官方固定单行 TabBar，五页签等宽居中且切换后标签矩形不变',
        (tester) async {
      _setView(tester);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final api = _SubSource(
        capabilities: entry.$2,
        artists: const [SourceArtist(id: 11, name: '收藏歌手')],
        albums: const [SourceAlbum(id: 21, name: '收藏专辑', artistName: '收藏歌手')],
      );
      await _pumpPlaylists(tester, api);
      final labels = _subTabLabels(tester);
      expect(labels, entry.$3);

      // 二级页签是固定单行、不横向滚动的官方 TabBar，不再使用 SegmentedButton。
      expect(
        find.descendant(
          of: find.byType(PageSubTabs),
          matching: find.byType(Scrollable),
        ),
        findsNothing,
      );
      expect(
        find.descendant(
          of: find.byType(PageSubTabs),
          matching: find.byType(SingleChildScrollView),
        ),
        findsNothing,
      );
      expect(
        find.descendant(
          of: find.byType(PageSubTabs),
          matching: find.byWidgetPredicate((w) => w is SegmentedButton<int>),
        ),
        findsNothing,
      );

      final barFinder = find.descendant(
        of: find.byType(PageSubTabs),
        matching: find.byType(TabBar),
      );
      final bar = tester.widget<TabBar>(barFinder);
      expect(bar.isScrollable, isFalse);
      expect(bar.tabAlignment, TabAlignment.fill);
      expect(bar.indicatorWeight, 0);
      expect(bar.indicatorPadding, EdgeInsets.zero);
      expect(bar.indicatorSize, TabBarIndicatorSize.tab);
      expect(bar.dividerColor, Colors.transparent);
      expect(bar.dividerHeight, 0);
      expect(bar.indicatorAnimation, TabIndicatorAnimation.linear);
      final indicator = bar.indicator;
      expect(indicator, isA<BoxDecoration>());
      final decoration = indicator! as BoxDecoration;
      expect(decoration.borderRadius, BorderRadius.circular(14));
      expect(decoration.color,
          Theme.of(tester.element(barFinder)).colorScheme.secondaryContainer);
      expect(bar.labelStyle?.fontWeight, FontWeight.w700);
      expect(bar.labelStyle?.fontSize, 12.5);
      expect(bar.unselectedLabelStyle?.fontWeight, FontWeight.w500);
      expect(bar.unselectedLabelStyle?.fontSize, 12.5);
      expect(bar.tabs.length, labels.length);
      final controller = bar.controller!;

      final overallRect = tester.getRect(barFinder);
      expect(overallRect.height, 32);
      // 整行左边界与 kPageGutter / 标题左边界对齐，不超出右侧边距。
      expect(overallRect.left, closeTo(kPageGutter, 0.5));
      expect(overallRect.right, lessThanOrEqualTo(360 - kPageGutter + 0.5));
      final sectionWidth = overallRect.width / labels.length;
      Rect chipRect(int i) =>
          tester.getRect(find.byKey(ValueKey('page-sub-tab-$i')));
      final initialRects = [
        for (var i = 0; i < labels.length; i++) chipRect(i),
      ];
      for (var i = 0; i < initialRects.length; i++) {
        final rect = initialRects[i];
        final sectionLeft = overallRect.left + sectionWidth * i;
        final sectionRight = sectionLeft + sectionWidth;
        expect(rect.width, greaterThan(0));
        expect(rect.left, greaterThanOrEqualTo(sectionLeft - 0.5));
        expect(rect.right, lessThanOrEqualTo(sectionRight + 0.5));
        expect(rect.center.dy, closeTo(overallRect.center.dy, 0.5));
        // 官方 TabBar 等宽铺满：每个标签中心落在均分段中心。
        expect(rect.center.dx, closeTo(sectionLeft + sectionWidth / 2, 0.5),
            reason: '页签「${labels[i]}」未落在等宽分段中心');
        if (i > 0) {
          expect(
              rect.left, greaterThanOrEqualTo(initialRects[i - 1].right - 0.01),
              reason: '页签「${labels[i]}」与上一项重叠');
        }
      }
      final fontSizes = <String, double?>{};
      for (var i = 0; i < labels.length; i++) {
        final label = labels[i];
        final textFinder = _subTabText(label);
        expect(textFinder, findsOneWidget);
        expect(textFinder.hitTestable(), findsOneWidget,
            reason: '页签「$label」被裁切或不可点击');
        final textWidget = tester.widget<Text>(textFinder);
        expect(textWidget.maxLines, 1);
        expect(textWidget.softWrap, isFalse);
        expect(textWidget.overflow == TextOverflow.ellipsis, isFalse);
        fontSizes[label] =
            DefaultTextStyle.of(tester.element(textFinder)).style.fontSize;
        final paragraph = tester.renderObject<RenderParagraph>(textFinder);
        expect(paragraph.didExceedMaxLines, isFalse);
        final textRect = tester.getRect(textFinder);
        final sectionLeft = overallRect.left + sectionWidth * i;
        expect(textRect.left, greaterThanOrEqualTo(sectionLeft - 0.5));
        expect(textRect.right,
            lessThanOrEqualTo(sectionLeft + sectionWidth + 0.5));
        expect(textRect.width, greaterThan(0));
      }
      final firstFont = fontSizes.values.first!;
      for (final size in fontSizes.values) {
        expect(size, closeTo(firstFont, 0.001));
      }
      expect(firstFont, closeTo(12.5, 0.001));

      // 依次选中每个页签（含后面的收藏页签），所有标签矩形始终不变。
      for (var index = 0; index < labels.length; index++) {
        final label = labels[index];
        await _tapSubTab(tester, label);
        expect(controller.index, index);
        for (var i = 0; i < labels.length; i++) {
          expect(chipRect(i), initialRects[i],
              reason: '选中「$label」后页签「${labels[i]}」位置或宽度发生变化');
        }
        expect(tester.getSize(barFinder), overallRect.size);
      }
      expect(tester.takeException(), isNull);
      await _disposePlaylists(tester);
    });
  }

  testWidgets('收藏歌手与收藏专辑页签只调用各自接口，失败互不影响', (tester) async {
    _setView(tester);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    // 正常：歌手页只拉 subscribedArtists，专辑页只拉 subscribedAlbums。
    final ok = _SubSource(
      capabilities: _qqCapabilities,
      artists: const [
        SourceArtist(id: 11, name: '歌手甲', albumCount: 2, mvCount: 1)
      ],
      albums: const [SourceAlbum(id: 21, name: '专辑甲', artistName: '歌手甲')],
    );
    await _pumpPlaylists(tester, ok);
    expect(ok.artistCalls, 0);
    expect(ok.albumCalls, 0);

    await _tapSubTab(tester, '收藏的歌手');
    expect(ok.artistCalls, 1);
    expect(ok.albumCalls, 0);
    expect(find.text('收藏的歌手 | 1'), findsOneWidget);
    expect(find.text('歌手甲'), findsOneWidget);
    expect(find.textContaining('收藏的专辑 |'), findsNothing);
    expect(find.byKey(const ValueKey('sub-album-21')), findsNothing);

    await _tapSubTab(tester, '收藏的专辑');
    expect(ok.albumCalls, 1);
    expect(find.text('收藏的专辑 | 1'), findsOneWidget);
    expect(find.text('专辑甲'), findsOneWidget);
    expect(find.textContaining('收藏的歌手 |'), findsNothing);
    expect(find.byKey(const ValueKey('sub-artist-11')), findsNothing);
    await _disposePlaylists(tester);

    // 歌手接口失败不影响专辑页签。
    final failArtists = _SubSource(
      capabilities: _qqCapabilities,
      albums: const [SourceAlbum(id: 22, name: '专辑正常', artistName: '歌手乙')],
      failArtists: true,
    );
    await _pumpPlaylists(tester, failArtists);
    await _tapSubTab(tester, '收藏的歌手');
    expect(failArtists.artistCalls, 1);
    expect(failArtists.albumCalls, 0);
    expect(find.textContaining('加载失败'), findsOneWidget);
    expect(find.text('重试'), findsOneWidget);

    await _tapSubTab(tester, '收藏的专辑');
    expect(failArtists.albumCalls, 1);
    expect(find.text('收藏的专辑 | 1'), findsOneWidget);
    expect(find.text('专辑正常'), findsOneWidget);
    expect(find.textContaining('加载失败'), findsNothing);
    await _disposePlaylists(tester);

    // 专辑接口失败不影响歌手页签。
    final failAlbums = _SubSource(
      capabilities: _qqCapabilities,
      artists: const [
        SourceArtist(id: 12, name: '歌手正常', albumCount: 1, mvCount: 0)
      ],
      failAlbums: true,
    );
    await _pumpPlaylists(tester, failAlbums);
    await _tapSubTab(tester, '收藏的歌手');
    expect(find.text('收藏的歌手 | 1'), findsOneWidget);
    expect(find.text('歌手正常'), findsOneWidget);
    expect(find.textContaining('加载失败'), findsNothing);

    await _tapSubTab(tester, '收藏的专辑');
    expect(find.textContaining('加载失败'), findsOneWidget);
    expect(find.text('重试'), findsOneWidget);
    // 返回歌手页仍能正常展示自己的数据。
    await _tapSubTab(tester, '收藏的歌手');
    expect(find.text('歌手正常'), findsOneWidget);
    expect(find.textContaining('加载失败'), findsNothing);
    await _disposePlaylists(tester);

    // 只支持一个能力时另一个接口完全不会调用。
    final onlyArtists = _SubSource(
      capabilities: const {
        'auth',
        'playlist',
        'playlist.sections',
        'playlist.liked',
        'user.subscribedArtists',
      },
      artists: const [SourceArtist(id: 13, name: '仅歌手能力')],
    );
    await _pumpPlaylists(tester, onlyArtists);
    expect(_subTabLabels(tester), ['我喜欢的', '收藏的歌手']);
    await _tapSubTab(tester, '收藏的歌手');
    expect(onlyArtists.artistCalls, 1);
    expect(onlyArtists.albumCalls, 0);
    expect(find.text('仅歌手能力'), findsOneWidget);
    await _disposePlaylists(tester);

    final onlyAlbums = _SubSource(
      capabilities: const {
        'auth',
        'playlist',
        'playlist.sections',
        'playlist.liked',
        'user.subscribedAlbums',
      },
      albums: const [SourceAlbum(id: 23, name: '仅专辑能力', artistName: '歌手')],
    );
    await _pumpPlaylists(tester, onlyAlbums);
    expect(_subTabLabels(tester), ['我喜欢的', '收藏的专辑']);
    await _tapSubTab(tester, '收藏的专辑');
    expect(onlyAlbums.artistCalls, 0);
    expect(onlyAlbums.albumCalls, 1);
    expect(find.text('仅专辑能力'), findsOneWidget);
    await _disposePlaylists(tester);
  });

  testWidgets('收藏歌手未知计数不显示假 0 副标题，歌手页与专辑页分开展示', (tester) async {
    _setView(tester);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final api = _SubSource(
      capabilities: _qqCapabilities,
      artists: const [
        SourceArtist(id: 1, name: '未知计数歌手'),
        SourceArtist(id: 2, name: '完整计数歌手', albumCount: 3, mvCount: 2),
        SourceArtist(id: 3, name: '仅专辑歌手', albumCount: 4, mvCount: 0),
        SourceArtist(id: 4, name: '仅MV歌手', albumCount: 0, mvCount: 5),
      ],
      albums: const [SourceAlbum(id: 31, name: '独立专辑页', artistName: '某歌手')],
    );
    await _pumpPlaylists(tester, api);
    await _tapSubTab(tester, '收藏的歌手');

    expect(find.text('收藏的歌手 | 4'), findsOneWidget);
    expect(find.text('专辑 0 | MV 0'), findsNothing);
    expect(find.textContaining('专辑 0'), findsNothing);
    expect(find.textContaining('MV 0'), findsNothing);
    expect(find.text('专辑 3 | MV 2'), findsOneWidget);
    expect(find.text('专辑 4'), findsOneWidget);
    expect(find.text('MV 5'), findsOneWidget);
    expect(find.text('专辑 4 | MV 0'), findsNothing);
    expect(find.text('专辑 0 | MV 5'), findsNothing);
    final unknownTile =
        tester.widget<ListTile>(find.byKey(const ValueKey('sub-artist-1')));
    expect(unknownTile.subtitle, isNull);
    expect(find.textContaining('收藏的专辑 |'), findsNothing);
    expect(find.byKey(const ValueKey('sub-album-31')), findsNothing);

    await _tapSubTab(tester, '收藏的专辑');
    expect(find.text('收藏的专辑 | 1'), findsOneWidget);
    expect(find.text('独立专辑页'), findsOneWidget);
    expect(find.byKey(const ValueKey('sub-album-31')), findsOneWidget);
    expect(find.textContaining('收藏的歌手 |'), findsNothing);
    expect(find.byKey(const ValueKey('sub-artist-1')), findsNothing);
    expect(find.text('未知计数歌手'), findsNothing);
    expect(tester.takeException(), isNull);
    await _disposePlaylists(tester);
  });

  testWidgets('一级 PageTabs 使用官方可滚动 TabBar 并保留官方指示器动画', (tester) async {
    _setView(tester, size: const Size(390, 800));
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    var selected = 0;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: StatefulBuilder(
          builder: (context, setState) => Column(
            children: [
              PageTabs(
                labels: const ['发现', '歌单', '播客', '搜索'],
                selected: selected,
                onSelected: (i) => setState(() => selected = i),
              ),
              Expanded(
                child: PageSubTabs(
                  labels: const ['我喜欢的', '创建的歌单', '收藏的歌手', '收藏的专辑'],
                  selected: 0,
                  onSelected: (_) {},
                ),
              ),
            ],
          ),
        ),
      ),
    ));
    await tester.pump();
    await tester.pump();
    expect(
      find.descendant(
        of: find.byType(PageTabs),
        matching: find.byType(SingleChildScrollView),
      ),
      findsOneWidget,
    );
    final bar = tester.widget<TabBar>(
      find.descendant(of: find.byType(PageTabs), matching: find.byType(TabBar)),
    );
    expect(bar.isScrollable, isTrue);
    final controller = bar.controller!;
    expect(controller.index, 0);
    await tester.tap(find.descendant(
      of: find.byType(PageTabs),
      matching: find.text('歌单'),
    ));
    await tester.pump();
    expect(controller.index, 1);
    expect(tester.binding.transientCallbackCount, greaterThan(0));
    await tester.pump(const Duration(milliseconds: 60));
    final mid = controller.animation!.value;
    expect(mid, greaterThan(0));
    expect(mid, lessThan(1));
    await tester.pumpAndSettle();
    expect(controller.animation!.value, closeTo(1, 0.001));
    expect(selected, 1);
    expect(tester.takeException(), isNull);
  });
}
