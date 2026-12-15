import 'dart:io' as io;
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

/// 封面：网络地址走带防盗链的图片通道，本地文件直接读盘（同一个入口）。
///
/// 本地曲目以前在这里只能落占位图（歌曲封面在曲库落地成文件路径，网络组件不认），
/// 现在播放页 / 迷你条 / 队列 / 弹层共用这一个入口，都能显示内嵌封面。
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
    image: NcmImageProvider(url),
    width: width,
    height: height,
    fit: fit,
    errorBuilder: err,
  );
}
