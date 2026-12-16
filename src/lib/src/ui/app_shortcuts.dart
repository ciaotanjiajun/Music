import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../library/keyboard_shortcuts.dart';

/// 把 Flutter 的 LogicalKeyboardKey 映射成纯规则层认得的键名。
String? shortcutKeyNameFor(LogicalKeyboardKey key) {
  if (key == LogicalKeyboardKey.space) return 'space';
  if (key == LogicalKeyboardKey.arrowLeft) return 'arrowleft';
  if (key == LogicalKeyboardKey.arrowRight) return 'arrowright';
  if (key == LogicalKeyboardKey.arrowUp) return 'arrowup';
  if (key == LogicalKeyboardKey.arrowDown) return 'arrowdown';
  if (key == LogicalKeyboardKey.keyM) return 'm';
  if (key == LogicalKeyboardKey.keyS) return 's';
  return null;
}

/// 当前焦点是否在文本输入控件里；是则快捷键让位给输入法 / 文本编辑。
bool isEditingTextFocused() {
  final ctx = FocusManager.instance.primaryFocus?.context;
  if (ctx == null) return false;
  if (ctx.widget is EditableText) return true;
  return ctx.findAncestorStateOfType<EditableTextState>() != null;
}

/// 应用级键盘快捷键监听器（续80）。
///
/// 用 HardwareKeyboard 顶层处理器而不是 `Shortcuts`：不依赖焦点落在哪个按钮，
/// 打开播放页、歌词页、设置页都能用；文本输入框聚焦时由 [resolveShortcut] 统一放行。
/// 只负责把按键翻译成 [ShortcutAction] 并回调，具体播放器动作在 main.dart 里装配。
class AppShortcuts extends StatefulWidget {
  final Widget child;
  final ValueChanged<ShortcutAction> onAction;
  final bool Function()? isEditingText;

  const AppShortcuts({
    super.key,
    required this.child,
    required this.onAction,
    this.isEditingText,
  });

  @override
  State<AppShortcuts> createState() => _AppShortcutsState();
}

class _AppShortcutsState extends State<AppShortcuts> {
  @override
  void initState() {
    super.initState();
    HardwareKeyboard.instance.addHandler(_handleKeyEvent);
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_handleKeyEvent);
    super.dispose();
  }

  bool _handleKeyEvent(KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) return false;
    final keyName = shortcutKeyNameFor(event.logicalKey);
    if (keyName == null) return false;
    final hw = HardwareKeyboard.instance;
    final editing = (widget.isEditingText ?? isEditingTextFocused)();
    final action = resolveShortcut(
      ShortcutChord(
        key: keyName,
        control: hw.isControlPressed,
        shift: hw.isShiftPressed,
        alt: hw.isAltPressed,
        meta: hw.isMetaPressed,
      ),
      editingText: editing,
    );
    if (action == null) return false;
    if (event is KeyRepeatEvent && !allowsShortcutRepeat(action)) {
      // 空格 / M / S / 切歌按住不放不连发，但事件也不该漏给页面当普通按键。
      return true;
    }
    widget.onAction(action);
    return true;
  }

  @override
  Widget build(BuildContext context) => widget.child;
}