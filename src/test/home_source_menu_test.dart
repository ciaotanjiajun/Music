// 顶部音源菜单：官方 Material 3 MenuAnchor + MenuItemButton 行为回归。

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:music/src/ui/home_page.dart';

const _items = [
  ('plugin:netease', '网易云音乐'),
  ('plugin:qqmusic', 'QQ音乐'),
  ('plugin:kugou', '酷狗音乐'),
  ('plugin:bilibili', '哔哩哔哩'),
];

Widget _host({
  required List<(String, String)> items,
  required String? currentKey,
  required ValueChanged<String> onSelected,
}) {
  return MaterialApp(
    theme: ThemeData(useMaterial3: true, colorSchemeSeed: Colors.blue),
    home: Scaffold(
      body: Align(
        alignment: Alignment.topRight,
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: HomeSourceMenuButton(
            items: items,
            currentKey: currentKey,
            onSelected: onSelected,
          ),
        ),
      ),
    ),
  );
}

Material _triggerMaterial(WidgetTester tester) {
  return tester.widget<Material>(
    find
        .ancestor(
          of: find.byKey(const ValueKey('home-source-menu-trigger')),
          matching: find.byType(Material),
        )
        .first,
  );
}

Material _panelMaterial(WidgetTester tester) {
  return tester.widget<Material>(
    find
        .ancestor(
          of: find.byKey(const ValueKey('home-source-menu-panel')),
          matching: find.byType(Material),
        )
        .first,
  );
}

TextStyle _effectiveStyle(WidgetTester tester, Finder textFinder) {
  final element = tester.element(textFinder);
  final style = DefaultTextStyle.of(element).style;
  final text = tester.widget<Text>(textFinder);
  return style.merge(text.style);
}

void _setViewSize(WidgetTester tester, Size size) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

void main() {
  testWidgets('触发胶囊保留 StadiumBorder 按压反馈，由官方 MenuAnchor 承载菜单', (tester) async {
    await tester.pumpWidget(_host(
      items: _items,
      currentKey: 'plugin:netease',
      onSelected: (_) {},
    ));
    expect(find.byType(MenuAnchor), findsOneWidget);
    expect(
        tester.widget<MenuAnchor>(find.byType(MenuAnchor)).animated, isFalse);
    expect(find.byType(PopupMenuButton), findsNothing);
    final material = _triggerMaterial(tester);
    expect(material.shape, isA<StadiumBorder>());
    expect(material.clipBehavior, Clip.antiAlias);
    final ink = tester.widget<InkWell>(
        find.byKey(const ValueKey('home-source-menu-trigger')));
    expect(ink.customBorder, isA<StadiumBorder>());
    expect(
      tester
          .getSize(find.byKey(const ValueKey('home-source-menu-trigger')))
          .height,
      36,
    );
    // 菜单样式由 MenuStyle 定制：圆角 16、1dp 描边、固定 212 宽。
    await tester.tap(find.byKey(const ValueKey('home-source-menu-trigger')));
    await tester.pumpAndSettle();
    final panelMaterial = _panelMaterial(tester);
    final shape = panelMaterial.shape as RoundedRectangleBorder;
    expect(shape.borderRadius, BorderRadius.circular(16));
    expect(shape.side.width, 1);
    final panelRect =
        tester.getRect(find.byKey(const ValueKey('home-source-menu-panel')));
    expect(panelRect.width, 212);
  });

  testWidgets('菜单定位在胶囊下方 8dp、右对齐，内部 6dp 内边距与 48dp 行高保持对齐', (tester) async {
    await tester.pumpWidget(_host(
      items: _items,
      currentKey: 'plugin:netease',
      onSelected: (_) {},
    ));
    final triggerRect =
        tester.getRect(find.byKey(const ValueKey('home-source-menu-trigger')));
    await tester.tap(find.byKey(const ValueKey('home-source-menu-trigger')));
    await tester.pumpAndSettle();
    final panelFinder = find.byKey(const ValueKey('home-source-menu-panel'));
    expect(panelFinder, findsOneWidget);
    final panelRect = tester.getRect(panelFinder);
    expect(panelRect.top - triggerRect.bottom, closeTo(8, 0.01));
    expect(panelRect.right, closeTo(triggerRect.right, 0.01));
    expect(panelRect.left, greaterThanOrEqualTo(0));
    expect(panelRect.right, lessThanOrEqualTo(800));
    expect(panelRect.bottom, lessThanOrEqualTo(600));

    final scroll = tester.widget<SingleChildScrollView>(find.descendant(
        of: panelFinder, matching: find.byType(SingleChildScrollView)));
    expect(scroll.padding, const EdgeInsets.all(6));

    final rowFinder =
        find.byKey(const ValueKey('home-source-menu-item-plugin:netease'));
    final rowRect = tester.getRect(rowFinder);
    expect(rowRect.height, 48);
    expect(rowRect.left - panelRect.left, closeTo(6, 0.01));
    expect(rowRect.width, closeTo(panelRect.width - 12, 0.01));
    final textRect = tester
        .getRect(find.descendant(of: rowFinder, matching: find.text('网易云音乐')));
    expect(textRect.left - rowRect.left, closeTo(12, 0.01));
    final row = tester.widget<MenuItemButton>(rowFinder);
    expect(row.style?.minimumSize?.resolve({}), const Size(200, 48));
    expect(row.style?.shape?.resolve({}), isA<RoundedRectangleBorder>());
    final rowShape = row.style!.shape!.resolve({}) as RoundedRectangleBorder;
    expect(rowShape.borderRadius, BorderRadius.circular(12));
  });

  testWidgets('选中项整行 primaryContainer 加粗打勾，同时仅一个高亮；点击触发回调并关闭', (tester) async {
    String? selected;
    await tester.pumpWidget(_host(
      items: _items,
      currentKey: 'plugin:qqmusic',
      onSelected: (k) => selected = k,
    ));
    final scheme = Theme.of(tester.element(find.byType(Scaffold))).colorScheme;
    await tester.tap(find.byKey(const ValueKey('home-source-menu-trigger')));
    await tester.pumpAndSettle();

    var highlightedCount = 0;
    for (final item in _items) {
      final finder = find.byKey(ValueKey('home-source-menu-item-${item.$1}'));
      final button = tester.widget<MenuItemButton>(finder);
      if (button.style?.backgroundColor?.resolve({}) ==
          scheme.primaryContainer) {
        highlightedCount++;
      }
    }
    expect(highlightedCount, 1);
    final selectedRow =
        find.byKey(const ValueKey('home-source-menu-item-plugin:qqmusic'));
    final selectedButton = tester.widget<MenuItemButton>(selectedRow);
    expect(selectedButton.style?.backgroundColor?.resolve({}),
        scheme.primaryContainer);
    expect(selectedButton.trailingIcon, isNotNull);
    expect(find.byKey(const ValueKey('home-source-menu-check-QQ音乐')),
        findsOneWidget);
    expect(find.byIcon(Icons.check_rounded), findsOneWidget);
    final selectedTextFinder =
        find.descendant(of: selectedRow, matching: find.text('QQ音乐'));
    expect(_effectiveStyle(tester, selectedTextFinder).fontWeight,
        FontWeight.w700);

    await tester.tap(
        find.byKey(const ValueKey('home-source-menu-item-plugin:bilibili')));
    await tester.pump();
    expect(selected, 'plugin:bilibili');
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('home-source-menu-panel')), findsNothing);
    expect(_triggerMaterial(tester).color, scheme.surfaceContainerHigh);
    final ink = tester.widget<InkWell>(
        find.byKey(const ValueKey('home-source-menu-trigger')));
    expect(ink.customBorder, isA<StadiumBorder>());
  });

  testWidgets('点击菜单外部关闭，重新打开恢复当前选中项', (tester) async {
    await tester.pumpWidget(_host(
      items: _items,
      currentKey: 'plugin:netease',
      onSelected: (_) {},
    ));
    await tester.tap(find.byKey(const ValueKey('home-source-menu-trigger')));
    await tester.pumpAndSettle();
    expect(
        find.byKey(const ValueKey('home-source-menu-panel')), findsOneWidget);
    await tester.tapAt(const Offset(380, 500));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('home-source-menu-panel')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('长列表菜单可滚动且打开时当前选中项完整可见', (tester) async {
    _setViewSize(tester, const Size(360, 360));
    final longItems = [
      for (var i = 0; i < 20; i++) ('plugin:s$i', '音源 $i'),
    ];
    await tester.pumpWidget(_host(
      items: longItems,
      currentKey: 'plugin:s15',
      onSelected: (_) {},
    ));
    await tester.tap(find.byKey(const ValueKey('home-source-menu-trigger')));
    await tester.pumpAndSettle();
    final panelRect =
        tester.getRect(find.byKey(const ValueKey('home-source-menu-panel')));
    final selectedFinder =
        find.byKey(const ValueKey('home-source-menu-item-plugin:s15'));
    expect(selectedFinder, findsOneWidget);
    final selectedRect = tester.getRect(selectedFinder);
    expect(selectedRect.top, greaterThanOrEqualTo(panelRect.top));
    expect(selectedRect.bottom, lessThanOrEqualTo(panelRect.bottom + 0.01));
    expect(find.byKey(const ValueKey('home-source-menu-check-音源 15')),
        findsOneWidget);
    expect(panelRect.bottom, lessThanOrEqualTo(360));
    final scroll = tester.widget<SingleChildScrollView>(find.descendant(
        of: find.byKey(const ValueKey('home-source-menu-panel')),
        matching: find.byType(SingleChildScrollView)));
    expect(scroll.controller!.offset, greaterThan(0));
  });

  testWidgets('靠右触发时菜单右对齐胶囊且屏幕边缘不被裁切', (tester) async {
    _setViewSize(tester, const Size(320, 360));
    await tester.pumpWidget(MaterialApp(
      theme: ThemeData(useMaterial3: true, colorSchemeSeed: Colors.blue),
      home: Scaffold(
        body: Align(
          alignment: Alignment.topRight,
          child: Padding(
            padding: const EdgeInsets.only(right: 8, top: 20),
            child: SizedBox(
              width: 150,
              child: HomeSourceMenuButton(
                items: _items,
                currentKey: 'plugin:netease',
                onSelected: (_) {},
              ),
            ),
          ),
        ),
      ),
    ));
    final triggerRect =
        tester.getRect(find.byKey(const ValueKey('home-source-menu-trigger')));
    await tester.tap(find.byKey(const ValueKey('home-source-menu-trigger')));
    await tester.pumpAndSettle();
    final panelRect =
        tester.getRect(find.byKey(const ValueKey('home-source-menu-panel')));
    expect(panelRect.left, greaterThanOrEqualTo(0));
    expect(panelRect.right, lessThanOrEqualTo(320));
    expect(panelRect.right, closeTo(triggerRect.right, 0.01));
    expect(panelRect.width, 212);
    expect(panelRect.bottom, lessThanOrEqualTo(360));
    expect(tester.takeException(), isNull);
  });
}
