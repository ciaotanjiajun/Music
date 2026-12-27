import 'dart:math' as math;

import 'package:flutter/material.dart';

/// 品牌标识容器形状。
///
/// [square] 为默认圆角方形品牌块，[circle] 为设置项使用的正圆形变体，
/// [note] 为透明底单音符。
enum BrandMarkShape { square, circle, note }

/// 品牌标识（Brand Mark）＝**应用图标本体**，任何尺寸都由同一段几何绘制。
///
/// 2026-12-19 简约版：纯色圆角底 + 单一超大音符（参考 QQ 音乐 / SPlayer 的
/// 大主体图标思路），去掉原先占满画面的双符干方块感。设置列表行等需要
/// 圆形底座的位置显式使用 [BrandMark.circle]，其余位置保持默认 [BrandMarkShape.square]。
/// 配色不再写死品牌紫，而是取当前 Material 3 主题 token：默认方形与透明底单音符
/// 使用 primaryContainer / onPrimaryContainer，圆形设置图标使用 surfaceContainerHighest /
/// primary，与同页 SettingsIconBox 保持一致；也支持通过 background / foreground 覆盖。
/// 莫奈取色开着时跟着当前歌曲封面动态变化，关闭时回退默认主题，与应用其余控件保持一致。
///
/// 几何与 `_setup\make_icon.ps1` / Android 矢量自适应前景（同一套坐标）对齐。
///
/// 用 CustomPainter 而不是贴图：应用内任意 dp 都矢量清晰，也不会出现
/// 「桌面一套、安卓一套、应用内又是另一套」的漂移。
class BrandMark extends StatelessWidget {
  const BrandMark({
    super.key,
    this.size = 96,
    bool square = true,
    BrandMarkShape? shape,
    this.background,
    this.foreground,
  }) : shape = shape ?? (square ? BrandMarkShape.square : BrandMarkShape.note);

  /// 正圆形品牌标识：38dp 设置图标等圆形底座使用。
  ///
  /// 默认圆底为 [ColorScheme.surfaceContainerHighest]、音符为
  /// [ColorScheme.primary]，与设置页其它 [SettingsIconBox] 一致；可通过
  /// [background] / [foreground] 显式覆盖。
  const BrandMark.circle({
    super.key,
    this.size = 96,
    this.background,
    this.foreground,
  }) : shape = BrandMarkShape.circle;

  /// 容器边长（dp）。
  final double size;

  /// 形状：默认圆角方形，设置页 logo 显式使用正圆形。
  final BrandMarkShape shape;

  /// 可选圆底颜色覆盖；空值按当前形状使用主题默认 token。
  final Color? background;

  /// 可选前景颜色覆盖；空值按当前形状使用主题默认 token。
  final Color? foreground;

  /// 兼容旧布尔口径：true = 圆角方形，false = 透明底单音符。
  bool get square => shape == BrandMarkShape.square;

  /// 当前形状实际使用的圆底颜色：圆形走设置图标灰圆底，其余保持品牌底色。
  Color resolveBackground(ColorScheme scheme) =>
      background ??
      (shape == BrandMarkShape.circle
          ? scheme.surfaceContainerHighest
          : scheme.primaryContainer);

  /// 当前形状实际使用的前景颜色：方形保持 onPrimaryContainer，其余走 primary。
  Color resolveForeground(ColorScheme scheme) =>
      foreground ??
      (shape == BrandMarkShape.square
          ? scheme.onPrimaryContainer
          : scheme.primary);

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return SizedBox(
      width: size,
      height: size,
      child: CustomPaint(
        painter: _BrandPainter(
          shape: shape,
          background: resolveBackground(scheme),
          foreground: resolveForeground(scheme),
        ),
      ),
    );
  }
}

/// 音符相对 1024 画布的缩放：0.76 对齐 QQ 图标主体比例（约 50% 最长边），
/// 不再贴满自适应图标圆形安全区（Android 前景矢量同步用 0.53 组缩放）。
const double brandNoteScale = 0.76;

/// 1024 基准下的光学校正：左下符头实心面积大、右上符尾细，按外接框居中时
/// 着色面积重心约在 x=0.469，视觉偏左。整体右移 30px 让着色面积重心回到
/// 画布水平中心 ±0.5%；外接框左留白约 310px、右约 246px 是预期结果，
/// 不得再按外接框自动回中。各端图标与 [brandCircleNotePath] 共用这一偏移。
const double brandNoteOpticalOffsetX = 30.0;

/// 1024 基准下的单音符几何。所有端（Flutter / PowerShell / Android）共用同一套坐标。
///
/// 结构对齐 QQ 音乐：圆角符头 + 圆角竖符干 + 右上弯钩符尾。
/// 符头 -22° 倾斜；按 [brandNoteScale] 绕外接框中心 (514,515) 缩小并回正到 (512,512)，
/// 再整体右移 [brandNoteOpticalOffsetX] 做视觉重心校正。
Path brandNotePath(double s, {double dx = 0, double dy = 0}) {
  final k = s / 1024.0;
  Offset p(double x, double y) => Offset(
        s / 2 + (x - 514) * k * brandNoteScale + (brandNoteOpticalOffsetX + dx) * k,
        s / 2 + (y - 515) * k * brandNoteScale + dy * k,
      );

  // 符尾：从符干顶部向右下扫出的弯钩。
  final flag = Path()
    ..moveTo(p(505, 189).dx, p(505, 189).dy)
    ..cubicTo(p(675, 194).dx, p(675, 194).dy, p(805, 289).dx, p(805, 289).dy,
        p(821, 479).dx, p(821, 479).dy)
    ..cubicTo(p(783, 379).dx, p(783, 379).dy, p(693, 315).dx, p(693, 315).dy,
        p(505, 307).dx, p(505, 307).dy)
    ..close();

  // 符干：圆角竖条，全部经 p() 与旗面/符头共用中心与 brandNoteScale 缩放；
  // 顶部收进旗面覆盖区（y=220 在旗面 189..307 内），避免圆帽从旗面上方露出。
  final stemTopLeft = p(505, 220);
  final stemBottomRight = p(593, 710);
  final stem = Path()
    ..addRRect(RRect.fromLTRBR(
      stemTopLeft.dx,
      stemTopLeft.dy,
      stemBottomRight.dx,
      stemBottomRight.dy,
      Radius.circular(44 * k * brandNoteScale),
    ));

  // 符头：-22° 倾斜椭圆（4 段三次贝塞尔，避免多边形折线）。
  const cx = 402.0, cy = 694.0, rx = 200.0, ry = 162.0;
  const rot = -22 * math.pi / 180;
  final cosR = math.cos(rot);
  final sinR = math.sin(rot);
  Offset e(double ux, double uy) {
    final x = cx + ux * cosR - uy * sinR;
    final y = cy + ux * sinR + uy * cosR;
    return p(x, y);
  }

  const kappa = 0.5522847498307936;
  Offset kx(double v) => e(v, 0);
  Offset ky(double v) => e(0, v);
  Offset kxy(double ax, double ay) => e(ax, ay);
  final a = kx(rx);
  final head = Path()
    ..moveTo(a.dx, a.dy)
    ..cubicTo(kxy(rx, kappa * ry).dx, kxy(rx, kappa * ry).dy,
        kxy(kappa * rx, ry).dx, kxy(kappa * rx, ry).dy, ky(ry).dx, ky(ry).dy)
    ..cubicTo(
        kxy(-kappa * rx, ry).dx,
        kxy(-kappa * rx, ry).dy,
        kxy(-rx, kappa * ry).dx,
        kxy(-rx, kappa * ry).dy,
        kx(-rx).dx,
        kx(-rx).dy)
    ..cubicTo(
        kxy(-rx, -kappa * ry).dx,
        kxy(-rx, -kappa * ry).dy,
        kxy(-kappa * rx, -ry).dx,
        kxy(-kappa * rx, -ry).dy,
        ky(-ry).dx,
        ky(-ry).dy)
    ..cubicTo(kxy(kappa * rx, -ry).dx, kxy(kappa * rx, -ry).dy,
        kxy(rx, -kappa * ry).dx, kxy(rx, -kappa * ry).dy, a.dx, a.dy)
    ..close();

  var out = Path.combine(PathOperation.union, flag, stem);
  out = Path.combine(PathOperation.union, out, head);
  return out;
}

/// 正圆形品牌标识内使用的音符路径：直接复用已含光学校正的 [brandNotePath]。
/// 不得再按外接框中心回中，否则会抵消 [brandNoteOpticalOffsetX] 的右移。
Path brandCircleNotePath(double s) => brandNotePath(s);

class _BrandPainter extends CustomPainter {
  const _BrandPainter({
    required this.shape,
    required this.background,
    required this.foreground,
  });

  final BrandMarkShape shape;
  final Color background;
  final Color foreground;

  @override
  void paint(Canvas canvas, Size size) {
    final s = size.shortestSide;
    final rect = Offset.zero & Size(s, s);

    if (shape == BrandMarkShape.square) {
      final bg = RRect.fromRectAndRadius(rect, Radius.circular(s * 0.2265));
      canvas.drawRRect(bg, Paint()..color = background);
    } else if (shape == BrandMarkShape.circle) {
      canvas.drawOval(rect, Paint()..color = background);
    }

    final note =
        shape == BrandMarkShape.circle ? brandCircleNotePath(s) : brandNotePath(s);
    canvas.drawPath(note, Paint()..color = foreground);
  }

  @override
  bool shouldRepaint(_BrandPainter old) =>
      old.shape != shape ||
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
