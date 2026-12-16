// 应用级键盘快捷键监听器测试（续80）。
//
// 验证 HardwareKeyboard 顶层处理器：空格/方向键/修饰键映射、文本输入框聚焦时让位、
// 长按连发只对进度与音量生效。不依赖真实播放器。

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:music/src/library/keyboard_shortcuts.dart';
import 'package:music/src/ui/app_shortcuts.dart';

void main() {
  testWidgets('空格、方向键与修饰键映射成动作', (tester) async {
    final got = <ShortcutAction>[];
    await tester.pumpWidget(MaterialApp(
      home: AppShortcuts(
        onAction: got.add,
        child: const Scaffold(body: Center(child: Text('shortcut host'))),
      ),
    ));

    await tester.sendKeyDownEvent(LogicalKeyboardKey.space);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.space);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.arrowRight);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.arrowRight);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.keyM);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.keyM);
    await tester.pump();
    expect(got, [
      ShortcutAction.playPause,
      ShortcutAction.seekForward,
      ShortcutAction.toggleMute,
    ]);

    got.clear();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.arrowRight);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.arrowRight);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.arrowLeft);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.arrowLeft);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.pump();
    expect(got, [
      ShortcutAction.nextTrack,
      ShortcutAction.seekBackwardLong,
    ]);
    expect(tester.takeException(), isNull);
  });

  testWidgets('文本输入框聚焦时快捷键让位，失焦后恢复', (tester) async {
    final got = <ShortcutAction>[];
    final ctrl = TextEditingController();
    addTearDown(ctrl.dispose);
    await tester.pumpWidget(MaterialApp(
      home: AppShortcuts(
        onAction: got.add,
        child: Scaffold(
          body: Center(child: SizedBox(width: 280, child: TextField(controller: ctrl))),
        ),
      ),
    ));
    await tester.tap(find.byType(TextField));
    await tester.pump();
    expect(isEditingTextFocused(), isTrue);

    // 测试环境里 TextField 不靠 sendKeyDownEvent 插字，改用一个下游处理器验证
    // 「AppShortcuts 没有吞掉这个键」：只有本层返回 false，后面的处理器才会收到。
    var downstreamSawSpace = false;
    bool downstream(KeyEvent e) {
      if (e is KeyDownEvent && e.logicalKey == LogicalKeyboardKey.space) {
        downstreamSawSpace = true;
      }
      return false;
    }

    HardwareKeyboard.instance.addHandler(downstream);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.space);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.space);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.arrowUp);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.arrowUp);
    await tester.pump();
    HardwareKeyboard.instance.removeHandler(downstream);
    expect(got, isEmpty);
    expect(downstreamSawSpace, isTrue);

    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pump();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.space);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.space);
    await tester.pump();
    expect(got, [ShortcutAction.playPause]);
    expect(tester.takeException(), isNull);
  });

  testWidgets('长按连发：切歌/开关不连发，快进与音量可连续触发', (tester) async {
    final got = <ShortcutAction>[];
    await tester.pumpWidget(MaterialApp(
      home: AppShortcuts(
        onAction: got.add,
        child: const Scaffold(body: Center(child: Text('repeat host'))),
      ),
    ));

    // 空格按住：只触发一次。
    await tester.sendKeyDownEvent(LogicalKeyboardKey.space);
    await tester.sendKeyRepeatEvent(LogicalKeyboardKey.space);
    await tester.sendKeyRepeatEvent(LogicalKeyboardKey.space);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.space);
    await tester.pump();
    expect(got, [ShortcutAction.playPause]);

    got.clear();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.arrowRight);
    await tester.sendKeyRepeatEvent(LogicalKeyboardKey.arrowRight);
    await tester.sendKeyRepeatEvent(LogicalKeyboardKey.arrowRight);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump();
    expect(got, [
      ShortcutAction.seekForward,
      ShortcutAction.seekForward,
      ShortcutAction.seekForward,
    ]);
    expect(tester.takeException(), isNull);
  });
}