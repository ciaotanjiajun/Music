import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'network_router.dart';
import 'rust_core.dart';

/// 本机回环转发：给无法自定义请求头的系统播放器 / 浏览器补上 MV 请求头。
///
/// 背景：B 站等视频 CDN 要求请求同时带 `Referer`（视频页地址）与 `User-Agent`，
/// 而桌面端把直链交给系统默认处理器打开时没法附加请求头。这里在
/// `127.0.0.1` 起一个只服务已登记 token 的临时 HTTP 转发口，把上游请求加上
/// 插件返回的 headers（并透传 `Range` 以支持拖动进度），再把
/// `http://127.0.0.1:<port>/mv/<token>.mp4` 交给系统打开。
///
/// 生命周期跟随应用进程：只监听回环地址、随机端口、随机 token，不对外暴露；
/// 登记表有上限，防止长时间运行无限增长。
class MvHeaderRelay {
  MvHeaderRelay._();

  static final MvHeaderRelay instance = MvHeaderRelay._();

  HttpServer? _server;
  Future<HttpServer>? _starting;
  final Random _rand = Random.secure();

  /// 登记一个带请求头的视频地址，返回可交给系统播放器的本机地址；失败返回 null。
  Future<String?> wrap(String url, Map<String, String> headers) async {
    final target = url.trim();
    if (target.isEmpty) return null;
    final server = await _ensureServer();
    if (server == null) return null;
    final token = _newToken();
    final out = RustCore.coreCommand('network', 'relayRegister', {
      'token': token,
      'url': target,
      'headers': headers,
    });
    if (out['ok'] != true) return null;
    return 'http://127.0.0.1:${server.port}/mv/$token.mp4';
  }

  /// 当前监听端口（未启动或启动失败返回 null；测试与诊断用）。
  int? get port => _server?.port;

  /// 关闭监听并清空登记（测试隔离用；生产进程内保持常驻）。
  Future<void> close() async {
    final server = _server;
    _server = null;
    _starting = null;
    RustCore.coreCommand('network', 'relayClear');
    await server?.close(force: true);
  }

  String _newToken() {
    final bytes = List<int>.generate(16, (_) => _rand.nextInt(256));
    final sb = StringBuffer();
    for (final b in bytes) {
      sb.write(b.toRadixString(16).padLeft(2, '0'));
    }
    return sb.toString();
  }

  Future<HttpServer?> _ensureServer() async {
    final existing = _server;
    if (existing != null) return existing;
    try {
      final starting = _starting ??= HttpServer.bind(
        InternetAddress.loopbackIPv4,
        0,
        shared: false,
      );
      final server = await starting;
      if (identical(_starting, starting)) _starting = null;
      // 并发调用时可能已被别的调用抢先写入，只保留一份监听。
      final current = _server;
      if (current != null) {
        if (!identical(current, server)) unawaited(server.close(force: true));
        return current;
      }
      _server = server;
      server.listen(
        (req) => unawaited(_handle(req)),
        onError: (Object _) {},
        cancelOnError: false,
      );
      return server;
    } catch (_) {
      _starting = null;
      return null;
    }
  }

  Future<void> _handle(HttpRequest req) async {
    final res = req.response;
    HttpClient? client;
    HttpClientResponse? up;
    try {
      final seg = req.uri.pathSegments;
      String token = '';
      if (seg.length == 2 && seg[0] == 'mv') {
        token = seg[1].endsWith('.mp4')
            ? seg[1].substring(0, seg[1].length - 4)
            : seg[1];
      }
      final lookup = RustCore.coreCommand('network', 'relayLookup', {'token': token});
      final lr = lookup['result'];
      final targetMap = lr is Map && lr['target'] is Map
          ? Map<String, dynamic>.from(lr['target'] as Map)
          : null;
      final targetUrl = (targetMap?['url'] ?? '').toString();
      if (targetMap == null || targetUrl.isEmpty) {
        res.statusCode = HttpStatus.notFound;
        await res.close();
        return;
      }
      final targetHeaders = targetMap['headers'] is Map
          ? Map<String, dynamic>.from(targetMap['headers'] as Map)
          : const <String, dynamic>{};
      final method = req.method.toUpperCase();
      if (method != 'GET' && method != 'HEAD') {
        res.statusCode = HttpStatus.methodNotAllowed;
        await res.close();
        return;
      }
      await NetworkRouter.instance.ensureDetected();
      final purpose = NetworkRouter.instance.purposeForUrl(targetUrl);
      client = NetworkRouter.instance.createHttpClient(purpose)
        ..connectionTimeout = const Duration(seconds: 15);
      final upReq = await client.openUrl(method, Uri.parse(targetUrl));
      upReq.followRedirects = true;
      upReq.maxRedirects = 5;
      // 不要自动压缩：保持字节区间与长度原样透传给播放器。
      upReq.headers.set(HttpHeaders.acceptEncodingHeader, 'identity');
      targetHeaders.forEach((k, v) {
        final key = k.trim();
        final value = v.toString();
        if (key.isEmpty || value.isEmpty) return;
        upReq.headers.set(key, value);
      });
      final range = req.headers.value(HttpHeaders.rangeHeader);
      if (range != null && range.isNotEmpty) {
        upReq.headers.set(HttpHeaders.rangeHeader, range);
      }
      up = await upReq.close();
      res.statusCode = up.statusCode;
      for (final name in const <String>[
        HttpHeaders.contentTypeHeader,
        HttpHeaders.contentLengthHeader,
        HttpHeaders.contentRangeHeader,
        HttpHeaders.acceptRangesHeader,
        HttpHeaders.lastModifiedHeader,
        HttpHeaders.etagHeader,
      ]) {
        final value = up.headers.value(name);
        if (value != null && value.isNotEmpty) res.headers.set(name, value);
      }
      if (method == 'HEAD') {
        await up.drain<void>();
        await res.close();
        return;
      }
      await res.addStream(up);
      await res.close();
    } catch (_) {
      try {
        if (up != null) await up.drain<void>();
      } catch (_) {}
      try {
        res.statusCode = HttpStatus.badGateway;
        await res.close();
      } catch (_) {}
    } finally {
      try {
        client?.close(force: true);
      } catch (_) {}
    }
  }
}
