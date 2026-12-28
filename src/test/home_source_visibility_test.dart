import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:music/src/framework/platform/noop_shell.dart';
import 'package:music/src/framework/platform/platform_shell.dart';
import 'package:music/src/framework/plugin/plugin_host.dart';
import 'package:music/src/framework/plugin/plugin_manifest.dart';
import 'package:music/src/framework/source/music_source.dart';
import 'package:music/src/services/app_settings.dart';
import 'package:music/src/state/auth_controller.dart';
import 'package:music/src/state/liked_controller.dart';
import 'package:music/src/state/lyric_controller.dart';
import 'package:music/src/state/monet_controller.dart';
import 'package:music/src/state/player_controller.dart';
import 'package:music/src/state/sleep_timer_controller.dart';
import 'package:music/src/ui/brand_mark.dart';
import 'package:music/src/ui/home_page.dart';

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

PluginEntry _entry(String id, String name) {
  final entry = PluginEntry(PluginManifest(
    id: id,
    name: name,
    version: '1.0.0',
    entry: 'plugin.js',
  ));
  entry.state = PluginState.ready;
  return entry;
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

  Widget build() {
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
      child: const MaterialApp(home: HomePage()),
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

    // 本地页不显示音源胶囊，顶栏只保留「音乐」文字标题和右侧定时入口。
    expect(find.byType(HomeSourceMenuButton), findsNothing);
    expect(find.text('音乐'), findsOneWidget);
    expect(find.byType(SleepTimerButton), findsOneWidget);
    final topBar = find.byKey(const ValueKey('home-top-bar'));
    expect(
      find.descendant(of: topBar, matching: find.byType(BrandMark)),
      findsNothing,
    );
    expect(
      find.descendant(
        of: topBar,
        matching: find.byKey(const ValueKey('home-top-title')),
      ),
      findsOneWidget,
    );
    final brandRect = tester.getRect(find.text('音乐'));
    expect(brandRect.left, closeTo(16, 0.01));
    expect(brandRect.top, greaterThanOrEqualTo(4));

    // 设置页不显示音源胶囊，也不留空白占位。
    await tester.tap(find.text('设置'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    expect(find.byType(HomeSourceMenuButton), findsNothing);
    expect(find.text('音乐'), findsOneWidget);
    expect(find.byType(SleepTimerButton), findsOneWidget);
    expect(
      find.descendant(of: topBar, matching: find.byType(BrandMark)),
      findsNothing,
    );
    expect(
      find.descendant(
        of: topBar,
        matching: find.byKey(const ValueKey('home-top-title')),
      ),
      findsOneWidget,
    );
    expect(tester.getRect(find.text('音乐')).left, closeTo(16, 0.01));

    // 回到本地，点击底部「音源」进入第一个音源页，顶部胶囊出现。
    await tester.tap(find.text('本地'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    expect(find.byType(HomeSourceMenuButton), findsNothing);
    await tester.tap(find.text('音源'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byType(HomeSourceMenuButton), findsOneWidget);
    expect(find.text('网易云音乐'), findsOneWidget);
    expect(find.byType(SleepTimerButton), findsOneWidget);
    // 音源页左上角第一个控件就是音源胶囊，不再有品牌图形或文字占位。
    expect(
      find.descendant(of: topBar, matching: find.byType(BrandMark)),
      findsNothing,
    );
    expect(
      find.descendant(
        of: topBar,
        matching: find.byKey(const ValueKey('home-top-title')),
      ),
      findsNothing,
    );
    expect(
      tester.getRect(find.byType(HomeSourceMenuButton)).left,
      closeTo(16, 0.01),
    );
    expect(tester.takeException(), isNull);

    // 已在音源页时再点底部「音源」弹出音源列表，整行选中高亮且只有一个选中项。
    await tester.tap(find.text('音源'));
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
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('home-source-menu-panel')), findsNothing);
    final updated =
        tester.widget<HomeSourceMenuButton>(find.byType(HomeSourceMenuButton));
    expect(updated.currentKey, other.$1);
    expect(find.text(other.$2), findsOneWidget);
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
    expect(find.text('音乐'), findsOneWidget);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('home-top-bar')),
        matching: find.byType(BrandMark),
      ),
      findsNothing,
    );
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const SizedBox());
    h.dispose();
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
