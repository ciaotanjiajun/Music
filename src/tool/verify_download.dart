/// 下载纯规则与本地 HTTP 下载引擎自检（续91，不联网，只连 127.0.0.1）。
///
/// 用法（在 src 目录）：`dart run tool\verify_download.dart`
///
/// 覆盖：
/// - 纯规则：扩展名严格解析、文件名清洗/保留名/长度、`.part` 径、状态码、
///   Content-Length 校验（截断/超长/空/未知长度）、进度；
/// - 真 HTTP（本机 HttpServer）：成功落盘 + 原子改名 + 进度、chunked 无长度、
///   404、截断响应、连接后无响应超时、读取空闲超时、总超时、取消清理、
///   不支持扩展名不发起请求、同名非空文件幂等跳过、0 字节残留文件替换、302 跟随。
library;

import 'dart:async';
import 'dart:io';

import 'package:music/src/library/download_http.dart';
import 'package:music/src/library/download_rules.dart';

int _pass = 0;
int _fail = 0;

void check(String name, bool ok, [String extra = '']) {
  if (ok) {
    _pass++;
    stdout.writeln('PASS  $name${extra.isEmpty ? '' : '  ($extra)'}');
  } else {
    _fail++;
    stdout.writeln('FAIL  $name${extra.isEmpty ? '' : '  ($extra)'}');
  }
}

void _serve(HttpServer server, Future<void> Function(HttpRequest req) handler) {
  server.listen((req) {
    unawaited(handler(req).catchError((_) {}));
  });
}

Future<HttpServer> _start(
    Future<void> Function(HttpRequest req) handler) async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  _serve(server, handler);
  return server;
}

String _url(HttpServer server, String path) =>
    'http://127.0.0.1:${server.port}$path';

const _fastTimeouts = DownloadTimeouts(
  connect: Duration(seconds: 2),
  response: Duration(seconds: 2),
  read: Duration(milliseconds: 300),
  total: Duration(seconds: 6),
);

Future<void> _expectError(
  String name,
  Future<DownloadOutcome> future,
  bool Function(Object e) predicate,
) async {
  try {
    await future;
    check(name, false, '未抛异常');
  } catch (e) {
    check(name, predicate(e), e.toString());
  }
}

Future<void> main() async {
  // ------------------------------------------------ 1) 扩展名严格解析
  check('ext.mp3', audioExtensionFromUrl('https://cdn/a/b.mp3') == '.mp3');
  check('ext.flacQuery',
      audioExtensionFromUrl('https://cdn/a/b.FLAC?auth=1&x=2') == '.flac');
  check('ext.m4aFragment',
      audioExtensionFromUrl('https://cdn/a/b.m4a#frag') == '.m4a');
  check('ext.opus', audioExtensionFromUrl('https://cdn/a/b.opus') == '.opus');
  check('ext.unknownBin', audioExtensionFromUrl('https://cdn/a/b.bin') == null);
  check('ext.unknownM4s', audioExtensionFromUrl('https://cdn/a/b.m4s') == null);
  check('ext.noExt', audioExtensionFromUrl('https://cdn/a/b') == null);
  check('ext.hiddenDot', audioExtensionFromUrl('https://cdn/a/.mp3') == null);
  check('ext.trailingDot', audioExtensionFromUrl('https://cdn/a/b.') == null);
  check('ext.notUri', audioExtensionFromUrl('not a url') == null);
  check('ext.noHost', audioExtensionFromUrl('https:///a.mp3') == null);
  check('ext.relative', audioExtensionFromUrl('/a/b.mp3') == null);

  // ------------------------------------------------ 2) 文件名清洗
  check('stem.normal', safeDownloadStem('歌手 - 歌名') == '歌手 - 歌名');
  check('stem.invalid',
      safeDownloadStem('a/b:c*d?e"f<g>h|i') == 'a_b_c_d_e_f_g_h_i');
  check('stem.control', safeDownloadStem('a\u0001b') == 'a_b');
  check('stem.trim', safeDownloadStem('  歌手 - 歌名  ') == '歌手 - 歌名');
  check('stem.trailingDots', safeDownloadStem('名字... ') == '名字');
  check('stem.empty', safeDownloadStem('   ') == '未命名');
  check('stem.emptyAfterTrim', safeDownloadStem('...') == '未命名');
  check('stem.reservedCon', safeDownloadStem('CON') == '_CON');
  check('stem.reservedConExt', safeDownloadStem('con.txt') == '_con.txt');
  check('stem.reservedCom1', safeDownloadStem('COM1') == '_COM1');
  check('stem.notReservedCom10', safeDownloadStem('COM10') == 'COM10');
  final longStem = '字' * 130;
  final cut = safeDownloadStem(longStem);
  check('stem.maxRunes', cut.runes.length == kDownloadStemMaxRunes);
  check('stem.maxRunesNoBroken', cut == ('字' * kDownloadStemMaxRunes));
  check(
      'stem.cutTrailingSpace', safeDownloadStem('${'a' * 119} b') == 'a' * 119);
  check('fileName.ok',
      downloadFileName(stem: '歌手 - 歌名', extension: '.flac') == '歌手 - 歌名.flac');
  check('fileName.badExtThrows', () {
    try {
      downloadFileName(stem: 'x', extension: '.mp3.part');
      return false;
    } on ArgumentError {
      return true;
    }
  }());
  check('fileName.upperExtThrows', () {
    try {
      downloadFileName(stem: 'x', extension: '.MP3');
      return false;
    } on ArgumentError {
      return true;
    }
  }());
  check('part.path', partialPathFor(r'D:\a\b.mp3') == r'D:\a\b.mp3.part');

  // ------------------------------------------------ 3) 状态 / 长度 / 进度
  check('status.200', isAcceptableDownloadStatus(200));
  check('status.206Rejected', !isAcceptableDownloadStatus(206));
  check('status.302Rejected', !isAcceptableDownloadStatus(302));
  check('status.404Rejected', !isAcceptableDownloadStatus(404));
  check('len.exact',
      contentLengthError(contentLength: 100, receivedBytes: 100) == null);
  check('len.short',
      contentLengthError(contentLength: 100, receivedBytes: 99) != null);
  check('len.over',
      contentLengthError(contentLength: 100, receivedBytes: 101) != null);
  check('len.unknownOk',
      contentLengthError(contentLength: -1, receivedBytes: 10) == null);
  check('len.unknownEmpty',
      contentLengthError(contentLength: -1, receivedBytes: 0) != null);
  check('len.zeroEmpty',
      contentLengthError(contentLength: 0, receivedBytes: 0) != null);
  check('len.zeroReceived',
      contentLengthError(contentLength: 0, receivedBytes: 5) != null);
  check('progress.0', downloadProgress(0, 100) == 0.0);
  check('progress.half', downloadProgress(50, 100) == 0.5);
  check('progress.one', downloadProgress(100, 100) == 1.0);
  check('progress.over', downloadProgress(120, 100) == 1.0);
  check('progress.negative', downloadProgress(-5, 100) == 0.0);
  check('progress.unknownTotal', downloadProgress(50, -1) == 0.0);
  check('progress.zeroTotal', downloadProgress(50, 0) == 0.0);

  // ------------------------------------------------ 4) 真 HTTP：成功 / 原子 / 进度
  final tmpRoot = await Directory.systemTemp.createTemp('music_dl_verify_');
  final payload = List<int>.generate(20000, (i) => i % 251);
  try {
    final okServer = await _start((req) async {
      final resp = req.response;
      resp.headers.contentLength = payload.length;
      for (var i = 0; i < payload.length; i += 4096) {
        final end = i + 4096 < payload.length ? i + 4096 : payload.length;
        resp.add(payload.sublist(i, end));
        await resp.flush();
      }
      await resp.close();
    });
    try {
      final dir = Directory('${tmpRoot.path}${Platform.pathSeparator}ok')
        ..createSync(recursive: true);
      final progress = <int>[];
      var progressTotalOk = true;
      final outcome =
          await const HttpFileDownloader(timeouts: _fastTimeouts).download(
        url: _url(okServer, '/media/song.mp3?auth=abc'),
        directory: dir.path,
        stem: '测试歌手 - 测试歌曲',
        cancelToken: DownloadCancelToken(),
        onProgress: (received, total) {
          progress.add(received);
          if (total != payload.length) progressTotalOk = false;
        },
      );
      final file = File(outcome.path);
      final bytes = await file.readAsBytes();
      final part = File(partialPathFor(outcome.path));
      final normalPath =
          outcome.path.endsWith('${Platform.pathSeparator}测试歌手 - 测试歌曲.mp3');
      final sameBytes = bytes.length == payload.length &&
          List<int>.generate(
                  payload.length, (i) => bytes[i] == payload[i] ? 1 : 0)
              .every((v) => v == 1);
      check('http.ok.path', normalPath, outcome.path);
      check('http.ok.bytes', outcome.bytes == payload.length && sameBytes);
      check('http.ok.notSkipped', !outcome.skippedExisting);
      check('http.ok.noPart', !part.existsSync());
      check('http.ok.progressTotal', progress.length > 1 && progressTotalOk);
      check('http.ok.progressLast',
          progress.isNotEmpty && progress.last == payload.length);
      var monotonic = true;
      for (var i = 1; i < progress.length; i++) {
        if (progress[i] < progress[i - 1]) monotonic = false;
      }
      check('http.ok.progressMonotonic', monotonic);
    } finally {
      await okServer.close(force: true);
    }

    // chunked（无 Content-Length）
    final chunkServer = await _start((req) async {
      req.response.add(payload.sublist(0, 3333));
      await req.response.close();
    });
    try {
      final dir = Directory('${tmpRoot.path}${Platform.pathSeparator}chunked')
        ..createSync(recursive: true);
      final outcome =
          await const HttpFileDownloader(timeouts: _fastTimeouts).download(
        url: _url(chunkServer, '/x/song.mp3'),
        directory: dir.path,
        stem: 'Chunk - Song',
        cancelToken: DownloadCancelToken(),
        onProgress: (_, __) {},
      );
      check('http.chunked.bytes', outcome.bytes == 3333);
    } finally {
      await chunkServer.close(force: true);
    }

    // 302 跟随
    final redirectServer = await _start((req) async {
      if (req.uri.path == '/start.mp3') {
        req.response.statusCode = 302;
        req.response.headers.set('location', '/real.mp3');
        await req.response.close();
      } else {
        req.response.headers.contentLength = 1234;
        req.response.add(payload.sublist(0, 1234));
        await req.response.close();
      }
    });
    try {
      final dir = Directory('${tmpRoot.path}${Platform.pathSeparator}redirect')
        ..createSync(recursive: true);
      final outcome =
          await const HttpFileDownloader(timeouts: _fastTimeouts).download(
        url: _url(redirectServer, '/start.mp3'),
        directory: dir.path,
        stem: 'Redir - Song',
        cancelToken: DownloadCancelToken(),
        onProgress: (_, __) {},
      );
      check('http.redirect.bytes', outcome.bytes == 1234);
    } finally {
      await redirectServer.close(force: true);
    }

    // ------------------------------------------------ 5) 错误与清理
    final badServer = await _start((req) async {
      final resp = req.response;
      if (req.uri.path.endsWith('404.mp3')) {
        resp.statusCode = 404;
        resp.write('no');
        await resp.close();
      } else if (req.uri.path.endsWith('truncated.mp3')) {
        resp.headers.contentLength = 10000;
        resp.add(List<int>.filled(100, 1));
        await resp.flush();
        try {
          await resp.close();
        } catch (_) {}
      } else if (req.uri.path.endsWith('empty.mp3')) {
        resp.headers.contentLength = 0;
        await resp.close();
      }
    });
    try {
      final dir = Directory('${tmpRoot.path}${Platform.pathSeparator}err')
        ..createSync(recursive: true);
      const downloader = HttpFileDownloader(timeouts: _fastTimeouts);
      await _expectError(
        'http.404.error',
        downloader.download(
          url: _url(badServer, '/404.mp3'),
          directory: dir.path,
          stem: 'E404 - Song',
          cancelToken: DownloadCancelToken(),
          onProgress: (_, __) {},
        ),
        (e) => e is DownloadException && e.message.contains('HTTP 404'),
      );
      check(
          'http.404.noFinal',
          !File('${dir.path}${Platform.pathSeparator}E404 - Song.mp3')
              .existsSync());
      check(
          'http.404.noPart',
          !File('${dir.path}${Platform.pathSeparator}E404 - Song.mp3.part')
              .existsSync());

      await _expectError(
        'http.truncated.error',
        downloader.download(
          url: _url(badServer, '/truncated.mp3'),
          directory: dir.path,
          stem: 'Trunc - Song',
          cancelToken: DownloadCancelToken(),
          onProgress: (_, __) {},
        ),
        (e) => e is DownloadException,
      );
      check(
          'http.truncated.noFinal',
          !File('${dir.path}${Platform.pathSeparator}Trunc - Song.mp3')
              .existsSync());
      check(
          'http.truncated.noPart',
          !File('${dir.path}${Platform.pathSeparator}Trunc - Song.mp3.part')
              .existsSync());

      await _expectError(
        'http.empty.error',
        downloader.download(
          url: _url(badServer, '/empty.mp3'),
          directory: dir.path,
          stem: 'Empty - Song',
          cancelToken: DownloadCancelToken(),
          onProgress: (_, __) {},
        ),
        (e) => e is DownloadException && e.message.contains('空'),
      );
      check(
          'http.empty.noPart',
          !File('${dir.path}${Platform.pathSeparator}Empty - Song.mp3.part')
              .existsSync());

      // 不支持扩展名：不发起请求
      var hit = 0;
      final extServer = await _start((req) async {
        hit++;
        await req.response.close();
      });
      try {
        await _expectError(
          'http.ext.error',
          downloader.download(
            url: _url(extServer, '/file.bin'),
            directory: dir.path,
            stem: 'Bad - Ext',
            cancelToken: DownloadCancelToken(),
            onProgress: (_, __) {},
          ),
          (e) => e is DownloadException && e.message.contains('扩展名'),
        );
        check('http.ext.noRequest', hit == 0);
      } finally {
        await extServer.close(force: true);
      }
    } finally {
      await badServer.close(force: true);
    }

    // ------------------------------------------------ 6) 同名幂等 / 0 字节替换
    var existingHits = 0;
    final existingServer = await _start((req) async {
      existingHits++;
      req.response.headers.contentLength = payload.length;
      req.response.add(payload);
      await req.response.close();
    });
    try {
      final dir = Directory('${tmpRoot.path}${Platform.pathSeparator}existing')
        ..createSync(recursive: true);
      final finalFile =
          File('${dir.path}${Platform.pathSeparator}已有歌手 - 已有歌曲.mp3');
      final keep = <int>[1, 2, 3, 4];
      await finalFile.writeAsBytes(keep);
      final outcome =
          await const HttpFileDownloader(timeouts: _fastTimeouts).download(
        url: _url(existingServer, '/song.mp3'),
        directory: dir.path,
        stem: '已有歌手 - 已有歌曲',
        cancelToken: DownloadCancelToken(),
        onProgress: (_, __) {},
      );
      final after = await finalFile.readAsBytes();
      check('http.existing.skipped', outcome.skippedExisting);
      check('http.existing.bytes', outcome.bytes == keep.length);
      check('http.existing.noRequest', existingHits == 0);
      check('http.existing.unchanged',
          after.length == keep.length && after[0] == 1 && after[3] == 4);

      final zeroFile = File('${dir.path}${Platform.pathSeparator}零字节 - 歌曲.mp3');
      await zeroFile.writeAsBytes(const <int>[]);
      final replaced =
          await const HttpFileDownloader(timeouts: _fastTimeouts).download(
        url: _url(existingServer, '/song.mp3'),
        directory: dir.path,
        stem: '零字节 - 歌曲',
        cancelToken: DownloadCancelToken(),
        onProgress: (_, __) {},
      );
      check('http.zeroFile.replaced',
          !replaced.skippedExisting && existingHits == 1);
      check('http.zeroFile.bytes', await zeroFile.length() == payload.length);
      check('http.zeroFile.noPart',
          !File(partialPathFor(zeroFile.path)).existsSync());
    } finally {
      await existingServer.close(force: true);
    }

    // ------------------------------------------------ 7) 超时
    final slowHeaderServer = await _start((req) async {
      await Future<void>.delayed(const Duration(milliseconds: 600));
      try {
        req.response.headers.contentLength = 1;
        req.response.add(const <int>[1]);
        await req.response.close();
      } catch (_) {}
    });
    try {
      final dir = Directory('${tmpRoot.path}${Platform.pathSeparator}timeout')
        ..createSync(recursive: true);
      await _expectError(
        'http.timeout.response',
        const HttpFileDownloader(
          timeouts: DownloadTimeouts(
            connect: Duration(seconds: 1),
            response: Duration(milliseconds: 150),
            read: Duration(milliseconds: 300),
            total: Duration(seconds: 3),
          ),
        ).download(
          url: _url(slowHeaderServer, '/slow.mp3'),
          directory: dir.path,
          stem: 'Timeout - Resp',
          cancelToken: DownloadCancelToken(),
          onProgress: (_, __) {},
        ),
        (e) => e is DownloadException && e.message.contains('等待响应超时'),
      );
      check(
          'http.timeout.response.noPart',
          !File('${dir.path}${Platform.pathSeparator}Timeout - Resp.mp3.part')
              .existsSync());
    } finally {
      await slowHeaderServer.close(force: true);
    }

    final slowReadServer = await _start((req) async {
      try {
        req.response.headers.contentLength = 5000;
        req.response.add(List<int>.filled(100, 2));
        await req.response.flush();
        await Future<void>.delayed(const Duration(milliseconds: 800));
        req.response.add(List<int>.filled(4900, 2));
        await req.response.close();
      } catch (_) {}
    });
    try {
      final dir = Directory('${tmpRoot.path}${Platform.pathSeparator}timeout')
        ..createSync(recursive: true);
      await _expectError(
        'http.timeout.read',
        const HttpFileDownloader(
          timeouts: DownloadTimeouts(
            connect: Duration(seconds: 1),
            response: Duration(seconds: 1),
            read: Duration(milliseconds: 150),
            total: Duration(seconds: 3),
          ),
        ).download(
          url: _url(slowReadServer, '/slowread.mp3'),
          directory: dir.path,
          stem: 'Timeout - Read',
          cancelToken: DownloadCancelToken(),
          onProgress: (_, __) {},
        ),
        (e) => e is DownloadException && e.message.contains('读取超时'),
      );
      check(
          'http.timeout.read.noPart',
          !File('${dir.path}${Platform.pathSeparator}Timeout - Read.mp3.part')
              .existsSync());
    } finally {
      await slowReadServer.close(force: true);
    }

    final slowTotalServer = await _start((req) async {
      try {
        req.response.headers.contentLength = 100000;
        for (var i = 0; i < 30; i++) {
          req.response.add(const <int>[3]);
          await req.response.flush();
          await Future<void>.delayed(const Duration(milliseconds: 80));
        }
        await req.response.close();
      } catch (_) {}
    });
    try {
      final dir = Directory('${tmpRoot.path}${Platform.pathSeparator}timeout')
        ..createSync(recursive: true);
      await _expectError(
        'http.timeout.total',
        const HttpFileDownloader(
          timeouts: DownloadTimeouts(
            connect: Duration(seconds: 1),
            response: Duration(seconds: 1),
            read: Duration(milliseconds: 500),
            total: Duration(milliseconds: 350),
          ),
        ).download(
          url: _url(slowTotalServer, '/slowtotal.mp3'),
          directory: dir.path,
          stem: 'Timeout - Total',
          cancelToken: DownloadCancelToken(),
          onProgress: (_, __) {},
        ),
        (e) => e is DownloadException && e.message.contains('下载超时'),
      );
      check(
          'http.timeout.total.noPart',
          !File('${dir.path}${Platform.pathSeparator}Timeout - Total.mp3.part')
              .existsSync());
    } finally {
      await slowTotalServer.close(force: true);
    }

    // ------------------------------------------------ 8) 取消：中断流 + 清理 .part
    final started = Completer<void>();
    final cancelServer = await _start((req) async {
      try {
        req.response.headers.contentLength = 100000;
        req.response.add(List<int>.filled(1024, 4));
        await req.response.flush();
        if (!started.isCompleted) started.complete();
        await Future<void>.delayed(const Duration(seconds: 2));
        req.response.add(List<int>.filled(98976, 4));
        await req.response.close();
      } catch (_) {}
    });
    try {
      final dir = Directory('${tmpRoot.path}${Platform.pathSeparator}cancel')
        ..createSync(recursive: true);
      final token = DownloadCancelToken();
      final future = const HttpFileDownloader(timeouts: _fastTimeouts).download(
        url: _url(cancelServer, '/cancel.mp3'),
        directory: dir.path,
        stem: 'Cancel - Song',
        cancelToken: token,
        onProgress: (_, __) {
          if (!started.isCompleted) started.complete();
        },
      );
      await started.future.timeout(const Duration(seconds: 2));
      token.cancel();
      await _expectError(
          'http.cancel.error', future, (e) => e is DownloadCanceled);
      check(
          'http.cancel.noFinal',
          !File('${dir.path}${Platform.pathSeparator}Cancel - Song.mp3')
              .existsSync());
      check(
          'http.cancel.noPart',
          !File('${dir.path}${Platform.pathSeparator}Cancel - Song.mp3.part')
              .existsSync());

      // 取消前已取消：立即抛 DownloadCanceled，不请求
      final pre = DownloadCancelToken()..cancel();
      await _expectError(
        'http.cancel.preCanceled',
        const HttpFileDownloader(timeouts: _fastTimeouts).download(
          url: _url(cancelServer, '/cancel.mp3'),
          directory: dir.path,
          stem: 'Pre - Canceled',
          cancelToken: pre,
          onProgress: (_, __) {},
        ),
        (e) => e is DownloadCanceled,
      );
    } finally {
      await cancelServer.close(force: true);
    }
  } finally {
    try {
      await tmpRoot.delete(recursive: true);
    } catch (_) {}
  }

  stdout.writeln(
      _fail == 0 ? '\nALL DONE  PASS=$_pass' : '\n$_fail CHECK(S) FAILED');
  if (_fail != 0) exitCode = 1;
}
