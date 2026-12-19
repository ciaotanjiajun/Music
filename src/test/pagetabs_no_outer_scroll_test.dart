// 2026-12-20：插件页一级标签点击回归。
// PageTabs 以前用 Scrollable.ensureVisible 定位选中胶囊，会连带外层首页
// PageView 一起滚动；点插件页标签时会把左侧本地页短暂带出来。改为只滚动
// 页签条自己的 ScrollController 后，外层 PageView 必须纹丝不动。

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:music/src/ui/page_chrome.dart';

void main() {
  testWidgets('PageTabs 点击只滚页签条，不带动外层 PageView 露出本地页', (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 760));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final controller = PageController(initialPage: 1);
    addTearDown(controller.dispose);
    var selected = 0;

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: PageView(
            controller: controller,
            physics: const NeverScrollableScrollPhysics(),
            children: [
              const Center(child: Text('本地页')),
              StatefulBuilder(
                builder: (context, setState) => Column(
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
                      child: PageTabs(
                        labels: const ['发现', '歌单', '播客', '搜索'],
                        selected: selected,
                        onSelected: (i) => setState(() => selected = i),
                      ),
                    ),
                    const Expanded(child: Center(child: Text('插件内容'))),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(controller.page, 1);

    for (final label in const ['搜索', '歌单', '播客', '发现', '搜索']) {
      await tester.tap(find.descendant(
        of: find.byType(PageTabs),
        matching: find.text(label),
      ));
      await tester.pump(const Duration(milliseconds: 40));
      expect(controller.page, 1, reason: '点「$label」时外层 PageView 被页签定位带动了');
      expect(find.text('本地页').hitTestable(), findsNothing);
      await tester.pumpAndSettle();
      expect(controller.page, 1);
    }
    expect(tester.takeException(), isNull);
  });
}