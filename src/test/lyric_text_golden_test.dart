// 歌词单行 UI 自检（Flutter widget test）。
//
// 这块是播放页视觉风险最高的地方：当前行用 `ShaderMask` + 硬停渐变做
// 「已唱亮 / 未唱暗」的逐句填充。历史上用双层 Stack 时在某些缩放下重影错位，
// 所以现在只允许单层实现；任何「加一层描边/阴影」的改动都该在这里被看出来。
//
// 验三件事：
// 1. 未激活行 17px / w400，激活行 20px / w600；
// 2. 只有激活行带 ShaderMask（未激活行是纯 Text）；
// 3. golden：暗色主题下「未唱 / 唱到 35% / 唱完」三态同屏。
//
// 跑法：
//   cd src && flutter test --update-goldens test\lyric_text_golden_test.dart
//   cd src && flutter test test\lyric_text_golden_test.dart

import 'dart:io';
import 'dart:typed_data';

import 'font_paths.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:music/src/ui/lyric_text.dart';

Future<void> _loadFont(String family, String path) async {
  final f = File(path);
  if (!f.existsSync()) {
    throw StateError('字体不存在：$path');
  }
  final bytes = await f.readAsBytes();
  final loader = FontLoader(family)
    ..addFont(Future.value(ByteData.sublistView(bytes)));
  await loader.load();
}

Widget _harness(List<Widget> children) => MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        useMaterial3: true,
        brightness: Brightness.dark,
        fontFamily: 'TestCN',
        colorSchemeSeed: const Color(0xFF6750A4),
      ),
      home: Scaffold(
        body: Center(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: children,
            ),
          ),
        ),
      ),
    );

void main() {
  setUpAll(() async {
    await _loadFont('TestCN', testChineseFontPath());
  });

  testWidgets('字号/字重/ShaderMask 按激活态区分', (tester) async {
    await tester.pumpWidget(_harness([
      const LyricText(text: '还没唱到的一句', active: false, progress: 0),
      const LyricText(text: '唱到一半的一句', active: true, progress: 0.35),
      const LyricText(text: '已经唱完的一句', active: true, progress: 1),
    ]));
    await tester.pumpAndSettle();

    final styles = tester
        .widgetList<AnimatedDefaultTextStyle>(find.descendant(
          of: find.byType(LyricText),
          matching: find.byType(AnimatedDefaultTextStyle),
        ))
        .toList();
    expect(styles.length, 3);
    expect(styles[0].style.fontSize, 17);
    expect(styles[0].style.fontWeight, FontWeight.w400);
    expect(styles[1].style.fontSize, 20);
    expect(styles[1].style.fontWeight, FontWeight.w600);
    expect(styles[2].style.fontSize, 20);

    // 只有两行激活歌词走 ShaderMask。
    expect(find.byType(ShaderMask), findsNWidgets(2));
    expect(tester.takeException(), isNull);
  });

  testWidgets('可选字重/颜色覆盖：播放页单行歌词条使用 w500', (tester) async {
    await tester.pumpWidget(_harness([
      const LyricText(
        text: '单行歌词条',
        active: true,
        progress: 0.5,
        baseSize: 15,
        activeSize: 16,
        activeWeight: FontWeight.w500,
        brightColor: Colors.white,
        dimColor: Color(0xB8FFFFFF),
      ),
    ]));
    await tester.pumpAndSettle();
    final style = tester
        .widget<AnimatedDefaultTextStyle>(find.descendant(
          of: find.byType(LyricText),
          matching: find.byType(AnimatedDefaultTextStyle),
        ))
        .style;
    expect(style.fontSize, 16);
    expect(style.fontWeight, FontWeight.w500);
  });

  testWidgets('进度越界不抛异常（会被 clamp）', (tester) async {
    await tester.pumpWidget(_harness([
      const LyricText(text: '进度为负', active: true, progress: -0.4),
      const LyricText(text: '进度超过一', active: true, progress: 1.8),
    ]));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.byType(ShaderMask), findsNWidgets(2));
  });

  testWidgets('golden：未唱 / 唱到 35% / 唱完', (tester) async {
    await tester.binding.setSurfaceSize(const Size(720, 300));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(_harness([
      const LyricText(text: '还没唱到的一句', active: false, progress: 0),
      const SizedBox(height: 18),
      const LyricText(text: '唱到一半的一句', active: true, progress: 0.35),
      const SizedBox(height: 18),
      const LyricText(text: '已经唱完的一句', active: true, progress: 1),
    ]));
    await tester.pumpAndSettle();
    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile(testGoldenPath('lyric_text.png')),
    );
  });
}
