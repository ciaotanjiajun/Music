// 本地搜索历史条测试（续85）：渲染 / 点词条 / 清空 / 空态 / 窄屏滚动 / 超长截断 / golden。

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'font_paths.dart';
import 'package:music/src/ui/local_search_history_bar.dart';

Future<void> _loadFont(String family, String path) async {
  final f = File(path);
  if (!f.existsSync()) throw StateError('字体不存在：$path');
  final bytes = await f.readAsBytes();
  final loader = FontLoader(family)
    ..addFont(Future.value(ByteData.sublistView(bytes)));
  await loader.load();
}

Widget _host(Widget child) => MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        useMaterial3: true,
        fontFamily: 'TestCN',
        colorSchemeSeed: const Color(0xFF6750A4),
      ),
      home: Scaffold(
        backgroundColor: const Color(0xFFEADDFF),
        body: Align(alignment: Alignment.topLeft, child: child),
      ),
    );

void main() {
  setUpAll(() async {
    await _loadFont('TestCN', testChineseFontPath());
    await _loadFont('MaterialIcons', materialIconsFontPath());
  });

  testWidgets('渲染词条并响应点词条与清空', (tester) async {
    final picked = <String>[];
    var cleared = 0;
    const items = ['歌手:林火', '格式:flac 年份:2026', '专辑:"夜航 精选"'];
    await tester.pumpWidget(_host(SizedBox(
      width: 640,
      child: LocalSearchHistoryBar(
        items: items,
        onPick: picked.add,
        onClear: () => cleared++,
      ),
    )));
    await tester.pumpAndSettle();
    expect(find.text('最近搜索'), findsOneWidget);
    expect(find.byType(ActionChip), findsNWidgets(items.length));
    for (final q in items) {
      expect(find.text(q), findsOneWidget);
    }
    await tester.tap(find.text('格式:flac 年份:2026'));
    await tester.pumpAndSettle();
    expect(picked, ['格式:flac 年份:2026']);
    await tester.tap(find.widgetWithText(TextButton, '清空'));
    await tester.pumpAndSettle();
    expect(cleared, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('空历史不渲染任何内容', (tester) async {
    await tester.pumpWidget(_host(SizedBox(
      width: 640,
      child: LocalSearchHistoryBar(
        items: const [],
        onPick: (_) {},
        onClear: () {},
      ),
    )));
    await tester.pumpAndSettle();
    expect(find.text('最近搜索'), findsNothing);
    expect(find.text('清空'), findsNothing);
    expect(find.byType(ListView), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('320 宽窄屏长列表可横向滚动并点到末尾词条', (tester) async {
    tester.view.physicalSize = const Size(320, 180);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final items = [for (var i = 0; i < 12; i++) '历史搜索词条$i'];
    const last = '格式:flac 年份:2026';
    final picked = <String>[];
    await tester.pumpWidget(_host(SizedBox(
      width: 320,
      child: LocalSearchHistoryBar(
        items: [...items, last],
        onPick: picked.add,
        onClear: () {},
      ),
    )));
    await tester.pumpAndSettle();
    expect(find.text('最近搜索'), findsOneWidget);
    expect(find.text('清空'), findsOneWidget);
    await tester.dragUntilVisible(
      find.text(last),
      find.byType(ListView),
      const Offset(-160, 0),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text(last));
    await tester.pumpAndSettle();
    expect(picked, [last]);
    expect(tester.takeException(), isNull);
  });

  testWidgets('超长搜索词在词条内截断，不超过最大宽度', (tester) async {
    tester.view.physicalSize = const Size(320, 180);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final longQuery = '专辑:"${'很长的专辑名字' * 16}" -格式:mp3';
    await tester.pumpWidget(_host(SizedBox(
      width: 320,
      child: LocalSearchHistoryBar(
        items: [longQuery, '歌手:林火'],
        onPick: (_) {},
        onClear: () {},
      ),
    )));
    await tester.pumpAndSettle();
    final chip = find.byKey(const ValueKey('local-search-history-chip-0'));
    expect(chip, findsOneWidget);
    expect(tester.getSize(chip).width,
        lessThanOrEqualTo(kLocalSearchHistoryChipMaxWidth));
    expect(find.text(longQuery), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('golden：最近搜索条', (tester) async {
    tester.view.physicalSize = const Size(640, 56);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(_host(SizedBox(
      width: 640,
      child: LocalSearchHistoryBar(
        items: const [
          '歌手:林火',
          '格式:flac 年份:2026',
          '专辑:"夜航 精选"',
          '文件夹:D:\\Music\\夜航',
          '-格式:mp3',
        ],
        onPick: (_) {},
        onClear: () {},
      ),
    )));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile(testGoldenPath('local_search_history_bar.png')),
    );
  });
}
