/// 单文件 HTTP 下载引擎（支持断点续传，纯 Dart，不 import Flutter）。
///
/// 规则见 `download_rules.dart`：
/// - 先写 `<最终路径>.part`，完整收完并校验长度后才改名成最终文件；
/// - 网络错误、连接/响应/读取超时、HTTP 5xx 等失败保留 `.part` 与旁挂 `.meta`，
///   只有用户主动取消才清理 `.part` 与 `.meta`；
/// - 已有 `.part` 大于 0 时发送 `Range` + `If-Range`，206 追加写入，200 截断重下；
/// - 416 已完整则直接收尾，否则删除 `.part` 从头重试一次，绝不无限循环；
/// - 206 的 Content-Range 起点必须等于本地已有字节数，不匹配时丢弃旧片段重下一次；
/// - 连接超时、等待响应超时、读取空闲超时、总超时四道超时；
/// - 同路径已有非空成品文件时直接返回（幂等），不重新下载；
/// - 不猜扩展名、不做多源回退。
library;

import 'dart:async';
import 'dart:convert';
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

class _ContentRange {
  const _ContentRange({this.start, this.end, this.total});
  final int? start;
  final int? end;
  final int? total;

  static final RegExp _range =
      RegExp(r'^bytes\s+(\d+)-(\d+)/(\d+|\*)$', caseSensitive: false);
  static final RegExp _unsatisfied =
      RegExp(r'^bytes\s+\*/(\d+|\*)$', caseSensitive: false);

  /// 解析 206 的 `bytes start-end/total`；格式不合法返回 null。
  static _ContentRange? parseRange(String? raw) {
    if (raw == null) return null;
    final m = _range.firstMatch(raw.trim());
    if (m == null) return null;
    final start = int.tryParse(m.group(1)!);
    final end = int.tryParse(m.group(2)!);
    if (start == null || end == null) return null;
    final totalRaw = m.group(3)!;
    final total = totalRaw == '*' ? null : int.tryParse(totalRaw);
    if (totalRaw != '*' && total == null) return null;
    return _ContentRange(start: start, end: end, total: total);
  }

  /// 解析 416 的 `bytes */total`；格式不合法返回 null。
  static _ContentRange? parseUnsatisfied(String? raw) {
    if (raw == null) return null;
    final m = _unsatisfied.firstMatch(raw.trim());
    if (m == null) return null;
    final totalRaw = m.group(1)!;
    final total = totalRaw == '*' ? null : int.tryParse(totalRaw);
    if (totalRaw != '*' && total == null) return null;
    return _ContentRange(total: total);
  }
}

class _PartMeta {
  const _PartMeta({this.etag, this.lastModified});
  final String? etag;
  final String? lastModified;

  String? get validator {
    final e = etag?.trim() ?? '';
    if (e.isNotEmpty) return e;
    final l = lastModified?.trim() ?? '';
    return l.isEmpty ? null : l;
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
  /// [onProgress] 每次收到数据块回调（receivedBytes / totalBytes），
  /// 续传时 receivedBytes 为完整文件已下载字节数，totalBytes 为完整文件总长度，
  /// -1 表示服务端未给总长度。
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
    final metaFile = File(partialMetaPathFor(finalPath));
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
        return await _runWithResume(
          client: client,
          uri: uri,
          partFile: partFile,
          metaFile: metaFile,
          finalFile: finalFile,
          finalPath: finalPath,
          cancelToken: cancelToken,
          onProgress: onProgress,
          userAgent: userAgent,
          headers: headers,
        );
      } catch (_) {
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

  Future<DownloadOutcome> _runWithResume({
    required HttpClient client,
    required Uri uri,
    required File partFile,
    required File metaFile,
    required File finalFile,
    required String finalPath,
    required DownloadCancelToken cancelToken,
    required void Function(int receivedBytes, int totalBytes) onProgress,
    required String userAgent,
    required Map<String, String> headers,
  }) async {
    var canRestartFromZero = true;
    try {
      while (true) {
        if (cancelToken.isCanceled) throw const DownloadCanceled();
        var existing = 0;
        try {
          if (await partFile.exists()) existing = await partFile.length();
        } on FileSystemException catch (e) {
          throw DownloadException(
              '读取临时文件失败 | ${e.osError?.message ?? e.message}');
        }
        if (existing <= 0) {
          existing = 0;
          await _deleteQuiet(partFile);
          await _deleteQuiet(metaFile);
        }

        final request = await _openRequest(
          client: client,
          uri: uri,
          userAgent: userAgent,
          headers: headers,
          existing: existing,
          metaFile: metaFile,
        );
        if (cancelToken.isCanceled) throw const DownloadCanceled();

        final HttpClientResponse response;
        try {
          response = await request.close().timeout(timeouts.response);
        } on TimeoutException {
          throw DownloadException(
              '等待响应超时 | ${_formatTimeout(timeouts.response)}');
        }
        if (cancelToken.isCanceled) {
          await _discardResponse(response);
          throw const DownloadCanceled();
        }
        final status = response.statusCode;

        if (status == HttpStatus.partialContent) {
          final cr = _ContentRange.parseRange(
              response.headers.value(HttpHeaders.contentRangeHeader));
          final validRange = existing > 0 &&
              cr != null &&
              cr.start == existing &&
              cr.end != null &&
              cr.total != null &&
              cr.end! >= cr.start! &&
              cr.end! < cr.total!;
          if (!validRange) {
            await _discardResponse(response);
            await _resetPart(partFile, metaFile);
            if (canRestartFromZero) {
              canRestartFromZero = false;
              continue;
            }
            throw const DownloadException('下载分段范围异常，已取消续传');
          }
          final total = cr.total!;
          await _saveResponseMeta(metaFile, response, replace: false);
          final received = await _writeResponse(
            response: response,
            partFile: partFile,
            append: true,
            offset: existing,
            totalBytes: total,
            cancelToken: cancelToken,
            onProgress: onProgress,
          );
          final fullBytes = existing + received;
          final lengthError = contentLengthError(
            contentLength: total,
            receivedBytes: fullBytes,
          );
          if (lengthError != null) throw DownloadException(lengthError);
          return await _finalize(
            partFile: partFile,
            metaFile: metaFile,
            finalFile: finalFile,
            finalPath: finalPath,
            bytes: fullBytes,
          );
        }

        if (status == HttpStatus.ok) {
          // 200 表示服务端不支持续传或文件已变化：必须截断旧片段从头写。
          await _deleteQuiet(metaFile);
          await _saveResponseMeta(metaFile, response, replace: true);
          final expected = response.contentLength;
          final received = await _writeResponse(
            response: response,
            partFile: partFile,
            append: false,
            offset: 0,
            totalBytes: expected,
            cancelToken: cancelToken,
            onProgress: onProgress,
          );
          final lengthError = contentLengthError(
            contentLength: expected,
            receivedBytes: received,
          );
          if (lengthError != null) throw DownloadException(lengthError);
          return await _finalize(
            partFile: partFile,
            metaFile: metaFile,
            finalFile: finalFile,
            finalPath: finalPath,
            bytes: received,
          );
        }

        if (status == HttpStatus.requestedRangeNotSatisfiable) {
          final cr = _ContentRange.parseUnsatisfied(
              response.headers.value(HttpHeaders.contentRangeHeader));
          await _discardResponse(response);
          final total = cr?.total;
          if (existing > 0 && total != null && existing == total) {
            onProgress(existing, existing);
            return await _finalize(
              partFile: partFile,
              metaFile: metaFile,
              finalFile: finalFile,
              finalPath: finalPath,
              bytes: existing,
            );
          }
          await _resetPart(partFile, metaFile);
          if (canRestartFromZero) {
            canRestartFromZero = false;
            continue;
          }
          throw const DownloadException('下载失败 | HTTP 416');
        }

        await _discardResponse(response);
        throw DownloadException('下载失败 | HTTP $status');
      }
    } catch (e) {
      if (cancelToken.isCanceled) {
        // 只有用户主动取消才丢弃 .part 与旁挂元信息。
        await _deleteQuiet(partFile);
        await _deleteQuiet(metaFile);
        throw const DownloadCanceled();
      }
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
    }
  }

  Future<HttpClientRequest> _openRequest({
    required HttpClient client,
    required Uri uri,
    required String userAgent,
    required Map<String, String> headers,
    required int existing,
    required File metaFile,
  }) async {
    final HttpClientRequest request;
    try {
      request = await client.getUrl(uri).timeout(timeouts.connect);
    } on TimeoutException {
      throw DownloadException('连接超时 | ${_formatTimeout(timeouts.connect)}');
    }
    request.headers.set(HttpHeaders.userAgentHeader, userAgent);
    headers.forEach((k, v) {
      if (v.isNotEmpty) request.headers.set(k, v);
    });
    request.headers.set(HttpHeaders.acceptEncodingHeader, 'identity');
    if (existing > 0) {
      request.headers.set(HttpHeaders.rangeHeader, 'bytes=$existing-');
      final validator = (await _readMeta(metaFile)).validator;
      if (validator != null && validator.isNotEmpty) {
        request.headers.set(HttpHeaders.ifRangeHeader, validator);
      }
    }
    return request;
  }

  Future<int> _writeResponse({
    required HttpClientResponse response,
    required File partFile,
    required bool append,
    required int offset,
    required int totalBytes,
    required DownloadCancelToken cancelToken,
    required void Function(int receivedBytes, int totalBytes) onProgress,
  }) async {
    IOSink? sink;
    try {
      sink = partFile.openWrite(
        mode: append ? FileMode.append : FileMode.write,
      );
      var received = 0;
      try {
        await for (final chunk in response.timeout(timeouts.read)) {
          if (cancelToken.isCanceled) throw const DownloadCanceled();
          sink.add(chunk);
          received += chunk.length;
          onProgress(offset + received, totalBytes);
          // 进度回调内可能触发用户取消：立即中断，不等下一个数据块或超时。
          if (cancelToken.isCanceled) throw const DownloadCanceled();
        }
      } on TimeoutException {
        throw DownloadException('读取超时 | ${_formatTimeout(timeouts.read)} 无数据');
      }
      await sink.flush();
      await sink.close();
      sink = null;
      return received;
    } finally {
      if (sink != null) {
        // 失败 / 取消时为已收到的片段尽量落盘，保证后续可续传；写盘异常
        // 不覆盖主错误。
        try {
          await sink.flush();
        } catch (_) {}
        try {
          await sink.close();
        } catch (_) {}
      }
    }
  }

  Future<DownloadOutcome> _finalize({
    required File partFile,
    required File metaFile,
    required File finalFile,
    required String finalPath,
    required int bytes,
  }) async {
    if (await finalFile.exists()) await finalFile.delete();
    await partFile.rename(finalPath);
    await _deleteQuiet(metaFile);
    return DownloadOutcome(
      path: finalPath,
      bytes: bytes,
      skippedExisting: false,
    );
  }

  Future<void> _resetPart(File partFile, File metaFile) async {
    await _deleteQuiet(partFile);
    await _deleteQuiet(metaFile);
  }

  Future<void> _discardResponse(HttpClientResponse response) async {
    try {
      await response.listen(null).cancel();
    } catch (_) {}
  }

  Future<_PartMeta> _readMeta(File metaFile) async {
    try {
      if (!await metaFile.exists()) return const _PartMeta();
      final raw = await metaFile.readAsString();
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return const _PartMeta();
      return _PartMeta(
        etag: decoded['etag'] is String ? decoded['etag'] as String : null,
        lastModified: decoded['lastModified'] is String
            ? decoded['lastModified'] as String
            : null,
      );
    } catch (_) {
      return const _PartMeta();
    }
  }

  Future<void> _saveResponseMeta(
    File metaFile,
    HttpClientResponse response, {
    required bool replace,
  }) async {
    final etag = response.headers.value(HttpHeaders.etagHeader)?.trim() ?? '';
    final lastModified =
        response.headers.value(HttpHeaders.lastModifiedHeader)?.trim() ?? '';
    if (etag.isEmpty && lastModified.isEmpty) {
      if (replace) await _deleteQuiet(metaFile);
      return;
    }
    try {
      final payload = <String, String>{
        if (etag.isNotEmpty) 'etag': etag,
        if (lastModified.isNotEmpty) 'lastModified': lastModified,
      };
      await metaFile.writeAsString(jsonEncode(payload), flush: true);
    } catch (_) {
      // 元信息只是续传校验辅助，写失败不影响当前下载。
    }
  }

  Future<void> _deleteQuiet(File f) async {
    try {
      if (await f.exists()) await f.delete();
    } catch (_) {}
  }
}
