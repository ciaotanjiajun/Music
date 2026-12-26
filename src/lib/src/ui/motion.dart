import 'package:flutter/animation.dart';
import 'package:flutter/widgets.dart';

/// 全局动效曲线（Material 3 emphasized easing）。
///
/// 所有页面/组件动画统一从这里取值，不再在业务文件里单独定义曲线。
class AppCurve {
  const AppCurve._();

  /// 进入/落位/展开：强调减速。
  static const decelerate = Cubic(0.05, 0.7, 0.1, 1.0);

  /// 退出/收起/反向：强调加速。
  static const accelerate = Cubic(0.3, 0.0, 0.8, 0.15);

  /// 按压缩放：短促减速。
  static const press = Curves.easeOut;

  /// 持续旋转与进度：线性。
  static const linear = Curves.linear;
}

/// 全局动效时长档位。
///
/// 使用口径：
/// - 按压反馈 90ms（缩放 0.96–0.98）；
/// - 浮层/小反馈 120ms；
/// - 小状态与选中控件 180ms；
/// - 页签/分段/菜单 240ms；
/// - 歌词与大内容 300–320ms；
/// - 退出统一使用 [AppCurve.accelerate]；
/// - 持续旋转/进度类使用 [AppCurve.linear]。
class AppMotion {
  const AppMotion._();

  static const Duration press = Duration(milliseconds: 90);
  static const Duration micro = Duration(milliseconds: 120);
  static const Duration smallState = Duration(milliseconds: 180);
  static const Duration tab = Duration(milliseconds: 240);
  static const Duration pageReveal = Duration(milliseconds: 180);
  static const Duration largeContent = Duration(milliseconds: 300);
  static const Duration lyrics = Duration(milliseconds: 320);
  static const Duration route = Duration(milliseconds: 300);

  /// 播放/暂停图标切换（落在小状态档内）。
  static const Duration iconSwap = Duration(milliseconds: 160);

  /// 扫码加载态 -> 二维码淡入。
  static const Duration qrReveal = Duration(milliseconds: 200);
}

/// 统一页面转场：淡入 + 轻微上移（约 12dp），退出使用加速曲线。
///
/// Android / Windows / Linux 共用同一构建器，不按平台各走一套观感。
class AppPageTransitionsBuilder extends PageTransitionsBuilder {
  const AppPageTransitionsBuilder();

  @override
  Widget buildTransitions<T>(
    PageRoute<T> route,
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    if (MediaQuery.maybeOf(context)?.disableAnimations ?? false) {
      return child;
    }
    final curved = CurvedAnimation(
      parent: animation,
      curve: AppCurve.decelerate,
      reverseCurve: AppCurve.accelerate,
    );
    final fade = Tween<double>(begin: 0, end: 1).animate(curved);
    final slide = Tween<Offset>(
      begin: const Offset(0, 0.018),
      end: Offset.zero,
    ).animate(curved);
    return FadeTransition(
      opacity: fade,
      child: SlideTransition(position: slide, child: child),
    );
  }
}