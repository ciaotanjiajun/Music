import 'dart:math' as math;

import 'package:flutter/material.dart';

/// 品牌标识（Brand Mark）＝**应用图标本体**，任何尺寸都由同一段几何绘制。
///
/// 口径（2026-12-18 续95 用户要求统一）：
/// 启动器图标、Windows exe 图标、应用内品牌块、通知栏小图标，四处必须是同一张「黑胶」。
/// 几何与 `_setup\make_icon.ps1`（1024 母版）逐项对齐：
/// - 紫色渐变底（#7A5CFF → #3A1A86）+ 左上柔光
/// - 白色唱片盘（半径 0.270）+ 三圈紫色纹路
/// - 金色唱片芯（#FFC857，半径 0.088）+ 白色内环 + 紫色中心孔
///
/// 这里用 CustomPainter 而不是贴图：任意 dp 都是矢量清晰，不必为每条路径出 PNG，
/// 也就不会出现「桌面一套、安卓一套、应用内又是另一套」的漂移。
class BrandMark extends StatelessWidget {
  const BrandMark({super.key, this.size = 96, this.square = true});

  /// 容器边长（dp）。
  final double size;

  /// true = 圆角方形品牌块（默认，跟启动器图标一致）；false = 只画唱片本体。
  final bool square;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: size,
      height: size,
      child: CustomPaint(painter: _BrandPainter(square: square)),
    );
  }
}

class _BrandPainter extends CustomPainter {
  const _BrandPainter({required this.square});

  final bool square;

  @override
  void paint(Canvas canvas, Size size) {
    final s = size.shortestSide;
    final rect = Rect.fromLTWH(0, 0, s, s);

    if (square) {
      final bg = RRect.fromRectAndRadius(
          rect, Radius.circular(s * 0.225));
      final shader = const LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: [
          Color(0xFF7A5CFF),
          Color(0xFF5B38D6),
          Color(0xFF3A1A86),
        ],
        stops: [0.0, 0.55, 1.0],
      ).createShader(rect);
      canvas.drawRRect(bg, Paint()..shader = shader);

      // 左上柔光：让纯色块有光源，跟图标母版一致。
      canvas.save();
      canvas.clipRRect(bg);
      final glowRect = Rect.fromCircle(
        center: Offset(s * 0.30, s * 0.28),
        radius: s * 0.36,
      );
      canvas.drawCircle(
        glowRect.center,
        glowRect.width / 2,
        Paint()
          ..shader = RadialGradient(
            colors: [
              Colors.white.withValues(alpha: 0.22),
              Colors.white.withValues(alpha: 0),
            ],
          ).createShader(glowRect),
      );
      canvas.restore();
    }

    final c = Offset(s / 2, s / 2);

    // 唱片投影（往下 0.02 偏移）
    canvas.drawCircle(
      c + Offset(0, s * 0.02),
      s * 0.270,
      Paint()..color = const Color(0xFF0B0620).withValues(alpha: 0.16),
    );

    // 白色唱片盘
    canvas.drawCircle(c, s * 0.270, Paint()..color = const Color(0xFFFAF7FF));

    // 三圈纹路
    for (final r in <double>[0.223, 0.186, 0.149]) {
      canvas.drawCircle(
        c,
        s * r,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = s * 0.011
          ..color = const Color(0xFF4B2AA8).withValues(alpha: 0.14),
      );
    }

    // 金色唱片芯
    canvas.drawCircle(c, s * 0.088, Paint()..color = const Color(0xFFFFC857));

    // 芯内白环 + 中心孔
    canvas.drawCircle(
      c,
      s * 0.059,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = s * 0.010
        ..color = Colors.white.withValues(alpha: 0.40),
    );
    canvas.drawCircle(c, s * 0.025, Paint()..color = const Color(0xFF3A1A86));
  }

  @override
  bool shouldRepaint(_BrandPainter old) => old.square != square;
}

/// 通知栏 / 状态栏用的单色唱片（Android `ic_stat_music` 的 Dart 版，供预览或调试用）。
class BrandMarkMono extends StatelessWidget {
  const BrandMarkMono({super.key, this.size = 24, this.color});

  final double size;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final c = color ?? Theme.of(context).colorScheme.onSurface;
    return SizedBox(
      width: size,
      height: size,
      child: CustomPaint(painter: _MonoPainter(c)),
    );
  }
}

class _MonoPainter extends CustomPainter {
  const _MonoPainter(this.color);
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final s = size.shortestSide;
    final c = Offset(s / 2, s / 2);
    // evenOdd：外盘实心 + 一圈镂空 = 24dp 下仍能读出「唱片」轮廓。
    final path = Path()
      ..fillType = PathFillType.evenOdd
      ..addOval(Rect.fromCircle(center: c, radius: s * 0.44))
      ..addOval(Rect.fromCircle(center: c, radius: s * 0.30))
      ..addOval(Rect.fromCircle(center: c, radius: s * 0.14))
      ..addOval(Rect.fromCircle(center: c, radius: s * 0.07));
    canvas.drawPath(path, Paint()..color = color);
  }

  @override
  bool shouldRepaint(_MonoPainter old) => old.color != color;
}

/// 角度换算（供需要绕中心旋转的场合复用）。
double brandRadians(double turns) => turns * 2 * math.pi;