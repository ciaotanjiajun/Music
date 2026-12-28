// 页签组件回归：官方 TabBar / TabController 与 SegmentedButton 的点击、横滑、
// 快速连点、外部选同步、窄屏 1.3 倍字体与本地曲库页面联动。

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:music/src/framework/source/music_source.dart';
import 'package:music/src/models/models.dart';
import 'package:music/src/state/player_controller.dart';
import 'package:music/src/ui/local_library_page.dart';
import 'package:music/src/ui/page_chrome.dart';

class _FakeSource implements MusicSource {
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
  Future<List<int>> likedSongIds(int uid) async => const [];
  @override
  Future<List<Playlist>> userPlaylists(int uid,
          {int limit = 30, int offset = 0}) async =>
      const [];

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

TextStyle _effectiveStyle(WidgetTester tester, Finder textFinder) {
  final element = tester.element(textFinder);
  return DefaultTextStyle.of(element)
      .style
      .merge(tester.widget<Text>(textFinder).style);
}

Widget _tabsApp({
  required int selected,
  required ValueChanged<int> onSelected,
  TabController? controller,
  List<String> labels = const ['发现', '歌单', '播客', '搜索'],
}) {
  return MaterialApp(
    home: Scaffold(
      body: StatefulBuilder(
        builder: (context, setState) => Column(
          children: [
            PageTabs(
              labels: labels,
              selected: selected,
              controller: controller,
              onSelected: (i) {
                onSelected(i);
                setState(() {});
              },
            ),
          ],
        ),
      ),
    ),
  );
}

void main() {
  testWidgets('PageTabs 点击立即选中，官方指示器带过渡动画，外部 selected 同步', (tester) async {
    var selected = 0;
    await tester.pumpWidget(_tabsApp(
      selected: selected,
      onSelected: (i) => selected = i,
    ));
    final bar = tester.widget<TabBar>(
      find.descendant(of: find.byType(PageTabs), matching: find.byType(TabBar)),
    );
    expect(bar.isScrollable, isTrue);
    expect(bar.tabAlignment, TabAlignment.start);
    expect(
      find.descendant(
        of: find.byType(PageTabs),
        matching: find.byType(SingleChildScrollView),
      ),
      findsOneWidget,
    );

    await tester.tap(find.descendant(
      of: find.byType(PageTabs),
      matching: find.text('歌单'),
    ));
    await tester.pump();
    expect(selected, 1);
    expect(bar.controller!.index, 1);
    expect(tester.binding.transientCallbackCount, greaterThan(0));
    await tester.pump(const Duration(milliseconds: 60));
    expect(bar.controller!.animation!.value, greaterThan(0));
    expect(bar.controller!.animation!.value, lessThan(1));
    await tester.pumpAndSettle();
    expect(bar.controller!.animation!.value, closeTo(1, 0.001));
    expect(
      _effectiveStyle(
        tester,
        find.descendant(
          of: find.byType(PageTabs),
          matching: find.text('歌单'),
        ),
      ).fontWeight,
      FontWeight.w700,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('PageTabs 快速连点落到最后目标，外部 selected 变化驱动官方动画', (tester) async {
    var selected = 0;
    await tester.pumpWidget(_tabsApp(
      selected: selected,
      onSelected: (i) => selected = i,
    ));
    final bar = tester.widget<TabBar>(
      find.descendant(of: find.byType(PageTabs), matching: find.byType(TabBar)),
    );
    final controller = bar.controller!;
    await tester.tap(find.descendant(
      of: find.byType(PageTabs),
      matching: find.text('播客'),
    ));
    await tester.pump(const Duration(milliseconds: 20));
    await tester.tap(find.descendant(
      of: find.byType(PageTabs),
      matching: find.text('搜索'),
    ));
    await tester.pumpAndSettle();
    expect(selected, 3);
    expect(controller.index, 3);

    // 无外部 controller 时，父级改 selected 也要带动官方 TabBar 动画。
    var external = 0;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: StatefulBuilder(
          builder: (context, setState) => Column(
            children: [
              PageTabs(
                labels: const ['发现', '歌单', '播客', '搜索'],
                selected: external,
                onSelected: (_) {},
              ),
              TextButton(
                key: const ValueKey('set-external'),
                onPressed: () => setState(() => external = 2),
                child: const Text('外部切到播客'),
              ),
            ],
          ),
        ),
      ),
    ));
    final ownBar = tester.widget<TabBar>(
      find.descendant(of: find.byType(PageTabs), matching: find.byType(TabBar)),
    );
    await tester.tap(find.byKey(const ValueKey('set-external')));
    await tester.pump();
    expect(ownBar.controller!.index, 2);
    expect(tester.binding.transientCallbackCount, greaterThan(0));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('PageTabs + TabBarView 横滑时控制器与选中态同步', (tester) async {
    final controller = TabController(length: 4, vsync: tester);
    addTearDown(controller.dispose);
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Column(
          children: [
            AnimatedBuilder(
              animation: controller,
              builder: (context, _) => PageTabs(
                labels: const ['发现', '歌单', '播客', '搜索'],
                selected: controller.index,
                controller: controller,
                onSelected: (_) {},
              ),
            ),
            Expanded(
              child: TabBarView(
                controller: controller,
                children: const [
                  Center(child: Text('页一')),
                  Center(child: Text('页二')),
                  Center(child: Text('页三')),
                  Center(child: Text('页四')),
                ],
              ),
            ),
          ],
        ),
      ),
    ));
    expect(find.text('页一'), findsOneWidget);
    await tester.fling(find.text('页一'), const Offset(-320, 0), 1200);
    await tester.pumpAndSettle();
    expect(controller.index, 1);
    expect(find.text('页二'), findsOneWidget);
    expect(
      _effectiveStyle(
        tester,
        find.descendant(of: find.byType(PageTabs), matching: find.text('歌单')),
      ).fontWeight,
      FontWeight.w700,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('PageSubTabs 点击、快速切换与 320dp 1.3 倍字体无溢出', (tester) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    var selected = 0;
    await tester.pumpWidget(MaterialApp(
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(
          textScaler: const TextScaler.linear(1.3),
        ),
        child: child!,
      ),
      home: Scaffold(
        body: StatefulBuilder(
          builder: (context, setState) => Column(
            children: [
              PageSubTabs(
                labels: const ['我喜欢的', '创建的歌单', '收藏的歌手', '收藏的专辑'],
                selected: selected,
                onSelected: (i) => setState(() => selected = i),
              ),
            ],
          ),
        ),
      ),
    ));
    await tester.pumpAndSettle();
    expect(find.byType(SegmentedButton<int>), findsNothing);
    expect(find.byType(AnimatedContainer), findsNothing);
    final barFinder = find.descendant(
      of: find.byType(PageSubTabs),
      matching: find.byType(TabBar),
    );
    final bar = tester.widget<TabBar>(barFinder);
    expect(bar.isScrollable, isFalse);
    expect(bar.tabAlignment, TabAlignment.fill);
    expect(bar.indicatorWeight, 0);
    expect(bar.indicatorPadding, EdgeInsets.zero);
    expect((bar.indicator! as BoxDecoration).borderRadius,
        BorderRadius.circular(14));
    final controller = bar.controller!;
    Rect rectOf(int i) =>
        tester.getRect(find.byKey(ValueKey('page-sub-tab-$i')));
    final initial = [for (var i = 0; i < 4; i++) rectOf(i)];
    final overallRect = tester.getRect(barFinder);
    for (var i = 0; i < 4; i++) {
      expect(overallRect.contains(initial[i].center), isTrue);
    }

    await tester.tap(find.byKey(const ValueKey('page-sub-tab-3')));
    await tester.pump();
    expect(selected, 3);
    expect(controller.index, 3);
    await tester.tap(find.byKey(const ValueKey('page-sub-tab-1')));
    await tester.pumpAndSettle();
    expect(selected, 1);
    expect(controller.index, 1);
    for (var i = 0; i < 4; i++) {
      expect(rectOf(i), initial[i]);
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('PageTabs 在 320dp 1.3 倍字体与禁用动画下仍可点击且无溢出', (tester) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    var selected = 0;
    await tester.pumpWidget(MaterialApp(
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(
          textScaler: const TextScaler.linear(1.3),
          disableAnimations: true,
        ),
        child: child!,
      ),
      home: Scaffold(
        body: StatefulBuilder(
          builder: (context, setState) => Column(
            children: [
              PageTabs(
                labels: const ['歌曲', '专辑', '歌手', '播放列表', '文件夹', '排行榜'],
                compact: true,
                selected: selected,
                onSelected: (i) => setState(() => selected = i),
              ),
            ],
          ),
        ),
      ),
    ));
    await tester.pump();
    final target = find.descendant(
      of: find.byType(PageTabs),
      matching: find.text('排行榜'),
    );
    await tester.dragUntilVisible(
      target,
      find.descendant(
          of: find.byType(PageTabs), matching: find.byType(Scrollable)),
      const Offset(-120, 0),
    );
    await tester.pumpAndSettle();
    await tester.tap(target);
    await tester.pumpAndSettle();
    expect(selected, 5);
    expect(tester.takeException(), isNull);
  });

  testWidgets('本地曲库点击一级页签当帧切到目标 PageView 页', (tester) async {
    tester.view.physicalSize = const Size(390, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final player = PlayerController(_FakeSource());
    addTearDown(player.dispose);
    await tester.pumpWidget(
      ChangeNotifierProvider<PlayerController>.value(
        value: player,
        child: const MaterialApp(home: Scaffold(body: LocalLibraryPage())),
      ),
    );
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.byType(PageTabs), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 20));
    final rootPageView = find.byType(PageView).first;
    final controller = tester.widget<PageView>(rootPageView).controller!;
    expect(controller.page, 0);
    await tester.tap(find.descendant(
      of: find.byType(PageTabs),
      matching: find.text('专辑'),
    ));
    await tester.pump();
    expect(controller.page, 1);
    expect(find.byKey(const ValueKey('local-tab-1')), findsOneWidget);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });
}
