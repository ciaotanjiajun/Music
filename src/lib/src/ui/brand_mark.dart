import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

/// 品牌标识（Brand Mark）＝**应用图标本体**，任何尺寸都由同一段几何绘制。
///
/// 2026-12-19 视觉焕新：极光音符。
/// - 深夜靛紫圆角底（#2B2064 → #191234 → #0B091B）+ 左上紫光 / 右下青光；
/// - 紫 → 粉 → 青渐变的双符干音符，带柔和投影与光晕；
/// - 几何与 `_setup\make_icon.ps1` / Android 自适应前景（同一张 1024 母版导出）对齐。
///
/// 用 CustomPainter 而不是贴图：应用内任意 dp 都矢量清晰，也不会出现
/// 「桌面一套、安卓一套、应用内又是另一套」的漂移。
class BrandMark extends StatelessWidget {
  const BrandMark({super.key, this.size = 96, this.square = true});

  /// 容器边长（dp）。
  final double size;

  /// true = 圆角方形品牌块（默认，跟启动器图标一致）；false = 只画音符本体（透明底）。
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

/// 1024 基准下的音符几何。所有端（Flutter / PowerShell / Android）共用同一套坐标。
Path brandNotePath(double s, {double dx = 0, double dy = 0}) {
  final k = s / 1024.0;
  Offset p(double x, double y) => Offset((x + dx) * k, (y + dy) * k);

  final stemLeft = Path()
    ..addPolygon([
      p(382, 275),
      p(458, 275),
      p(458, 690),
      p(382, 690),
    ], true);
  final stemRight = Path()
    ..addPolygon([
      p(710, 205),
      p(786, 205),
      p(786, 606),
      p(710, 606),
    ], true);
  final beam = Path()
    ..addPolygon([
      p(382, 262),
      p(786, 178),
      p(786, 264),
      p(382, 348),
    ], true);

  Path head(double cx, double cy) {
    final oval = Path()
      ..addOval(Rect.fromCenter(
          center: Offset.zero, width: 248 * k, height: 192 * k));
    final m = Matrix4.translationValues(cx * k, cy * k, 0)
      ..multiply(Matrix4.rotationZ(-18 * math.pi / 180));
    return oval.transform(m.storage);
  }

  var out = Path.combine(PathOperation.union, stemLeft, stemRight);
  out = Path.combine(PathOperation.union, out, beam);
  out = Path.combine(PathOperation.union, out, head(342, 690));
  out = Path.combine(PathOperation.union, out, head(670, 606));
  return out;
}

class _BrandPainter extends CustomPainter {
  const _BrandPainter({required this.square});

  final bool square;

  @override
  void paint(Canvas canvas, Size size) {
    final s = size.shortestSide;
    final rect = Offset.zero & Size(s, s);

    if (square) {
      final bg = RRect.fromRectAndRadius(rect, Radius.circular(s * 0.2265));
      final shader = const LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: [
          Color(0xFF2B2064),
          Color(0xFF191234),
          Color(0xFF0B091B),
        ],
        stops: [0.0, 0.52, 1.0],
      ).createShader(rect);
      canvas.drawRRect(bg, Paint()..shader = shader);

      canvas.save();
      canvas.clipRRect(bg);
      // 左上紫色柔光
      final g1 = Rect.fromCircle(
          center: Offset(s * 0.28, s * 0.24), radius: s * 0.58);
      canvas.drawCircle(
        g1.center,
        g1.width / 2,
        Paint()
          ..shader = RadialGradient(
            colors: [
              const Color(0xFF8B5CF6).withValues(alpha: 0.42),
              const Color(0xFF8B5CF6).withValues(alpha: 0.0),
            ],
            stops: const [0.0, 1.0],
          ).createShader(g1),
      );
      // 右下青色柔光
      final g2 = Rect.fromCircle(
          center: Offset(s * 0.78, s * 0.82), radius: s * 0.50);
      canvas.drawCircle(
        g2.center,
        g2.width / 2,
        Paint()
          ..shader = RadialGradient(
            colors: [
              const Color(0xFF22D3EE).withValues(alpha: 0.28),
              const Color(0xFF22D3EE).withValues(alpha: 0.0),
            ],
            stops: const [0.0, 1.0],
          ).createShader(g2),
      );
      canvas.restore();
    }

    final note = brandNotePath(s);
    // 柔光
    canvas.drawPath(
      note,
      Paint()
        ..color = const Color(0xFFA78BFA).withValues(alpha: 0.38)
        ..maskFilter = ui.MaskFilter.blur(BlurStyle.normal, s * 0.045),
    );
    // 投影
    canvas.save();
    canvas.translate(0, s * 0.022);
    canvas.drawPath(
      note,
      Paint()
        ..color = const Color(0xFF060412).withValues(alpha: 0.42)
        ..maskFilter = ui.MaskFilter.blur(BlurStyle.normal, s * 0.022),
    );
    canvas.restore();

    // 渐变本体
    final noteRect = Rect.fromLTRB(
        s * 0.215, s * 0.168, s * 0.780, s * 0.797);
    final noteShader = const LinearGradient(
      begin: Alignment.topLeft,
      end: Alignment.bottomRight,
      colors: [
        Color(0xFFD8B4FE),
        Color(0xFFF472B6),
        Color(0xFF38BDF8),
      ],
      stops: [0.0, 0.48, 1.0],
    ).createShader(noteRect);
    canvas.drawPath(note, Paint()..shader = noteShader);
  }

  @override
  bool shouldRepaint(_BrandPainter old) => old.square != square;
}

/// 通知栏 / 状态栏用的单色音符（Android `ic_stat_music` 的 Dart 版，供预览或调试用）。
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
    canvas.drawPath(brandNotePath(s), Paint()..color = color);
  }

  @override
  bool shouldRepaint(_MonoPainter old) => old.color != color;
}

/// 角度换算（供需要绕中心旋转的场合复用）。
double brandRadians(double turns) => turns * 2 * math.pi;