/// 单文件 HTTP 下载引擎适配层：下载任务、断点续传、超时、写盘、校验与收尾
/// 全部由 Rust `http.submitDownload` 后台任务完成，Dart 只轮询进度并把结果映射
/// 为原有异常/结果类型。
library;

import 'dart:async';

import '../services/business_core.dart';
import '../services/network_router.dart';
import '../services/rust_http.dart';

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

/// 下载取消令牌：记录 Rust 后台任务 ID，取消时通知 Rust 终止并清理临时文件。
class DownloadCancelToken {
  bool _canceled = false;
  int? _jobId;

  bool get isCanceled => _canceled;

  void cancel() {
    _canceled = true;
    final id = _jobId;
    if (id != null) rustHttpCancel(id);
  }

  void _attach(int id) {
    _jobId = id;
    if (_canceled) rustHttpCancel(id);
  }

  void _detach(int id) {
    if (_jobId == id) _jobId = null;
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
    final uri = Uri.parse(url.trim());
    final purpose = NetworkRouter.instance.purposeForSource(
      sourceId,
      url: uri,
    );
    await NetworkRouter.instance.ensureDetected();
    final decision =
        NetworkRouter.instance.resolveRoute(purpose, sourceId: sourceId);
    var proxy = '';
    if (decision.usesProxy && !NetworkRouter.isDirectUri(uri)) {
      proxy = rustProxyUrlFromFindProxy(decision.findProxy, uri);
    }
    final id = await rustHttpSubmitDownload({
      'url': url.trim(),
      'directory': directory,
      'stem': stem,
      'headers': headers,
      'userAgent': userAgent,
      if (proxy.isNotEmpty) 'proxy': proxy,
      'connectMs': timeouts.connect.inMilliseconds,
      'responseMs': timeouts.response.inMilliseconds,
      'readMs': timeouts.read.inMilliseconds,
      'timeoutMs': timeouts.total.inMilliseconds,
    });
    cancelToken._attach(id);
    if (cancelToken.isCanceled) {
      rustHttpCancel(id);
      throw const DownloadCanceled();
    }
    rustHttpRegisterProgress(id, onProgress);
    try {
      final result = await rustHttpWaitJob(id);
      if (result['canceled'] == true) throw const DownloadCanceled();
      if (result['ok'] != true) {
        throw DownloadException(result['message']?.toString() ?? '下载失败');
      }
      if (cancelToken.isCanceled) {
        final path = result['path']?.toString() ?? '';
        if (path.isNotEmpty) {
          BusinessCore.instance
              .command('platform', 'fileRemove', {'path': path});
        }
        throw const DownloadCanceled();
      }
      return DownloadOutcome(
        path: result['path']?.toString() ?? '',
        bytes: (result['bytes'] as num?)?.toInt() ?? 0,
        skippedExisting: result['skippedExisting'] == true,
      );
    } finally {
      rustHttpUnregisterProgress(id);
      cancelToken._detach(id);
    }
  }
}
