// 歌词单行 UI 自检（Flutter widget test）。
//
// 这块是播放页视觉风险最高的地方：有逐词时间的当前行用 `ShaderMask` + 硬停
// 渐变做逐词填充；没有逐词时间的当前行必须整句亮色，不能出现半截渐变或匀速
// 扫过的假逐字动画。历史上用双层 Stack 时在某些缩放下重影错位，所以现在只
// 允许单层实现；任何「加一层描边/阴影」的改动都该在这里被看出来。
//
// 验三件事：
// 1. 未激活行 17px / w400，激活行 20px / w600；
// 2. 只有「激活且有逐词时间」带 ShaderMask；无逐词当前行整句高亮、无 ShaderMask；
// 3. golden：暗色主题下「未唱 / 无逐词整句高亮 / 逐词 35% / 逐词唱完」四态同屏。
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

  testWidgets('无逐词当前行整句高亮，有逐词当前行仍按词推进', (tester) async {
    await tester.pumpWidget(_harness([
      const LyricText(
        text: '还没唱到的一句',
        active: false,
        progress: 0,
        hasWordTiming: false,
      ),
      const LyricText(
        text: '无逐词当前行',
        active: true,
        progress: 0.35,
        hasWordTiming: false,
      ),
      const LyricText(
        text: '逐词唱到一半',
        active: true,
        progress: 0.35,
        hasWordTiming: true,
      ),
      const LyricText(
        text: '逐词已经唱完',
        active: true,
        progress: 1,
        hasWordTiming: true,
      ),
    ]));
    await tester.pumpAndSettle();

    final styles = tester
        .widgetList<AnimatedDefaultTextStyle>(find.descendant(
          of: find.byType(LyricText),
          matching: find.byType(AnimatedDefaultTextStyle),
        ))
        .toList();
    expect(styles.length, 4);
    expect(styles[0].style.fontSize, 17);
    expect(styles[0].style.fontWeight, FontWeight.w400);
    expect(styles[1].style.fontSize, 20);
    expect(styles[1].style.fontWeight, FontWeight.w600);
    expect(styles[2].style.fontSize, 20);
    expect(styles[3].style.fontSize, 20);

    // 无逐词当前行：整句亮色，即使 progress 仍是 0.35 也不出现 ShaderMask。
    final noWord = find.widgetWithText(LyricText, '无逐词当前行');
    expect(noWord, findsOneWidget);
    expect(
      find.descendant(of: noWord, matching: find.byType(ShaderMask)),
      findsNothing,
    );
    final noWordStyle = tester
        .widget<AnimatedDefaultTextStyle>(find.descendant(
          of: noWord,
          matching: find.byType(AnimatedDefaultTextStyle),
        ))
        .style;
    final scheme = Theme.of(tester.element(noWord)).colorScheme;
    expect(noWordStyle.color, scheme.onSurface);

    // 有逐词当前行：仍按词推进的 ShaderMask；未激活行和无逐词行不进入渐变。
    final wordHalf = find.widgetWithText(LyricText, '逐词唱到一半');
    expect(
      find.descendant(of: wordHalf, matching: find.byType(ShaderMask)),
      findsOneWidget,
    );
    expect(find.byType(ShaderMask), findsNWidgets(2));
    expect(tester.takeException(), isNull);
  });

  testWidgets('可选字重/颜色覆盖：播放页单行歌词条使用 w500', (tester) async {
    await tester.pumpWidget(_harness([
      const LyricText(
        text: '单行歌词条',
        active: true,
        progress: 0.5,
        hasWordTiming: true,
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
      const LyricText(
        text: '进度为负',
        active: true,
        progress: -0.4,
        hasWordTiming: true,
      ),
      const LyricText(
        text: '进度超过一',
        active: true,
        progress: 1.8,
        hasWordTiming: true,
      ),
    ]));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.byType(ShaderMask), findsNWidgets(2));
  });

  testWidgets('golden：未唱 / 无逐词整句高亮 / 逐词 35% / 逐词唱完', (tester) async {
    await tester.binding.setSurfaceSize(const Size(720, 300));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(_harness([
      const LyricText(
        text: '还没唱到的一句',
        active: false,
        progress: 0,
        hasWordTiming: false,
      ),
      const SizedBox(height: 18),
      const LyricText(
        text: '无逐词当前行',
        active: true,
        progress: 0.35,
        hasWordTiming: false,
      ),
      const SizedBox(height: 18),
      const LyricText(
        text: '逐词唱到一半',
        active: true,
        progress: 0.35,
        hasWordTiming: true,
      ),
      const SizedBox(height: 18),
      const LyricText(
        text: '逐词已经唱完',
        active: true,
        progress: 1,
        hasWordTiming: true,
      ),
    ]));
    await tester.pumpAndSettle();
    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile(testGoldenPath('lyric_text.png')),
    );
  });
}
