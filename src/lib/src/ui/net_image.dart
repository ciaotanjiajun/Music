import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;

/// 网易云图片 CDN 请求头（部分环境下防盗链会校验 Referer/UA）。
const Map<String, String> ncmImgHeaders = {
  'Referer': 'https://music.163.com/',
  'User-Agent':
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/122.0.0.0 Safari/537.36',
};

/// 归一化网易云图片地址：`//p1.music.126.net/..`、`http://..` → `https://..`。
String ncmImgUrl(String url) {
  final u = url.trim();
  if (u.isEmpty) return '';
  if (u.startsWith('//')) return 'https:$u';
  if (u.startsWith('http://')) return 'https://${u.substring(7)}';
  return u;
}

/// 同一张图的候选地址：原地址 + p1/p2/p3.music.126.net 节点轮换
/// （同一路径在各节点通用，单节点抽风时换一个就能拉到）。
List<String> _imgCandidates(String url) {
  final u = ncmImgUrl(url);
  final out = <String>[u];
  final m = RegExp(r'^https://p\d\.music\.126\.net/').firstMatch(u);
  if (m != null) {
    final path = u.substring(m.group(0)!.length);
    for (final n in ['1', '2', '3']) {
      final cand = 'https://p$n.music.126.net/$path';
      if (!out.contains(cand)) out.add(cand);
    }
  }
  return out;
}

/// 用 `http` 显式拉取字节再解码的图片 Provider。
///
/// 直接用 `Image.network` / `NetworkImage` 在 Windows 上对网易云 CDN 的
/// 加载不稳定（网络连通、地址正确仍常落占位图）。这里改走与业务接口一致的
/// `http` 客户端取字节，再交给 Flutter 解码，稳定拿到真实封面/头像。
class NcmImageProvider extends ImageProvider<NcmImageProvider> {
  final String url;
  const NcmImageProvider(this.url);

  @override
  Future<NcmImageProvider> obtainKey(ImageConfiguration configuration) =>
      SynchronousFuture<NcmImageProvider>(this);

  @override
  ImageStreamCompleter loadImage(
      NcmImageProvider key, ImageDecoderCallback decode) {
    return OneFrameImageStreamCompleter(_fetchAndDecode(decode));
  }

  Future<ImageInfo> _fetchAndDecode(ImageDecoderCallback decode) async {
    // 网易云图片 CDN 节点会偶发拉不到：重试 + p1/p2/p3 节点轮换后再放弃。
    Object? lastErr;
    for (final cand in _imgCandidates(url)) {
      for (var attempt = 0; attempt < 2; attempt++) {
        try {
          final resp = await http
              .get(Uri.parse(ncmImgUrl(cand)), headers: ncmImgHeaders)
              .timeout(const Duration(seconds: 12));
          if (resp.statusCode != 200) {
            throw Exception('image http ${resp.statusCode}');
          }
          final codec =
              await decode(await ui.ImmutableBuffer.fromUint8List(resp.bodyBytes));
          final frame = await codec.getNextFrame();
          return ImageInfo(image: frame.image);
        } catch (e) {
          lastErr = e;
        }
      }
    }
    throw lastErr ?? Exception('image load failed');
  }

  @override
  bool operator ==(Object other) =>
      other is NcmImageProvider && other.url == url;

  @override
  int get hashCode => url.hashCode;
}

/// 带网络图片的 Provider（`CircleAvatar.backgroundImage` 等使用）。
ImageProvider<Object> ncmImageProvider(String url) => NcmImageProvider(url);

/// 网络图片：修正协议相对地址 + 显式拉取字节解码，
/// 加载失败或地址为空时回退到占位图。
Widget ncmImage(
  String url, {
  double? width,
  double? height,
  BoxFit? fit,
  Widget Function(BuildContext, Object, StackTrace?)? errorBuilder,
  Widget placeholder = const Icon(Icons.music_note_rounded),
}) {
  Widget err(BuildContext c, Object e, StackTrace? s) =>
      errorBuilder?.call(c, e, s) ?? placeholder;
  final u = ncmImgUrl(url);
  if (u.isEmpty) {
    return SizedBox(
      width: width,
      height: height,
      child: errorBuilder != null
          ? Builder(builder: (c) => errorBuilder(c, 'no-image', StackTrace.empty))
          : placeholder,
    );
  }
  return Image(
    image: NcmImageProvider(url),
    width: width,
    height: height,
    fit: fit,
    errorBuilder: err,
  );
}
