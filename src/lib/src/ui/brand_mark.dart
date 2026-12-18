import 'dart:math' as math;

import 'package:flutter/material.dart';

/// 品牌标识（Brand Mark）＝**应用图标本体**，任何尺寸都由同一段几何绘制。
///
/// 2026-12-19 简约版：纯色圆角底 + 单色双符干音符，无渐变、无光晕、无投影。
/// 配色不再写死品牌紫，而是取当前 Material 3 主题的 primaryContainer /
/// onPrimaryContainer：莫奈取色开着时跟着当前歌曲封面动态变化，关闭时回退
/// 默认紫色主题，与应用其余控件保持一致。
///
/// 几何与 `_setup\make_icon.ps1` / Android 矢量自适应前景（同一套坐标）对齐。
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
    final scheme = Theme.of(context).colorScheme;
    return SizedBox(
      width: size,
      height: size,
      child: CustomPaint(
        painter: _BrandPainter(
          square: square,
          background: scheme.primaryContainer,
          foreground:
              square ? scheme.onPrimaryContainer : scheme.primary,
        ),
      ),
    );
  }
}

/// 1024 基准下的音符几何。所有端（Flutter / PowerShell / Android）共用同一套坐标。
///
/// 音符取「水平横梁 + 垂直双符干 + 水平双符头」的端正站姿，不再用斜梁/斜椭圆，
/// 包围盒严格落在画布中心 (512,512)，桌面图标不会看起来向上/向左歪。
Path brandNotePath(double s, {double dx = 0, double dy = 0}) {
  final k = s / 1024.0;
  Offset p(double x, double y) => Offset((x + dx) * k, (y + dy) * k);

  // 全部坐标已整体平移 (+6,-6)，让外接矩形 x=224..800 / y=244..780
  // 的中心正好是 (512,512)。
  final stemLeft = Path()
    ..addPolygon([
      p(388, 244),
      p(464, 244),
      p(464, 684),
      p(388, 684),
    ], true);
  final stemRight = Path()
    ..addPolygon([
      p(716, 244),
      p(792, 244),
      p(792, 684),
      p(716, 684),
    ], true);
  final beam = Path()
    ..addPolygon([
      p(388, 244),
      p(792, 244),
      p(792, 330),
      p(388, 330),
    ], true);

  Path head(double cx, double cy) {
    return Path()
      ..addOval(Rect.fromCenter(
          center: p(cx, cy), width: 248 * k, height: 192 * k));
  }

  var out = Path.combine(PathOperation.union, stemLeft, stemRight);
  out = Path.combine(PathOperation.union, out, beam);
  out = Path.combine(PathOperation.union, out, head(348, 684));
  out = Path.combine(PathOperation.union, out, head(676, 684));
  return out;
}

class _BrandPainter extends CustomPainter {
  const _BrandPainter({
    required this.square,
    required this.background,
    required this.foreground,
  });

  final bool square;
  final Color background;
  final Color foreground;

  @override
  void paint(Canvas canvas, Size size) {
    final s = size.shortestSide;
    final rect = Offset.zero & Size(s, s);

    if (square) {
      final bg = RRect.fromRectAndRadius(rect, Radius.circular(s * 0.2265));
      canvas.drawRRect(bg, Paint()..color = background);
    }

    canvas.drawPath(brandNotePath(s), Paint()..color = foreground);
  }

  @override
  bool shouldRepaint(_BrandPainter old) =>
      old.square != square ||
      old.background != background ||
      old.foreground != foreground;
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