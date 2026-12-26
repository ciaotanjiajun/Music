import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:music/src/framework/platform/noop_shell.dart';
import 'package:music/src/framework/platform/platform_shell.dart';
import 'package:music/src/framework/source/music_source.dart';
import 'package:music/src/models/models.dart';
import 'package:music/src/state/player_controller.dart';
import 'package:music/src/ui/adaptive.dart';
import 'package:music/src/ui/mini_player.dart';
import 'package:music/src/ui/page_chrome.dart';
import 'package:music/src/ui/theme.dart';

class _DummySource implements MusicSource {
  @override
  String get id => 'demo';
  @override
  String get displayName => '测试源';
  @override
  String get version => '1.0.0';
  @override
  Set<String> get capabilities => const {};
  @override
  bool get hasSession => false;
  @override
  bool supports(String capability) => false;
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

Widget _app(Widget home, {double textScale = 1.0}) {
  return MaterialApp(
    theme: AppTheme.light(),
    builder: (context, child) {
      final base = Theme.of(context);
      final withScale = MediaQuery(
        data: MediaQuery.of(context)
            .copyWith(textScaler: TextScaler.linear(textScale)),
        child: child!,
      );
      return Theme(data: adaptiveThemeData(context, base), child: withScale);
    },
    home: home,
  );
}

void _setSize(WidgetTester tester, Size size) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => PlatformShell.debugOverride(NoopShell()));
  tearDown(() => PlatformShell.debugOverride(null));

  testWidgets('密度 token：手机 390×844 与桌面 1280/1440/1920 分档正确', (tester) async {
    _setSize(tester, const Size(390, 844));
    late AppDensity mobile;
    late ThemeData mobileTheme;
    await tester.pumpWidget(_app(Builder(builder: (context) {
      mobile = AppDensity.of(context);
      mobileTheme = Theme.of(context);
      return const SizedBox();
    })));
    expect(mobile.isDesktop, isFalse);
    expect(mobile.buttonHeight, 48);
    expect(mobile.pageGutter, 16);
    expect(mobile.cardRadius, 24);
    expect(mobile.titleSize, 28);
    expect(mobile.gridGap, 14);
    expect(mobileTheme.filledButtonTheme.style!.minimumSize!.resolve({})!.height,
        52);
    expect(
        (mobileTheme.cardTheme.shape as RoundedRectangleBorder)
            .borderRadius,
        BorderRadius.circular(24));

    for (final size in const [
      Size(1280, 720),
      Size(1440, 900),
      Size(1920, 1080),
      Size(960, 640),
    ]) {
      tester.view.physicalSize = size;
      late AppDensity desktop;
      late ThemeData desktopTheme;
      await tester.pumpWidget(_app(Builder(builder: (context) {
        desktop = AppDensity.of(context);
        desktopTheme = Theme.of(context);
        return const SizedBox();
      })));
      expect(desktop.isDesktop, isTrue, reason: '$size 应走桌面密度');
      expect(desktop.buttonHeight, inInclusiveRange(40, 44));
      expect(desktop.iconButtonSize, inInclusiveRange(36, 40));
      expect(desktop.listRowHeight, inInclusiveRange(52, 56));
      expect(desktop.cardRadius, inInclusiveRange(16, 20));
      expect(desktop.pageGutter, inInclusiveRange(24, 32));
      expect(desktop.titleSize, inInclusiveRange(24, 26));
      expect(desktop.bodySize, inInclusiveRange(13, 14));
      expect(desktop.miniPlayerMaxWidth, lessThanOrEqualTo(720));
      expect(desktopTheme.filledButtonTheme.style!.minimumSize!.resolve({})!.height,
          inInclusiveRange(40, 44));
      expect(desktopTheme.iconButtonTheme.style!.minimumSize!.resolve({})!.height,
          inInclusiveRange(36, 40));
      expect(
          (desktopTheme.cardTheme.shape as RoundedRectangleBorder)
              .borderRadius,
          BorderRadius.circular(desktop.cardRadius));
      expect(desktopTheme.listTileTheme.dense, isTrue);
      expect(
        desktopTheme.listTileTheme.mouseCursor!.resolve({}),
        SystemMouseCursors.click,
      );
      expect(desktopTheme.focusColor, isNotNull);
      expect(desktopTheme.focusColor, isNot(Colors.transparent));
    }
  });

  test('卡片网格列数：手机 2 列，桌面随宽度 2–4 列自适应', () {
    expect(adaptiveGridColumns(390, isDesktop: false), 2);
    expect(adaptiveGridColumns(890, isDesktop: true), 2);
    expect(adaptiveGridColumns(1280, minTileWidth: 380), 3);
    expect(adaptiveGridColumns(1280, minTileWidth: 190), 4);
    expect(adaptiveGridColumns(1920, minTileWidth: 190), 4);
    expect(adaptiveGridColumns(1920, minTileWidth: 700), 2);
  });

  testWidgets('AdaptiveContent 按页面类型限制宽度：阅读 840 / 列表 1320 / 详情 1120', (tester) async {
    _setSize(tester, const Size(1920, 1080));
    Future<double> widthFor(AdaptivePageKind kind, Size size) async {
      tester.view.physicalSize = size;
      await tester.pumpWidget(_app(Scaffold(
        body: AdaptiveContent(
          kind: kind,
          child: const SizedBox(
              key: ValueKey('adaptive-content-box'),
              width: double.infinity,
              height: 24),
        ),
      )));
      return tester.getSize(find.byKey(const ValueKey('adaptive-content-box'))).width;
    }

    expect(await widthFor(AdaptivePageKind.reading, const Size(1920, 1080)),
        lessThanOrEqualTo(840));
    expect(await widthFor(AdaptivePageKind.list, const Size(1920, 1080)),
        lessThanOrEqualTo(1320));
    expect(await widthFor(AdaptivePageKind.detail, const Size(1920, 1080)),
        lessThanOrEqualTo(1120));
    expect(await widthFor(AdaptivePageKind.reading, const Size(390, 844)),
        closeTo(390, 0.01));
  });

  testWidgets('迷你播放器桌面宽度不超过 720，手机不套桌面约束', (tester) async {
    final source = _DummySource();
    final player = PlayerController(source);
    addTearDown(player.dispose);
    const song = Song(
      id: 1,
      name: '迷你播放器宽度测试',
      artists: ['测试歌手'],
      album: '专辑',
      coverUrl: '',
      durationMs: 180000,
    );
    player.queue = const [song];
    player.index = 0;

    for (final size in const [Size(1920, 1080), Size(1280, 720), Size(390, 844)]) {
      _setSize(tester, size);
      await tester.pumpWidget(ChangeNotifierProvider<PlayerController>.value(
        value: player,
        child: _app(const Scaffold(
          body: Align(alignment: Alignment.bottomCenter, child: MiniPlayer()),
        )),
      ));
      await tester.pump();
      final shell = find.byKey(const ValueKey('mini-player-shell'));
      expect(shell, findsOneWidget);
      final width = tester.getSize(shell).width;
      if (size.width >= 900) {
        expect(width, lessThanOrEqualTo(720.01));
        expect(width, greaterThan(360));
      } else {
        expect(width, lessThanOrEqualTo(size.width));
      }
      expect(tester.takeException(), isNull);
    }
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('showAdaptiveSheet：手机底部面板、桌面居中对话框/右侧面板、宽度高度约束与返回值一致',
      (tester) async {
    _setSize(tester, const Size(390, 844));
    String? result;
    Widget host() => Scaffold(
          body: Builder(builder: (context) {
            return Center(
              child: ElevatedButton(
                key: const ValueKey('open-sheet'),
                onPressed: () async {
                  result = await showAdaptiveSheet<String>(
                    context: context,
                    builder: (ctx) => Padding(
                      padding: const EdgeInsets.all(16),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Text('手机面板标题'),
                          const SizedBox(height: 8),
                          ElevatedButton(
                            key: const ValueKey('sheet-return'),
                            onPressed: () => Navigator.of(ctx).pop(
                              AppDensity.of(ctx).isDesktop ? 'desktop-ok' : 'mobile-ok'),
                            child: const Text('返回手机值'),
                          ),
                        ],
                      ),
                    ),
                  );
                },
                child: const Text('打开'),
              ),
            );
          }),
        );

    await tester.pumpWidget(_app(host()));
    await tester.tap(find.byKey(const ValueKey('open-sheet')));
    await tester.pumpAndSettle();
    expect(find.byType(BottomSheet), findsOneWidget);
    expect(find.byKey(const ValueKey('adaptive-sheet-dialog')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('sheet-return')));
    await tester.pumpAndSettle();
    expect(result, 'mobile-ok');

    // 桌面居中对话框：360–520 宽、≤85% 窗高、返回值一致。
    _setSize(tester, const Size(1280, 720));
    result = null;
    await tester.pumpWidget(_app(host()));
    await tester.tap(find.byKey(const ValueKey('open-sheet')));
    await tester.pumpAndSettle();
    expect(find.byType(BottomSheet), findsNothing);
    expect(find.byKey(const ValueKey('adaptive-sheet-dialog')), findsOneWidget);
    final panel = find.byKey(const ValueKey('adaptive-sheet-panel'));
    final rect = tester.getRect(panel);
    expect(rect.width, inInclusiveRange(360, 520));
    expect(rect.height, lessThanOrEqualTo(720 * 0.85 + 1));
    expect(rect.center.dx, closeTo(640, 2));
    await tester.tap(find.byKey(const ValueKey('sheet-return')));
    await tester.pumpAndSettle();
    expect(result, 'desktop-ok');
  });

  testWidgets('showAdaptiveSheet 桌面右侧面板/滚动/Escape 与遮罩关闭', (tester) async {
    _setSize(tester, const Size(1280, 720));
    String? result;
    late BuildContext hostContext;
    await tester.pumpWidget(_app(Scaffold(
      body: Builder(builder: (context) {
        hostContext = context;
        return const SizedBox();
      }),
    )));

    Future<void> open({required bool side, required bool long}) async {
      result = 'unchanged';
      // 忽略未等待返回值的 Future，让测试控制弹层生命周期。
      showAdaptiveSheet<String>(
        context: hostContext,
        desktopSidePanel: side,
        desktopMaxWidth: side ? 480 : 440,
        builder: (ctx) => Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text('桌面面板'),
            ElevatedButton(
              key: const ValueKey('sheet-return'),
              onPressed: () => Navigator.of(ctx).pop('desktop-ok'),
              child: const Text('返回桌面值'),
            ),
            if (long)
              for (var i = 0; i < 28; i++)
                SizedBox(
                  height: 44,
                  child: Center(child: Text('滚动行 $i')),
                ),
          ],
        ),
      ).then((v) => result = v);
      await tester.pumpAndSettle();
    }

    // 居中对话框 + 长内容默认滚动。
    await open(side: false, long: true);
    expect(find.byKey(const ValueKey('adaptive-sheet-dialog')), findsOneWidget);
    expect(find.byKey(const ValueKey('adaptive-sheet-scroll')), findsOneWidget);
    final scrollable = tester.state<ScrollableState>(find
        .descendant(
            of: find.byKey(const ValueKey('adaptive-sheet-scroll')),
            matching: find.byType(Scrollable))
        .first);
    await tester.drag(
        find.byKey(const ValueKey('adaptive-sheet-scroll')), const Offset(0, -360));
    await tester.pumpAndSettle();
    expect(scrollable.position.pixels, greaterThan(0));

    // 返回值一致。
    await tester.drag(
        find.byKey(const ValueKey('adaptive-sheet-scroll')), const Offset(0, 600));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('sheet-return')));
    await tester.pumpAndSettle();
    expect(result, 'desktop-ok');
    expect(find.byKey(const ValueKey('adaptive-sheet-panel')), findsNothing);

    // 右侧面板靠右、宽度 <=520。
    await open(side: true, long: false);
    final sideRect =
        tester.getRect(find.byKey(const ValueKey('adaptive-sheet-panel')));
    expect(sideRect.width, inInclusiveRange(360, 520));
    expect(sideRect.center.dx, greaterThan(1280 / 2));
    expect(sideRect.right, lessThanOrEqualTo(1280));
    expect(sideRect.right, greaterThan(1280 - 60));

    // Escape 关闭并返回 null。
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('adaptive-sheet-panel')), findsNothing);
    expect(result, isNull);

    // 点击遮罩关闭并返回 null。
    await open(side: false, long: false);
    await tester.tapAt(const Offset(8, 8));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('adaptive-sheet-panel')), findsNothing);
    expect(result, isNull);
    expect(tester.takeException(), isNull);
  });

  testWidgets('桌面 hover、手型光标、右键菜单与键盘焦点态；手机端不弹右键菜单', (tester) async {
    _setSize(tester, const Size(1280, 720));
    bool? hovered;
    await tester.pumpWidget(_app(Scaffold(
      body: Column(
        children: [
          AdaptiveHoverRegion(
            builder: (context, hover) {
              hovered = hover;
              return const SizedBox(
                  key: ValueKey('hover-box'), width: 120, height: 48);
            },
          ),
          AdaptiveContextMenuRegion(
            itemsBuilder: (_) => const [
              PopupMenuItem<String>(value: 'copy', child: Text('右键菜单项')),
            ],
            child: const SizedBox(
                key: ValueKey('context-box'), width: 120, height: 48),
          ),
          InkWell(
            key: const ValueKey('focus-target'),
            focusColor: const Color(0x33000000),
            onTap: () {},
            child: const SizedBox(
                width: 120, height: 40, child: Center(child: Text('可聚焦'))),
          ),
          const Tooltip(
            message: '主要操作提示',
            child: IconButton(onPressed: null, icon: Icon(Icons.play_arrow)),
          ),
        ],
      ),
    )));

    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    addTearDown(mouse.removePointer);
    await mouse.moveTo(tester.getCenter(find.byKey(const ValueKey('hover-box'))));
    await tester.pump();
    expect(hovered, isTrue);
    final region = tester.widget<MouseRegion>(
      find
          .descendant(
              of: find.byType(AdaptiveHoverRegion),
              matching: find.byType(MouseRegion))
          .first,
    );
    expect(region.cursor, SystemMouseCursors.click);
    await mouse.moveTo(const Offset(500, 500));
    await tester.pump();
    expect(hovered, isFalse);

    await tester.tap(find.byKey(const ValueKey('context-box')),
        buttons: kSecondaryButton);
    await tester.pumpAndSettle();
    expect(find.text('右键菜单项'), findsOneWidget);
    await tester.tap(find.text('右键菜单项'));
    await tester.pumpAndSettle();
    expect(find.text('右键菜单项'), findsNothing);

    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    expect(FocusManager.instance.primaryFocus, isNotNull);
    expect(
      FocusManager.instance.primaryFocus!.context!
          .findAncestorWidgetOfExactType<InkWell>(),
      isNotNull,
    );

    // tooltip 在鼠标 hover 后显示。
    final tooltipButton = find.byType(IconButton);
    await mouse.moveTo(tester.getCenter(tooltipButton));
    await tester.pump(const Duration(milliseconds: 700));
    expect(find.text('主要操作提示'), findsOneWidget);

    // 手机端右键不会弹出桌面菜单。
    _setSize(tester, const Size(390, 844));
    await tester.pumpWidget(_app(Scaffold(
      body: Center(
        child: AdaptiveContextMenuRegion(
          itemsBuilder: (_) => const [
            PopupMenuItem<String>(value: 'copy', child: Text('手机右键项')),
          ],
          child: const SizedBox(
              key: ValueKey('context-mobile-box'), width: 120, height: 48),
        ),
      ),
    )));
    await tester.tap(find.byKey(const ValueKey('context-mobile-box')),
        buttons: kSecondaryButton);
    await tester.pumpAndSettle();
    expect(find.text('手机右键项'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('960×640 最小窗口与 100%/125%/150% 缩放无 RenderFlex overflow', (tester) async {
    for (final scale in const [1.0, 1.25, 1.5]) {
      _setSize(tester, const Size(960, 640));
      await tester.pumpWidget(_app(
        Scaffold(
          body: Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(24, 12, 24, 8),
                child: PageSubTabs(
                  labels: const ['推荐', '歌单', '播客', '听书', '搜索'],
                  selected: 2,
                  onSelected: (_) {},
                ),
              ),
              Expanded(
                child: AdaptiveContent(
                  kind: AdaptivePageKind.reading,
                  child: ListView(
                    padding: const EdgeInsets.all(24),
                    children: [
                      const Text(
                        '桌面端长标题文字缩放测试：保持单行布局与清晰密度，不出现溢出。',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 25, fontWeight: FontWeight.w800),
                      ),
                      const SizedBox(height: 12),
                      Text(
                        '正文内容在系统缩放 100% / 125% / 150% 下应保持完整、不被裁切。'
                        '这里用较长的一段说明文字验证自动换行与行高。',
                        style: const TextStyle(fontSize: 13.5, height: 1.35),
                      ),
                      const SizedBox(height: 16),
                      Row(
                        children: [
                          Expanded(
                            child: FilledButton(
                              onPressed: () {},
                              child: const Text('主要操作',
                                  maxLines: 1, overflow: TextOverflow.ellipsis),
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: OutlinedButton(
                              onPressed: () {},
                              child: const Text('次要操作',
                                  maxLines: 1, overflow: TextOverflow.ellipsis),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
        textScale: scale,
      ));
      await tester.pump();
      expect(tester.takeException(), isNull, reason: '960×640 @ $scale 不应溢出');
    }
  });
}