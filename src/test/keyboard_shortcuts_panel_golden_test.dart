// 键盘快捷键面板 golden（续80）。
//
// 本机不能向 Flutter 窗口注入点击，面板视觉靠渲染真实 KeyboardShortcutsPanel 出图：
// 640×820 桌面底部面板最大宽，三组 11 个动作与页脚全部可见。

import 'dart:io';
import 'dart:typed_data';

import 'font_paths.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:music/src/ui/keyboard_shortcuts_sheet.dart';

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

void main() {
  setUpAll(() async {
    await _loadFont('TestCN', testChineseFontPath());
  });

  testWidgets('golden：键盘快捷键面板', (tester) async {
    await tester.binding.setSurfaceSize(const Size(640, 820));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        useMaterial3: true,
        fontFamily: 'TestCN',
        colorSchemeSeed: const Color(0xFF6750A4),
      ),
      home: Builder(builder: (ctx) {
        final s = Theme.of(ctx).colorScheme;
        return Scaffold(
          backgroundColor: s.surfaceContainerHigh,
          body: const KeyboardShortcutsPanel(),
        );
      }),
    ));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile(testGoldenPath('keyboard_shortcuts_panel.png')),
    );
  });
}