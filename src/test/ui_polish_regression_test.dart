// 本轮 UI 修复回归：
// 1. 音源菜单 MenuAnchor.animated == false，PopupMenuButton 全部关闭弹出动画；
// 2. PageTabs 自定义胶囊下文字垂直中心回正到指示块中心 ±0.5dp；
// 3. PageSubTabs 使用固定单行等宽圆角胶囊 TabBar，窄屏 / 1.3 倍字体 / 桌面宽屏无溢出；
// 4. PageTabs / PageSubTabs 关闭 InkWell overlay 与水波纹，只保留色块滑动与文字选中态。

import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:music/src/ui/home_page.dart';
import 'package:music/src/ui/page_chrome.dart';
import 'package:music/src/ui/theme.dart';

const _sizes = <Size>[
  Size(320, 640),
  Size(360, 800),
  Size(412, 915),
  Size(1280, 800),
];

const _fiveLabels = [
  '我喜欢的',
  '创建的歌单',
  '收藏的歌单',
  '收藏的歌手',
  '收藏的专辑',
];

List<ThemeData> get _themes => [
      AppTheme.light(),
      AppTheme.dark(),
      AppTheme.light(
        dynamicScheme: ColorScheme.fromSeed(
          seedColor: const Color(0xFF8B5CF6),
          brightness: Brightness.light,
        ),
      ),
      AppTheme.dark(
        dynamicScheme: ColorScheme.fromSeed(
          seedColor: const Color(0xFF8B5CF6),
          brightness: Brightness.dark,
        ),
      ),
    ];

Widget _wrap({
  required ThemeData theme,
  required Widget child,
  double textScale = 1.3,
}) {
  return MaterialApp(
    debugShowCheckedModeBanner: false,
    theme: theme,
    builder: (context, node) => MediaQuery(
      data: MediaQuery.of(context).copyWith(
        textScaler: TextScaler.linear(textScale),
        disableAnimations: true,
      ),
      child: node!,
    ),
    home: Scaffold(body: child),
  );
}

void _setView(WidgetTester tester, Size size) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
}

void _resetView(WidgetTester tester) {
  tester.view.resetPhysicalSize();
  tester.view.resetDevicePixelRatio();
}

const _allOverlayStates = <Set<WidgetState>>[
  <WidgetState>{},
  {WidgetState.pressed},
  {WidgetState.hovered},
  {WidgetState.focused},
  {WidgetState.selected},
  {WidgetState.disabled},
  {
    WidgetState.pressed,
    WidgetState.hovered,
    WidgetState.focused,
    WidgetState.selected,
  },
];

/// 断言页签的 TabBarTheme、TabBar 与每个标签内部 InkWell 都不再绘制
/// 按压高亮、悬停覆盖、聚焦亮块或水波纹。
void _expectTransparentTabInk(
  WidgetTester tester,
  Finder scope, {
  required int tabCount,
}) {
  final barFinder = find.descendant(of: scope, matching: find.byType(TabBar));
  final bar = tester.widget<TabBar>(barFinder);
  expect(bar.splashFactory, same(NoSplash.splashFactory));
  expect(bar.overlayColor, isNotNull);
  for (final states in _allOverlayStates) {
    expect(
      bar.overlayColor!.resolve(states),
      Colors.transparent,
      reason: 'TabBar.overlayColor 在 $states 下必须全透明',
    );
  }
  final themeFinder =
      find.descendant(of: scope, matching: find.byType(TabBarTheme));
  expect(themeFinder, findsOneWidget);
  final theme = tester.widget<TabBarTheme>(themeFinder);
  expect(theme.data.overlayColor, isNotNull);
  for (final states in _allOverlayStates) {
    expect(
      theme.data.overlayColor!.resolve(states),
      Colors.transparent,
      reason: 'TabBarThemeData.overlayColor 在 $states 下必须全透明',
    );
  }
  final inks = tester
      .widgetList<InkWell>(
        find.descendant(of: barFinder, matching: find.byType(InkWell)),
      )
      .toList();
  expect(inks.length, tabCount);
  for (final ink in inks) {
    expect(ink.splashFactory, same(NoSplash.splashFactory));
    expect(ink.overlayColor, isNotNull);
    for (final states in _allOverlayStates) {
      expect(
        ink.overlayColor!.resolve(states),
        Colors.transparent,
        reason: '标签 InkWell.overlayColor 在 $states 下必须全透明',
      );
    }
  }
}

void main() {
  testWidgets('音源菜单 MenuAnchor 关闭动画，点击后直接出现并保留定位与关闭', (tester) async {
    String? selected;
    await tester.pumpWidget(_wrap(
      theme: AppTheme.light(),
      child: Center(
        child: HomeSourceMenuButton(
          items: const [('a', '音源甲'), ('b', '音源乙')],
          currentKey: 'a',
          onSelected: (key) => selected = key,
        ),
      ),
    ));
    final anchor = tester.widget<MenuAnchor>(find.byType(MenuAnchor));
    expect(anchor.animated, isFalse);
    final trigger = find.byKey(const ValueKey('home-source-menu-trigger'));
    final triggerRect = tester.getRect(trigger);
    await tester.tap(trigger);
    await tester.pump();
    final panel = find.byKey(const ValueKey('home-source-menu-panel'));
    expect(panel, findsOneWidget);
    final panelRect = tester.getRect(panel);
    expect(panelRect.top - triggerRect.bottom, closeTo(8, 0.01));
    expect(panelRect.right, closeTo(triggerRect.right, 0.01));
    expect(panelRect.left, greaterThanOrEqualTo(0));

    await tester.tap(find.byKey(const ValueKey('home-source-menu-item-b')));
    await tester.pump();
    expect(selected, 'b');
    expect(panel, findsNothing);
    expect(tester.takeException(), isNull);
  });

  test('仓库内 PopupMenuButton / showMenu 全部显式关闭弹出动画', () {
    var total = 0;
    var showMenuTotal = 0;
    var noAnimation = 0;
    final dir = Directory('lib/src/ui');
    for (final entity in dir.listSync()) {
      if (entity is! File || !entity.path.endsWith('.dart')) continue;
      final source = entity.readAsStringSync();
      total += RegExp(r'PopupMenuButton<[^>]+>\(').allMatches(source).length;
      showMenuTotal += RegExp(r'\bshowMenu<[^>]+>\(').allMatches(source).length;
      noAnimation += RegExp(
        r'popUpAnimationStyle:\s*AnimationStyle\.noAnimation\b',
      ).allMatches(source).length;
    }
    expect(total, 7);
    expect(showMenuTotal, 1);
    expect(noAnimation, total + showMenuTotal);
  });

  testWidgets('PageTabs 在 320/360/412dp 与桌面宽屏、浅深色、莫奈开关、1.3 倍字体下文字垂直居中',
      (tester) async {
    addTearDown(() => _resetView(tester));
    for (final theme in _themes) {
      for (final size in _sizes) {
        for (final compact in const [false, true]) {
          _setView(tester, size);
          final labels = compact
              ? const ['歌曲', '专辑', '歌手', '播放列表', '文件夹', '排行榜']
              : const ['发现', '歌单', '播客', '搜索'];
          await tester.pumpWidget(_wrap(
            theme: theme,
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Align(
                alignment: Alignment.topLeft,
                child: SizedBox(
                  width: size.width - 32,
                  child: PageTabs(
                    labels: labels,
                    selected: 1,
                    compact: compact,
                    onSelected: (_) {},
                  ),
                ),
              ),
            ),
          ));
          await tester.pump();

          final barFinder = find.descendant(
            of: find.byType(PageTabs),
            matching: find.byType(TabBar),
          );
          final bar = tester.widget<TabBar>(barFinder);
          _expectTransparentTabInk(tester, find.byType(PageTabs),
              tabCount: labels.length);
          expect(bar.indicatorWeight, 0);
          expect(bar.indicatorPadding, EdgeInsets.zero);
          expect(bar.indicatorSize, TabBarIndicatorSize.tab);
          expect(bar.indicator, isA<BoxDecoration>());
          final expectedRadius = compact ? 14.0 : 18.0;
          expect(
            (bar.indicator! as BoxDecoration).borderRadius,
            BorderRadius.circular(expectedRadius),
          );
          final barRect = tester.getRect(barFinder);
          final expectedHeight = compact ? 32.0 : 38.0;
          expect(barRect.height, closeTo(expectedHeight, 0.01));

          // indicatorSize.tab + indicatorPadding.zero 时，胶囊指示块铺满整条
          // TabBar 高度，指示块中心就是 barRect 的垂直中心。
          final label = compact ? '专辑' : '歌单';
          final textFinder = find.descendant(
            of: find.byType(PageTabs),
            matching: find.text(label),
          );
          expect(textFinder, findsOneWidget);
          final textRect = tester.getRect(textFinder);
          expect(
            (textRect.center.dy - barRect.center.dy).abs(),
            lessThanOrEqualTo(0.5),
            reason: '$theme ${size.width.toInt()}dp compact=$compact '
                '「$label」文字中心 ${textRect.center.dy} 与指示块中心 '
                '${barRect.center.dy} 偏差超过 0.5dp',
          );
          expect(textRect.top, greaterThanOrEqualTo(barRect.top - 0.5));
          expect(textRect.bottom, lessThanOrEqualTo(barRect.bottom + 0.5));
          final paragraph = tester.renderObject<RenderParagraph>(textFinder);
          expect(paragraph.didExceedMaxLines, isFalse);
          expect(tester.takeException(), isNull);
          await tester.pumpWidget(const SizedBox());
        }
      }
    }
  });

  testWidgets('PageSubTabs 固定单行圆角胶囊 TabBar 在 320/360/412dp、桌面宽屏、1.3 倍字体下无溢出',
      (tester) async {
    addTearDown(() => _resetView(tester));
    for (final theme in _themes) {
      for (final size in _sizes) {
        for (final textScale in const [1.0, 1.3]) {
          _setView(tester, size);
          var selected = 0;
          await tester.pumpWidget(_wrap(
            theme: theme,
            textScale: textScale,
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Align(
                alignment: Alignment.topLeft,
                child: SizedBox(
                  width: size.width - 32,
                  child: StatefulBuilder(
                    builder: (context, setState) => PageSubTabs(
                      labels: _fiveLabels,
                      selected: selected,
                      onSelected: (i) => setState(() => selected = i),
                    ),
                  ),
                ),
              ),
            ),
          ));
          await tester.pump();

          final subFinder = find.byType(PageSubTabs);
          final barFinder = find.descendant(
            of: subFinder,
            matching: find.byType(TabBar),
          );
          final bar = tester.widget<TabBar>(barFinder);
          _expectTransparentTabInk(tester, subFinder,
              tabCount: _fiveLabels.length);
          expect(bar.isScrollable, isFalse);
          expect(bar.tabAlignment, TabAlignment.fill);
          expect(bar.indicatorWeight, 0);
          expect(bar.indicatorPadding, EdgeInsets.zero);
          expect(bar.indicatorSize, TabBarIndicatorSize.tab);
          expect(bar.indicatorAnimation, TabIndicatorAnimation.linear);
          expect(bar.dividerColor, Colors.transparent);
          expect(bar.dividerHeight, 0);
          final indicator = bar.indicator! as BoxDecoration;
          expect(indicator.color, theme.colorScheme.secondaryContainer);
          expect(indicator.borderRadius, BorderRadius.circular(14));
          expect(bar.labelStyle?.color, theme.colorScheme.onSecondaryContainer);
          expect(bar.labelStyle?.fontWeight, FontWeight.w700);
          expect(bar.labelStyle?.fontSize, 12.5);
          expect(bar.unselectedLabelStyle?.color,
              theme.colorScheme.onSurfaceVariant);
          expect(bar.unselectedLabelStyle?.fontWeight, FontWeight.w500);
          expect(bar.unselectedLabelStyle?.fontSize, 12.5);
          expect(
            find.descendant(of: subFinder, matching: find.byType(Scrollable)),
            findsNothing,
          );
          expect(
            find.descendant(
              of: subFinder,
              matching: find.byWidgetPredicate(
                (w) => w is SegmentedButton<int>,
              ),
            ),
            findsNothing,
          );

          final barRect = tester.getRect(barFinder);
          expect(barRect.height, 32);
          final sectionWidth = barRect.width / _fiveLabels.length;
          final initialRects = <Rect>[];
          for (var i = 0; i < _fiveLabels.length; i++) {
            final label = _fiveLabels[i];
            final textFinder = find.descendant(
              of: subFinder,
              matching: find.text(label),
            );
            expect(textFinder, findsOneWidget);
            expect(textFinder.hitTestable(), findsOneWidget,
                reason: '$theme ${size.width.toInt()}dp x$textScale '
                    '「$label」被裁切或不可点击');
            final textWidget = tester.widget<Text>(textFinder);
            expect(textWidget.maxLines, 1);
            expect(textWidget.softWrap, isFalse);
            final paragraph = tester.renderObject<RenderParagraph>(textFinder);
            expect(paragraph.didExceedMaxLines, isFalse);
            final textRect = tester.getRect(textFinder);
            final sectionLeft = barRect.left + sectionWidth * i;
            final sectionRight = sectionLeft + sectionWidth;
            expect(textRect.left, greaterThanOrEqualTo(sectionLeft - 0.5));
            expect(textRect.right, lessThanOrEqualTo(sectionRight + 0.5));
            expect((textRect.center.dy - barRect.center.dy).abs(),
                lessThanOrEqualTo(0.5),
                reason: '$theme ${size.width.toInt()}dp x$textScale '
                    '「$label」文字垂直未居中');
            final keyedRect = tester.getRect(
              find.byKey(ValueKey('page-sub-tab-$i')),
            );
            expect(
              keyedRect.center.dx,
              closeTo(sectionLeft + sectionWidth / 2, 0.5),
              reason: '$theme ${size.width.toInt()}dp x$textScale '
                  '「$label」未落在等宽分段中心',
            );
            initialRects.add(keyedRect);
          }
          expect(tester.takeException(), isNull,
              reason: '$theme ${size.width.toInt()}dp x$textScale 不得溢出');

          await tester.tap(find.descendant(
            of: subFinder,
            matching: find.text('收藏的专辑'),
          ));
          await tester.pumpAndSettle();
          expect(bar.controller!.index, 4);
          for (var i = 0; i < _fiveLabels.length; i++) {
            expect(
              tester.getRect(find.byKey(ValueKey('page-sub-tab-$i'))),
              initialRects[i],
              reason: '切换后页签「${_fiveLabels[i]}」位置或宽度发生变化',
            );
          }
          expect(tester.takeException(), isNull);
          await tester.pumpWidget(const SizedBox());
        }
      }
    }
  });

  testWidgets('设置页悬浮歌词样式与专辑封面方形圆形小切换在 320dp 1.3 倍字体下不溢出', (tester) async {
    _setView(tester, const Size(320, 640));
    addTearDown(() => _resetView(tester));
    var cover = 0;
    var floatStyle = 0;
    await tester.pumpWidget(_wrap(
      theme: AppTheme.light(),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            PageSubTabs(
              labels: const ['简约单行', '双行歌词', '大字醒目'],
              selected: floatStyle,
              onSelected: (i) => floatStyle = i,
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                const Expanded(child: Text('专辑封面')),
                StatefulBuilder(
                  builder: (context, setState) => PageSubTabs(
                    labels: const ['方形', '圆形'],
                    selected: cover,
                    onSelected: (i) => setState(() => cover = i),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    ));
    await tester.pump();

    expect(find.text('方形').hitTestable(), findsOneWidget);
    expect(find.text('圆形').hitTestable(), findsOneWidget);
    expect(find.text('大字醒目').hitTestable(), findsOneWidget);
    final tabBars = tester
        .widgetList<TabBar>(find.descendant(
          of: find.byType(PageSubTabs),
          matching: find.byType(TabBar),
        ))
        .toList();
    expect(tabBars.length, 2);
    // Row 内无界宽度场景使用稳定的 120dp 两段等宽宽度。
    final coverBarRect = tester.getRect(find.descendant(
      of: find.byType(PageSubTabs).last,
      matching: find.byType(TabBar),
    ));
    expect(coverBarRect.width, 120);
    expect(coverBarRect.height, 32);

    await tester.tap(find.text('圆形'));
    await tester.pumpAndSettle();
    expect(cover, 1);
    final coverBar = tester.widget<TabBar>(find.descendant(
      of: find.byType(PageSubTabs).last,
      matching: find.byType(TabBar),
    ));
    expect(coverBar.controller!.index, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('PageSubTabs 处理空 labels、外部 selected 同步与 labels 变化重建控制器',
      (tester) async {
    _setView(tester, const Size(360, 640));
    addTearDown(() => _resetView(tester));
    var labels = <String>[];
    var selected = 0;
    late StateSetter rebuild;
    await tester.pumpWidget(_wrap(
      theme: AppTheme.light(),
      child: StatefulBuilder(
        builder: (context, setState) {
          rebuild = setState;
          return PageSubTabs(
            labels: labels,
            selected: selected,
            onSelected: (i) => setState(() => selected = i),
          );
        },
      ),
    ));
    expect(find.byType(TabBar), findsNothing);
    expect(tester.takeException(), isNull);

    rebuild(() => labels = const ['甲', '乙']);
    await tester.pump();
    var bar = tester.widget<TabBar>(find.byType(TabBar));
    expect(bar.controller!.length, 2);
    expect(bar.controller!.index, 0);

    rebuild(() => selected = 1);
    await tester.pumpAndSettle();
    bar = tester.widget<TabBar>(find.byType(TabBar));
    expect(bar.controller!.index, 1);

    rebuild(() {
      labels = const ['一', '二', '三'];
      selected = 2;
    });
    await tester.pumpAndSettle();
    bar = tester.widget<TabBar>(find.byType(TabBar));
    expect(bar.controller!.length, 3);
    expect(bar.controller!.index, 2);
    expect(find.text('三').hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('PageTabs / PageSubTabs 点击、快速连点、长按、悬停与键盘聚焦仅切换选中态',
      (tester) async {
    _setView(tester, const Size(360, 640));
    addTearDown(() => _resetView(tester));
    var top = 0;
    var sub = 0;
    await tester.pumpWidget(_wrap(
      theme: AppTheme.light(),
      textScale: 1.0,
      child: StatefulBuilder(
        builder: (context, setState) => Align(
          alignment: Alignment.topCenter,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              PageTabs(
                labels: const ['发现', '歌单', '播客', '搜索'],
                selected: top,
                onSelected: (i) => setState(() => top = i),
              ),
              PageSubTabs(
                labels: const [
                  '我喜欢的',
                  '创建的歌单',
                  '收藏的歌单',
                  '收藏的歌手',
                  '收藏的专辑',
                ],
                selected: sub,
                onSelected: (i) => setState(() => sub = i),
              ),
            ],
          ),
        ),
      ),
    ));
    await tester.pump();
    _expectTransparentTabInk(tester, find.byType(PageTabs), tabCount: 4);
    _expectTransparentTabInk(tester, find.byType(PageSubTabs), tabCount: 5);

    Finder topText(String label) => find.descendant(
          of: find.byType(PageTabs),
          matching: find.text(label),
        );
    Finder subText(String label) => find.descendant(
          of: find.byType(PageSubTabs),
          matching: find.text(label),
        );

    // 单击选中
    await tester.tap(topText('播客'));
    await tester.tap(subText('收藏的歌单'));
    await tester.pumpAndSettle();
    expect(top, 2);
    expect(sub, 2);

    // 快速连点落到最后目标
    for (final label in const ['搜索', '发现', '歌单']) {
      await tester.tap(topText(label));
      await tester.pump(const Duration(milliseconds: 16));
    }
    for (final label in const ['我喜欢的', '收藏的歌手', '收藏的专辑']) {
      await tester.tap(subText(label));
      await tester.pump(const Duration(milliseconds: 16));
    }
    await tester.pumpAndSettle();
    expect(top, 1);
    expect(sub, 4);
    expect(
      tester
          .widget<TabBar>(find.descendant(
            of: find.byType(PageTabs),
            matching: find.byType(TabBar),
          ))
          .controller!
          .index,
      1,
    );
    expect(
      tester
          .widget<TabBar>(find.descendant(
            of: find.byType(PageSubTabs),
            matching: find.byType(TabBar),
          ))
          .controller!
          .index,
      4,
    );

    // 长按不应触发额外高亮或异常
    await tester.longPress(topText('搜索'));
    await tester.longPress(subText('收藏的歌单'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    // 桌面鼠标悬停
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: tester.getCenter(topText('播客')));
    await tester.pump();
    await mouse.moveTo(tester.getCenter(topText('发现')));
    await tester.pump();
    await mouse.moveTo(tester.getCenter(subText('我喜欢的')));
    await tester.pump();
    await mouse.removePointer();
    await tester.pumpAndSettle();

    // 键盘聚焦
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    final focusContext = FocusManager.instance.primaryFocus?.context;
    expect(focusContext, isNotNull);
    expect(
      find.descendant(
        of: find.byType(PageTabs),
        matching: find.byElementPredicate(
          (element) => identical(element, focusContext),
        ),
      ),
      findsOneWidget,
    );
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    // 交互全程结束后，内部 InkWell 仍全透明且无水波纹。
    _expectTransparentTabInk(tester, find.byType(PageTabs), tabCount: 4);
    _expectTransparentTabInk(tester, find.byType(PageSubTabs), tabCount: 5);
  });

  testWidgets('PageTabs compact 页签条关闭 Ink 后仍可横滑定位', (tester) async {
    _setView(tester, const Size(320, 640));
    addTearDown(() => _resetView(tester));
    await tester.pumpWidget(_wrap(
      theme: AppTheme.light(),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Align(
          alignment: Alignment.topLeft,
          child: SizedBox(
            width: 288,
            child: PageTabs(
              labels: const ['歌曲', '专辑', '歌手', '播放列表', '文件夹', '排行榜'],
              selected: 0,
              compact: true,
              onSelected: (_) {},
            ),
          ),
        ),
      ),
    ));
    await tester.pump();
    _expectTransparentTabInk(tester, find.byType(PageTabs), tabCount: 6);
    final scrollFinder = find
        .descendant(
          of: find.byType(PageTabs),
          matching: find.byType(Scrollable),
        )
        .first;
    final scrollState = tester.state<ScrollableState>(scrollFinder);
    expect(scrollState.position.maxScrollExtent, greaterThan(0));
    await tester.drag(
      find.descendant(
        of: find.byType(PageTabs),
        matching: find.byType(TabBar),
      ),
      const Offset(-120, 0),
    );
    await tester.pumpAndSettle();
    expect(scrollState.position.pixels, greaterThan(0));
    expect(tester.takeException(), isNull);
  });
}
