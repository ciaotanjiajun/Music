import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'motion.dart';

/// 自绘选中块控件专用：透明覆盖层，关闭 Material 默认按压灰块、splash、
/// highlight 与 hover 灰色反馈。仅用于视觉反馈由自绘指示块承担的组件，
/// 普通按钮、列表项、图标按钮仍保留各自的水波纹。
const WidgetStateProperty<Color?> kSelfDrawnSelectionOverlay =
    WidgetStatePropertyAll<Color?>(Colors.transparent);

/// 同样只由自绘选中块承担按压/splash/hover 反馈；键盘聚焦时额外给一层
/// 轻量 primary 覆盖，保留清晰的桌面键盘焦点态（其它状态全部透明）。
WidgetStateProperty<Color?> selfDrawnSelectionOverlayWithFocus(Color focusColor) {
  return WidgetStateProperty.resolveWith<Color?>(
    (states) => states.contains(WidgetState.focused)
        ? focusColor
        : Colors.transparent,
  );
}

/// 触摸反馈强度。桌面端自动 no-op，仅 Android / iOS 发送震动。
enum TouchHaptic { selection, light, medium, heavy }

/// 全应用统一的触摸反馈入口。
///
/// 系统触感反馈关闭时，Flutter 的 `HapticFeedback` 通道不会产生震动，
/// 这里也不额外申请 VIBRATE 权限绕过系统设置；视觉反馈由 InkWell 提供。
class TouchFeedback {
  static bool get enabled =>
      !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.android ||
          defaultTargetPlatform == TargetPlatform.iOS);

  static Future<void> fire(TouchHaptic kind) async {
    if (!enabled) return;
    switch (kind) {
      case TouchHaptic.selection:
        await HapticFeedback.selectionClick();
      case TouchHaptic.light:
        await HapticFeedback.lightImpact();
      case TouchHaptic.medium:
        await HapticFeedback.mediumImpact();
      case TouchHaptic.heavy:
        await HapticFeedback.heavyImpact();
    }
  }

  static Future<void> selection() => fire(TouchHaptic.selection);
  static Future<void> light() => fire(TouchHaptic.light);
  static Future<void> medium() => fire(TouchHaptic.medium);
  static Future<void> heavy() => fire(TouchHaptic.heavy);

  /// 普通点击的震动 + 原回调。
  static VoidCallback? onTap(
    VoidCallback? callback, {
    TouchHaptic haptic = TouchHaptic.selection,
  }) {
    if (callback == null) return null;
    return () {
      unawaited(fire(haptic));
      callback();
    };
  }

  /// 带值的开关 / 选择回调。
  static ValueChanged<T>? onChanged<T>(
    ValueChanged<T>? callback, {
    TouchHaptic haptic = TouchHaptic.selection,
  }) {
    if (callback == null) return null;
    return (value) {
      unawaited(fire(haptic));
      callback(value);
    };
  }
}

/// 带 Material 水波纹与按压缩放的可点击容器。
///
/// 自带一层透明 `Material`，因此即使被放在没有 Material 祖先的布局里，
/// `InkWell` 的水波纹也能正常显示；不使用全局关闭 splash 的做法。
class AppPressable extends StatefulWidget {
  const AppPressable({
    super.key,
    required this.onTap,
    required this.child,
    this.onLongPress,
    this.borderRadius,
    this.shape,
    this.haptic = TouchHaptic.selection,
    this.pressedScale = 0.96,
    this.splashColor,
    this.highlightColor,
  });

  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  final Widget child;
  final BorderRadius? borderRadius;
  final ShapeBorder? shape;
  final TouchHaptic haptic;
  final double pressedScale;
  final Color? splashColor;
  final Color? highlightColor;

  @override
  State<AppPressable> createState() => _AppPressableState();
}

class _AppPressableState extends State<AppPressable> {
  bool _pressed = false;
  bool _hovered = false;
  bool _focused = false;

  void _setPressed(bool value) {
    if (!mounted || _pressed == value) return;
    setState(() => _pressed = value);
  }

  void _setHovered(bool value) {
    if (!mounted || _hovered == value) return;
    setState(() => _hovered = value);
  }

  void _setFocused(bool value) {
    if (!mounted || _focused == value) return;
    setState(() => _focused = value);
  }

  @override
  Widget build(BuildContext context) {
    final shape = widget.shape;
    final radius = widget.borderRadius;
    final scheme = Theme.of(context).colorScheme;
    final interactive = widget.onTap != null;
    return MouseRegion(
      cursor: interactive ? SystemMouseCursors.click : MouseCursor.defer,
      onEnter: (_) => _setHovered(true),
      onExit: (_) => _setHovered(false),
      child: AnimatedScale(
        scale: _pressed && interactive ? widget.pressedScale : 1.0,
        duration: AppMotion.press,
        curve: AppCurve.press,
        child: Material(
          type: MaterialType.transparency,
          shape: shape,
          borderRadius: shape == null ? radius : null,
          clipBehavior: Clip.antiAlias,
          child: Stack(
            children: [
              InkWell(
                customBorder: shape,
                borderRadius: shape == null ? radius : null,
                splashColor: widget.splashColor,
                highlightColor: widget.highlightColor,
                hoverColor: scheme.surfaceContainerHighest
                    .withValues(alpha: _hovered ? 0.35 : 0.0),
                focusColor: scheme.primary.withValues(alpha: 0.14),
                enableFeedback: false,
                onHighlightChanged: _setPressed,
                onFocusChange: _setFocused,
                onTap: TouchFeedback.onTap(widget.onTap, haptic: widget.haptic),
                onLongPress: widget.onLongPress == null
                    ? null
                    : () {
                        unawaited(TouchFeedback.heavy());
                        widget.onLongPress!();
                      },
                child: widget.child,
              ),
              // 悬停/键盘焦点覆盖层：部分卡片自带不透明底色，InkWell 的水波纹
              // 与 hoverColor 会被底色盖住，这里用前景轻量高亮保证鼠标反馈可见。
              if (interactive)
                Positioned.fill(
                  child: IgnorePointer(
                    child: AnimatedContainer(
                      duration: AppMotion.press,
                      curve: AppCurve.press,
                      decoration: BoxDecoration(
                        color: _focused
                            ? scheme.primary.withValues(alpha: 0.10)
                            : (_hovered
                                ? scheme.onSurface.withValues(alpha: 0.05)
                                : Colors.transparent),
                        borderRadius: shape is CircleBorder
                            ? BorderRadius.circular(999)
                            : (radius ?? BorderRadius.circular(12)),
                        border: _focused
                            ? Border.all(
                                color: scheme.primary.withValues(alpha: 0.75),
                                width: 1.5)
                            : null,
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}