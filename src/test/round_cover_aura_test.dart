import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:music/src/ui/player_page.dart';

void main() {
  test('圆形封面光晕不在封面边缘产生亮白描边环', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    const size = 340;
    const center = size / 2;
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    canvas.drawRect(
      const Rect.fromLTWH(0, 0, 340, 340),
      Paint()..color = const Color(0xFF15121C),
    );
    const CoverAuraPainter(
      primary: Color(0xFFD0BCFF),
      secondary: Color(0xFFFFB4AB),
    ).paint(canvas, const Size(340, 340));
    final image = recorder.endRecording().toImageSync(size, size);
    final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
    expect(data, isNotNull);
    final bytes = data!.buffer.asUint8List();
    final bg = bytes.sublist(0, 4);

    // 封面半径 = halo 半径 * 0.735；采样封面边缘外侧 1–15dp 一圈。
    // 旧实现 4 圈 drawCircle 硬描边在 0.785/0.833/0.881/0.929 半径处会出现
    // 明显亮环（亮度大幅高于背景）；新实现只保留柔和外晕，不应出现亮带。
    var maxLum = 0.0;
    var maxJump = 0.0;
    for (var deg = 0; deg < 360; deg += 5) {
      final rad = deg * math.pi / 180;
      var prev = _lum(bytes, size, center, center, rad, 124.0);
      for (var r = 124.0; r <= 152.0; r += 1.0) {
        final lum = _lum(bytes, size, center, center, rad, r);
        maxLum = math.max(maxLum, lum);
        maxJump = math.max(maxJump, (lum - prev).abs());
        prev = lum;
      }
    }
    final bgLum = 0.299 * bg[0] + 0.587 * bg[1] + 0.114 * bg[2];
    // 没有紧贴封面的亮白环：边缘外圈的最大亮度只比底色高一点（柔光）。
    expect(maxLum - bgLum, lessThan(36.0));
    // 没有硬描边：径向相邻像素亮度变化平滑，不出现突变。
    expect(maxJump, lessThan(8.0));
    image.dispose();
  });
}

double _lum(Uint8List bytes, int size, double cx, double cy, double rad,
    double r) {
  final x = (cx + math.cos(rad) * r).round().clamp(0, size - 1);
  final y = (cy + math.sin(rad) * r).round().clamp(0, size - 1);
  final i = (y * size + x) * 4;
  return 0.299 * bytes[i] + 0.587 * bytes[i + 1] + 0.114 * bytes[i + 2];
}
