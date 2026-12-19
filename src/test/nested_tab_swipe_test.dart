// 2026-12-19：插件页嵌套横向页签（播客 / 听书）滑动回归。
// 目标：在播客页内左右滑切二级页签时，外层插件页不跟着位移，
// 不会把相邻的「歌单」页（收藏的歌手/专辑）带出来。

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:music/src/framework/source/music_source.dart';
import 'package:music/src/models/models.dart';
import 'package:music/src/state/auth_controller.dart';
import 'package:music/src/state/player_controller.dart';
import 'package:music/src/ui/page_chrome.dart';
import 'package:music/src/ui/plugin_page.dart';

class _NestedSource implements MusicSource {
  @override
  bool get hasSession => false;

  @override
  String get id => 'nested-fake';

  @override
  String get displayName => '网易云音乐';

  @override
  bool supports(String capability) => const {
        'recommend',
        'auth',
        'playlist',
        'podcast',
        'search',
      }.contains(capability);

  @override
  Future<List<Song>> dailySongs() async => const [];

  @override
  Future<List<Playlist>> hotPlaylists({int limit = 30, int offset = 0}) async =>
      const [];

  @override
  Future<List<Playlist>> recommendPlaylists() async => const [];

  @override
  Future<List<Playlist>> userPlaylists(int uid,
          {int limit = 100, int offset = 0}) async =>
      const [];

  @override
  Future<SourcePage<Playlist>> searchPlaylists(
    String keyword, {
    int limit = 30,
    int offset = 0,
  }) async =>
      const SourcePage(items: []);

  @override
  Future<List<SourcePodcastEpisode>> recommendPodcasts(
          {int limit = 20}) async =>
      const [];

  @override
  Future<SourcePage<SourcePodcastShow>> searchPodcastShows(
    String keyword, {
    int limit = 15,
    int offset = 0,
  }) async =>
      const SourcePage(items: []);

  @override
  Future<SourcePage<Song>> searchTracks(
    String keyword, {
    int limit = 30,
    int offset = 0,
  }) async =>
      const SourcePage(items: []);

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

void main() {
  testWidgets('播客页滑切 听书→播客 不带动外层歌单页', (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 760));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final api = _NestedSource();
    final player = PlayerController(api);
    final auth = AuthController(api);
    addTearDown(player.dispose);
    addTearDown(auth.dispose);

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          Provider<MusicSource>.value(value: api),
          ChangeNotifierProvider<PlayerController>.value(value: player),
          ChangeNotifierProvider<AuthController>.value(value: auth),
        ],
        child: MaterialApp(home: Scaffold(body: PluginPage(source: api))),
      ),
    );
    await tester.pumpAndSettle();

    // 切到插件页「播客」一级页签。
    await tester.tap(find.descendant(
      of: find.byType(PageTabs),
      matching: find.text('播客'),
    ));
    await tester.pumpAndSettle();
    expect(find.text('听书'), findsOneWidget);

    // 切到二级「听书」。
    await tester.tap(find.descendant(
      of: find.byType(PageSubTabs),
      matching: find.text('听书'),
    ));
    await tester.pumpAndSettle();
    expect(find.byType(TextField), findsOneWidget);

    // 在内容区向右拖，手势目标是内部的 TabBarView（听书 → 播客）。
    final gesture = await tester.startGesture(const Offset(80, 420));
    for (var i = 0; i < 6; i++) {
      await gesture.moveBy(const Offset(40, 0));
      await tester.pump(const Duration(milliseconds: 16));
    }
    // 外层插件页不该跟着位移：相邻歌单页的二级页签不能出现在视口里。
    final peek = find.text('收藏的歌手/专辑').hitTestable();
    expect(peek, findsNothing, reason: '播客页横滑时外层歌单页被带出来了');
    await gesture.up();
    await tester.pumpAndSettle();
    expect(find.byType(TextField), findsNothing);
    expect(find.text('听书'), findsOneWidget);
  });

  testWidgets('四个一级标签快速连点：播客高亮与播客内容永远一致，不串歌单', (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 760));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final api = _NestedSource();
    final player = PlayerController(api);
    final auth = AuthController(api);
    addTearDown(player.dispose);
    addTearDown(auth.dispose);

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          Provider<MusicSource>.value(value: api),
          ChangeNotifierProvider<PlayerController>.value(value: player),
          ChangeNotifierProvider<AuthController>.value(value: auth),
        ],
        child: MaterialApp(home: Scaffold(body: PluginPage(source: api))),
      ),
    );
    await tester.pumpAndSettle();

    Future<void> tapTab(String label, {bool settle = true}) async {
      await tester.tap(find.descendant(
        of: find.byType(PageTabs),
        matching: find.text(label),
      ));
      if (settle) {
        await tester.pumpAndSettle();
      } else {
        await tester.pump();
      }
    }

    TextStyle tabStyle(String label) => tester
        .widget<Text>(find.descendant(
          of: find.byType(PageTabs),
          matching: find.text(label),
        ))
        .style!;

    // 先切到歌单，再切播客：必须立即显示播客页的二级页签，绝不显示歌单内容。
    await tapTab('歌单');
    expect(find.text('收藏的歌手/专辑').hitTestable(), findsOneWidget);
    await tapTab('播客');
    expect(tabStyle('播客').fontWeight, FontWeight.w700);
    expect(find.text('听书').hitTestable(), findsOneWidget);
    expect(find.text('收藏的歌手/专辑').hitTestable(), findsNothing);

    // 模拟连续快速点四个一级标签（每 10ms 一次，不等动画），最终停在播客。
    for (final label in const ['歌单', '搜索', '发现', '歌单', '播客', '搜索', '播客']) {
      await tapTab(label, settle: false);
      await tester.pump(const Duration(milliseconds: 10));
    }
    await tester.pumpAndSettle();
    expect(tabStyle('播客').fontWeight, FontWeight.w700);
    expect(find.text('听书').hitTestable(), findsOneWidget);
    expect(find.text('收藏的歌手/专辑').hitTestable(), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('带二级页签的一级页签横滑归二级消费，不穿到歌单/搜索', (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 760));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final api = _NestedSource();
    final player = PlayerController(api);
    final auth = AuthController(api);
    addTearDown(player.dispose);
    addTearDown(auth.dispose);

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          Provider<MusicSource>.value(value: api),
          ChangeNotifierProvider<PlayerController>.value(value: player),
          ChangeNotifierProvider<AuthController>.value(value: auth),
        ],
        child: MaterialApp(home: Scaffold(body: PluginPage(source: api))),
      ),
    );
    await tester.pumpAndSettle();

    TextStyle tabStyle(String label) => tester
        .widget<Text>(find.descendant(
          of: find.byType(PageTabs),
          matching: find.text(label),
        ))
        .style!;

    Future<void> swipeHorizontal(
        {required double fromX, required double dx}) async {
      final gesture = await tester.startGesture(Offset(fromX, 420));
      final step = dx / 6;
      for (var i = 0; i < 6; i++) {
        await gesture.moveBy(Offset(step, 0));
        await tester.pump(const Duration(milliseconds: 16));
      }
      await gesture.up();
      await tester.pumpAndSettle();
    }

    // 发现页（无二级页签）向左滑 → 歌单。
    await swipeHorizontal(fromX: 320, dx: -240);
    expect(tabStyle('歌单').fontWeight, FontWeight.w700);

    // 歌单未登录没有二级 TabBarView：向左滑直接 → 播客。
    await swipeHorizontal(fromX: 320, dx: -240);
    expect(tabStyle('播客').fontWeight, FontWeight.w700);
    expect(find.text('听书').hitTestable(), findsOneWidget);

    // 播客页第 1 个二级「播客」向左滑：先被二级消费，切到「听书」，大标签不动。
    await swipeHorizontal(fromX: 320, dx: -240);
    expect(tabStyle('播客').fontWeight, FontWeight.w700);
    expect(find.byType(TextField).hitTestable(), findsOneWidget);

    // 「听书」不是最后一页：再向左滑先切第三个二级「我的听书」，大标签仍不动。
    await swipeHorizontal(fromX: 320, dx: -240);
    expect(tabStyle('播客').fontWeight, FontWeight.w700);
    expect(find.text('登录后查看我的听书').hitTestable(), findsOneWidget);

    // 再向左滑切第四个二级「我的播客」，大标签仍不动。
    await swipeHorizontal(fromX: 320, dx: -240);
    expect(tabStyle('播客').fontWeight, FontWeight.w700);
    expect(find.text('登录后查看订阅的播客').hitTestable(), findsOneWidget);

    // 二级「我的播客」已是最后一页，再向左滑：留在播客，绝不切到下一个大标签「搜索」。
    await swipeHorizontal(fromX: 320, dx: -240);
    expect(tabStyle('播客').fontWeight, FontWeight.w700);
    expect(find.text('登录后查看订阅的播客').hitTestable(), findsOneWidget);
    expect(tabStyle('搜索').fontWeight, isNot(FontWeight.w700));

    // 点击顶部「搜索」切走，再在搜索页向右滑回播客；播客保留在最后一个二级「我的播客」。
    await tester.tap(find.descendant(
      of: find.byType(PageTabs),
      matching: find.text('搜索'),
    ));
    await tester.pumpAndSettle();
    expect(tabStyle('搜索').fontWeight, FontWeight.w700);
    await swipeHorizontal(fromX: 70, dx: 240);
    expect(tabStyle('播客').fontWeight, FontWeight.w700);
    expect(find.text('登录后查看订阅的播客').hitTestable(), findsOneWidget);

    // 从「我的播客」向右滑回「我的听书」，大标签仍不动。
    await swipeHorizontal(fromX: 70, dx: 240);
    expect(tabStyle('播客').fontWeight, FontWeight.w700);
    expect(find.text('登录后查看我的听书').hitTestable(), findsOneWidget);

    // 从「我的听书」向右滑回「听书」，大标签仍不动。
    await swipeHorizontal(fromX: 70, dx: 240);
    expect(tabStyle('播客').fontWeight, FontWeight.w700);
    expect(find.byType(TextField).hitTestable(), findsOneWidget);

    // 从「听书」向右滑回第一个二级「播客」，大标签仍不动。
    await swipeHorizontal(fromX: 70, dx: 240);
    expect(tabStyle('播客').fontWeight, FontWeight.w700);
    expect(find.byType(TextField).hitTestable(), findsNothing);

    // 已在播客页第一个二级「播客」，再向右滑：留在播客，不能滑回上一个一级「歌单」。
    await swipeHorizontal(fromX: 70, dx: 240);
    expect(tabStyle('播客').fontWeight, FontWeight.w700);
    expect(find.text('听书').hitTestable(), findsOneWidget);
    expect(tabStyle('歌单').fontWeight, isNot(FontWeight.w700));
    expect(tester.takeException(), isNull);
  });
}
