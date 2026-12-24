import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:music/src/framework/platform/noop_shell.dart';
import 'package:music/src/framework/platform/platform_shell.dart';
import 'package:music/src/framework/plugin/plugin_host.dart';
import 'package:music/src/framework/plugin/plugin_manifest.dart';
import 'package:music/src/framework/plugin/plugin_process.dart';
import 'package:music/src/framework/source/music_source.dart';
import 'package:music/src/framework/source/plugin_music_source.dart';
import 'package:music/src/models/models.dart';
import 'package:music/src/services/app_settings.dart';
import 'package:music/src/state/auth_controller.dart';
import 'package:music/src/state/liked_controller.dart';
import 'package:music/src/state/lyric_controller.dart';
import 'package:music/src/state/monet_controller.dart';
import 'package:music/src/state/player_controller.dart';
import 'package:music/src/state/sleep_timer_controller.dart';
import 'package:music/src/ui/home_page.dart';
import 'package:music/src/ui/local_library_page.dart';
import 'package:music/src/ui/page_chrome.dart';
import 'package:music/src/ui/playlists_page.dart';
import 'package:music/src/ui/plugin_page.dart';

TextStyle _tabStyle(WidgetTester tester, Type tabsType, String label) {
  final text = tester.widget<Text>(find.descendant(
    of: find.byType(tabsType),
    matching: find.text(label),
  ));
  return text.style!;
}

class _PendingPlaylistSource implements MusicSource {
  _PendingPlaylistSource({
    this.capabilities = const {'auth', 'playlist'},
    this.pendingLiked = false,
  });

  final List<Completer<List<Playlist>>> playlistCalls = [];
  final bool pendingLiked;

  @override
  String get id => 'netease';
  @override
  String get displayName => '网易云音乐';
  @override
  String get version => '1.0.0';
  @override
  final Set<String> capabilities;
  @override
  bool get hasSession => true;
  @override
  bool supports(String capability) => capabilities.contains(capability);

  @override
  Future<List<Playlist>> userPlaylists(int uid,
      {int limit = 30, int offset = 0}) {
    final c = Completer<List<Playlist>>();
    playlistCalls.add(c);
    return c.future;
  }

  @override
  Future<List<int>> likedSongIds(int uid) {
    if (pendingLiked) return Completer<List<int>>().future;
    return Future.value(const []);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _PendingPluginProcess implements PluginProcessHandle {
  final List<String> calls = [];
  final List<Completer<Object?>> pending = [];

  Future<Object?> _wait(String method) {
    calls.add(method);
    final c = Completer<Object?>();
    pending.add(c);
    return c.future;
  }

  @override
  Future<Object?> call(
    String method, [
    Map<String, Object?>? params,
    Duration timeout = const Duration(seconds: 30),
  ]) async {
    if (method == 'auth.account') {
      calls.add(method);
      return <String, Object?>{'loggedIn': false};
    }
    return _wait(method);
  }

  void completeAll(Object? value) {
    for (final c in pending) {
      if (!c.isCompleted) c.complete(value);
    }
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

PluginEntry _readyPlugin(PluginMusicSource source) {
  final entry = PluginEntry(PluginManifest(
    id: source.id,
    name: source.displayName,
    version: source.version,
    entry: 'plugin.js',
  ));
  entry.state = PluginState.ready;
  entry.source = source;
  return entry;
}

class _HomeHarness {
  _HomeHarness(this.source) {
    player = PlayerController(source);
    auth = AuthController(source);
    liked = LikedController(source);
    timer = SleepTimerController(player);
    lyric = LyricController(source, player);
    monet = MonetController(player);
  }

  final MusicSource source;
  late final PlayerController player;
  late final AuthController auth;
  late final LikedController liked;
  late final SleepTimerController timer;
  late final LyricController lyric;
  late final MonetController monet;

  Widget build() => MultiProvider(
        providers: [
          Provider<MusicSource>.value(value: source),
          ChangeNotifierProvider<AppSettings>.value(value: AppSettings.instance),
          ChangeNotifierProvider<AuthController>.value(value: auth),
          ChangeNotifierProvider<PlayerController>.value(value: player),
          ChangeNotifierProvider<SleepTimerController>.value(value: timer),
          ChangeNotifierProvider<LyricController>.value(value: lyric),
          ChangeNotifierProvider<MonetController>.value(value: monet),
          ChangeNotifierProvider<LikedController>.value(value: liked),
        ],
        child: const MaterialApp(home: HomePage()),
      );

  void dispose() {
    auth.dispose();
    player.dispose();
    liked.dispose();
    timer.dispose();
    lyric.dispose();
    monet.dispose();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() {
    PlatformShell.debugOverride(NoopShell());
    PluginHost.instance.debugSetReadyEntriesForTest([]);
  });
  tearDown(() {
    PlatformShell.debugOverride(null);
    PluginHost.instance.debugSetReadyEntriesForTest([]);
  });

  testWidgets('PageTabs 点击立即高亮并滑动，父级等待加载重建也不回退',
      (tester) async {
    tester.view.physicalSize = const Size(390, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    var selected = 0;
    Completer<void>? gate;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: StatefulBuilder(
          builder: (context, setState) => Column(
            children: [
              Padding(
                padding: const EdgeInsets.all(16),
                child: PageTabs(
                  labels: const ['发现', '歌单', '播客', '搜索'],
                  selected: selected,
                  onSelected: (i) {
                    final c = Completer<void>();
                    gate = c;
                    setState(() {});
                    c.future.then((_) {
                      if (context.mounted) setState(() => selected = i);
                    });
                  },
                ),
              ),
              Expanded(
                child: gate == null
                    ? const Center(child: Text('初始内容'))
                    : FutureBuilder<void>(
                        future: gate!.future,
                        builder: (context, snap) => snap.connectionState ==
                                ConnectionState.waiting
                            ? const Center(child: CircularProgressIndicator())
                            : const Center(child: Text('目标内容')),
                      ),
              ),
            ],
          ),
        ),
      ),
    ));
    await tester.pump();
    await tester.pump();
    final indicator = find.byKey(const ValueKey('page-tabs-indicator'));
    expect(indicator, findsOneWidget);
    final start = tester.getCenter(indicator);
    final startLeft = tester.widget<AnimatedPositioned>(indicator).left!;

    await tester.tap(find.descendant(
      of: find.byType(PageTabs),
      matching: find.text('播客'),
    ));
    await tester.pump();
    // 一帧内选中态已经是目标页签，滑块目标左边界已切到目标项，父级仍是旧值加载中。
    expect(_tabStyle(tester, PageTabs, '播客').fontWeight, FontWeight.w700);
    expect(_tabStyle(tester, PageTabs, '发现').fontWeight, FontWeight.w500);
    expect(selected, 0);
    expect(tester.widget<AnimatedPositioned>(indicator).left!,
        greaterThan(startLeft + 10));
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 80));
    final mid = tester.getCenter(indicator);
    expect(mid.dx, greaterThan(start.dx + 5), reason: '滑块没有开始向目标滑动');
    await tester.pump(const Duration(milliseconds: 180));
    final end = tester.getCenter(indicator);
    expect(end.dx, greaterThan(mid.dx + 5));

    gate!.complete();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 20));
    expect(selected, 2);
    expect(find.text('目标内容'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(_tabStyle(tester, PageTabs, '播客').fontWeight, FontWeight.w700);
  });

  testWidgets('PageSubTabs 点击立即高亮并滑动，不等父级数据加载完成',
      (tester) async {
    tester.view.physicalSize = const Size(390, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    var selected = 0;
    Completer<void>? gate;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: StatefulBuilder(
          builder: (context, setState) => Column(
            children: [
              Padding(
                padding: const EdgeInsets.all(16),
                child: PageSubTabs(
                  labels: const ['我喜欢的', '创建的歌单', '收藏的歌单', '收藏的歌手/专辑'],
                  selected: selected,
                  onSelected: (i) {
                    final c = Completer<void>();
                    gate = c;
                    setState(() {});
                    c.future.then((_) {
                      if (context.mounted) setState(() => selected = i);
                    });
                  },
                ),
              ),
              Expanded(
                child: gate == null
                    ? const Center(child: Text('二级初始'))
                    : FutureBuilder<void>(
                        future: gate!.future,
                        builder: (context, snap) => snap.connectionState ==
                                ConnectionState.waiting
                            ? const Center(child: CircularProgressIndicator())
                            : const Center(child: Text('二级内容')),
                      ),
              ),
            ],
          ),
        ),
      ),
    ));
    await tester.pump();
    await tester.pump();
    final indicator =
        find.byKey(const ValueKey('page-sub-tabs-indicator'));
    expect(indicator, findsOneWidget);
    final start = tester.getCenter(indicator);
    final startLeft = tester.widget<AnimatedPositioned>(indicator).left!;

    await tester.tap(find.descendant(
      of: find.byType(PageSubTabs),
      matching: find.text('收藏的歌单'),
    ));
    await tester.pump();
    expect(_tabStyle(tester, PageSubTabs, '收藏的歌单').fontWeight,
        FontWeight.w700);
    expect(_tabStyle(tester, PageSubTabs, '我喜欢的').fontWeight,
        FontWeight.w500);
    expect(selected, 0);
    expect(tester.widget<AnimatedPositioned>(indicator).left!,
        greaterThan(startLeft + 10));
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 70));
    final mid = tester.getCenter(indicator);
    expect(mid.dx, greaterThan(start.dx + 5));
    await tester.pump(const Duration(milliseconds: 180));
    expect(tester.getCenter(indicator).dx, greaterThan(mid.dx + 5));

    gate!.complete();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 20));
    expect(selected, 2);
    expect(find.text('二级内容'), findsOneWidget);
  });

  testWidgets('播客页二级标签：接口未完成时滑块与高亮立即切到目标页签',
      (tester) async {
    tester.view.physicalSize = const Size(390, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final api = _PendingPlaylistSource();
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
    await tester.pump(const Duration(milliseconds: 100));
    final indicator =
        find.byKey(const ValueKey('page-sub-tabs-indicator'));
    final start = tester.getCenter(indicator);
    expect(api.playlistCalls.length, greaterThanOrEqualTo(1));

    await tester.tap(find.descendant(
      of: find.byType(PageSubTabs),
      matching: find.text('创建的歌单'),
    ));
    await tester.pump();
    expect(_tabStyle(tester, PageSubTabs, '创建的歌单').fontWeight,
        FontWeight.w700);
    await tester.pump(const Duration(milliseconds: 80));
    expect(tester.getCenter(indicator).dx, greaterThan(start.dx + 5));
    expect(find.byType(CircularProgressIndicator), findsWidgets);

    final target = api.playlistCalls.last;
    target.complete(const [
      Playlist(
        id: 33,
        name: '新歌单标题',
        coverUrl: '',
        trackCount: 2,
        creatorName: '测试账号',
        subscribed: false,
      ),
    ]);
    if (api.playlistCalls.isNotEmpty &&
        !identical(api.playlistCalls.first, target) &&
        !api.playlistCalls.first.isCompleted) {
      api.playlistCalls.first.complete(const []);
    }
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 280));
    expect(find.text('新歌单标题'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(milliseconds: 20));
  });

  testWidgets('PluginPage 一级标签：目标页慢加载时第一帧高亮与滑块目标已切换',
      (tester) async {
    tester.view.physicalSize = const Size(390, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final api = _PendingPlaylistSource(
      capabilities: const {'recommend', 'auth', 'playlist'},
      pendingLiked: true,
    );
    final auth = AuthController(api)
      ..profile = const UserProfile(
          userId: 7, nickname: '测试账号', avatarUrl: '', vipType: 0);
    addTearDown(auth.dispose);
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(body: PluginPage(source: api, auth: auth)),
    ));
    await tester.pump();
    await tester.pumpAndSettle();
    expect(find.byType(PageTabs), findsOneWidget);
    final indicator = find.byKey(const ValueKey('page-tabs-indicator'));
    expect(indicator, findsOneWidget);
    final startLeft = tester.widget<AnimatedPositioned>(indicator).left!;

    await tester.tap(find.descendant(
      of: find.byType(PageTabs),
      matching: find.text('歌单'),
    ));
    await tester.pump();
    // 点击当帧：目标一级页签已高亮，滑块目标位置已切到「歌单」，
    // 目标页内容区只在自己的范围内显示加载指示器。
    expect(_tabStyle(tester, PageTabs, '歌单').fontWeight, FontWeight.w700);
    expect(_tabStyle(tester, PageTabs, '发现').fontWeight, FontWeight.w500);
    expect(tester.widget<AnimatedPositioned>(indicator).left!,
        greaterThan(startLeft + 10));

    await tester.pump(const Duration(milliseconds: 80));
    expect(tester.getCenter(indicator).dx, greaterThan(startLeft + 10));
    expect(find.byType(TabBarView), findsWidgets);
    expect(tester.widget<TabBarView>(find.byType(TabBarView).first).controller!.index,
        1);
    expect(find.byType(PlaylistsPage), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsWidgets);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  });

  testWidgets('本地曲库标签：点击选中态与 PageView 同时立即开始切换',
      (tester) async {
    tester.view.physicalSize = const Size(390, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final api = _PendingPlaylistSource();
    final player = PlayerController(api);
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
    final indicator = find.byKey(const ValueKey('page-tabs-indicator'));
    final start = tester.getCenter(indicator);
    final rootPageView = find.byType(PageView);
    expect(rootPageView, findsOneWidget);
    final controller = tester.widget<PageView>(rootPageView).controller!;
    expect(controller.page, 0);

    await tester.tap(find.descendant(
      of: find.byType(PageTabs),
      matching: find.text('专辑'),
    ));
    await tester.pump();
    expect(_tabStyle(tester, PageTabs, '专辑').fontWeight, FontWeight.w700);
    expect(_tabStyle(tester, PageTabs, '歌曲').fontWeight, FontWeight.w500);
    await tester.pump(const Duration(milliseconds: 60));
    expect(tester.getCenter(indicator).dx, greaterThan(start.dx + 4));
    expect(controller.page, greaterThan(0.05));
    expect(controller.page, lessThan(1));
    await tester.pump(const Duration(milliseconds: 300));
    expect(controller.page, 1);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(milliseconds: 20));
  });

  testWidgets('底部导航：选中指示与 PageView 立即切换，插件页加载不阻塞',
      (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final process = _PendingPluginProcess();
    final plugin = PluginMusicSource(
      manifestId: 'demo',
      displayName: '演示音源',
      version: '1.0.0',
      capabilities: const {'recommend', 'auth'},
      process: process,
    );
    PluginHost.instance.debugSetReadyEntriesForTest([_readyPlugin(plugin)]);
    final h = _HomeHarness(plugin);
    addTearDown(h.dispose);
    await tester.pumpWidget(h.build());
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    expect(find.byType(NavigationBar), findsOneWidget);
    expect(
        tester.widget<NavigationBar>(find.byType(NavigationBar)).selectedIndex,
        0);
    final rootPageView = find.ancestor(
      of: find.byType(LocalLibraryPage),
      matching: find.byType(PageView),
    );
    final controller =
        tester.widget<PageView>(rootPageView.first).controller!;
    expect(controller.page, 0);

    await tester.tap(find.text('音源'));
    await tester.pump();
    // 一帧内底部导航已经高亮音源，目标插件页开始进入视口并显示加载占位。
    expect(
        tester.widget<NavigationBar>(find.byType(NavigationBar)).selectedIndex,
        1);
    await tester.pump(const Duration(milliseconds: 90));
    expect(controller.page, greaterThan(0.05));
    expect(controller.page, lessThan(1));
    expect(find.byType(CircularProgressIndicator), findsWidgets);
    await tester.pump(const Duration(milliseconds: 260));
    expect(controller.page, 1);
    expect(find.text('演示音源'), findsWidgets);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);

    process.completeAll(const [
      {
        'id': 9,
        'name': '最终热门歌单',
        'coverUrl': '',
        'trackCount': 2,
        'creatorName': '测试',
        'subscribed': false,
      },
    ]);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('最终热门歌单'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  });
}