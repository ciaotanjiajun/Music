// 2026-12-19 界面一致性修复回归：
// 1. 外观设置切换封面样式即时刷新（ChangeNotifierProvider + 同步 notify）；
// 2. BrandMark 读取主题 primaryContainer / onPrimaryContainer 动态取色；
// 3. 在线搜索页统一使用 PageSearchField / PageEmptyState，空态与输入清除行为正常。

import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:music/src/framework/source/music_source.dart';
import 'package:music/src/models/models.dart';
import 'package:music/src/services/app_settings.dart';
import 'package:music/src/services/profile_store.dart';
import 'package:music/src/state/auth_controller.dart';
import 'package:music/src/state/player_controller.dart';
import 'package:music/src/theme/brand_color.dart';
import 'package:music/src/ui/brand_mark.dart';
import 'package:music/src/ui/page_chrome.dart';
import 'package:music/src/ui/plugin_page.dart';
import 'package:music/src/ui/search_page.dart';
import 'package:music/src/ui/settings_subpages.dart';
import 'package:music/src/ui/source_image.dart';

class _FakeSource implements MusicSource {
  @override
  bool get hasSession => false;

  @override
  Future<SourcePage<Song>> searchTracks(
    String keyword, {
    int limit = 30,
    int offset = 0,
  }) async {
    if (keyword == '空') return const SourcePage(items: []);
    return SourcePage(items: [
      Song(
        id: 1,
        name: 'Tale of Primavera',
        artists: const ['いきづらい部!'],
        album: 'Spring',
        coverUrl: '',
        durationMs: 240000,
      ),
    ]);
  }

  @override
  bool supports(String capability) => true;

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _SwipeFakeSource extends _FakeSource {
  @override
  String get id => 'swipe-fake';

  @override
  String get displayName => '网易云音乐';

  @override
  bool supports(String capability) =>
      capability == 'recommend' ||
      capability == 'recommend.daily' ||
      capability == 'search';

  @override
  Future<List<Playlist>> hotPlaylists({int limit = 30, int offset = 0}) async =>
      const [];
}

Future<(Color bg, Color fg)> _sample(WidgetTester tester, GlobalKey key) async {
  final result = await tester.runAsync(() async {
    final boundary =
        key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    final image = await boundary.toImage(pixelRatio: 1);
    final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
    Color at(int x, int y) {
      final i = (y * image.width + x) * 4;
      return Color.fromARGB(
        data!.getUint8(i + 3),
        data.getUint8(i),
        data.getUint8(i + 1),
        data.getUint8(i + 2),
      );
    }

    // 新单音符几何：左上圆角内取底色；符干中段（x≈549/1024, y≈450/1024）取前景色。
    final out = (at(32, 6), at(34, 28));
    image.dispose();
    return out;
  });
  return result!;
}

void main() {
  testWidgets('悬浮歌词锁定位置：状态即时通知并持久化', (tester) async {
    final settings = AppSettings.instance;
    await settings.setFloatLocked(false);
    await ProfileStore.instance.flush();
    var notified = 0;
    void listener() => notified++;
    settings.addListener(listener);
    addTearDown(() => settings.removeListener(listener));

    await settings.setFloatLocked(true);
    expect(settings.floatLocked, isTrue);
    expect(notified, greaterThanOrEqualTo(1));

    await settings.setFloatLocked(false);
    await ProfileStore.instance.flush();
    expect(settings.floatLocked, isFalse);
    expect(tester.takeException(), isNull);
  });

  testWidgets('外观设置切换专辑封面样式：点下立即选中，不等异步落盘', (tester) async {
    final settings = AppSettings.instance;
    await settings.setCoverStyle('square');
    await ProfileStore.instance.flush();

    await tester.pumpWidget(
      ChangeNotifierProvider<AppSettings>.value(
        value: settings,
        child: const MaterialApp(home: AppearanceSettingsPage()),
      ),
    );
    await tester.pumpAndSettle();

    TextStyle styleOf(String label) {
      final finder = find.text(label);
      final element = tester.element(finder);
      return DefaultTextStyle.of(element)
          .style
          .merge(tester.widget<Text>(finder).style);
    }

    expect(styleOf('方形').fontWeight, FontWeight.w700);
    expect(styleOf('圆形').fontWeight, FontWeight.w500);

    await tester.tap(find.text('圆形'));
    await tester.pumpAndSettle();

    // 设置值当帧立即切换；官方 TabBar 同步更新选中态与文案。
    expect(settings.coverStyle, 'round');
    final subBar = tester.widget<TabBar>(
      find.descendant(
        of: find.byType(PageSubTabs),
        matching: find.byType(TabBar),
      ),
    );
    expect(subBar.isScrollable, isFalse);
    expect(subBar.tabAlignment, TabAlignment.fill);
    expect((subBar.indicator! as BoxDecoration).borderRadius,
        BorderRadius.circular(14));
    expect(subBar.controller!.index, 1);
    expect(styleOf('圆形').fontWeight, FontWeight.w700);
    expect(styleOf('方形').fontWeight, FontWeight.w500);

    await settings.setCoverStyle('square');
    await ProfileStore.instance.flush();
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('BrandMark 跟随主题 primaryContainer / onPrimaryContainer 取色',
      (tester) async {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(120, 120);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    Future<(Color bg, Color fg)> render(ColorScheme scheme) async {
      final key = GlobalKey();
      await tester.pumpWidget(
        MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: ThemeData(useMaterial3: true, colorScheme: scheme),
          home: Scaffold(
            body: Center(
              child: RepaintBoundary(
                key: key,
                child: BrandMark(size: 64),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      return _sample(tester, key);
    }

    final blue = ColorScheme.fromSeed(seedColor: const Color(0xFF1565C0));
    final green = ColorScheme.fromSeed(seedColor: const Color(0xFF2E7D32));

    final a = await render(blue);
    expect(a.$1, blue.primaryContainer);
    expect(a.$2, blue.onPrimaryContainer);

    final b = await render(green);
    expect(b.$1, green.primaryContainer);
    expect(b.$2, green.onPrimaryContainer);
    expect(a.$1, isNot(b.$1));
  });

  testWidgets('BrandMark 圆形变体使用设置图标灰圆底与主题色音符，默认方形保持原品牌配色', (tester) async {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(120, 120);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    Future<(Color bg, Color fg)> render(
        ColorScheme scheme, BrandMark mark) async {
      final key = GlobalKey();
      await tester.pumpWidget(
        MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: ThemeData(useMaterial3: true, colorScheme: scheme),
          home: Scaffold(
            body: Center(
              child: RepaintBoundary(
                key: key,
                child: mark,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      return _sample(tester, key);
    }

    final scheme = ColorScheme.fromSeed(seedColor: kBrandSeed);
    final circle = await render(scheme, const BrandMark.circle(size: 64));
    expect(circle.$1, scheme.surfaceContainerHighest,
        reason: '圆形 BrandMark 圆底应跟随设置图标的 surfaceContainerHighest');
    expect(circle.$2, scheme.primary,
        reason: '圆形 BrandMark 音符应跟随设置图标的前景色 primary');
    expect(circle.$1, isNot(scheme.primaryContainer));
    expect(circle.$2, isNot(scheme.onPrimaryContainer));

    final square = await render(scheme, const BrandMark(size: 64));
    expect(square.$1, scheme.primaryContainer,
        reason: '其他位置的默认 BrandMark 仍使用原品牌底色');
    expect(square.$2, scheme.onPrimaryContainer,
        reason: '其他位置的默认 BrandMark 仍使用原品牌音符色');
  });

  testWidgets('appIconFallback 随主题 primaryContainer 动态取色并按短边适配',
      (tester) async {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(160, 160);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    Future<(Color bg, Color fg)> render(ColorScheme scheme) async {
      final key = GlobalKey();
      await tester.pumpWidget(
        MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: ThemeData(useMaterial3: true, colorScheme: scheme),
          home: Scaffold(
            body: Center(
              child: RepaintBoundary(
                key: key,
                child: appIconFallback(width: 64, height: 64),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      return _sample(tester, key);
    }

    final blue = ColorScheme.fromSeed(seedColor: const Color(0xFF1565C0));
    final green = ColorScheme.fromSeed(seedColor: const Color(0xFF2E7D32));

    final a = await render(blue);
    expect(a.$1, blue.primaryContainer,
        reason: '空封面回退底色应跟随当前主题的 primaryContainer');
    expect(a.$2, blue.onPrimaryContainer);

    final b = await render(green);
    expect(b.$1, green.primaryContainer);
    expect(b.$2, green.onPrimaryContainer);
    expect(a.$1, isNot(b.$1), reason: '切换主题后回退颜色必须同步刷新');
    expect(find.byType(BrandMark), findsOneWidget);

    // 非方形封面按宽高短边取方形品牌块，不溢出、不保留静态 PNG。
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(child: appIconFallback(width: 80, height: 56)),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.getSize(find.byType(BrandMark)), const Size(56, 56));
    expect(
      find.byWidgetPredicate((w) =>
          w is Image &&
          w.image is AssetImage &&
          (w.image as AssetImage).assetName == 'assets/app_icon.png'),
      findsNothing,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('在线搜索页：共享空态 / 搜索框，输入时高度不跳，清除后回到初始态', (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 760));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final api = _FakeSource();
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

    expect(find.byType(PageEmptyState), findsOneWidget);
    expect(find.text('搜索歌曲'), findsOneWidget);
    expect(find.text('搜索歌曲、歌手'), findsOneWidget);

    final fieldSize = tester.getSize(find.byType(TextField));
    await tester.enterText(find.byType(TextField), 'Primavera');
    await tester.pump();
    // 清除按钮出现不应改变搜索框高度。
    expect(tester.getSize(find.byType(TextField)), fieldSize);
    expect(find.byTooltip('清除'), findsOneWidget);

    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();
    expect(find.text('Tale of Primavera'), findsOneWidget);

    await tester.enterText(find.byType(TextField), '空');
    await tester.pump();
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();
    expect(find.byType(PageEmptyState), findsOneWidget);
    expect(find.text('没有找到相关歌曲'), findsOneWidget);

    await tester.tap(find.byTooltip('清除'));
    await tester.pump();
    expect(find.text('搜索歌曲'), findsOneWidget);
    expect(find.byType(PageEmptyState), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('插件页一级页签：复用二级页签的 TabBarView 横滑过渡', (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 760));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final api = _SwipeFakeSource();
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
        child: MaterialApp(
          home: Scaffold(body: PluginPage(source: api)),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('每日推荐'), findsOneWidget);

    TextStyle tabStyle(String label) {
      final finder = find.descendant(
        of: find.byType(PageTabs),
        matching: find.text(label),
      );
      final element = tester.element(finder);
      return DefaultTextStyle.of(element)
          .style
          .merge(tester.widget<Text>(finder).style);
    }

    expect(tabStyle('发现').fontWeight, FontWeight.w700);
    expect(tabStyle('搜索').fontWeight, FontWeight.w500);

    // 一级页签复用小标签页同款 TabBarView（拖动由底层 Listener 统一协调）。
    expect(find.byType(TabBarView), findsOneWidget);

    await tester.tap(find.descendant(
      of: find.byType(PageTabs),
      matching: find.text('搜索'),
    ));
    await tester.pumpAndSettle();
    expect(find.text('搜索歌曲').hitTestable(), findsOneWidget);
    expect(find.text('每日推荐').hitTestable(), findsNothing);
    expect(tabStyle('搜索').fontWeight, FontWeight.w700);
    expect(tabStyle('发现').fontWeight, FontWeight.w500);

    await tester.tap(find.descendant(
      of: find.byType(PageTabs),
      matching: find.text('发现'),
    ));
    await tester.pumpAndSettle();
    expect(find.text('每日推荐').hitTestable(), findsOneWidget);
    expect(find.text('搜索歌曲').hitTestable(), findsNothing);
    expect(tabStyle('发现').fontWeight, FontWeight.w700);
    expect(tester.takeException(), isNull);
  });
}
