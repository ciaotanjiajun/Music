import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:music/src/ui/home_page.dart';

void main() {
  const pluginKeys = [
    'plugin:netease',
    'plugin:bilibili',
    'plugin:qqmusic',
    'plugin:kugou',
    'plugin:ytmusic',
    'plugin:apple',
    'plugin:spotify',
  ];

  testWidgets('手机底部导航固定为 本地/音源/设置，5+ 插件也不溢出', (tester) async {
    await tester.binding.setSurfaceSize(const Size(320, 640));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final taps = <String>[];
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(useMaterial3: true),
        home: Scaffold(
          bottomNavigationBar: HomeBottomNav(
            selectedKey: 'plugin:kugou',
            hasPlugins: true,
            onLocalTap: () => taps.add('local'),
            onSourceTap: () => taps.add('source'),
            onSettingsTap: () => taps.add('settings'),
          ),
        ),
      ),
    );
    await tester.pump();

    expect(find.byType(NavigationDestination), findsNWidgets(3));
    expect(find.text('本地'), findsOneWidget);
    expect(find.text('音源'), findsOneWidget);
    expect(find.text('设置'), findsOneWidget);
    // 选中任一插件页时底部高亮「音源」。
    expect(tester.widget<NavigationBar>(find.byType(NavigationBar)).selectedIndex,
        1);
    expect(tester.takeException(), isNull);

    // 三个标签各自单行且互不重叠。
    final rects = [
      tester.getRect(find.text('本地')),
      tester.getRect(find.text('音源')),
      tester.getRect(find.text('设置')),
    ];
    for (final r in rects) {
      expect(r.height, lessThan(28));
      expect(r.width, greaterThan(0));
    }
    expect(rects[0].right, lessThanOrEqualTo(rects[1].left));
    expect(rects[1].right, lessThanOrEqualTo(rects[2].left));

    await tester.tap(find.text('本地'));
    await tester.tap(find.text('音源'));
    await tester.tap(find.text('设置'));
    expect(taps, ['local', 'source', 'settings']);
    expect(tester.takeException(), isNull);
  });

  testWidgets('顶部音源下拉在 7 个插件下不溢出，可切换全部音源', (tester) async {
    await tester.binding.setSurfaceSize(const Size(320, 640));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final items = [
      for (final key in pluginKeys) (key, '音源 ${key.split(':').last}'),
    ];
    String? selected;
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(useMaterial3: true),
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 150,
              child: HomeSourceMenuButton(
                items: items,
                currentKey: 'plugin:kugou',
                onSelected: (k) => selected = k,
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.text('音源 kugou'), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.tap(find.text('音源 kugou'));
    await tester.pumpAndSettle();
    for (final item in items) {
      expect(find.text(item.$2), findsWidgets);
    }
    await tester.tap(find.text('音源 ytmusic').last);
    await tester.pumpAndSettle();
    expect(selected, 'plugin:ytmusic');
    expect(tester.takeException(), isNull);
  });

  test('底部导航选中索引映射：插件页归入音源入口', () {
    expect(HomeBottomNav.selectedIndexFor('local', hasPlugins: true), 0);
    expect(HomeBottomNav.selectedIndexFor('plugin:any', hasPlugins: true), 1);
    expect(HomeBottomNav.selectedIndexFor('settings', hasPlugins: true), 2);
    expect(HomeBottomNav.selectedIndexFor('plugin:any', hasPlugins: false), 0);
  });
}