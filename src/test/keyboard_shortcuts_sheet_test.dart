// 键盘快捷键帮助面板测试（续80）：内容口径、打开/关闭、窄屏不溢出。

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:music/src/library/keyboard_shortcuts.dart';
import 'package:music/src/ui/keyboard_shortcuts_sheet.dart';

Widget _host({Widget? home}) => MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: ThemeData(useMaterial3: true, colorSchemeSeed: const Color(0xFF6750A4)),
      home: home ??
          Scaffold(
            body: Builder(
              builder: (ctx) => Center(
                child: TextButton(
                  onPressed: () => showKeyboardShortcutsSheet(ctx),
                  child: const Text('打开快捷键'),
                ),
              ),
            ),
          ),
    );

void main() {
  testWidgets('面板列出全部 11 个动作与分组', (tester) async {
    await tester.binding.setSurfaceSize(const Size(640, 720));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(_host());
    await tester.tap(find.text('打开快捷键'));
    await tester.pumpAndSettle();

    expect(find.text('键盘快捷键'), findsOneWidget);
    expect(find.text('播放'), findsOneWidget);
    expect(find.text('播放进度'), findsOneWidget);
    expect(find.text('音量与静音'), findsOneWidget);
    for (final e in kShortcutHelpGroups.expand((g) => g.entries)) {
      expect(find.text(e.action), findsOneWidget, reason: e.action);
      expect(find.text(e.keys), findsOneWidget, reason: e.keys);
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('点「完成」关闭底部面板', (tester) async {
    await tester.binding.setSurfaceSize(const Size(640, 720));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(_host());
    await tester.tap(find.text('打开快捷键'));
    await tester.pumpAndSettle();
    expect(find.byType(KeyboardShortcutsPanel), findsOneWidget);

    await tester.tap(find.text('完成'));
    await tester.pumpAndSettle();
    expect(find.byType(KeyboardShortcutsPanel), findsNothing);
    expect(find.text('打开快捷键'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('320×640 窄屏不溢出，长列表可滚动', (tester) async {
    await tester.binding.setSurfaceSize(const Size(320, 640));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(_host(home: const Scaffold(body: KeyboardShortcutsPanel())));
    await tester.pumpAndSettle();
    expect(find.text('键盘快捷键'), findsOneWidget);
    expect(find.byType(SingleChildScrollView), findsOneWidget);
    await tester.drag(find.byType(SingleChildScrollView), const Offset(0, -240));
    await tester.pumpAndSettle();
    expect(find.text('静音 / 取消静音'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}