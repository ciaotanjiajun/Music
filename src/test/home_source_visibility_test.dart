import 'dart:math' as math;

import 'package:flutter/foundation.dart';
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
import 'package:music/src/services/app_settings.dart';
import 'package:music/src/state/auth_controller.dart';
import 'package:music/src/state/liked_controller.dart';
import 'package:music/src/state/lyric_controller.dart';
import 'package:music/src/state/monet_controller.dart';
import 'package:music/src/state/player_controller.dart';
import 'package:music/src/state/sleep_timer_controller.dart';
import 'package:music/src/ui/brand_mark.dart';
import 'package:music/src/ui/home_page.dart';
import 'package:music/src/ui/page_chrome.dart';

class _HomeFakeSource implements MusicSource {
  @override
  String get id => 'demo';
  @override
  String get displayName => '演示音源';
  @override
  Set<String> get capabilities => const {};
  @override
  bool get hasSession => false;
  @override
  bool supports(String capability) => false;
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _DummyPluginProcess implements PluginProcessHandle {
  @override
  Future<Object?> call(
    String method, [
    Map<String, Object?>? params,
    Duration timeout = const Duration(seconds: 30),
  ]) async {
    if (method == 'auth.account') return <String, Object?>{'loggedIn': false};
    return <String, Object?>{};
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

PluginEntry _entry(
  String id,
  String name, {
  bool withSource = true,
  bool withAuth = false,
}) {
  final entry = PluginEntry(PluginManifest(
    id: id,
    name: name,
    version: '1.0.0',
    entry: 'plugin.js',
  ));
  entry.state = PluginState.ready;
  if (withSource) {
    entry.source = PluginMusicSource(
      manifestId: id,
      displayName: name,
      version: '1.0.0',
      capabilities: withAuth ? const {'auth'} : const {},
      process: _DummyPluginProcess(),
    );
  }
  return entry;
}

double _pageTitleTop(WidgetTester tester, String title) {
  final titleFinder = find.descendant(
    of: find.byType(PageHeader),
    matching: find.text(title),
  );
  expect(titleFinder, findsOneWidget);
  return tester.getRect(titleFinder).top;
}

class _HomeHarness {
  _HomeHarness() {
    player = PlayerController(source);
    auth = AuthController(source);
    liked = LikedController(source);
    timer = SleepTimerController(player);
    lyric = LyricController(source, player);
    monet = MonetController(player);
  }

  final _HomeFakeSource source = _HomeFakeSource();
  late final PlayerController player;
  late final AuthController auth;
  late final LikedController liked;
  late final SleepTimerController timer;
  late final LyricController lyric;
  late final MonetController monet;

  Widget build({double textScale = 1.0}) {
    return MultiProvider(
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
      child: MaterialApp(
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            textScaler: TextScaler.linear(textScale),
          ),
          child: child!,
        ),
        home: const HomePage(),
      ),
    );
  }

  void dispose() {
    auth.dispose();
    player.dispose();
    liked.dispose();
    timer.dispose();
    lyric.dispose();
    monet.dispose();
  }
}

void _setViewSize(WidgetTester tester, Size size) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

void main() {
  setUp(() {
    PlatformShell.debugOverride(NoopShell());
  });

  tearDown(() {
    PluginHost.instance.debugSetReadyEntriesForTest([]);
  });

  testWidgets('紧凑布局仅插件音源页显示顶部音源胶囊：本地/设置隐藏，从本地点音源可进入', (tester) async {
    _setViewSize(tester, const Size(390, 844));
    PluginHost.instance
        .debugSetReadyEntriesForTest([_entry('netease', '网易云音乐')]);
    final h = _HomeHarness();
    await tester.pumpWidget(h.build());
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));

    // 本地页不显示音源胶囊，顶栏左侧留空，只保留右侧定时入口。
    expect(find.byType(HomeSourceMenuButton), findsNothing);
    expect(find.byKey(const ValueKey('home-top-title')), findsNothing);
    expect(find.byType(SleepTimerButton), findsOneWidget);
    final topBar = find.byKey(const ValueKey('home-top-bar'));
    final bottomNav = find.byKey(const ValueKey('home-bottom-nav'));
    expect(tester.getSize(topBar).height, closeTo(36, 0.01));
    final topBarRect = tester.getRect(topBar);
    expect(topBarRect.left, closeTo(16, 0.01));
    expect(topBarRect.top, closeTo(4, 0.01));
    expect(390 - topBarRect.right, closeTo(8, 0.01));
    expect(tester.widget<Row>(topBar).children.first, isA<Spacer>());
    expect(
      find.descendant(of: topBar, matching: find.text('音乐')),
      findsNothing,
    );
    expect(
      find.descendant(of: topBar, matching: find.byType(BrandMark)),
      findsNothing,
    );
    final localTitleTop = _pageTitleTop(tester, '本地曲库');
    final localTimerRect = tester.getRect(find.byType(SleepTimerButton));

    // 设置页不显示音源胶囊，顶栏左侧同样留空，标题与定时按钮位置与本地页一致。
    await tester.tap(
      find.descendant(of: bottomNav, matching: find.text('设置')),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    expect(find.byType(HomeSourceMenuButton), findsNothing);
    expect(find.byKey(const ValueKey('home-top-title')), findsNothing);
    expect(find.byType(SleepTimerButton), findsOneWidget);
    expect(tester.getSize(topBar).height, closeTo(36, 0.01));
    expect(tester.widget<Row>(topBar).children.first, isA<Spacer>());
    expect(
      find.descendant(of: topBar, matching: find.text('音乐')),
      findsNothing,
    );
    expect(
      find.descendant(of: topBar, matching: find.byType(BrandMark)),
      findsNothing,
    );
    expect(_pageTitleTop(tester, '设置'), closeTo(localTitleTop, 0.01));
    final settingsTimerRect = tester.getRect(find.byType(SleepTimerButton));
    expect(settingsTimerRect.left, closeTo(localTimerRect.left, 0.01));
    expect(settingsTimerRect.top, closeTo(localTimerRect.top, 0.01));

    // 回到本地，点击底部「音源」进入第一个音源页，顶部胶囊出现。
    await tester.tap(
      find.descendant(of: bottomNav, matching: find.text('本地')),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    expect(find.byType(HomeSourceMenuButton), findsNothing);
    await tester.tap(
      find.descendant(of: bottomNav, matching: find.text('音源')),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byType(HomeSourceMenuButton), findsOneWidget);
    expect(find.text('网易云音乐'), findsWidgets);
    expect(find.byType(SleepTimerButton), findsOneWidget);
    // 顶栏保留 36dp 且右侧只放账号与定时；音源胶囊属于插件页，移到
    // 页签栏右侧并与定时按钮右缘（页边距 8dp）对齐，避免右上角堆叠。
    expect(tester.getSize(topBar).height, closeTo(36, 0.01));
    expect(tester.widget<Row>(topBar).children.first, isA<Spacer>());
    expect(
      find.descendant(of: topBar, matching: find.byType(BrandMark)),
      findsNothing,
    );
    expect(
      find.descendant(of: topBar, matching: find.byType(HomeSourceMenuButton)),
      findsNothing,
    );
    expect(find.byKey(const ValueKey('home-top-title')), findsNothing);
    expect(_pageTitleTop(tester, '网易云音乐'), closeTo(localTitleTop, 0.01));
    final sourceRect = tester.getRect(find.byType(HomeSourceMenuButton));
    final pluginTimerRect = tester.getRect(find.byType(SleepTimerButton));
    expect(sourceRect.top, greaterThan(topBarRect.bottom));
    expect(sourceRect.right, closeTo(topBarRect.right, 0.01));
    expect(sourceRect.right, lessThanOrEqualTo(390 - 8));
    expect(sourceRect.height, closeTo(36, 0.01));
    expect(pluginTimerRect.left, closeTo(localTimerRect.left, 0.01));
    expect(pluginTimerRect.top, closeTo(localTimerRect.top, 0.01));
    expect(tester.takeException(), isNull);

    // 已在音源页时再点底部「音源」弹出音源列表，整行选中高亮且只有一个选中项。
    await tester.tap(
      find.descendant(of: bottomNav, matching: find.text('音源')),
    );
    await tester.pumpAndSettle();
    expect(find.text('选择音源'), findsOneWidget);
    final scheme =
        Theme.of(tester.element(find.byType(Scaffold).first)).colorScheme;
    final row = find.byKey(const ValueKey('source-sheet-item-plugin:netease'));
    expect(row, findsOneWidget);
    final rowMaterial = tester.widget<Material>(row);
    expect(rowMaterial.color, scheme.primaryContainer);
    expect(rowMaterial.borderRadius, BorderRadius.circular(12));
    expect(tester.getSize(row).height, 48);
    expect(find.byIcon(Icons.check_rounded), findsOneWidget);

    await tester.tapAt(const Offset(20, 20));
    await tester.pumpAndSettle();
    await tester.pumpWidget(const SizedBox());
    h.dispose();
  });

  testWidgets('顶部胶囊选择另一音源立即更新文案并关闭菜单', (tester) async {
    _setViewSize(tester, const Size(390, 844));
    PluginHost.instance.debugSetReadyEntriesForTest([
      _entry('netease', '网易云音乐'),
      _entry('qqmusic', 'QQ音乐'),
    ]);
    final h = _HomeHarness();
    await tester.pumpWidget(h.build());
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    await tester.tap(find.text('音源'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    final button =
        tester.widget<HomeSourceMenuButton>(find.byType(HomeSourceMenuButton));
    expect(button.items.length, 2);
    final current = button.currentKey!;
    final other = button.items.firstWhere((e) => e.$1 != current);
    expect(find.text('选择音源'), findsNothing);

    await tester.tap(find.byKey(const ValueKey('home-source-menu-trigger')));
    await tester.pumpAndSettle();
    expect(
        find.byKey(const ValueKey('home-source-menu-panel')), findsOneWidget);
    await tester.tap(find.byKey(ValueKey('home-source-menu-item-${other.$1}')));
    await tester.pump();
    // 切换音源第一帧直接显示目标页，不再给整页套 0→1 淡入造成空帧卡顿。
    final rootPageView = find.byType(PageView).first;
    for (final element in find
        .ancestor(of: rootPageView, matching: find.byType(FadeTransition))
        .evaluate()) {
      final fade = element.widget as FadeTransition;
      expect(fade.opacity.value, closeTo(1.0, 0.001));
    }
    final targetIndex = 1 +
        sortPluginEntries(PluginHost.instance.ready)
            .indexWhere((e) => 'plugin:${e.id}' == other.$1);
    final page = tester.widget<PageView>(rootPageView).controller!;
    expect(page.page, targetIndex);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('home-source-menu-panel')), findsNothing);
    final updated =
        tester.widget<HomeSourceMenuButton>(find.byType(HomeSourceMenuButton));
    expect(updated.currentKey, other.$1);
    expect(find.text(other.$2), findsWidgets);
    expect(find.byKey(const ValueKey('home-source-menu-panel')), findsNothing);
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const SizedBox());
    h.dispose();
  });

  testWidgets('没有可用插件时本地/设置不显示胶囊也不占位，点音源提示无可用音源', (tester) async {
    _setViewSize(tester, const Size(390, 844));
    PluginHost.instance.debugSetReadyEntriesForTest([]);
    final h = _HomeHarness();
    await tester.pumpWidget(h.build());
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    expect(find.byType(HomeSourceMenuButton), findsNothing);
    await tester.tap(find.text('音源'));
    await tester.pump();
    expect(find.text('暂无可用音源，请先到设置安装插件'), findsOneWidget);
    expect(find.byType(HomeSourceMenuButton), findsNothing);
    await tester.tap(find.text('设置'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    expect(find.byType(HomeSourceMenuButton), findsNothing);
    expect(find.byKey(const ValueKey('home-top-title')), findsNothing);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('home-top-bar')),
        matching: find.text('音乐'),
      ),
      findsNothing,
    );
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('home-top-bar')),
        matching: find.byType(BrandMark),
      ),
      findsNothing,
    );
    expect(
      tester.getSize(find.byKey(const ValueKey('home-top-bar'))).height,
      closeTo(36, 0.01),
    );
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const SizedBox());
    h.dispose();
  });

  testWidgets('各布局顶栏统一 36dp，本地/设置/音源页标题顶部与定时按钮位置一致', (tester) async {
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final cases =
        <({Size size, TargetPlatform platform, String mode, double left})>[
      (
        size: const Size(390, 844),
        platform: TargetPlatform.android,
        mode: 'compact',
        left: 16
      ),
      (
        size: const Size(873, 393),
        platform: TargetPlatform.android,
        mode: 'rail',
        left: 16
      ),
      (
        size: const Size(760, 640),
        platform: TargetPlatform.windows,
        mode: 'rail',
        left: 28
      ),
      (
        size: const Size(1000, 800),
        platform: TargetPlatform.windows,
        mode: 'sidebar',
        left: 28
      ),
    ];
    for (final c in cases) {
      debugDefaultTargetPlatformOverride = c.platform;
      _setViewSize(tester, c.size);
      PluginHost.instance.debugSetReadyEntriesForTest([
        _entry('bilibili', '哔哩哔哩', withSource: true),
      ]);
      final h = _HomeHarness();
      await tester.pumpWidget(h.build());
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));

      final topBar = find.byKey(const ValueKey('home-top-bar'));
      final contentLeft = switch (c.mode) {
        'rail' => tester.getRect(find.byKey(const ValueKey('home-rail'))).right,
        'sidebar' =>
          tester.getRect(find.byKey(const ValueKey('home-sidebar'))).right,
        _ => 0.0,
      };
      void expectTopBar() {
        final rect = tester.getRect(topBar);
        expect(tester.getSize(topBar).height, closeTo(36, 0.01));
        expect(rect.top, closeTo(4, 0.01));
        expect(rect.left, closeTo(contentLeft + c.left, 0.01));
        expect(c.size.width - rect.right, closeTo(8, 0.01));
        expect(
          find.descendant(of: topBar, matching: find.byType(BrandMark)),
          findsNothing,
        );
        expect(
          find.descendant(of: topBar, matching: find.text('音乐')),
          findsNothing,
        );
        expect(find.byKey(const ValueKey('home-top-title')), findsNothing);
      }

      Future<void> go(String navKey, String compactLabel) async {
        if (c.mode == 'compact') {
          await tester.tap(
            find.descendant(
              of: find.byKey(const ValueKey('home-bottom-nav')),
              matching: find.text(compactLabel),
            ),
          );
        } else {
          final prefix = c.mode == 'sidebar' ? 'side-nav' : 'rail-nav';
          await tester.tap(find.byKey(ValueKey('$prefix-$navKey')));
        }
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
      }

      // 本地曲库页。
      expectTopBar();
      final localTitleTop = _pageTitleTop(tester, '本地曲库');
      final localTimer = tester.getRect(find.byType(SleepTimerButton));
      expect(localTimer.top, greaterThanOrEqualTo(4));
      expect(tester.takeException(), isNull);

      // 设置页。
      await go('settings', '设置');
      expectTopBar();
      expect(_pageTitleTop(tester, '设置'), closeTo(localTitleTop, 0.01));
      final settingsTimer = tester.getRect(find.byType(SleepTimerButton));
      expect(settingsTimer.left, closeTo(localTimer.left, 0.01));
      expect(settingsTimer.top, closeTo(localTimer.top, 0.01));
      expect(tester.takeException(), isNull);

      // 音源页。
      await go('plugin:bilibili', '音源');
      expectTopBar();
      expect(_pageTitleTop(tester, '哔哩哔哩'), closeTo(localTitleTop, 0.01));
      final pluginTimer = tester.getRect(find.byType(SleepTimerButton));
      expect(pluginTimer.left, closeTo(localTimer.left, 0.01));
      expect(pluginTimer.top, closeTo(localTimer.top, 0.01));
      if (c.mode == 'compact') {
        expect(find.byType(HomeSourceMenuButton), findsOneWidget);
        expect(tester.widget<Row>(topBar).children.first, isA<Spacer>());
        expect(
          find.descendant(
              of: topBar, matching: find.byType(HomeSourceMenuButton)),
          findsNothing,
        );
        final sourceRect = tester.getRect(find.byType(HomeSourceMenuButton));
        expect(sourceRect.left, greaterThan(tester.getRect(topBar).left + 16));
        expect(sourceRect.height, closeTo(36, 0.01));
        expect(sourceRect.right, lessThanOrEqualTo(c.size.width - 8 + 0.01));
        expect(sourceRect.right, closeTo(tester.getRect(topBar).right, 0.01));
      } else {
        expect(find.byType(HomeSourceMenuButton), findsNothing);
      }
      expect(tester.takeException(), isNull);

      await tester.pumpWidget(const SizedBox());
      h.dispose();
    }
  });

  testWidgets('紧凑布局窄屏 1.3 倍字体下音源胶囊在右侧限宽省略，账号与定时入口排列稳定', (tester) async {
    for (final width in [320.0, 360.0, 390.0]) {
      _setViewSize(tester, Size(width, 844));
      for (final variant in const [
        (id: 'bilibili', name: '哔哩哔哩', auth: false),
        (id: 'netease', name: '网易云音乐超长名称测试音源', auth: true),
      ]) {
        PluginHost.instance.debugSetReadyEntriesForTest([
          _entry(
            variant.id,
            variant.name,
            withSource: true,
            withAuth: variant.auth,
          ),
        ]);
        final h = _HomeHarness();
        await tester.pumpWidget(h.build(textScale: 1.3));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));

        final topBar = find.byKey(const ValueKey('home-top-bar'));
        final bottomNav = find.byKey(const ValueKey('home-bottom-nav'));
        final localTitleTop = _pageTitleTop(tester, '本地曲库');
        final localTimer = tester.getRect(find.byType(SleepTimerButton));
        expect(tester.widget<Row>(topBar).children.first, isA<Spacer>());
        expect(find.byKey(const ValueKey('home-top-account')), findsNothing);

        await tester.tap(
          find.descendant(of: bottomNav, matching: find.text('设置')),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
        expect(_pageTitleTop(tester, '设置'), closeTo(localTitleTop, 0.01));
        final settingsTimer = tester.getRect(find.byType(SleepTimerButton));
        expect(settingsTimer.left, closeTo(localTimer.left, 0.01));
        expect(settingsTimer.top, closeTo(localTimer.top, 0.01));
        expect(tester.widget<Row>(topBar).children.first, isA<Spacer>());

        await tester.tap(
          find.descendant(of: bottomNav, matching: find.text('音源')),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        expect(find.byType(HomeSourceMenuButton), findsOneWidget);
        expect(tester.getSize(topBar).height, closeTo(36, 0.01));
        expect(tester.widget<Row>(topBar).children.first, isA<Spacer>());
        final topBarRect = tester.getRect(topBar);
        final sourceRect = tester.getRect(find.byType(HomeSourceMenuButton));
        final timerRect = tester.getRect(find.byType(SleepTimerButton));
        expect(
            _pageTitleTop(tester, variant.name), closeTo(localTitleTop, 0.01));
        expect(timerRect.right, closeTo(localTimer.right, 0.01));
        expect(timerRect.top, closeTo(localTimer.top, 0.01));
        expect(sourceRect.height, closeTo(36, 0.01));
        expect(sourceRect.left, greaterThan(topBarRect.left + 16));
        expect(sourceRect.top, greaterThan(topBarRect.bottom));
        expect(
          sourceRect.width,
          lessThanOrEqualTo(math.min(150.0, width * 0.40) + 0.01),
        );
        expect(sourceRect.right, closeTo(width - 8, 0.01));
        expect(timerRect.right, closeTo(width - 8, 0.01));
        expect(
          find.descendant(
              of: topBar, matching: find.byType(HomeSourceMenuButton)),
          findsNothing,
        );
        final sourceText = tester.widget<Text>(
          find.descendant(
            of: find.byType(HomeSourceMenuButton),
            matching: find.text(variant.name),
          ),
        );
        expect(sourceText.maxLines, 1);
        expect(sourceText.overflow, TextOverflow.ellipsis);

        if (variant.auth) {
          final account = find.byKey(const ValueKey('home-top-account'));
          expect(account, findsOneWidget);
          final accountRect = tester.getRect(account);
          expect(accountRect.width, closeTo(36, 0.01));
          expect(accountRect.height, closeTo(36, 0.01));
          expect(accountRect.right, closeTo(timerRect.left - 2, 0.01));
          expect(sourceRect.right, closeTo(timerRect.right, 0.01));
        } else {
          expect(find.byKey(const ValueKey('home-top-account')), findsNothing);
          expect(sourceRect.right, closeTo(timerRect.right, 0.01));
        }

        // 展开菜单不超出屏幕：空间足够时右对齐胶囊，320 窄屏由官方自动避让。
        await tester
            .tap(find.byKey(const ValueKey('home-source-menu-trigger')));
        await tester.pumpAndSettle();
        final triggerRect = tester.getRect(
          find.byKey(const ValueKey('home-source-menu-trigger')),
        );
        final panelRect = tester.getRect(
          find.byKey(const ValueKey('home-source-menu-panel')),
        );
        expect(panelRect.top - triggerRect.bottom, closeTo(8, 0.01));
        expect(panelRect.left, greaterThanOrEqualTo(0));
        expect(panelRect.right, lessThanOrEqualTo(width));
        expect(panelRect.bottom, lessThanOrEqualTo(844));
        if (triggerRect.right - 212 >= 0) {
          expect(panelRect.right, closeTo(triggerRect.right, 0.01));
        }
        await tester.tapAt(const Offset(4, 840));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);

        await tester.pumpWidget(const SizedBox());
        h.dispose();
      }
    }
  });

  testWidgets('宽屏布局始终不显示紧凑顶部音源胶囊', (tester) async {
    _setViewSize(tester, const Size(1000, 800));
    PluginHost.instance
        .debugSetReadyEntriesForTest([_entry('netease', '网易云音乐')]);
    final h = _HomeHarness();
    await tester.pumpWidget(h.build());
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    expect(find.byType(HomeSourceMenuButton), findsNothing);
    await tester.pumpWidget(const SizedBox());
    h.dispose();
  });

  testWidgets('桌面 sidebar 标题仅保留文字、rail 无品牌标和顶部空白占位', (tester) async {
    // 窄 rail：NavigationRail.leading 为空，首个导航项直接从顶部开始。
    _setViewSize(tester, const Size(740, 360));
    PluginHost.instance.debugSetReadyEntriesForTest([]);
    var h = _HomeHarness();
    await tester.pumpWidget(h.build());
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    final rail = find.byKey(const ValueKey('home-rail'));
    expect(rail, findsOneWidget);
    final railWidget = tester.widget<NavigationRail>(
      find.descendant(of: rail, matching: find.byType(NavigationRail)),
    );
    expect(railWidget.leading, isNull);
    expect(
      find.descendant(of: rail, matching: find.byType(BrandMark)),
      findsNothing,
    );
    final firstDestination = tester.getRect(
      find.byKey(const ValueKey('rail-nav-local')),
    );
    expect(
      firstDestination.top,
      lessThan(56),
      reason: 'rail 导航项应从顶部开始，不能保留品牌标空白占位',
    );
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    h.dispose();

    // 桌面 sidebar：leading 只保留「音乐」标题文字，保留原左内边距与行高。
    _setViewSize(tester, const Size(1000, 800));
    h = _HomeHarness();
    await tester.pumpWidget(h.build());
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    final sidebar = find.byKey(const ValueKey('home-sidebar'));
    expect(sidebar, findsOneWidget);
    expect(
      find.descendant(of: sidebar, matching: find.byType(BrandMark)),
      findsNothing,
    );
    final title = find.byKey(const ValueKey('home-sidebar-title'));
    expect(title, findsOneWidget);
    expect(tester.widget<Text>(title).data, '音乐');
    expect(
      tester.getRect(title).left,
      closeTo(tester.getRect(sidebar).left + 20, 0.5),
    );
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    h.dispose();
  });
}
