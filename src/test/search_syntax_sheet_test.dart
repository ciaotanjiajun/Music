// 搜索语法面板测试（续84）：字段表 / 示例填入 / 关闭 / 真实弹层返回 / 窄屏 / golden。

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:music/src/library/local_search.dart';
import 'package:music/src/ui/search_syntax_sheet.dart';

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
        body: child,
      ),
    );

void main() {
  setUpAll(() async {
    await _loadFont('TestCN', r'C:\Windows\Fonts\Deng.ttf');
    await _loadFont(
      'MaterialIcons',
      r'C:\Users\Admin\Downloads\music\程序\data\flutter_assets\fonts\MaterialIcons-Regular.otf',
    );
  });

  testWidgets('渲染全部字段与示例，点示例回调其查询', (tester) async {
    final picked = <String>[];
    await tester.pumpWidget(_host(SearchSyntaxSheet(
      onPick: picked.add,
      onClose: () {},
    )));
    await tester.pumpAndSettle();
    expect(find.text('搜索语法'), findsWidgets);
    expect(find.text('支持的字段'), findsOneWidget);
    for (final doc in kLocalSearchFieldDocs) {
      expect(find.text(localSearchFieldLabel(doc.field)), findsOneWidget);
      expect(find.text(doc.aliases), findsOneWidget);
      expect(find.text(doc.description), findsOneWidget);
    }
    expect(find.text('点一下示例即可填入搜索框'), findsOneWidget);
    for (final example in kLocalSearchExamples) {
      expect(find.text(example.query), findsOneWidget);
      expect(find.text(example.note), findsOneWidget);
    }
    await tester.ensureVisible(find.text('专辑:"夜航 精选"'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('专辑:"夜航 精选"'));
    await tester.pumpAndSettle();
    expect(picked, ['专辑:"夜航 精选"']);
    await tester.ensureVisible(find.text('格式:flac 年份:2026'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('格式:flac 年份:2026'));
    await tester.pumpAndSettle();
    expect(picked, ['专辑:"夜航 精选"', '格式:flac 年份:2026']);
    expect(tester.takeException(), isNull);
  });

  testWidgets('点击关闭触发 onClose', (tester) async {
    var closed = 0;
    await tester.pumpWidget(_host(SearchSyntaxSheet(
      onPick: (_) {},
      onClose: () => closed++,
    )));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(TextButton, '关闭'));
    await tester.pumpAndSettle();
    expect(closed, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('showSearchSyntaxSheet 点示例后关闭并返回查询', (tester) async {
    final results = <String?>[];
    await tester.pumpWidget(MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        useMaterial3: true,
        fontFamily: 'TestCN',
        colorSchemeSeed: const Color(0xFF6750A4),
      ),
      home: Scaffold(
        body: Builder(
          builder: (ctx) => Center(
            child: TextButton(
              onPressed: () async {
                results.add(await showSearchSyntaxSheet(ctx));
              },
              child: const Text('打开语法'),
            ),
          ),
        ),
      ),
    ));
    await tester.pumpAndSettle();
    await tester.tap(find.text('打开语法'));
    await tester.pumpAndSettle();
    expect(find.text('搜索语法'), findsOneWidget);
    await tester.ensureVisible(find.text('歌手:林火'));
    await tester.tap(find.text('歌手:林火'));
    await tester.pumpAndSettle();
    expect(results, ['歌手:林火']);
    expect(find.text('搜索语法'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('showSearchSyntaxSheet 直接关闭返回 null', (tester) async {
    final results = <String?>[];
    await tester.pumpWidget(MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: ThemeData(useMaterial3: true, fontFamily: 'TestCN'),
      home: Scaffold(
        body: Builder(
          builder: (ctx) => Center(
            child: TextButton(
              onPressed: () async {
                results.add(await showSearchSyntaxSheet(ctx));
              },
              child: const Text('打开语法'),
            ),
          ),
        ),
      ),
    ));
    await tester.pumpAndSettle();
    await tester.tap(find.text('打开语法'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(TextButton, '关闭'));
    await tester.pumpAndSettle();
    expect(results, [null]);
    expect(tester.takeException(), isNull);
  });

  testWidgets('360×600 窄屏单列不溢出，可滚动到最后一条示例', (tester) async {
    tester.view.physicalSize = const Size(360, 600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    String? picked;
    await tester.pumpWidget(_host(SearchSyntaxSheet(
      onPick: (q) => picked = q,
      onClose: () {},
    )));
    await tester.pumpAndSettle();
    expect(find.byType(SingleChildScrollView), findsOneWidget);
    final last = kLocalSearchExamples.last.query;
    await tester.scrollUntilVisible(
      find.text(last),
      180,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text(last));
    await tester.pumpAndSettle();
    expect(picked, last);
    expect(tester.takeException(), isNull);
  });

  testWidgets('golden：搜索语法面板', (tester) async {
    tester.view.physicalSize = const Size(640, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(_host(SearchSyntaxSheet(
      onPick: (_) {},
      onClose: () {},
    )));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile('goldens/search_syntax_sheet.png'),
    );
  });
}