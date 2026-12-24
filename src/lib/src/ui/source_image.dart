import 'dart:async';
import 'dart:io' as io;
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../services/network_router.dart';
import 'brand_mark.dart';

/// 通用图片请求头（不带任何具体音乐源的域名或 Referer）。
const Map<String, String> sourceImgHeaders = {
  'User-Agent': 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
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

  /// 原始字节缓存：解决「解码缓存被挤掉 → 又重新下载」的反复刷新。
  ///
  /// Flutter 的 ImageCache 只存解码后的图（默认 100MB），封面一多就被挤掉；
  /// 被挤掉后同一张封面再出现又要走一次网络。这里按 URL 留最近 48 张原图字节
  /// （歌单封面一般 50–150KB），命中就直接解码，不再发请求。
  static const int _bytesCacheLimit = 48;
  static final Map<String, Uint8List> _bytesCache = <String, Uint8List>{};
  static final Set<String> _prefetching = <String>{};

  static Uint8List? _cachedBytes(String url) => _bytesCache[url];

  static void _rememberBytes(String url, Uint8List bytes) {
    if (_bytesCache.containsKey(url)) return;
    if (_bytesCache.length >= _bytesCacheLimit) {
      _bytesCache.remove(_bytesCache.keys.first);
    }
    _bytesCache[url] = bytes;
  }

  /// 后台预取图片字节：切歌前把下一首封面放进字节缓存，
  /// 切过去时不用再等网络请求。
  static void prefetch(String url) {
    final normalized = sourceImgUrl(url);
    if (normalized.isEmpty ||
        isLocalImagePath(normalized) ||
        _bytesCache.containsKey(normalized) ||
        !_prefetching.add(normalized)) {
      return;
    }
    unawaited(() async {
      try {
        final resp = await NetworkRouter.instance.get(
          Uri.parse(normalized),
          purpose: NetworkRouter.instance.purposeForUrl(normalized),
          headers: sourceImgHeaders,
          timeout: const Duration(seconds: 12),
        );
        if (resp.statusCode == 200 && resp.bodyBytes.isNotEmpty) {
          _rememberBytes(normalized, resp.bodyBytes);
        }
      } catch (_) {
        // 预取失败不影响正常加载，显示时还会按常规路径再试。
      } finally {
        _prefetching.remove(normalized);
      }
    }());
  }

  @override
  Future<SourceImageProvider> obtainKey(ImageConfiguration configuration) =>
      SynchronousFuture<SourceImageProvider>(this);

  @override
  ImageStreamCompleter loadImage(
      SourceImageProvider key, ImageDecoderCallback decode) {
    return OneFrameImageStreamCompleter(_fetchAndDecode(decode));
  }

  Future<ImageInfo> _fetchAndDecode(ImageDecoderCallback decode) async {
    final normalized = sourceImgUrl(url);
    var bytes = _cachedBytes(normalized);
    if (bytes == null) {
      Object? lastErr;
      for (var attempt = 0; attempt < 2; attempt++) {
        try {
          final resp = await NetworkRouter.instance.get(
            Uri.parse(normalized),
            purpose: NetworkRouter.instance.purposeForUrl(normalized),
            headers: sourceImgHeaders,
            timeout: const Duration(seconds: 12),
          );
          if (resp.statusCode != 200) {
            throw Exception('image http ${resp.statusCode}');
          }
          bytes = resp.bodyBytes;
          _rememberBytes(normalized, bytes);
          break;
        } catch (e) {
          lastErr = e;
        }
      }
      if (bytes == null) throw lastErr ?? Exception('image load failed');
    }
    final codec = await decode(await ui.ImmutableBuffer.fromUint8List(bytes));
    final frame = await codec.getNextFrame();
    return ImageInfo(image: frame.image);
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

/// 头像地址归一化：网易云头像原图动辄 100KB+，移动网络下缩小到 200×200
/// （服务端裁切，约 10KB），失败率更低、加载也更快。
String avatarImgUrl(String url) {
  final u = sourceImgUrl(url);
  if (u.isEmpty) return '';
  if (u.contains('music.126.net') && !u.contains('param=')) {
    return '$u?param=200y200';
  }
  return u;
}

/// 圆形头像：走统一图片通道 + `errorBuilder`，加载失败时显示人物图标，
/// 不再留一个空荡荡的主题纯色圆。`CircleAvatar.backgroundImage` 无法接管
/// 错误态，之前失败时整块是 primaryContainer 棕色，看起来像「头像没了」。
Widget avatarImage(
  String url, {
  required double size,
  double? iconSize,
  Color? iconColor,
  Color? backgroundColor,
}) {
  final normalized = avatarImgUrl(url);
  final fallback = ColoredBox(
    color: backgroundColor ?? Colors.transparent,
    child: Center(
      child:
          Icon(Icons.person, size: iconSize ?? size * 0.56, color: iconColor),
    ),
  );
  return ClipOval(
    child: SizedBox(
      width: size,
      height: size,
      child: normalized.isEmpty
          ? fallback
          : sourceImage(
              normalized,
              width: size,
              height: size,
              fit: BoxFit.cover,
              errorBuilder: (_, __, ___) => fallback,
            ),
    ),
  );
}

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

/// 动态应用图标回退：封面地址为空（或未提供 errorBuilder 且加载失败）时，
/// 用应用内 [BrandMark] 填满封面区域，颜色跟随当前莫奈主题的
/// `primaryContainer` / `onPrimaryContainer`，不再是写死紫色的静态 PNG。
///
/// 保留宽高参数与裁切；宽高不一致时按短边取方形品牌块并居中适配。
/// 静态 `assets/app_icon.png` 仅用于启动器 / 系统图标，不参与应用内封面渲染。
Widget appIconFallback({double? width, double? height}) {
  return SizedBox(
    width: width,
    height: height,
    child: LayoutBuilder(
      builder: (context, constraints) {
        final w = width ??
            (constraints.hasBoundedWidth ? constraints.maxWidth : null);
        final h = height ??
            (constraints.hasBoundedHeight ? constraints.maxHeight : null);
        final rawSide =
            w != null && h != null ? math.min(w, h) : (w ?? h ?? 96.0);
        final side = rawSide > 0 && rawSide.isFinite ? rawSide : 96.0;
        return ClipRect(
          child: FittedBox(
            fit: BoxFit.contain,
            child: BrandMark(size: side),
          ),
        );
      },
    ),
  );
}

/// 封面：网络地址走统一图片通道，本地文件直接读盘（同一个入口）。
///
/// [placeholder] 不传时回退软件应用图标（[appIconFallback]）；传了 [errorBuilder]
/// 的调用点仍由自己的 errorBuilder 接管空封面与加载失败（如头像用人物图标）。
/// [maxDecodeWidth] 是「没有显式宽高、但也不需要原图」的场景（模糊背景这类）
/// 的解码上限：按 1080 宽解码，既够铺满高分屏，又不会把整张 3000px 封面塞进
/// 解码缓存。
Widget sourceImage(
  String url, {
  double? width,
  double? height,
  BoxFit? fit,
  Widget Function(BuildContext, Object, StackTrace?)? errorBuilder,
  Widget? placeholder,
  double? maxDecodeWidth,
  bool gaplessPlayback = true,
}) {
  Widget fallback() =>
      placeholder ?? appIconFallback(width: width, height: height);
  Widget err(BuildContext c, Object e, StackTrace? s) =>
      errorBuilder?.call(c, e, s) ?? fallback();
  final u = sourceImgUrl(url);
  if (u.isEmpty) {
    return SizedBox(
      width: width,
      height: height,
      child: errorBuilder != null
          ? Builder(
              builder: (c) => errorBuilder(c, 'no-image', StackTrace.empty))
          : fallback(),
    );
  }
  // 解码尺寸：给了显示宽高就按 2.5× 取（覆盖 3x 屏），否则用调用方给的上限。
  final decodeFrom = width ?? maxDecodeWidth;
  final decodeWidth = decodeFrom == null ? null : (decodeFrom * 2.5).round();
  if (isLocalImagePath(u)) {
    return Image.file(
      io.File(u),
      width: width,
      height: height,
      fit: fit,
      cacheWidth: decodeWidth,
      gaplessPlayback: gaplessPlayback,
      errorBuilder: err,
    );
  }
  // 网络封面：按显示尺寸缩放解码。
  //
  // 以前不管显示多大都按原图解码（列表里 44dp 的小封面也解一张 1000px 的图），
  // 十几张就把 100MB 解码缓存挤爆；挤掉之后滚动回来又得重新下载、重新解码，
  // 看起来就是「封面反复刷新」。缩放解码 + 字节缓存把这两件事一起干掉。
  ImageProvider<Object> provider = SourceImageProvider(url);
  if (decodeWidth != null && decodeWidth > 0) {
    provider = ResizeImage(
      provider,
      width: decodeWidth,
      allowUpscaling: false,
      policy: ResizeImagePolicy.fit,
    );
  }
  return Image(
    image: provider,
    width: width,
    height: height,
    fit: fit,
    gaplessPlayback: gaplessPlayback,
    errorBuilder: err,
  );
}
