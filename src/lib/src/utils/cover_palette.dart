import 'dart:async';
import 'dart:isolate';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import '../ui/source_image.dart';

/// 封面取色（Monet/莫奈动态取色）。
///
/// 从专辑封面里挑出一个鲜艳、明度适中的代表色，交给
/// [ColorScheme.fromSeed] 生成一整套 Material You 十色调色板，
/// 让全局强调色 / 进度条 / 播放页背景渐变都随封面变化。
///
/// 字节统一来自 [SourceImageProvider.loadBytes]：与图片显示、预取、本地读盘共享
/// 同一个进行中 Future 和同一份 LRU 字节缓存，不会重复下载或重复读盘；
/// 64x64 缩放解码后，像素分桶统计交给常驻后台 worker，不占用 UI isolate。
Future<Color?> extractAccentFromCover(String url) async {
  if (url.isEmpty) return null;
  try {
    final bytes = await SourceImageProvider.loadBytes(url);
    if (bytes.isEmpty) return null;
    return await _accentFromBytes(bytes);
  } catch (_) {
    return null;
  }
}

Future<Color?> _accentFromBytes(Uint8List bytes) async {
  ui.Codec? codec;
  ui.Image? img;
  try {
    // 解码到 64x64 小图，够取色又快。
    codec = await ui.instantiateImageCodec(bytes, targetWidth: 64);
    final frame = await codec.getNextFrame();
    img = frame.image;
    final data = await img.toByteData(format: ui.ImageByteFormat.rawRgba);
    if (data == null) return null;
    final px = data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
    final rgb = await _PaletteWorker.analyze(px);
    if (rgb == null || rgb.length < 3) return null;
    final c = Color.fromARGB(255, rgb[0], rgb[1], rgb[2]);
    if (rgb.length > 3 && rgb[3] == 1) {
      // 选到鲜艳主色：略提饱和/明度，让动态色更精神但不刺眼。
      return _boost(c, 1.10, 1.05);
    }
    return c;
  } catch (_) {
    return null;
  } finally {
    img?.dispose();
    codec?.dispose();
  }
}

/// 轻微提升饱和度/明度，保持色相不变。
Color _boost(Color c, double satFactor, double lightFactor) {
  final hsl = HSLColor.fromColor(c);
  final s = (hsl.saturation * satFactor).clamp(0.0, 1.0);
  final l = (hsl.lightness * lightFactor).clamp(0.0, 1.0);
  return hsl.withSaturation(s).withLightness(l).toColor();
}

class _PaletteWorker {
  static SendPort? _command;
  static Future<SendPort>? _starting;
  static ReceivePort? _replies;
  static final Map<int, Completer<List<int>?>> _pending =
      <int, Completer<List<int>?>>{};
  static int _seq = 0;

  static Future<List<int>?> analyze(Uint8List rgba) async {
    final port = await _ensure();
    final seq = ++_seq;
    final completer = Completer<List<int>?>();
    _pending[seq] = completer;
    try {
      port.send(<Object?>[
        seq,
        TransferableTypedData.fromList(<Uint8List>[rgba]),
      ]);
    } catch (_) {
      _pending.remove(seq);
      return null;
    }
    return completer.future.timeout(const Duration(seconds: 3), onTimeout: () {
      _pending.remove(seq);
      return null;
    });
  }

  static Future<SendPort> _ensure() {
    final existing = _command;
    if (existing != null) return Future<SendPort>.value(existing);
    return _starting ??= _start();
  }

  static Future<SendPort> _start() async {
    final replies = ReceivePort();
    _replies = replies;
    replies.listen((message) {
      if (message is! List || message.length < 3) return;
      final seq = message[0] as int;
      final ok = message[1] as bool;
      final payload = message[2];
      final completer = _pending.remove(seq);
      if (completer == null || completer.isCompleted) return;
      if (ok && payload is List<int>) {
        completer.complete(payload);
      } else {
        completer.complete(null);
      }
    });
    try {
      final handshake = ReceivePort();
      final isolate = await Isolate.spawn<_PaletteWorkerInit>(
        _paletteWorkerMain,
        _PaletteWorkerInit(handshake.sendPort, replies.sendPort),
        debugName: 'music-palette',
      );
      final commandPort = await handshake.first.timeout(
        const Duration(seconds: 5),
      );
      handshake.close();
      if (commandPort is! SendPort) {
        isolate.kill(priority: Isolate.immediate);
        throw StateError('palette worker handshake failed');
      }
      _command = commandPort;
      isolate.addErrorListener(replies.sendPort);
      return commandPort;
    } catch (_) {
      _starting = null;
      _replies?.close();
      _replies = null;
      rethrow;
    }
  }
}

class _PaletteWorkerInit {
  const _PaletteWorkerInit(this.handshake, this.replies);
  final SendPort handshake;
  final SendPort replies;
}

void _paletteWorkerMain(_PaletteWorkerInit init) {
  final commands = ReceivePort();
  init.handshake.send(commands.sendPort);
  commands.listen((message) {
    if (message is! List || message.length < 2) return;
    final seq = message[0] as int;
    final data = message[1] as TransferableTypedData;
    final bytes = data.materialize().asUint8List();
    List<int>? result;
    try {
      result = _analyzePixels(bytes);
    } catch (_) {
      result = null;
    }
    init.replies.send(<Object?>[seq, result != null, result]);
  });
}

List<int>? _analyzePixels(Uint8List px) {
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
    final hue = _hueOf(r, g, b, maxc, minc, delta);
    final bi = (hue / 30).floor() % buckets;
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
    return <int>[
      rS[best] ~/ cnt[best],
      gS[best] ~/ cnt[best],
      bS[best] ~/ cnt[best],
      1,
    ];
  }
  // 没有鲜艳色：退回平均色（低饱和封面）。
  if (nAll == 0) return null;
  return <int>[rAll ~/ nAll, gAll ~/ nAll, bAll ~/ nAll, 0];
}

double _hueOf(int r, int g, int b, int maxc, int minc, double delta) {
  if (delta == 0) return 0;
  double h;
  if (maxc == r) {
    h = ((g - b) / delta) % 6;
  } else if (maxc == g) {
    h = (b - r) / delta + 2;
  } else {
    h = (r - g) / delta + 4;
  }
  h *= 60;
  if (h < 0) h += 360;
  return h;
}
