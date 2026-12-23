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
  double screenWidth = 400,
  double screenHeight = 600,
  Alignment alignment = Alignment.topLeft,
}) {
  return MaterialApp(
    theme: ThemeData(useMaterial3: true, colorSchemeSeed: Colors.blue),
    home: Scaffold(
      body: Align(
        alignment: alignment,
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

Material _rowMaterial(WidgetTester tester, String id) {
  final row = find.byKey(ValueKey('home-source-menu-item-$id'));
  return tester.widget<Material>(
      find.descendant(of: row, matching: find.byType(Material)).first);
}

Material _triggerMaterial(WidgetTester tester) {
  return tester.widget<Material>(
    find.ancestor(
      of: find.byKey(const ValueKey('home-source-menu-trigger')),
      matching: find.byType(Material),
    ).first,
  );
}

void _setViewSize(WidgetTester tester, Size size) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

void main() {
  testWidgets('胶囊使用 StadiumBorder 裁剪，水波纹 customBorder 同形状', (tester) async {
    await tester.pumpWidget(_host(
      items: _items,
      currentKey: 'plugin:netease',
      onSelected: (_) {},
    ));
    final material = _triggerMaterial(tester);
    expect(material.shape, isA<StadiumBorder>());
    expect(material.clipBehavior, Clip.antiAlias);
    final ink = tester.widget<InkWell>(
        find.byKey(const ValueKey('home-source-menu-trigger')));
    expect(ink.customBorder, isA<StadiumBorder>());
    expect(tester.getSize(find.byKey(const ValueKey('home-source-menu-trigger'))).height, 36);
    expect(find.byType(PopupMenuButton), findsNothing);
    expect(find.byType(MenuAnchor), findsNothing);
  });

  testWidgets('菜单与胶囊间距 8、左对齐、宽度 200-220，圆角 16 内边距 6，打开关闭 120ms 淡入缩放起点左上',
      (tester) async {
    await tester.pumpWidget(_host(
      items: _items,
      currentKey: 'plugin:netease',
      onSelected: (_) {},
    ));
    final triggerRect =
        tester.getRect(find.byKey(const ValueKey('home-source-menu-trigger')));
    await tester.tap(find.byKey(const ValueKey('home-source-menu-trigger')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    final panelFinder = find.byKey(const ValueKey('home-source-menu-panel'));
    expect(panelFinder, findsOneWidget);
    final fade = tester.widget<FadeTransition>(find
        .ancestor(of: panelFinder, matching: find.byType(FadeTransition))
        .first);
    expect(fade.opacity.value, greaterThan(0));
    expect(fade.opacity.value, lessThan(1));
    final scale = tester.widget<ScaleTransition>(find
        .ancestor(of: panelFinder, matching: find.byType(ScaleTransition))
        .first);
    expect(scale.alignment, Alignment.topLeft);
    expect(scale.scale.value, lessThan(1));
    expect(scale.scale.value, greaterThan(0.9));

    await tester.pumpAndSettle();
    final panelRect = tester.getRect(panelFinder);
    expect(panelRect.top - triggerRect.bottom, closeTo(8, 0.01));
    expect(panelRect.left, closeTo(triggerRect.left, 0.01));
    expect(panelRect.width, inInclusiveRange(200, 220));
    expect(panelRect.width, greaterThanOrEqualTo(triggerRect.width));
    expect(panelRect.right, lessThanOrEqualTo(400));
    expect(panelRect.bottom, lessThanOrEqualTo(600));

    final panel = tester.widget<Material>(panelFinder);
    expect(panel.color, isNot(Colors.transparent));
    final shape = panel.shape as RoundedRectangleBorder;
    expect(shape.borderRadius, BorderRadius.circular(16));
    expect(shape.side.width, 1);
    final scroll = tester.widget<SingleChildScrollView>(find.descendant(
        of: panelFinder, matching: find.byType(SingleChildScrollView)));
    expect(scroll.padding, const EdgeInsets.all(6));

    final rowFinder = find.byKey(const ValueKey('home-source-menu-item-plugin:netease'));
    final rowRect = tester.getRect(rowFinder);
    expect(rowRect.height, 48);
    expect(rowRect.left - panelRect.left, closeTo(6, 0.01));
    expect(rowRect.width, closeTo(panelRect.width - 12, 0.01));
    final textRect = tester.getRect(find.descendant(of: rowFinder, matching: find.text('网易云音乐')));
    expect(textRect.left - rowRect.left, closeTo(12, 0.01));
    final rowMaterial = _rowMaterial(tester, 'plugin:netease');
    expect(rowMaterial.borderRadius, BorderRadius.circular(12));
    expect(rowMaterial.clipBehavior, Clip.antiAlias);

    await tester.pumpAndSettle();
  });

  testWidgets('选中项整行 primaryContainer 加粗打勾，同时仅一个高亮；点击触发 onSelected 并关闭无残留',
      (tester) async {
    String? selected;
    await tester.pumpWidget(_host(
      items: _items,
      currentKey: 'plugin:qqmusic',
      onSelected: (k) => selected = k,
    ));
    final scheme = Theme.of(tester.element(find.byType(Scaffold))).colorScheme;
    await tester.tap(find.byKey(const ValueKey('home-source-menu-trigger')));
    await tester.pumpAndSettle();

    final selectedMaterial = _rowMaterial(tester, 'plugin:qqmusic');
    expect(selectedMaterial.color, scheme.primaryContainer);
    expect(find.byKey(const ValueKey('home-source-menu-check-QQ音乐')), findsOneWidget);
    final selectedText =
        tester.widget<Text>(find.descendant(of: find.byKey(const ValueKey('home-source-menu-item-plugin:qqmusic')), matching: find.text('QQ音乐')));
    expect(selectedText.style?.fontWeight, FontWeight.w700);

    var highlightedCount = 0;
    for (final item in _items) {
      final mat = _rowMaterial(tester, item.$1);
      if (mat.color == scheme.primaryContainer) highlightedCount++;
    }
    expect(highlightedCount, 1);
    expect(find.byIcon(Icons.check_rounded), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('home-source-menu-item-plugin:bilibili')));
    await tester.pump();
    expect(selected, 'plugin:bilibili');
    await tester.pump(const Duration(milliseconds: 130));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('home-source-menu-panel')), findsNothing);
    final trigger = _triggerMaterial(tester);
    expect(trigger.color, scheme.surfaceContainerHigh);
    expect(find.byKey(const ValueKey('home-source-menu-panel')), findsNothing);
    // 菜单关闭后没有残留按压/水波纹高亮。
    final ink = tester.widget<InkWell>(
        find.byKey(const ValueKey('home-source-menu-trigger')));
    expect(ink.customBorder, isA<StadiumBorder>());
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
      screenWidth: 360,
      screenHeight: 360,
    ));
    await tester.tap(find.byKey(const ValueKey('home-source-menu-trigger')));
    await tester.pumpAndSettle();
    final panelRect = tester.getRect(find.byKey(const ValueKey('home-source-menu-panel')));
    final selectedFinder = find.byKey(const ValueKey('home-source-menu-item-plugin:s15'));
    expect(selectedFinder, findsOneWidget);
    final selectedRect = tester.getRect(selectedFinder);
    expect(selectedRect.top, greaterThanOrEqualTo(panelRect.top));
    expect(selectedRect.bottom, lessThanOrEqualTo(panelRect.bottom + 0.01));
    expect(find.byKey(const ValueKey('home-source-menu-check-音源 15')), findsOneWidget);
    expect(panelRect.bottom, lessThanOrEqualTo(360));
    final scroll = tester.widget<SingleChildScrollView>(find.descendant(
        of: find.byKey(const ValueKey('home-source-menu-panel')),
        matching: find.byType(SingleChildScrollView)));
    expect(scroll.controller!.offset, greaterThan(0));
  });

  testWidgets('屏幕空间不足时自动向左调整不溢出', (tester) async {
    _setViewSize(tester, const Size(320, 360));
    await tester.pumpWidget(MaterialApp(
      theme: ThemeData(useMaterial3: true, colorSchemeSeed: Colors.blue),
      home: Scaffold(
        body: Align(
          alignment: Alignment.topLeft,
          child: Padding(
            padding: const EdgeInsets.only(left: 150, top: 20),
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
    await tester.tap(find.byKey(const ValueKey('home-source-menu-trigger')));
    await tester.pumpAndSettle();
    final panelRect = tester.getRect(find.byKey(const ValueKey('home-source-menu-panel')));
    expect(panelRect.left, greaterThanOrEqualTo(8));
    expect(panelRect.right, lessThanOrEqualTo(312));
    expect(panelRect.width, inInclusiveRange(200, 220));
    expect(panelRect.bottom, lessThanOrEqualTo(360));
    expect(tester.takeException(), isNull);
  });
}