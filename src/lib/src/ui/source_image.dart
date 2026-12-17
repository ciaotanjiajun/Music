import 'dart:io' as io;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;

/// 通用图片请求头（不带任何具体音乐源的域名或 Referer）。
const Map<String, String> sourceImgHeaders = {
  'User-Agent':
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/122.0.0.0 Safari/537.36',
};

/// 归一化图片地址：协议相对地址 / http 统一升级为 https。
String sourceImgUrl(String url) {
  final u = url.trim();
  if (u.isEmpty) return '';
  if (u.startsWith('//')) return 'https:$u';
  if (u.startsWith('http://')) return 'https://${u.substring(7)}';
  return u;
}

/// 用 `http` 显式拉取字节再解码的图片 Provider。
///
/// 直接用 `Image.network` / `NetworkImage` 在 Windows 上加载远程封面常不稳定，
/// 这里改走 `http` 客户端取字节，再交给 Flutter 解码。
class SourceImageProvider extends ImageProvider<SourceImageProvider> {
  final String url;
  const SourceImageProvider(this.url);

  @override
  Future<SourceImageProvider> obtainKey(ImageConfiguration configuration) =>
      SynchronousFuture<SourceImageProvider>(this);

  @override
  ImageStreamCompleter loadImage(
      SourceImageProvider key, ImageDecoderCallback decode) {
    return OneFrameImageStreamCompleter(_fetchAndDecode(decode));
  }

  Future<ImageInfo> _fetchAndDecode(ImageDecoderCallback decode) async {
    Object? lastErr;
    final normalized = sourceImgUrl(url);
    for (var attempt = 0; attempt < 2; attempt++) {
      try {
        final resp = await http
            .get(Uri.parse(normalized), headers: sourceImgHeaders)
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
    throw lastErr ?? Exception('image load failed');
  }

  @override
  bool operator ==(Object other) =>
      other is SourceImageProvider && other.url == url;

  @override
  int get hashCode => url.hashCode;
}

/// 带网络图片的 Provider（`CircleAvatar.backgroundImage` 等使用）。
ImageProvider<Object> sourceImageProvider(String url) =>
    SourceImageProvider(url);

/// 这个地址是不是**磁盘上的图片文件**（而不是网络地址）。
///
/// 本地曲目的内嵌封面会落地到 `library\covers\`，`Song.coverUrl` 里放的就是
/// 这个文件路径；这里统一判断，避免调用方到处写 if。
bool isLocalImagePath(String u) {
  if (u.isEmpty) return false;
  final lower = u.toLowerCase();
  if (lower.startsWith('http://') ||
      lower.startsWith('https://') ||
      lower.startsWith('//') ||
      lower.startsWith('data:')) {
    return false;
  }
  try {
    return io.File(u).existsSync();
  } catch (_) {
    return false;
  }
}

/// 封面：网络地址走统一图片通道，本地文件直接读盘（同一个入口）。
Widget sourceImage(
  String url, {
  double? width,
  double? height,
  BoxFit? fit,
  Widget Function(BuildContext, Object, StackTrace?)? errorBuilder,
  Widget placeholder = const Icon(Icons.music_note_rounded),
}) {
  Widget err(BuildContext c, Object e, StackTrace? s) =>
      errorBuilder?.call(c, e, s) ?? placeholder;
  final u = sourceImgUrl(url);
  if (u.isEmpty) {
    return SizedBox(
      width: width,
      height: height,
      child: errorBuilder != null
          ? Builder(builder: (c) => errorBuilder(c, 'no-image', StackTrace.empty))
          : placeholder,
    );
  }
  if (isLocalImagePath(u)) {
    return Image.file(
      io.File(u),
      width: width,
      height: height,
      fit: fit,
      cacheWidth: width == null ? null : (width * 2.5).round(),
      errorBuilder: err,
    );
  }
  return Image(
    image: SourceImageProvider(url),
    width: width,
    height: height,
    fit: fit,
    errorBuilder: err,
  );
}