import '../services/rust_platform_io.dart';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import '../services/network_router.dart';
import '../ui/source_image.dart';

/// 封面取色（Monet/莫奈动态取色）。
///
/// 从专辑封面里挑出一个鲜艳、明度适中的代表色，交给
/// [ColorScheme.fromSeed] 生成一整套 Material You 十色调色板，
/// 让全局强调色 / 进度条 / 播放页背景渐变都随封面变化。
///
/// 取色为纯 Dart（dart:ui 解码 + 逐像素采样），不依赖额外插件。
/// 本地曲目的封面是磁盘文件（`library\covers\`），走读盘；网络封面走 http。
Future<Color?> extractAccentFromCover(String url) async {
  if (url.isEmpty) return null;
  final local = isLocalImagePath(url);
  try {
    if (local) {
      final bytes = await rustReadFileBytes(url);
      if (bytes == null || bytes.isEmpty) return null;
      return bytes.isEmpty ? null : await _accentFromBytes(bytes);
    }
    final uri = Uri.parse(sourceImgUrl(url));
    final resp = await NetworkRouter.instance.get(
      uri,
      purpose: NetworkRouter.instance.purposeForUrl(uri.toString()),
      headers: sourceImgHeaders,
      timeout: const Duration(seconds: 8),
    );
    if (resp.statusCode != 200 || resp.bodyBytes.isEmpty) return null;
    return await _accentFromBytes(resp.bodyBytes);
  } catch (_) {
    return null;
  }
}

Future<Color?> _accentFromBytes(Uint8List bytes) async {
  // 解码到 64x64 小图，够取色又快。
  final codec = await ui.instantiateImageCodec(bytes, targetWidth: 64);
  final frame = await codec.getNextFrame();
  final img = frame.image;
  final data = await img.toByteData(format: ui.ImageByteFormat.rawRgba);
  if (data == null) return null;
  final px = data.buffer.asUint8List();

  // 按色相分桶（12 桶 x 30°），只收鲜艳像素。取「面积最大的鲜艳主色」而非
  // 单个最亮点——单点容易被绿叶、高光、噪点带偏，分桶取主色更贴封面整体。
  const buckets = 12;
  final cnt = List<int>.filled(buckets, 0);
  final rS = List<int>.filled(buckets, 0);
  final gS = List<int>.filled(buckets, 0);
  final bS = List<int>.filled(buckets, 0);
  final satS = List<double>.filled(buckets, 0);
  int rAll = 0, gAll = 0, bAll = 0, nAll = 0;

  for (var i = 0; i + 3 < px.length; i += 4) {
    final r = px[i], g = px[i + 1], b = px[i + 2];
    rAll += r;
    gAll += g;
    bAll += b;
    nAll++;
    final maxc = r > g ? (r > b ? r : b) : (g > b ? g : b);
    final minc = r < g ? (r < b ? r : b) : (g < b ? g : b);
    final l = (maxc + minc) / 2 / 255; // 明度 0..1
    if (l < 0.16 || l > 0.92) continue; // 太暗/太亮的不要
    final delta = (maxc - minc).toDouble();
    final sat = maxc == 0 ? 0.0 : delta / maxc; // 饱和度 0..1
    if (sat < 0.20) continue; // 只要鲜艳色（灰/白/黑不参与主色）
    final hsl = HSLColor.fromColor(Color.fromARGB(255, r, g, b));
    final bi = (hsl.hue / 30).floor() % buckets;
    cnt[bi]++;
    rS[bi] += r;
    gS[bi] += g;
    bS[bi] += b;
    satS[bi] += sat;
  }

  // 在像素够多的色相桶里，挑「面积大且鲜艳」的主色（面积 x 平均饱和加权）。
  var best = -1;
  double bestW = -1;
  for (var bi = 0; bi < buckets; bi++) {
    if (cnt[bi] == 0) continue;
    final w = cnt[bi] * (satS[bi] / cnt[bi]); // 面积 x 平均饱和
    if (w > bestW) {
      bestW = w;
      best = bi;
    }
  }

  if (best >= 0) {
    final c = Color.fromARGB(255, rS[best] ~/ cnt[best], gS[best] ~/ cnt[best],
        bS[best] ~/ cnt[best]);
    // 选到鲜艳主色：略提饱和/明度，让动态色更精神但不刺眼。
    return _boost(c, 1.10, 1.05);
  }
  // 没有鲜艳色：退回平均色（低饱和封面）。
  if (nAll == 0) return null;
  return Color.fromARGB(255, rAll ~/ nAll, gAll ~/ nAll, bAll ~/ nAll);
}

/// 轻微提升饱和度/明度，保持色相不变。
Color _boost(Color c, double satFactor, double lightFactor) {
  final hsl = HSLColor.fromColor(c);
  final s = (hsl.saturation * satFactor).clamp(0.0, 1.0);
  final l = (hsl.lightness * lightFactor).clamp(0.0, 1.0);
  return hsl.withSaturation(s).withLightness(l).toColor();
}

