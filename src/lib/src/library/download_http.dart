/// 单文件 HTTP 下载引擎（续91，纯 Dart，不 import Flutter）。
///
/// 负责把在线音频严格落到本地，规则见 `download_rules.dart`：
/// - 先写 `<最终路径>.part`，完整收完并校验长度后才改名成最终文件；
/// - 失败 / 取消 / 超时都会关闭 HTTP client、关闭文件流并删除 `.part`；
/// - 连接超时、等待响应超时、读取空闲超时、总超时四道超时；
/// - 支持用 [DownloadCancelToken] 中途取消；
/// - 同路径已有非空成品文件时直接返回（幂等），不重新下载；
/// - 0 字节的旧残留文件删除后重新下载。
///
/// 不做断点续传、不复用旧 `.part`、不猜扩展名、不做多源回退。
library;

import 'dart:async';
import 'dart:io';

import 'download_rules.dart';
import '../services/network_router.dart';

/// 下载失败（面向用户的中文消息，`toString()` 直接可展示）。
class DownloadException implements Exception {
  const DownloadException(this.message);
  final String message;

  @override
  String toString() => message;
}

/// 下载被用户取消（内部流程控制，不作为错误消息展示）。
class DownloadCanceled implements Exception {
  const DownloadCanceled();

  @override
  String toString() => '已取消';
}

/// 下载超时配置。
class DownloadTimeouts {
  const DownloadTimeouts({
    this.connect = const Duration(seconds: 10),
    this.response = const Duration(seconds: 20),
    this.read = const Duration(seconds: 15),
    this.total = const Duration(minutes: 10),
  });

  /// 建立 TCP 连接的超时。
  final Duration connect;

  /// 发出请求后等待响应头的超时。
  final Duration response;

  /// 响应体读取的两块数据之间允许的最长空闲。
  final Duration read;

  /// 整个下载（连接 + 响应 + 写完并改名）的总时限。
  final Duration total;
}

/// 下载成功结果。
class DownloadOutcome {
  const DownloadOutcome({
    required this.path,
    required this.bytes,
    required this.skippedExisting,
  });

  /// 最终文件绝对/相对路径（取决于传入目录）。
  final String path;

  /// 最终文件字节数。
  final int bytes;

  /// 是否因为同名非空文件已存在而直接完成（未发起网络请求）。
  final bool skippedExisting;
}

/// 超时文案：不足 1 秒显示毫秒，避免出现「0 秒」。
String _formatTimeout(Duration d) {
  if (d.inMilliseconds < 1000) return '${d.inMilliseconds} 毫秒';
  return '${d.inSeconds} 秒';
}

/// 下载取消令牌
class DownloadCancelToken {
  bool _canceled = false;
  HttpClient? _client;

  bool get isCanceled => _canceled;

  void cancel() {
    _canceled = true;
    _client?.close(force: true);
  }

  void _attach(HttpClient client) {
    if (_canceled) {
      client.close(force: true);
      throw const DownloadCanceled();
    }
    _client = client;
  }

  void _detach(HttpClient client) {
    if (identical(_client, client)) _client = null;
  }
}

/// 单文件下载器：一个实例可复用，无内部可变状态。
class HttpFileDownloader {
  const HttpFileDownloader({this.timeouts = const DownloadTimeouts()});

  final DownloadTimeouts timeouts;

  static const String defaultUserAgent =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/122.0.0.0 Safari/537.36';

  /// 下载 [url] 到 [directory]，文件名由 [stem] 清洗后加 URL 扩展名。
  ///
  /// [onProgress] 每次收到数据块回调（receivedBytes / totalBytes，
  /// totalBytes 为 -1 表示服务端未给 Content-Length）。
  Future<DownloadOutcome> download({
    required String url,
    required String directory,
    required String stem,
    required DownloadCancelToken cancelToken,
    required void Function(int receivedBytes, int totalBytes) onProgress,
    String userAgent = defaultUserAgent,
    Map<String, String> headers = const {},
    String? sourceId,
  }) async {
    if (cancelToken.isCanceled) throw const DownloadCanceled();
    final extension = audioExtensionFromUrl(url);
    if (extension == null) {
      throw DownloadException(
        '下载地址缺少受支持的音频扩展名 | ${kSupportedAudioExtensions.join(' / ')}',
      );
    }
    final uri = Uri.parse(url.trim());
    final fileName = downloadFileName(stem: stem, extension: extension);
    final dir = Directory(directory);
    try {
      await dir.create(recursive: true);
    } on FileSystemException catch (e) {
      throw DownloadException(
        '无法创建下载目录 | ${e.osError?.message ?? e.message}',
      );
    }
    final sep = Platform.pathSeparator;
    final trimmedDir = dir.path.replaceAll(RegExp(r'[\\/]+$'), '');
    final finalPath =
        trimmedDir.isEmpty ? fileName : '$trimmedDir$sep$fileName';
    final finalFile = File(finalPath);

    try {
      if (await finalFile.exists()) {
        final existingBytes = await finalFile.length();
        if (existingBytes > 0) {
          return DownloadOutcome(
            path: finalPath,
            bytes: existingBytes,
            skippedExisting: true,
          );
        }
        await finalFile.delete();
      }
    } on FileSystemException catch (e) {
      throw DownloadException(
        '写入文件失败 | ${e.osError?.message ?? e.message}',
      );
    }

    final partFile = File(partialPathFor(finalPath));
    final purpose = NetworkRouter.instance.purposeForSource(
      sourceId,
      url: uri,
    );
    final client = NetworkRouter.instance.createHttpClient(
      purpose,
      sourceId: sourceId,
    )..connectionTimeout = timeouts.connect;
    cancelToken._attach(client);
    var totalExpired = false;
    final totalTimer = Timer(timeouts.total, () {
      totalExpired = true;
      // 强制关闭以中断仍在读取的响应流；令牌保持未取消，错误按超时上报。
      client.close(force: true);
    });
    try {
      try {
        return await _run(
          client: client,
          uri: uri,
          partFile: partFile,
          finalFile: finalFile,
          finalPath: finalPath,
          cancelToken: cancelToken,
          onProgress: onProgress,
          userAgent: userAgent,
          headers: headers,
        );
      } catch (_) {
        // 总超时触发后先让 _run 的 finally 关流并删掉 .part，再改成超时文案。
        if (totalExpired) {
          throw DownloadException('下载超时 | ${_formatTimeout(timeouts.total)}');
        }
        rethrow;
      }
    } finally {
      totalTimer.cancel();
      cancelToken._detach(client);
      client.close(force: true);
    }
  }

  Future<DownloadOutcome> _run({
    required HttpClient client,
    required Uri uri,
    required File partFile,
    required File finalFile,
    required String finalPath,
    required DownloadCancelToken cancelToken,
    required void Function(int receivedBytes, int totalBytes) onProgress,
    required String userAgent,
    required Map<String, String> headers,
  }) async {
    IOSink? sink;
    try {
      if (cancelToken.isCanceled) throw const DownloadCanceled();

      final HttpClientRequest request;
      try {
        request = await client.getUrl(uri).timeout(timeouts.connect);
      } on TimeoutException {
        throw DownloadException('连接超时 | ${_formatTimeout(timeouts.connect)}');
      }
      if (cancelToken.isCanceled) throw const DownloadCanceled();
      request.headers.set(HttpHeaders.userAgentHeader, userAgent);
      headers.forEach((k, v) {
        if (v.isNotEmpty) request.headers.set(k, v);
      });
      request.headers.set(HttpHeaders.acceptEncodingHeader, 'identity');

      final HttpClientResponse response;
      try {
        response = await request.close().timeout(timeouts.response);
      } on TimeoutException {
        throw DownloadException(
            '等待响应超时 | ${_formatTimeout(timeouts.response)}');
      }
      if (!isAcceptableDownloadStatus(response.statusCode)) {
        throw DownloadException('下载失败 | HTTP ${response.statusCode}');
      }

      final totalBytes = response.contentLength;
      sink = partFile.openWrite();
      var received = 0;
      try {
        await for (final chunk in response.timeout(timeouts.read)) {
          if (cancelToken.isCanceled) throw const DownloadCanceled();
          sink.add(chunk);
          received += chunk.length;
          onProgress(received, totalBytes);
        }
      } on TimeoutException {
        throw DownloadException('读取超时 | ${_formatTimeout(timeouts.read)} 无数据');
      }
      await sink.flush();
      await sink.close();
      sink = null;

      if (cancelToken.isCanceled) throw const DownloadCanceled();
      final lengthError = contentLengthError(
        contentLength: totalBytes,
        receivedBytes: received,
      );
      if (lengthError != null) throw DownloadException(lengthError);

      if (await finalFile.exists()) await finalFile.delete();
      await partFile.rename(finalPath);
      return DownloadOutcome(
        path: finalPath,
        bytes: received,
        skippedExisting: false,
      );
    } catch (e) {
      if (cancelToken.isCanceled) throw const DownloadCanceled();
      if (e is DownloadException || e is DownloadCanceled) rethrow;
      if (e is SocketException) {
        final detail = e.osError?.message;
        throw DownloadException(
          detail == null || detail.isEmpty
              ? '网络错误：${e.message}'
              : '网络错误：${e.message} | $detail',
        );
      }
      if (e is HttpException) throw DownloadException('网络错误：${e.message}');
      if (e is FileSystemException) {
        throw DownloadException('写入文件失败：${e.message}');
      }
      throw DownloadException('下载失败：$e');
    } finally {
      if (sink != null) {
        try {
          await sink.close();
        } catch (_) {
          // 关闭流时的次生异常不覆盖主错误；随后统一清理 .part。
        }
      }
      try {
        if (await partFile.exists()) await partFile.delete();
      } catch (_) {
        // 清理临时文件失败不掩盖主错误；下次下载会截断同名 .part。
      }
    }
  }
}
