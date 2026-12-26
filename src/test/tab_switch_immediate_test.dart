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
import 'package:music/src/ui/podcasts_page.dart';
import 'package:music/src/ui/search_page.dart';
import 'package:music/src/ui/theme.dart' show AppCurve, AppMotion;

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

class _AllTabsPendingSource extends _PendingPlaylistSource {
  _AllTabsPendingSource()
      : super(
          capabilities: const {
            'recommend',
            'auth',
            'playlist',
            'podcast',
            'search',
          },
          pendingLiked: true,
        );

  final Completer<List<Song>> daily = Completer<List<Song>>();
  final Completer<List<Playlist>> hot = Completer<List<Playlist>>();
  final Completer<List<SourcePodcastEpisode>> podcasts =
      Completer<List<SourcePodcastEpisode>>();

  @override
  Future<List<Song>> dailySongs() => daily.future;

  @override
  Future<List<Playlist>> hotPlaylists({int limit = 30, int offset = 0}) =>
      hot.future;

  @override
  Future<List<Playlist>> recommendPlaylists() => hot.future;

  @override
  Future<List<SourcePodcastEpisode>> recommendPodcasts({int limit = 20}) =>
      podcasts.future;

  @override
  Future<List<SourcePodcastEpisode>> recentPodcastVoices(
          {int limit = 50}) async =>
      const [];

  @override
  Future<List<SourcePodcastShow>> subscribedPodcasts(
          {int limit = 30, int offset = 0}) async =>
      const [];

  @override
  Future<SourcePage<SourcePodcastShow>> searchPodcastShows(
    String keyword, {
    int limit = 30,
    int offset = 0,
  }) async =>
      const SourcePage<SourcePodcastShow>(items: []);

  @override
  Future<SourcePage<Playlist>> searchPlaylists(
    String keyword, {
    int limit = 30,
    int offset = 0,
  }) async =>
      const SourcePage<Playlist>(items: []);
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
          ChangeNotifierProvider<AppSettings>.value(
              value: AppSettings.instance),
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

  testWidgets('PageTabs 目标数据未返回时点击当帧高亮切换、滑块平滑到位', (tester) async {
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
    expect(
      find.descendant(
        of: find.byType(PageTabs),
        matching: find.byType(AnimatedPositioned),
      ),
      findsNothing,
      reason: '一级页签滑块与文字也统一由同一个动画进度驱动',
    );
    final targetTab = find.descendant(
      of: find.byType(PageTabs),
      matching: find.text('播客'),
    );
    final startCenter = tester.getCenter(indicator).dx;
    final targetCenter = tester.getCenter(targetTab).dx;
    expect(targetCenter, greaterThan(startCenter + 40));
    final selectedColor = _tabStyle(tester, PageTabs, '发现').color!;
    final idleColor = _tabStyle(tester, PageTabs, '播客').color!;

    await tester.tap(targetTab);
    await tester.pump();
    // 0ms：目标页/加载态当帧已挂载、动画已启动，但不能文字先高亮、
    // 让滑块随后再追过去；滑块与文字都仍在旧状态起点。
    expect(selected, 0);
    expect(tester.binding.transientCallbackCount, greaterThan(0));
    expect(tester.getCenter(indicator).dx, closeTo(startCenter, 0.5));
    expect(_tabStyle(tester, PageTabs, '发现').fontWeight, FontWeight.w700);
    expect(_tabStyle(tester, PageTabs, '播客').fontWeight, FontWeight.w500);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);

    final span = targetCenter - startCenter;
    double rectProgress() =>
        ((tester.getCenter(indicator).dx - startCenter) / span).clamp(0.0, 1.0);
    void expectWeightSync(String label) {
      final p = rectProgress();
      final oldWeight =
          _tabStyle(tester, PageTabs, '发现').fontWeight!.value;
      final newWeight =
          _tabStyle(tester, PageTabs, '播客').fontWeight!.value;
      expect(oldWeight, closeTo(700 - 200 * p, 1.5),
          reason: '$label 旧页签文字高亮必须与滑块进度同步');
      expect(newWeight, closeTo(500 + 200 * p, 1.5),
          reason: '$label 新页签文字高亮必须与滑块进度同步');
      return;
    }

    // 25% / 50% / 75%：滑块处于旧/新之间，文字字重与颜色始终按同一进度插值。
    for (final step in [0.25, 0.5, 0.75]) {
      await tester.pump(const Duration(milliseconds: 60));
      final p = rectProgress();
      expect(p, greaterThan(0.05), reason: '$step 滑块应离开旧页签');
      expect(p, lessThan(0.999), reason: '$step 滑块仍在过渡途中');
      expectWeightSync('${(step * 100).round()}%');
      final oldColor = _tabStyle(tester, PageTabs, '发现').color!;
      final newColor = _tabStyle(tester, PageTabs, '播客').color!;
      if (p < 0.9) {
        expect(oldColor.toARGB32(), isNot(selectedColor.toARGB32()));
        expect(newColor.toARGB32(), isNot(idleColor.toARGB32()));
      }
      expect(tester.binding.transientCallbackCount, greaterThan(0));
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
    }

    // 240ms（1.0）：滑块与文字同时到达目标页签，期间目标数据一直未返回。
    await tester.pump(const Duration(milliseconds: 60));
    final endCenter = tester.getCenter(indicator);
    final finalTargetCenter = tester.getCenter(targetTab);
    expect(endCenter.dx, closeTo(finalTargetCenter.dx, 0.5));
    expect(endCenter.dy, closeTo(finalTargetCenter.dy, 0.5));
    expect(_tabStyle(tester, PageTabs, '播客').fontWeight, FontWeight.w700);
    expect(_tabStyle(tester, PageTabs, '发现').fontWeight, FontWeight.w500);
    expect(_tabStyle(tester, PageTabs, '播客').color!.toARGB32(),
        selectedColor.toARGB32());
    expect(_tabStyle(tester, PageTabs, '发现').color!.toARGB32(),
        idleColor.toARGB32());
    expect(find.byType(CircularProgressIndicator), findsOneWidget);

    gate!.complete();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 20));
    expect(selected, 2);
    expect(find.text('目标内容'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(_tabStyle(tester, PageTabs, '播客').fontWeight, FontWeight.w700);
  });

  testWidgets('PageSubTabs 点击时滑块与文字共用同一动画进度，数据未返回也不延迟到位', (tester) async {
    tester.view.physicalSize = const Size(390, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    const labels = ['我喜欢的', '创建的歌单', '收藏的歌单', '收藏的歌手', '收藏的专辑'];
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
                  labels: labels,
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
    final indicator = find.byKey(const ValueKey('page-sub-tabs-indicator'));
    expect(indicator, findsOneWidget);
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
        matching: find.byType(AnimatedPositioned),
      ),
      findsNothing,
      reason:
          '二级页签滑块与文字必须由同一个 AnimationController 驱动，不能再用独立 AnimatedPositioned',
    );
    Finder tab(String label) => find.descendant(
          of: find.byType(PageSubTabs),
          matching: find.text(label),
        );
    Color colorOf(String label) => _tabStyle(tester, PageSubTabs, label).color!;
    final targetTab = tab('收藏的歌单');
    final startCenter = tester.getCenter(indicator).dx;
    final targetCenter = tester.getCenter(targetTab).dx;
    expect(targetCenter, greaterThan(startCenter + 40));
    final selectedColor = colorOf('我喜欢的');
    final idleColor = colorOf('收藏的歌单');
    expect(selectedColor.toARGB32(), isNot(idleColor.toARGB32()));
    expect(_tabStyle(tester, PageSubTabs, '我喜欢的').fontWeight, FontWeight.w700);
    expect(_tabStyle(tester, PageSubTabs, '收藏的歌单').fontWeight, FontWeight.w500);
    final beforeRects = {
      for (var i = 0; i < labels.length; i++)
        i: tester.getRect(find.byKey(ValueKey('page-sub-tab-$i'))),
    };

    await tester.tap(targetTab);
    await tester.pump();
    // 0ms：滑块仍在起点，旧文字仍高亮、新文字仍未选中，禁止文字先切完再让滑块追。
    expect(_tabStyle(tester, PageSubTabs, '收藏的歌单').fontWeight, FontWeight.w500);
    expect(_tabStyle(tester, PageSubTabs, '我喜欢的').fontWeight, FontWeight.w700);
    expect(colorOf('我喜欢的'), selectedColor);
    expect(colorOf('收藏的歌单'), idleColor);
    expect(selected, 0);
    expect(tester.binding.transientCallbackCount, greaterThan(0));
    expect(tester.getCenter(indicator).dx, closeTo(startCenter, 0.5));
    for (var i = 0; i < labels.length; i++) {
      expect(tester.getRect(find.byKey(ValueKey('page-sub-tab-$i'))),
          beforeRects[i],
          reason: '点击后页签「${labels[i]}」位置或宽度不应改变');
    }
    expect(find.byType(CircularProgressIndicator), findsOneWidget);

    // 120ms（50%）：滑块位于旧/新之间，旧、新文字颜色都处于同一进度插值中。
    await tester.pump(const Duration(milliseconds: 120));
    final midX = tester.getCenter(indicator).dx;
    expect(midX, greaterThan(startCenter + 1));
    expect(midX, lessThan(targetCenter - 1));
    // 用滑块实际进度反推文字字重：两者必须由同一 easing 进度驱动。
    final rectProgress = (midX - startCenter) / (targetCenter - startCenter);
    final oldWeight = _tabStyle(tester, PageSubTabs, '我喜欢的').fontWeight!.value;
    final newWeight = _tabStyle(tester, PageSubTabs, '收藏的歌单').fontWeight!.value;
    expect(rectProgress, greaterThan(0.1));
    expect(rectProgress, lessThan(0.99));
    expect(oldWeight, closeTo(700 - 200 * rectProgress, 1.0));
    expect(newWeight, closeTo(500 + 200 * rectProgress, 1.0));
    expect(oldWeight, greaterThan(500));
    expect(oldWeight, lessThan(700));
    expect(newWeight, greaterThan(500));
    expect(newWeight, lessThan(700));
    expect(colorOf('我喜欢的'), isNot(idleColor));
    expect(colorOf('收藏的歌单'), isNot(selectedColor));
    expect(tester.binding.transientCallbackCount, greaterThan(0));
    expect(find.byType(CircularProgressIndicator), findsOneWidget);

    // 240ms：滑块与文字同时到达目标页签。
    await tester.pump(const Duration(milliseconds: 120));
    final endCenter = tester.getCenter(indicator);
    final finalTargetCenter = tester.getCenter(targetTab);
    expect(endCenter.dx, closeTo(finalTargetCenter.dx, 0.5));
    expect(endCenter.dy, closeTo(finalTargetCenter.dy, 0.5));
    expect(_tabStyle(tester, PageSubTabs, '收藏的歌单').fontWeight, FontWeight.w700);
    expect(_tabStyle(tester, PageSubTabs, '我喜欢的').fontWeight, FontWeight.w500);
    expect(colorOf('收藏的歌单'), selectedColor);
    expect(colorOf('我喜欢的'), idleColor);
    await tester.pump();
    expect(find.byType(CircularProgressIndicator), findsOneWidget);

    gate!.complete();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 20));
    expect(selected, 2);
    expect(find.text('二级内容'), findsOneWidget);
  });

  testWidgets('PageSubTabs 快速连续点击从当前位置继续转向最后目标，不回跳抖动', (tester) async {
    tester.view.physicalSize = const Size(390, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    const labels = ['我喜欢的', '创建的歌单', '收藏的歌单', '收藏的歌手', '收藏的专辑'];
    var selected = 0;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: StatefulBuilder(
          builder: (context, setState) => Padding(
            padding: const EdgeInsets.all(16),
            child: PageSubTabs(
              labels: labels,
              selected: selected,
              onSelected: (i) => setState(() => selected = i),
            ),
          ),
        ),
      ),
    ));
    await tester.pump();
    await tester.pump();
    final indicator = find.byKey(const ValueKey('page-sub-tabs-indicator'));
    Finder tab(String label) => find.descendant(
          of: find.byType(PageSubTabs),
          matching: find.text(label),
        );
    final startX = tester.getCenter(indicator).dx;

    await tester.tap(tab('收藏的歌手'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    final firstMidX = tester.getCenter(indicator).dx;
    expect(firstMidX, greaterThan(startX + 1));
    final oldColorAtRestart = _tabStyle(tester, PageSubTabs, '我喜欢的').color!;

    // 动画进行中改点最后一个页签：新动画必须从当前位置/当前高亮继续，
    // 不能在重启时跳回起点或瞬间完成文字高亮。
    await tester.tap(tab('收藏的专辑'));
    await tester.pump();
    expect(tester.binding.transientCallbackCount, greaterThan(0));
    expect(tester.getCenter(indicator).dx, closeTo(firstMidX, 0.5));
    expect(_tabStyle(tester, PageSubTabs, '收藏的专辑').fontWeight,
        isNot(FontWeight.w700));
    expect(_tabStyle(tester, PageSubTabs, '我喜欢的').fontWeight,
        isNot(FontWeight.w500));
    // 重启动画当帧外观必须与上一帧完全衔接，不能跳变。
    expect(_tabStyle(tester, PageSubTabs, '我喜欢的').color, oldColorAtRestart);

    final targetX = tester.getCenter(tab('收藏的专辑')).dx;
    await tester.pump(const Duration(milliseconds: 120));
    final secondMidX = tester.getCenter(indicator).dx;
    expect(secondMidX, greaterThan(firstMidX + 1));
    expect(secondMidX, lessThan(targetX - 1));

    await tester.pump(const Duration(milliseconds: 120));
    await tester.pump();
    expect(tester.getCenter(indicator).dx, closeTo(targetX, 0.5));
    expect(_tabStyle(tester, PageSubTabs, '收藏的专辑').fontWeight, FontWeight.w700);
    for (final label in labels.where((l) => l != '收藏的专辑')) {
      expect(_tabStyle(tester, PageSubTabs, label).fontWeight, FontWeight.w500);
    }
  });

  testWidgets('PageSubTabs 随 TabBarView 横滑切换时滑块与文字同步过渡', (tester) async {
    tester.view.physicalSize = const Size(390, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final controller = TabController(length: 3, vsync: const TestVSync());
    addTearDown(controller.dispose);
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: AnimatedBuilder(
          animation: controller,
          builder: (context, _) => Column(
            children: [
              Padding(
                padding: const EdgeInsets.all(16),
                child: PageSubTabs(
                  labels: const ['我喜欢的', '创建的歌单', '收藏的歌手'],
                  selected: controller.index,
                  onSelected: (i) => controller.animateTo(
                    i,
                    duration: kPageTabSwitchDuration,
                    curve: AppCurve.decelerate,
                  ),
                ),
              ),
              Expanded(
                child: TabBarView(
                  controller: controller,
                  children: const [
                    Center(child: Text('页一')),
                    Center(child: Text('页二')),
                    Center(child: Text('页三')),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    ));
    await tester.pump();
    await tester.pump();
    final indicator = find.byKey(const ValueKey('page-sub-tabs-indicator'));
    Finder tab(String label) => find.descendant(
          of: find.byType(PageSubTabs),
          matching: find.text(label),
        );
    final startX = tester.getCenter(indicator).dx;
    final targetX = tester.getCenter(tab('创建的歌单')).dx;
    final selectedColor =
        _tabStyle(tester, PageSubTabs, '我喜欢的').color!.toARGB32();
    final idleColor = _tabStyle(tester, PageSubTabs, '创建的歌单').color!.toARGB32();
    expect(selectedColor, isNot(idleColor));

    await tester.drag(find.byType(TabBarView), const Offset(-320, 0));
    await tester.pump();
    var waited = 0;
    while (controller.index == 0 && waited < 600) {
      await tester.pump(const Duration(milliseconds: 16));
      waited += 16;
    }
    expect(controller.index, 1);
    await tester.pump();
    expect(tester.binding.transientCallbackCount, greaterThan(0));
    expect(tester.getCenter(indicator).dx, closeTo(startX, 0.5));
    // 横滑切页后同样不能先亮文字：滑块与文字从旧状态一起出发。
    expect(_tabStyle(tester, PageSubTabs, '创建的歌单').fontWeight, FontWeight.w500);
    expect(_tabStyle(tester, PageSubTabs, '我喜欢的').fontWeight, FontWeight.w700);

    await tester.pump(const Duration(milliseconds: 120));
    final midX = tester.getCenter(indicator).dx;
    expect(midX, greaterThan(startX + 1));
    expect(midX, lessThan(targetX - 1));
    final rectProgress = (midX - startX) / (targetX - startX);
    expect(rectProgress, greaterThan(0.1));
    expect(rectProgress, lessThan(0.99));
    final oldWeight = _tabStyle(tester, PageSubTabs, '我喜欢的').fontWeight!.value;
    final newWeight = _tabStyle(tester, PageSubTabs, '创建的歌单').fontWeight!.value;
    expect(oldWeight, closeTo(700 - 200 * rectProgress, 1.0));
    expect(newWeight, closeTo(500 + 200 * rectProgress, 1.0));
    expect(oldWeight, greaterThan(500));
    expect(oldWeight, lessThan(700));
    expect(newWeight, greaterThan(500));
    expect(newWeight, lessThan(700));
    expect(_tabStyle(tester, PageSubTabs, '创建的歌单').color, isNot(selectedColor));
    expect(_tabStyle(tester, PageSubTabs, '我喜欢的').color, isNot(selectedColor));

    await tester.pump(const Duration(milliseconds: 120));
    await tester.pump();
    expect(controller.index, 1);
    expect(tester.getCenter(indicator).dx, closeTo(targetX, 0.5));
    expect(_tabStyle(tester, PageSubTabs, '创建的歌单').fontWeight, FontWeight.w700);
    expect(_tabStyle(tester, PageSubTabs, '我喜欢的').fontWeight, FontWeight.w500);
    expect(find.text('页二'), findsOneWidget);
  });

  testWidgets('PageSubTabs 首次布局与标签数量变化直接落位，不播放位移动画', (tester) async {
    tester.view.physicalSize = const Size(390, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    var labels = const ['我喜欢的', '创建的歌单', '收藏的歌手'];
    var selected = 1;
    late StateSetter rebuild;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: StatefulBuilder(builder: (context, setState) {
          rebuild = setState;
          return Padding(
            padding: const EdgeInsets.all(16),
            child: PageSubTabs(
              labels: labels,
              selected: selected,
              onSelected: (_) {},
            ),
          );
        }),
      ),
    ));
    await tester.pump();
    await tester.pump();
    final indicator = find.byKey(const ValueKey('page-sub-tabs-indicator'));
    Finder tab(String label) => find.descendant(
          of: find.byType(PageSubTabs),
          matching: find.text(label),
        );
    expect(tester.getCenter(indicator).dx,
        closeTo(tester.getCenter(tab('创建的歌单')).dx, 0.5));
    expect(_tabStyle(tester, PageSubTabs, '创建的歌单').fontWeight, FontWeight.w700);
    expect(tester.binding.transientCallbackCount, 0);

    rebuild(() {
      labels = const ['我喜欢的', '创建的歌单', '收藏的歌手', '收藏的专辑'];
      selected = 2;
    });
    await tester.pump();
    await tester.pump();
    // 结构变化后直接落在新的选中页签，不经过旧页签位置，也没有位移动画。
    expect(tester.getCenter(indicator).dx,
        closeTo(tester.getCenter(tab('收藏的歌手')).dx, 0.5));
    expect(tester.binding.transientCallbackCount, 0);
    expect(_tabStyle(tester, PageSubTabs, '收藏的歌手').fontWeight, FontWeight.w700);
    expect(_tabStyle(tester, PageSubTabs, '创建的歌单').fontWeight, FontWeight.w500);
  });

  testWidgets('PageTabs 快速连点从当前位置平滑转向最后目标，标签数量变化直接定位', (tester) async {
    tester.view.physicalSize = const Size(390, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    var labels = const ['发现', '歌单', '播客', '搜索'];
    var selected = 0;
    late StateSetter setOuter;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: StatefulBuilder(builder: (context, setState) {
          setOuter = setState;
          return Column(
            children: [
              Padding(
                padding: const EdgeInsets.all(16),
                child: PageTabs(
                  labels: labels,
                  selected: selected,
                  onSelected: (i) => setState(() => selected = i),
                ),
              ),
              const Expanded(child: SizedBox()),
            ],
          );
        }),
      ),
    ));
    await tester.pump();
    await tester.pump();
    final indicator = find.byKey(const ValueKey('page-tabs-indicator'));
    expect(indicator, findsOneWidget);
    // 首次布局直接落位，不播放过渡动画。
    expect(tester.getCenter(indicator).dx,
        closeTo(tester.getCenter(find.text('发现')).dx, 0.5));

    Finder tab(String label) =>
        find.descendant(of: find.byType(PageTabs), matching: find.text(label));
    final startX = tester.getCenter(indicator).dx;
    final firstTargetX = tester.getCenter(tab('歌单')).dx;

    await tester.tap(tab('歌单'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    final afterFirst = tester.getCenter(indicator).dx;
    expect(afterFirst, greaterThan(startX + 1));
    expect(afterFirst, lessThan(firstTargetX - 1));

    // 动画中段快速改点更靠右的页签：从当前位置继续向右，不回跳起点。
    await tester.tap(tab('播客'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 40));
    final afterSecond = tester.getCenter(indicator).dx;
    expect(afterSecond, greaterThan(afterFirst));

    await tester.tap(tab('搜索'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    final afterThird = tester.getCenter(indicator).dx;
    expect(afterThird, greaterThan(afterSecond));
    expect(tester.binding.transientCallbackCount, greaterThan(0));

    await tester.pump(const Duration(milliseconds: 240));
    expect(selected, 3);
    expect(tester.getCenter(indicator).dx,
        closeTo(tester.getCenter(tab('搜索')).dx, 0.5));

    // 标签数量变化：直接定位到新的目标页签，不播放位移动画。
    setOuter(() {
      labels = const ['发现', '歌单'];
      selected = 1;
    });
    await tester.pump();
    await tester.pump();
    final newIndicator = find.byKey(const ValueKey('page-tabs-indicator'));
    expect(newIndicator, findsOneWidget);
    expect(tester.getCenter(newIndicator).dx,
        closeTo(tester.getCenter(tab('歌单')).dx, 0.5));
  });

  testWidgets('PageTabs 外部 selected 变化同样平滑过渡', (tester) async {
    tester.view.physicalSize = const Size(390, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    var selected = 0;
    late StateSetter setOuter;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: StatefulBuilder(builder: (context, setState) {
          setOuter = setState;
          return Column(
            children: [
              Padding(
                padding: const EdgeInsets.all(16),
                child: PageTabs(
                  labels: const ['发现', '歌单', '播客', '搜索'],
                  selected: selected,
                  onSelected: (i) => setState(() => selected = i),
                ),
              ),
              const Expanded(child: SizedBox()),
            ],
          );
        }),
      ),
    ));
    await tester.pump();
    await tester.pump();
    final indicator = find.byKey(const ValueKey('page-tabs-indicator'));
    Finder tab(String label) =>
        find.descendant(of: find.byType(PageTabs), matching: find.text(label));
    final startX = tester.getCenter(indicator).dx;
    final targetX = tester.getCenter(tab('播客')).dx;

    setOuter(() => selected = 2);
    await tester.pump();
    // 0ms：外部 selected 变化与点击一样，先启动单一进度动画，
    // 不允许目标文字当帧先完成高亮。
    expect(_tabStyle(tester, PageTabs, '发现').fontWeight, FontWeight.w700);
    expect(_tabStyle(tester, PageTabs, '播客').fontWeight, FontWeight.w500);
    expect(tester.binding.transientCallbackCount, greaterThan(0));
    expect(tester.getCenter(indicator).dx, closeTo(startX, 0.5));
    await tester.pump(const Duration(milliseconds: 60));
    final midX = tester.getCenter(indicator).dx;
    expect(midX, greaterThan(startX + 1));
    expect(midX, lessThan(targetX - 1));
    final p = (midX - startX) / (targetX - startX);
    expect(
      _tabStyle(tester, PageTabs, '发现').fontWeight!.value,
      closeTo(700 - 200 * p, 1.5),
    );
    expect(
      _tabStyle(tester, PageTabs, '播客').fontWeight!.value,
      closeTo(500 + 200 * p, 1.5),
    );
    await tester.pump(const Duration(milliseconds: 180));
    expect(tester.getCenter(indicator).dx,
        closeTo(tester.getCenter(tab('播客')).dx, 0.5));
    expect(_tabStyle(tester, PageTabs, '播客').fontWeight, FontWeight.w700);
    expect(_tabStyle(tester, PageTabs, '发现').fontWeight, FontWeight.w500);
  });

  testWidgets('歌单页二级标签：接口未完成时内容区与高亮立即切到目标页签', (tester) async {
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
    final firstLoad = api.playlistCalls.first;
    firstLoad.complete(const []);
    await tester.pump();
    await tester.pump();
    expect(find.textContaining('未找到我喜欢的歌单'), findsOneWidget);
    expect(find.text('还没有喜欢的歌曲'), findsNothing);
    expect(find.text('重试'), findsOneWidget);
    expect(api.playlistCalls.length, greaterThanOrEqualTo(1));

    await tester.tap(find.descendant(
      of: find.byType(PageSubTabs),
      matching: find.text('创建的歌单'),
    ));
    await tester.pump();
    // 点击当帧：TabController 索引立即切到目标页，内容横向过渡与滑块/
    // 文字高亮动画同时启动；文字不能先于滑块完成高亮。
    expect(_tabStyle(tester, PageSubTabs, '创建的歌单').fontWeight, FontWeight.w500);
    expect(_tabStyle(tester, PageSubTabs, '我喜欢的').fontWeight, FontWeight.w700);
    expect(tester.widget<TabBarView>(find.byType(TabBarView)).controller!.index,
        1);
    expect(tester.binding.transientCallbackCount, greaterThan(0));
    await tester.pump(const Duration(milliseconds: 100));
    // 过渡途中目标页已挂载并显示自己的加载态，旧页面开始滑出。
    expect(find.byType(CircularProgressIndicator), findsWidgets);
    expect(api.playlistCalls.length, greaterThanOrEqualTo(2));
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
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    await tester.pump();
    expect(find.text('新歌单标题'), findsOneWidget);
    expect(find.textContaining('未找到我喜欢的歌单'), findsNothing);
    expect(_tabStyle(tester, PageSubTabs, '创建的歌单').fontWeight, FontWeight.w700);
    expect(_tabStyle(tester, PageSubTabs, '我喜欢的').fontWeight, FontWeight.w500);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(milliseconds: 20));
  });

  testWidgets('PluginPage 一级标签：目标页慢加载时不阻塞高亮与滑块过渡', (tester) async {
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
    await tester.pump();
    expect(find.byType(PageTabs), findsOneWidget);
    final indicator = find.byKey(const ValueKey('page-tabs-indicator'));
    expect(indicator, findsOneWidget);
    expect(kPageTabSwitchDuration, AppMotion.tab);
    final targetTab = find.descendant(
      of: find.byType(PageTabs),
      matching: find.text('歌单'),
    );
    final startX = tester.getCenter(indicator).dx;
    final targetX = tester.getCenter(targetTab).dx;
    expect(targetX, greaterThan(startX + 20));

    await tester.tap(targetTab);
    await tester.pump();
    // 点击当帧：TabController 索引与目标页当帧切换，滑块和文字共用同一进度，
    // 0ms 仍在旧页签状态，不能文字先完成高亮。
    expect(_tabStyle(tester, PageTabs, '发现').fontWeight, FontWeight.w700);
    expect(_tabStyle(tester, PageTabs, '歌单').fontWeight, FontWeight.w500);
    expect(
        tester
            .widget<TabBarView>(find.byType(TabBarView).first)
            .controller!
            .index,
        1);
    expect(tester.binding.transientCallbackCount, greaterThan(0));
    expect(tester.getCenter(indicator).dx, closeTo(startX, 0.5));

    await tester.pump(const Duration(milliseconds: 80));
    final midX = tester.getCenter(indicator).dx;
    expect(midX, greaterThan(startX + 1));
    expect(midX, lessThan(targetX - 1));
    // 过渡途中目标页已构建并只在自己的内容区显示加载态。
    expect(find.byType(PlaylistsPage), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsWidgets);

    await tester.pump(const Duration(milliseconds: 160));
    final endCenter = tester.getCenter(indicator);
    final finalTargetCenter = tester.getCenter(targetTab);
    expect(endCenter.dx, closeTo(finalTargetCenter.dx, 0.5));
    expect(endCenter.dy, closeTo(finalTargetCenter.dy, 0.5));
    expect(_tabStyle(tester, PageTabs, '歌单').fontWeight, FontWeight.w700);
    expect(_tabStyle(tester, PageTabs, '发现').fontWeight, FontWeight.w500);
    expect(find.byType(PlaylistsPage), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsWidgets);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  });

  testWidgets('PluginPage 顶部歌单、播客、搜索快速连点落到最后目标', (tester) async {
    tester.view.physicalSize = const Size(390, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final api = _AllTabsPendingSource();
    final auth = AuthController(api)
      ..profile = const UserProfile(
          userId: 7, nickname: '测试账号', avatarUrl: '', vipType: 0);
    addTearDown(auth.dispose);
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(body: PluginPage(source: api, auth: auth)),
    ));
    await tester.pump();
    await tester.pump();
    expect(find.byType(PageTabs), findsOneWidget);
    final indicator = find.byKey(const ValueKey('page-tabs-indicator'));

    TabBarView outerView() =>
        tester.widget<TabBarView>(find.byType(TabBarView).first);
    Finder tab(String label) => find.descendant(
          of: find.byType(PageTabs),
          matching: find.text(label),
        );

    final startX = tester.getCenter(indicator).dx;
    await tester.tap(tab('歌单'));
    await tester.pump();
    expect(outerView().controller!.index, 1);
    expect(_tabStyle(tester, PageTabs, '发现').fontWeight, FontWeight.w700);
    expect(_tabStyle(tester, PageTabs, '歌单').fontWeight, FontWeight.w500);
    expect(tester.binding.transientCallbackCount, greaterThan(0));
    expect(tester.getCenter(indicator).dx, closeTo(startX, 0.5));
    await tester.pump(const Duration(milliseconds: 80));
    expect(find.byType(PlaylistsPage), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsWidgets);
    final afterFirst = tester.getCenter(indicator).dx;
    expect(afterFirst, greaterThan(startX + 1));

    // 过渡中段继续连点播客，从当前实际位置继续转向，不回跳也不瞬切文字。
    await tester.tap(tab('播客'));
    await tester.pump();
    expect(outerView().controller!.index, 2);
    expect(_tabStyle(tester, PageTabs, '播客').fontWeight, isNot(FontWeight.w700));
    expect(tester.binding.transientCallbackCount, greaterThan(0));
    expect(tester.getCenter(indicator).dx, closeTo(afterFirst, 0.5));
    await tester.pump(const Duration(milliseconds: 80));
    expect(find.byType(PodcastsPage), findsOneWidget);
    expect(find.text('听书'), findsOneWidget);
    final afterSecond = tester.getCenter(indicator).dx;
    expect(afterSecond, greaterThan(afterFirst + 1));

    await tester.tap(tab('搜索'));
    await tester.pump();
    expect(outerView().controller!.index, 3);
    expect(_tabStyle(tester, PageTabs, '搜索').fontWeight, isNot(FontWeight.w700));
    expect(tester.getCenter(indicator).dx, closeTo(afterSecond, 0.5));
    await tester.pump(const Duration(milliseconds: 80));
    expect(find.byType(SearchPage), findsOneWidget);
    expect(find.text('搜索歌曲'), findsOneWidget);
    expect(tester.getCenter(indicator).dx, greaterThan(afterSecond + 1));

    await tester.pump(const Duration(milliseconds: 200));
    expect(outerView().controller!.index, 3);
    expect(tester.getCenter(indicator).dx,
        closeTo(tester.getCenter(tab('搜索')).dx, 0.5));
    expect(_tabStyle(tester, PageTabs, '搜索').fontWeight, FontWeight.w700);
    expect(tester.takeException(), isNull);
    if (!api.daily.isCompleted) api.daily.complete(const []);
    if (!api.hot.isCompleted) api.hot.complete(const []);
    if (!api.podcasts.isCompleted) api.podcasts.complete(const []);
    for (final c in api.playlistCalls) {
      if (!c.isCompleted) c.complete(const []);
    }
    await tester.pump();
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  });

  testWidgets('播客页二级标签与去听书：点击当帧切到听书页', (tester) async {
    tester.view.physicalSize = const Size(390, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final api = _AllTabsPendingSource();
    final auth = AuthController(api)
      ..profile = const UserProfile(
        userId: 7,
        nickname: '测试账号',
        avatarUrl: '',
        vipType: 0,
      );
    final player = PlayerController(api);
    addTearDown(auth.dispose);
    addTearDown(player.dispose);
    await tester.pumpWidget(MultiProvider(
      providers: [
        Provider<MusicSource>.value(value: api),
        ChangeNotifierProvider<AuthController>.value(value: auth),
        ChangeNotifierProvider<PlayerController>.value(value: player),
      ],
      child: const MaterialApp(home: Scaffold(body: PodcastsPage())),
    ));
    await tester.pump();
    await tester.pump();
    TabBarView view() => tester.widget<TabBarView>(find.byType(TabBarView));

    await tester.tap(find.descendant(
      of: find.byType(PageSubTabs),
      matching: find.text('我的听书'),
    ));
    await tester.pump();
    expect(view().controller!.index, 3);
    expect(_tabStyle(tester, PageSubTabs, '我的听书').fontWeight, FontWeight.w500);
    expect(tester.binding.transientCallbackCount, greaterThan(0));
    await tester.pump(const Duration(milliseconds: 260));
    await tester.pump();
    expect(_tabStyle(tester, PageSubTabs, '我的听书').fontWeight, FontWeight.w700);
    expect(find.text('去听书'), findsOneWidget);

    await tester.tap(find.text('去听书'));
    await tester.pump();
    expect(view().controller!.index, 1);
    expect(_tabStyle(tester, PageSubTabs, '听书').fontWeight, FontWeight.w500);
    expect(tester.binding.transientCallbackCount, greaterThan(0));
    await tester.pump(const Duration(milliseconds: 260));
    await tester.pump();
    expect(_tabStyle(tester, PageSubTabs, '听书').fontWeight, FontWeight.w700);
    expect(find.byType(TextField), findsOneWidget);
    expect(tester.takeException(), isNull);
    if (!api.podcasts.isCompleted) api.podcasts.complete(const []);
    await tester.pump();
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  });

  testWidgets('本地曲库标签：点击当帧内容区与 PageView 直接切到目标页', (tester) async {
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
    final rootPageView = find.byType(PageView);
    expect(rootPageView, findsOneWidget);
    final controller = tester.widget<PageView>(rootPageView).controller!;
    expect(controller.page, 0);

    final indicator = find.byKey(const ValueKey('page-tabs-indicator'));
    final startX = tester.getCenter(indicator).dx;
    await tester.tap(find.descendant(
      of: find.byType(PageTabs),
      matching: find.text('专辑'),
    ));
    await tester.pump();
    // 内容区/PageView 当帧切到专辑页，但滑块与文字共用 240ms 同一进度，
    // 0ms 不能先完成文字高亮。
    expect(_tabStyle(tester, PageTabs, '歌曲').fontWeight, FontWeight.w700);
    expect(_tabStyle(tester, PageTabs, '专辑').fontWeight, FontWeight.w500);
    expect(tester.getCenter(indicator).dx, closeTo(startX, 0.5));
    expect(controller.page, 1);
    expect(find.byKey(const ValueKey('local-tab-1')), findsOneWidget);
    expect(tester.binding.transientCallbackCount, greaterThan(0));
    await tester.pump(const Duration(milliseconds: 120));
    final midX = tester.getCenter(indicator).dx;
    final targetX = tester.getCenter(find.descendant(
      of: find.byType(PageTabs),
      matching: find.text('专辑'),
    )).dx;
    expect(midX, greaterThan(startX + 1));
    expect(midX, lessThan(targetX - 1));
    final p = (midX - startX) / (targetX - startX);
    expect(
      _tabStyle(tester, PageTabs, '歌曲').fontWeight!.value,
      closeTo(700 - 200 * p, 1.5),
    );
    expect(
      _tabStyle(tester, PageTabs, '专辑').fontWeight!.value,
      closeTo(500 + 200 * p, 1.5),
    );
    await tester.pump(const Duration(milliseconds: 120));
    await tester.pump();
    expect(tester.getCenter(indicator).dx, closeTo(targetX, 0.5));
    expect(_tabStyle(tester, PageTabs, '专辑').fontWeight, FontWeight.w700);
    expect(_tabStyle(tester, PageTabs, '歌曲').fontWeight, FontWeight.w500);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(milliseconds: 20));
  });

  testWidgets('底部导航：选中指示与 PageView 同帧切换，插件页加载不阻塞', (tester) async {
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
    final controller = tester.widget<PageView>(rootPageView.first).controller!;
    expect(controller.page, 0);

    await tester.tap(find.text('音源'));
    await tester.pump();
    // 一帧内底部导航高亮音源，PageView 已直接跳到插件页，插件只在自己的
    // 内容区显示加载态。
    expect(
        tester.widget<NavigationBar>(find.byType(NavigationBar)).selectedIndex,
        1);
    expect(controller.page, 1);
    expect(find.text('演示音源'), findsWidgets);
    expect(find.byType(CircularProgressIndicator), findsWidgets);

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

  testWidgets('PageTabs / PageSubTabs 按压未选中项不出现灰块，滑块与文字共享单一进度且键盘焦点可达',
      (tester) async {
    tester.view.physicalSize = const Size(390, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final cases = <({
      String name,
      List<String> labels,
      String target,
      Widget Function(
        List<String> labels,
        int selected,
        ValueChanged<int> onSelected,
      ) buildTabs,
    })>[
      (
        name: 'PageTabs',
        labels: const ['发现', '歌单', '播客', '搜索'],
        target: '歌单',
        buildTabs: (labels, selected, onSelected) => PageTabs(
          labels: labels,
          selected: selected,
          onSelected: onSelected,
        ),
      ),
      (
        name: 'PageSubTabs',
        labels: const ['我喜欢的', '创建的歌单', '收藏的歌单'],
        target: '创建的歌单',
        buildTabs: (labels, selected, onSelected) => PageSubTabs(
          labels: labels,
          selected: selected,
          onSelected: onSelected,
        ),
      ),
    ];

    for (final c in cases) {
      var selected = 0;
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: StatefulBuilder(
            builder: (context, setState) => Column(
              children: [
                Padding(
                  padding: const EdgeInsets.all(16),
                  child: c.buildTabs(c.labels, selected, (i) {
                    setState(() => selected = i);
                  }),
                ),
                const Expanded(child: SizedBox.expand()),
              ],
            ),
          ),
        ),
      ));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 16));

      final tabsType =
          c.name == 'PageTabs' ? PageTabs : PageSubTabs;
      final indicatorKey = c.name == 'PageTabs'
          ? const ValueKey('page-tabs-indicator')
          : const ValueKey('page-sub-tabs-indicator');
      final indicator = find.byKey(indicatorKey);
      expect(indicator, findsOneWidget);
      final target = find.descendant(
        of: find.byType(tabsType),
        matching: find.text(c.target),
      );
      expect(target, findsOneWidget);

      // 1) 未选中页签的 InkWell 必须关闭默认按压灰块、splash、highlight、
      // hover 与 focus 覆盖层；普通按钮/列表项的全局 splash 不受影响。
      final inkFinder = find.ancestor(
        of: target,
        matching: find.byType(InkWell),
      );
      expect(inkFinder, findsOneWidget, reason: '${c.name} 页签仍保留 InkWell 点击/焦点');
      final ink = tester.widget<InkWell>(inkFinder);
      expect(identical(ink.splashFactory, NoSplash.splashFactory), isTrue,
          reason: '${c.name} 使用 NoSplash，不产生即时 splash');
      for (final states in [
        {WidgetState.pressed},
        {WidgetState.hovered},
        {WidgetState.focused},
        {WidgetState.pressed, WidgetState.focused},
      ]) {
        final color = ink.overlayColor?.resolve(states);
        expect(color, isNotNull, reason: '${c.name} 应显式声明透明 overlay');
        expect(color!.toARGB32(), 0x00000000,
            reason: '${c.name} $states 不应有即时覆盖层');
      }
      expect(ink.highlightColor?.toARGB32(), 0x00000000);
      expect(ink.splashColor?.toARGB32(), 0x00000000);
      expect(ink.hoverColor?.toARGB32(), 0x00000000);
      expect(ink.canRequestFocus, isTrue,
          reason: '${c.name} 页签必须保持键盘焦点可达');

      final idleStyle = _tabStyle(tester, tabsType, c.target);
      final idleColor = idleStyle.color!.toARGB32();
      expect(idleStyle.fontWeight, FontWeight.w500);
      final startCenter = tester.getCenter(indicator).dx;

      // 2) pointer down 停留在未选中页签：不得出现任何即时视觉变化，
      // 滑块与文字都保持原位/未选中样式，随后抬手才由同一 progress 驱动。
      final gesture = await tester.startGesture(tester.getCenter(target));
      await tester.pump(const Duration(milliseconds: 60));
      expect(tester.getCenter(indicator).dx, closeTo(startCenter, 0.01),
          reason: '${c.name} pointer down 时滑块不应先动');
      final downStyle = _tabStyle(tester, tabsType, c.target);
      expect(downStyle.fontWeight, FontWeight.w500,
          reason: '${c.name} pointer down 时文字不应先高亮');
      expect(downStyle.color!.toARGB32(), idleColor);
      await gesture.up();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 60));

      // 3) 中间帧：滑块进度与文字字重插值使用同一个 progress。
      final targetCenter = tester.getCenter(target).dx;
      final span = targetCenter - startCenter;
      final p = ((tester.getCenter(indicator).dx - startCenter) / span)
          .clamp(0.0, 1.0);
      expect(p, greaterThan(0.05), reason: '${c.name} 点击后动画已启动');
      expect(p, lessThan(0.999), reason: '${c.name} 中间帧仍在过渡');
      final oldWeight = _tabStyle(tester, tabsType, c.labels[0]).fontWeight!.value;
      final newWeight = _tabStyle(tester, tabsType, c.target).fontWeight!.value;
      expect(oldWeight, closeTo(700 - 200 * p, 1.5),
          reason: '${c.name} 旧页签字重必须与滑块同进度');
      expect(newWeight, closeTo(500 + 200 * p, 1.5),
          reason: '${c.name} 新页签字重必须与滑块同进度');
      await tester.pump(const Duration(milliseconds: 240));

      // 4) 键盘焦点可达且有清晰描边焦点态（不依赖灰色填充）。
      Focus.of(tester.element(target)).requestFocus();
      await tester.pump();
      await tester.pump();
      expect(Focus.of(tester.element(target)).hasFocus, isTrue,
          reason: '${c.name} 页签 Focus 节点应可获得焦点');
      final focusRing = find.ancestor(
        of: target,
        matching: find.byWidgetPredicate((w) {
          if (w is! Container) return false;
          final deco = w.foregroundDecoration;
          return deco is BoxDecoration &&
              deco.border != null &&
              deco.border!.top.width > 0;
        }),
      );
      expect(focusRing, findsWidgets,
          reason: '${c.name} 页签键盘焦点应有清晰描边环');
      FocusManager.instance.primaryFocus?.unfocus();
      await tester.pump();
    }
    expect(tester.takeException(), isNull);
  });
}
