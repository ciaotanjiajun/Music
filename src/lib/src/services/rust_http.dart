/// Rust HTTP 运行时适配薄层：提交后台任务并轮询完成事件，主线程从不等待网络。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:isolate';
import 'dart:typed_data';

import 'business_core.dart';
import 'rust_core.dart';

class RustHttpException implements Exception {
  RustHttpException(this.kind, this.message, {required this.retryable});
  final String kind;
  final String message;
  final bool retryable;
  @override
  String toString() => message;
}

class RustHttpResponse {
  RustHttpResponse({
    required this.statusCode,
    required this.headers,
    required this.bodyBytes,
    required this.finalUrl,
  });
  final int statusCode;
  final Map<String, String> headers;
  final Uint8List bodyBytes;
  final String finalUrl;
  String get body => utf8.decode(bodyBytes, allowMalformed: true);
}

Map<String, dynamic> _command(String action, Map<String, dynamic> payload) =>
    BusinessCore.instance.command('http', action, payload);

final Map<int, Completer<Map<String, dynamic>>> _waiters = {};
final Map<int, void Function(int received, int total)> _progressListeners = {};
Timer? _poller;
bool _pollBusy = false;

void _ensurePoller() {
  if (_poller != null) return;
  _poller = Timer.periodic(const Duration(milliseconds: 8), (_) => _pollOnce());
}

void _pollOnce() {
  if (_pollBusy) return;
  if (_waiters.isEmpty && _progressListeners.isEmpty) {
    _poller?.cancel();
    _poller = null;
    return;
  }
  _pollBusy = true;
  try {
    final env = _command('poll', const {});
    final result = env['result'];
    if (result is! Map) return;
    final completed = result['completed'];
    if (completed is List) {
      for (final raw in completed) {
        if (raw is! Map) continue;
        final id = (raw['id'] as num?)?.toInt();
        if (id == null) continue;
        final finalProgress = raw['progress'];
        if (finalProgress is Map) {
          final listener = _progressListeners[id];
          if (listener != null) {
            final received = (finalProgress['received'] as num?)?.toInt() ?? 0;
            final total = (finalProgress['total'] as num?)?.toInt() ?? -1;
            try {
              listener(received, total);
            } catch (_) {}
          }
        }
        _progressListeners.remove(id);
        final waiter = _waiters.remove(id);
        final out = raw['result'];
        if (waiter != null && !waiter.isCompleted) {
          if (out is Map) {
            waiter.complete(Map<String, dynamic>.from(out));
          } else {
            waiter.complete(<String, dynamic>{
              'ok': false,
              'errorKind': 'protocol',
              'retryable': false,
              'message': '空任务结果',
            });
          }
        }
      }
    }
    final progresses = result['progress'];
    if (progresses is List) {
      for (final raw in progresses) {
        if (raw is! Map) continue;
        final id = (raw['id'] as num?)?.toInt();
        if (id == null) continue;
        final listener = _progressListeners[id];
        if (listener == null) continue;
        final p = raw['progress'];
        if (p is! Map) continue;
        final received = (p['received'] as num?)?.toInt() ?? 0;
        final total = (p['total'] as num?)?.toInt() ?? -1;
        try {
          listener(received, total);
        } catch (_) {}
      }
    }
    if (_waiters.isEmpty && _progressListeners.isEmpty) {
      _poller?.cancel();
      _poller = null;
    }
  } catch (_) {
    // 核心不可用或序列化异常时保留轮询，由等待方超时或启动自检负责致命失败。
  } finally {
    _pollBusy = false;
  }
}

int _submit(String kind, Map<String, dynamic> payload) {
  final env = _command(kind, payload);
  final result = env['result'];
  final id = result is Map ? (result['id'] as num?)?.toInt() : null;
  if (env['ok'] != true || id == null) {
    throw StateError('http.$kind 失败：${env['error']}');
  }
  return id;
}

/// 直接提交并返回运行中任务 ID（下载任务用，调用方稍后监听进度/等待结果）。
int rustHttpSubmitDownload(Map<String, dynamic> payload) =>
    _submit('submitDownload', payload);

int rustHttpSubmitAudioCache(Map<String, dynamic> payload) =>
    _submit('submitAudioCache', payload);

int rustHttpSubmitImageFetch(Map<String, dynamic> payload) =>
    _submit('submitImageFetch', payload);

void rustHttpRegisterProgress(
    int id, void Function(int received, int total) listener) {
  _progressListeners[id] = listener;
  _ensurePoller();
}

void rustHttpUnregisterProgress(int id) {
  _progressListeners.remove(id);
}

Future<Map<String, dynamic>> rustHttpWaitJob(int id) {
  final c = Completer<Map<String, dynamic>>();
  _waiters[id] = c;
  _ensurePoller();
  return c.future;
}

Future<Map<String, dynamic>> rustHttpSubmitRequest(
    Map<String, dynamic> payload) async {
  final out = await Isolate.run(() {
    final env = RustCore.coreCommand('http', 'requestSync', payload);
    final result = env['result'];
    if (result is Map) return Map<String, dynamic>.from(result);
    return <String, dynamic>{
      'ok': false,
      'errorKind': 'engine',
      'retryable': false,
      'message': env['error']?.toString() ?? 'Rust HTTP 核心不可用',
    };
  });
  return out;
}

void rustHttpCancel(int id) {
  try {
    _command('cancel', {'id': id});
  } catch (_) {}
}

Future<RustHttpResponse> rustHttpRequest({
  String method = 'GET',
  required String url,
  Map<String, String> headers = const {},
  Uint8List? bodyBytes,
  String? bodyText,
  Duration timeout = const Duration(seconds: 15),
  Duration? connectTimeout,
  Duration? readTimeout,
  String proxy = '',
  bool followRedirects = true,
}) async {
  final payload = <String, dynamic>{
    'method': method,
    'url': url,
    'headers': headers,
    'timeoutMs': timeout.inMilliseconds,
    if (connectTimeout != null) 'connectMs': connectTimeout.inMilliseconds,
    if (readTimeout != null) 'readMs': readTimeout.inMilliseconds,
    if (proxy.isNotEmpty) 'proxy': proxy,
    'followRedirects': followRedirects,
    if (bodyBytes != null)
      'bodyBase64': base64Encode(bodyBytes)
    else if (bodyText != null)
      'bodyText': bodyText,
  };
  final result = await rustHttpSubmitRequest(payload);
  if (result['ok'] != true) {
    final kind = result['errorKind']?.toString() ?? 'network';
    final message = result['message']?.toString() ?? '网络请求失败';
    final retryable = result['retryable'] == true;
    if (kind == 'timeout') {
      throw TimeoutException(message, timeout);
    }
    throw RustHttpException(kind, message, retryable: retryable);
  }
  final rawHeaders = result['headers'];
  final headersOut = <String, String>{};
  if (rawHeaders is Map) {
    rawHeaders.forEach((k, v) => headersOut[k.toString()] = v.toString());
  }
  final rawBody = result['bodyBase64']?.toString() ?? '';
  final bytes = rawBody.isEmpty
      ? Uint8List(0)
      : Uint8List.fromList(base64Decode(rawBody));
  return RustHttpResponse(
    statusCode: (result['statusCode'] as num?)?.toInt() ?? 0,
    headers: headersOut,
    bodyBytes: bytes,
    finalUrl: result['finalUrl']?.toString() ?? url,
  );
}

/// 把线路决策的 findProxy 写法转成 Rust 代理 URL。
String rustProxyUrlFromFindProxy(String findProxy, Uri uri) {
  final trimmed = findProxy.trim();
  if (trimmed.isEmpty || trimmed.toUpperCase() == 'DIRECT') return '';
  final upper = trimmed.toUpperCase();
  if (upper.startsWith('PROXY ')) {
    final rest = trimmed.substring(6).trim();
    if (rest.isEmpty) return '';
    return rest.contains('://') ? rest : 'http://$rest';
  }
  return trimmed;
}
