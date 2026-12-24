import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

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

  void _setPressed(bool value) {
    if (!mounted || _pressed == value) return;
    setState(() => _pressed = value);
  }

  @override
  Widget build(BuildContext context) {
    final shape = widget.shape;
    final radius = widget.borderRadius;
    return AnimatedScale(
      scale: _pressed && widget.onTap != null ? widget.pressedScale : 1.0,
      duration: const Duration(milliseconds: 90),
      curve: Curves.easeOut,
      child: Material(
        type: MaterialType.transparency,
        shape: shape,
        borderRadius: shape == null ? radius : null,
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          customBorder: shape,
          borderRadius: shape == null ? radius : null,
          splashColor: widget.splashColor,
          highlightColor: widget.highlightColor,
          enableFeedback: false,
          onHighlightChanged: _setPressed,
          onTap: TouchFeedback.onTap(widget.onTap, haptic: widget.haptic),
          onLongPress: widget.onLongPress == null
              ? null
              : () {
                  unawaited(TouchFeedback.heavy());
                  widget.onLongPress!();
                },
          child: widget.child,
        ),
      ),
    );
  }
}