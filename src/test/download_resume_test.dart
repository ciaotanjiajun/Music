import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:music/src/library/download_http.dart';
import 'package:music/src/library/download_rules.dart';
import 'package:music/src/services/rust_core.dart';

class _TestServer {
  _TestServer._(this.server, this.handler);
  final HttpServer server;
  final Future<void> Function(HttpRequest req, int index) handler;
  final List<Map<String, String?>> requests = [];

  Uri get uri => Uri.parse('http://127.0.0.1:${server.port}/track.mp3');

  /// 默认路径：/track.mp3 就是带受支持扩展名的目标音频地址。
  Uri get audioUri => Uri.parse('http://127.0.0.1:${server.port}/track.mp3');

  static Future<_TestServer> start(
    Future<void> Function(HttpRequest req, int index) handler,
  ) async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final s = _TestServer._(server, handler);
    server.listen((req) async {
      s.requests.add({
        'range': req.headers.value('range'),
        'if-range': req.headers.value('if-range'),
        'accept-encoding': req.headers.value('accept-encoding'),
      });
      try {
        await handler(req, s.requests.length - 1);
      } catch (_) {
        // 测试里主动断流 / 取消会触发服务端写异常，忽略。
      }
    });
    return s;
  }

  Future<void> close() => server.close(force: true);
}

List<int> _bytes(int n) => List<int>.generate(n, (i) => (i * 7 + 3) & 0xff);

String _fileName() =>
    downloadFileName(stem: '歌手 - 歌名', extension: '.mp3');

void main() {
  setUpAll(RustCore.ensureCoreAvailable);
  const downloader = HttpFileDownloader(
    timeouts: DownloadTimeouts(
      connect: Duration(seconds: 2),
      response: Duration(seconds: 2),
      read: Duration(seconds: 2),
      total: Duration(seconds: 10),
    ),
  );

  late Directory tmp;
  late String finalPath;
  late File partFile;
  late File metaFile;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('music_dl_test_');
    finalPath = '${tmp.path}${Platform.pathSeparator}${_fileName()}';
    partFile = File(partialPathFor(finalPath));
    metaFile = File(partialMetaPathFor(finalPath));
  });

  tearDown(() async {
    if (await tmp.exists()) await tmp.delete(recursive: true);
  });

  test('从已有 .part 续传 206 成功：Range/If-Range 正确，进度按完整文件计算', () async {
    final full = _bytes(1000);
    await partFile.writeAsBytes(full.sublist(0, 400));
    await metaFile.writeAsString(jsonEncode({'etag': '"v1"'}));
    final server = await _TestServer.start((req, i) async {
      req.response.statusCode = HttpStatus.partialContent;
      req.response.headers
          .set(HttpHeaders.contentRangeHeader, 'bytes 400-999/1000');
      req.response.headers.set(HttpHeaders.etagHeader, '"v1"');
      req.response.contentLength = 600;
      req.response.add(full.sublist(400));
      await req.response.close();
    });
    addTearDown(server.close);
    final progress = <(int, int)>[];
    final token = DownloadCancelToken();
    final outcome = await downloader.download(
      url: server.audioUri.toString(),
      directory: tmp.path,
      stem: '歌手 - 歌名',
      cancelToken: token,
      onProgress: (r, t) => progress.add((r, t)),
    );
    expect(outcome.bytes, 1000);
    expect(outcome.skippedExisting, isFalse);
    expect(await File(finalPath).readAsBytes(), full);
    expect(await partFile.exists(), isFalse);
    expect(await metaFile.exists(), isFalse);
    expect(server.requests.single['range'], 'bytes=400-');
    expect(server.requests.single['if-range'], '"v1"');
    expect(server.requests.single['accept-encoding'], 'identity');
    expect(progress, isNotEmpty);
    expect(progress.last, (1000, 1000));
    expect(progress.any((p) => p.$1 > 400 && p.$2 == 1000), isTrue);
  });

  test('服务端返回 200 时截断旧 .part 从头覆盖，不拼接旧片段', () async {
    final body = _bytes(300);
    await partFile.writeAsBytes(List<int>.filled(120, 9));
    await metaFile.writeAsString(jsonEncode({'etag': '"old"'}));
    final server = await _TestServer.start((req, i) async {
      req.response.statusCode = HttpStatus.ok;
      req.response.headers.set(HttpHeaders.etagHeader, '"new"');
      req.response.contentLength = body.length;
      req.response.add(body);
      await req.response.close();
    });
    addTearDown(server.close);
    final progress = <(int, int)>[];
    final outcome = await downloader.download(
      url: server.audioUri.toString(),
      directory: tmp.path,
      stem: '歌手 - 歌名',
      cancelToken: DownloadCancelToken(),
      onProgress: (r, t) => progress.add((r, t)),
    );
    expect(outcome.bytes, 300);
    expect(await File(finalPath).readAsBytes(), body);
    expect(await partFile.exists(), isFalse);
    expect(await metaFile.exists(), isFalse);
    expect(server.requests.single['range'], 'bytes=120-');
    expect(progress.last, (300, 300));
    expect(progress.every((p) => p.$1 <= 300), isTrue);
  });

  test('416 且 Content-Range 显示本地进度等于总长度时直接成功收尾', () async {
    final full = _bytes(200);
    await partFile.writeAsBytes(full);
    await metaFile.writeAsString('{"lastModified":"Wed, 01 Jan 2026 00:00:00 GMT"}');
    final server = await _TestServer.start((req, i) async {
      req.response.statusCode = HttpStatus.requestedRangeNotSatisfiable;
      req.response.headers.set(HttpHeaders.contentRangeHeader, 'bytes */200');
      await req.response.close();
    });
    addTearDown(server.close);
    final progress = <(int, int)>[];
    final outcome = await downloader.download(
      url: server.audioUri.toString(),
      directory: tmp.path,
      stem: '歌手 - 歌名',
      cancelToken: DownloadCancelToken(),
      onProgress: (r, t) => progress.add((r, t)),
    );
    expect(outcome.bytes, 200);
    expect(await File(finalPath).readAsBytes(), full);
    expect(await partFile.exists(), isFalse);
    expect(await metaFile.exists(), isFalse);
    expect(server.requests.length, 1);
    expect(server.requests.single['range'], 'bytes=200-');
    expect(progress.last, (200, 200));
  });

  test('416 且本地进度不等于总长度时删除 .part 从头重试一次', () async {
    final full = _bytes(200);
    await partFile.writeAsBytes(full.sublist(0, 50));
    final server = await _TestServer.start((req, i) async {
      if (i == 0) {
        req.response.statusCode = HttpStatus.requestedRangeNotSatisfiable;
        req.response.headers.set(HttpHeaders.contentRangeHeader, 'bytes */200');
      } else {
        req.response.statusCode = HttpStatus.ok;
        req.response.contentLength = full.length;
        req.response.add(full);
      }
      await req.response.close();
    });
    addTearDown(server.close);
    final outcome = await downloader.download(
      url: server.audioUri.toString(),
      directory: tmp.path,
      stem: '歌手 - 歌名',
      cancelToken: DownloadCancelToken(),
      onProgress: (_, __) {},
    );
    expect(outcome.bytes, 200);
    expect(await File(finalPath).readAsBytes(), full);
    expect(server.requests.length, 2);
    expect(server.requests[0]['range'], 'bytes=50-');
    expect(server.requests[1]['range'], isNull);
  });

  test('206 的 Content-Range 起点与本地大小不一致时丢弃旧 .part 重来一次', () async {
    final full = _bytes(200);
    await partFile.writeAsBytes(full.sublist(0, 50));
    final server = await _TestServer.start((req, i) async {
      if (i == 0) {
        req.response.statusCode = HttpStatus.partialContent;
        req.response.headers
            .set(HttpHeaders.contentRangeHeader, 'bytes 10-199/200');
        req.response.contentLength = 190;
        req.response.add(full.sublist(10));
      } else {
        req.response.statusCode = HttpStatus.ok;
        req.response.contentLength = full.length;
        req.response.add(full);
      }
      await req.response.close();
    });
    addTearDown(server.close);
    final outcome = await downloader.download(
      url: server.audioUri.toString(),
      directory: tmp.path,
      stem: '歌手 - 歌名',
      cancelToken: DownloadCancelToken(),
      onProgress: (_, __) {},
    );
    expect(outcome.bytes, 200);
    expect(await File(finalPath).readAsBytes(), full);
    expect(server.requests.length, 2);
    expect(server.requests[0]['range'], 'bytes=50-');
    expect(server.requests[1]['range'], isNull);
  });

  test('HTTP 5xx 可重试失败保留 .part 与元信息，不生成成品文件', () async {
    final full = _bytes(500);
    await partFile.writeAsBytes(full.sublist(0, 100));
    await metaFile.writeAsString(jsonEncode({'etag': '"v1"'}));
    final server = await _TestServer.start((req, i) async {
      req.response.statusCode = HttpStatus.serviceUnavailable;
      await req.response.close();
    });
    addTearDown(server.close);
    await expectLater(
      downloader.download(
        url: server.audioUri.toString(),
        directory: tmp.path,
        stem: '歌手 - 歌名',
        cancelToken: DownloadCancelToken(),
        onProgress: (_, __) {},
      ),
      throwsA(isA<DownloadException>()),
    );
    expect(await partFile.exists(), isTrue);
    expect(await partFile.length(), 100);
    expect(await metaFile.exists(), isTrue);
    expect(await File(finalPath).exists(), isFalse);
  });

  test('网络中途断开保留已收下的 .part 进度', () async {
    final full = _bytes(500);
    final server = await _TestServer.start((req, i) async {
      req.response.bufferOutput = false;
      req.response.statusCode = HttpStatus.ok;
      req.response.headers.set(HttpHeaders.etagHeader, '"net"');
      req.response.contentLength = 500;
      req.response.add(full.sublist(0, 120));
      await req.response.flush();
      // 声明的长度远大于实际发送内容，强制断开连接。
      final socket = await req.response.detachSocket(writeHeaders: false);
      socket.destroy();
    });
    addTearDown(server.close);
    await expectLater(
      downloader.download(
        url: server.audioUri.toString(),
        directory: tmp.path,
        stem: '歌手 - 歌名',
        cancelToken: DownloadCancelToken(),
        onProgress: (_, __) {},
      ),
      throwsA(isA<DownloadException>()),
    );
    expect(await File(finalPath).exists(), isFalse);
    expect(await partFile.exists(), isTrue);
    final kept = await partFile.length();
    expect(kept, greaterThan(0));
    expect(kept, lessThan(500));
    expect(await metaFile.exists(), isTrue);
    expect(await metaFile.readAsString(), contains('net'));
  });

  test('用户主动取消时删除 .part 与元信息', () async {
    final full = _bytes(1000);
    await partFile.writeAsBytes(full.sublist(0, 50));
    await metaFile.writeAsString(jsonEncode({'etag': '"v1"'}));
    final wait = Completer<void>();
    final server = await _TestServer.start((req, i) async {
      req.response.bufferOutput = false;
      req.response.statusCode = HttpStatus.partialContent;
      req.response.headers
          .set(HttpHeaders.contentRangeHeader, 'bytes 50-999/1000');
      req.response.contentLength = 950;
      req.response.add(full.sublist(50, 150));
      await req.response.flush();
      await wait.future;
    });
    addTearDown(() async {
      if (!wait.isCompleted) wait.complete();
      await server.close();
    });
    final token = DownloadCancelToken();
    await expectLater(
      downloader.download(
        url: server.audioUri.toString(),
        directory: tmp.path,
        stem: '歌手 - 歌名',
        cancelToken: token,
        onProgress: (received, total) {
          if (!token.isCanceled) token.cancel();
        },
      ),
      throwsA(isA<DownloadCanceled>()),
    );
    expect(await partFile.exists(), isFalse);
    expect(await metaFile.exists(), isFalse);
    expect(await File(finalPath).exists(), isFalse);
  });

  test('最终长度与 Content-Range 总长度不符时报错并保留可续传的 .part', () async {
    final full = _bytes(100);
    await partFile.writeAsBytes(full.sublist(0, 40));
    final server = await _TestServer.start((req, i) async {
      req.response.statusCode = HttpStatus.partialContent;
      req.response.headers
          .set(HttpHeaders.contentRangeHeader, 'bytes 40-79/100');
      req.response.contentLength = 40;
      req.response.add(full.sublist(40, 80));
      await req.response.close();
    });
    addTearDown(server.close);
    await expectLater(
      downloader.download(
        url: server.audioUri.toString(),
        directory: tmp.path,
        stem: '歌手 - 歌名',
        cancelToken: DownloadCancelToken(),
        onProgress: (_, __) {},
      ),
      throwsA(isA<DownloadException>()),
    );
    expect(await partFile.exists(), isTrue);
    expect(await partFile.length(), 80);
    expect(await File(finalPath).exists(), isFalse);
  });
}

