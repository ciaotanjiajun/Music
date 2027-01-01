/// Rust HTTP 运行时适配薄层。
///
/// 所有 FFI、JSON 编解码和阻塞等待都在后台 isolate：主 isolate 只接收结果、
/// 节流后的进度与完成回调，不再用定时器高频轮询 `http poll`。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:isolate';
import 'dart:typed_data';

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

// ---------------------------------------------------------------------------
// 主 isolate 状态：只保存回调与已完成结果缓存，不保留任何轮询定时器。
// ---------------------------------------------------------------------------

/// 同一任务进度回调最小间隔：只保留最新进度并合并中间更新。
const Duration kRustHttpProgressInterval = Duration(milliseconds: 100);

final Map<int, Completer<Map<String, dynamic>>> _waiters = {};
final Map<int, _ProgressReporter> _progressReporters = {};
final Map<int, Map<String, dynamic>> _earlyCompleted = {};

ReceivePort? _eventReceivePort;
bool _eventPumpStarting = false;

/// Rust 后台事件泵：阻塞在 `http_wait_events` 的 Condvar 上，不轮询、不占 UI。
Future<void> _httpEventIsolateMain(SendPort eventsPort) async {
  while (true) {
    try {
      // 后台线程长时间阻塞在 Rust Condvar 上，只有真实事件或超时才返回。
      final events = RustCore.httpWaitEvents(60000);
      final completed = events['completed'];
      final progress = events['progress'];
      final hasCompleted = completed is List && completed.isNotEmpty;
      final hasProgress = progress is List && progress.isNotEmpty;
      if (hasCompleted || hasProgress) {
        eventsPort.send(events);
      }
    } catch (e) {
      eventsPort.send(<String, dynamic>{
        'completed': const <dynamic>[],
        'progress': const <dynamic>[],
        'error': e.toString(),
      });
      await Future<void>.delayed(const Duration(seconds: 1));
    }
  }
}

void _ensureEventPump() {
  if (_eventReceivePort != null || _eventPumpStarting) return;
  _eventPumpStarting = true;
  final receivePort = ReceivePort();
  _eventReceivePort = receivePort;
  receivePort.listen(_onHttpEvents);
  Isolate.spawn(_httpEventIsolateMain, receivePort.sendPort)
      .then((_) {
    _eventPumpStarting = false;
  }).catchError((Object e) {
    _eventPumpStarting = false;
    _eventReceivePort?.close();
    _eventReceivePort = null;
    // 下一次注册等待/进度时会重试启动；核心不可用由启动自检负责致命失败。
  });
}

void _onHttpEvents(dynamic raw) {
  if (raw is! Map) return;
  final completed = raw['completed'];
  if (completed is List) {
    for (final item in completed) {
      if (item is! Map) continue;
      final id = (item['id'] as num?)?.toInt();
      if (id == null) continue;
      final result = item['result'];
      final out = result is Map
          ? Map<String, dynamic>.from(result)
          : <String, dynamic>{
              'ok': false,
              'errorKind': 'protocol',
              'retryable': false,
              'message': '空任务结果',
            };
      final reporter = _progressReporters.remove(id);
      if (reporter != null) {
        final finalProgress = item['progress'];
        if (finalProgress is Map) {
          reporter.finish(
            (finalProgress['received'] as num?)?.toInt() ?? 0,
            (finalProgress['total'] as num?)?.toInt() ?? -1,
          );
        } else {
          reporter.dispose();
        }
      }
      final waiter = _waiters.remove(id);
      if (waiter != null && !waiter.isCompleted) {
        waiter.complete(out);
      } else {
        // 完成事件先于 waitJob 注册到达：缓存结果，避免等待者永久挂起。
        _earlyCompleted[id] = out;
      }
    }
  }
  final progress = raw['progress'];
  if (progress is List) {
    for (final item in progress) {
      if (item is! Map) continue;
      final id = (item['id'] as num?)?.toInt();
      if (id == null) continue;
      final reporter = _progressReporters[id];
      if (reporter == null) continue;
      final p = item['progress'];
      if (p is! Map) continue;
      reporter.add(
        (p['received'] as num?)?.toInt() ?? 0,
        (p['total'] as num?)?.toInt() ?? -1,
      );
    }
  }
}

/// 同一任务最多每 100ms 上报一次进度，并把窗口内的多次更新合并为最新值。
class _ProgressReporter {
  _ProgressReporter(this.listener);
  final void Function(int received, int total) listener;
  DateTime _lastDelivered = DateTime.fromMillisecondsSinceEpoch(0);
  int? _latestReceived;
  int? _latestTotal;
  Timer? _timer;
  bool _disposed = false;

  void add(int received, int total) {
    if (_disposed) return;
    _latestReceived = received;
    _latestTotal = total;
    if (_timer != null) return;
    final elapsed = DateTime.now().difference(_lastDelivered);
    final wait = kRustHttpProgressInterval - elapsed;
    if (wait <= Duration.zero) {
      _deliver();
    } else {
      _timer = Timer(wait, () {
        _timer = null;
        _deliver();
      });
    }
  }

  void finish(int received, int total) {
    add(received, total);
  }

  void _deliver() {
    if (_disposed) return;
    final received = _latestReceived;
    final total = _latestTotal;
    if (received == null || total == null) return;
    _latestReceived = null;
    _latestTotal = null;
    _lastDelivered = DateTime.now();
    try {
      listener(received, total);
    } catch (_) {}
  }

  void dispose() {
    _disposed = true;
    _timer?.cancel();
    _timer = null;
    _latestReceived = null;
    _latestTotal = null;
  }
}

// ---------------------------------------------------------------------------
// 后台 isolate 批量执行提交/取消等 FFI，主 isolate 不编码大 JSON。
// ---------------------------------------------------------------------------

Map<String, dynamic> _submitInIsolate(String kind, Map<String, dynamic> payload) {
  try {
    final env = RustCore.coreCommand('http', kind, payload);
    final result = env['result'];
    final id = result is Map ? (result['id'] as num?)?.toInt() : null;
    if (env['ok'] != true || id == null) {
      return <String, dynamic>{
        'ok': false,
        'error': env['error']?.toString() ?? '未知错误',
        'id': null,
      };
    }
    return <String, dynamic>{'ok': true, 'id': id};
  } catch (e) {
    return <String, dynamic>{'ok': false, 'error': e.toString(), 'id': null};
  }
}

Future<int> _submit(String kind, Map<String, dynamic> payload) async {
  final out = await Isolate.run(() => _submitInIsolate(kind, payload));
  final id = (out['id'] as num?)?.toInt();
  if (out['ok'] != true || id == null) {
    throw StateError('http.$kind 失败：${out['error']}');
  }
  return id;
}

/// 直接提交并返回运行中任务 ID（下载任务用，调用方稍后监听进度/等待结果）。
Future<int> rustHttpSubmitDownload(Map<String, dynamic> payload) =>
    _submit('submitDownload', payload);

Future<int> rustHttpSubmitAudioCache(Map<String, dynamic> payload) =>
    _submit('submitAudioCache', payload);

Future<int> rustHttpSubmitImageFetch(Map<String, dynamic> payload) =>
    _submit('submitImageFetch', payload);

void rustHttpRegisterProgress(
    int id, void Function(int received, int total) listener) {
  _progressReporters[id]?.dispose();
  _progressReporters[id] = _ProgressReporter(listener);
  _ensureEventPump();
}

void rustHttpUnregisterProgress(int id) {
  _progressReporters.remove(id)?.dispose();
}

Future<Map<String, dynamic>> rustHttpWaitJob(int id) {
  final early = _earlyCompleted.remove(id);
  if (early != null) return Future.value(early);
  final completer = Completer<Map<String, dynamic>>();
  _waiters[id] = completer;
  _ensureEventPump();
  return completer.future;
}

Future<Map<String, dynamic>> rustHttpSubmitRequest(
    Map<String, dynamic> payload) async {
  final out = await Isolate.run(() {
    try {
      final env = RustCore.coreCommand('http', 'requestSync', payload);
      final result = env['result'];
      if (result is Map) return Map<String, dynamic>.from(result);
      return <String, dynamic>{
        'ok': false,
        'errorKind': 'engine',
        'retryable': false,
        'message': env['error']?.toString() ?? 'Rust HTTP 核心不可用',
      };
    } catch (e) {
      return <String, dynamic>{
        'ok': false,
        'errorKind': 'engine',
        'retryable': false,
        'message': e.toString(),
      };
    }
  });
  return out;
}

void rustHttpCancel(int id) {
  // 取消也放到后台 isolate，避免在主线程做 JSON 编解码或等待 Rust 锁。
  unawaited(Isolate.run(() {
    try {
      RustCore.coreCommand('http', 'cancel', <String, dynamic>{'id': id});
    } catch (_) {}
  }));
}

/// 在后台 isolate 内完成请求体 base64 编码、Rust 请求与响应体解码。
Map<String, dynamic> _requestSyncInIsolate(Map<String, dynamic> args) {
  try {
    final body = args['bodyBytes'];
    final payload = <String, dynamic>{
      'method': args['method'] as String,
      'url': args['url'] as String,
      'headers': args['headers'],
      'timeoutMs': args['timeoutMs'],
      if (args['connectMs'] != null) 'connectMs': args['connectMs'],
      if (args['readMs'] != null) 'readMs': args['readMs'],
      if (args['proxy'] != null && (args['proxy'] as String).isNotEmpty)
        'proxy': args['proxy'],
      'followRedirects': args['followRedirects'],
      if (body is Uint8List)
        'bodyBase64': base64Encode(body)
      else if (args['bodyText'] != null)
        'bodyText': args['bodyText'],
    };
    final env = RustCore.coreCommand('http', 'requestSync', payload);
    final result = env['result'];
    if (result is! Map) {
      return <String, dynamic>{
        'ok': false,
        'errorKind': 'engine',
        'retryable': false,
        'message': env['error']?.toString() ?? 'Rust HTTP 核心不可用',
      };
    }
    final out = Map<String, dynamic>.from(result);
    if (out['ok'] == true) {
      final raw = out.remove('bodyBase64')?.toString() ?? '';
      out['bodyBytes'] = raw.isEmpty
          ? Uint8List(0)
          : base64Decode(raw);
    }
    return out;
  } catch (e) {
    return <String, dynamic>{
      'ok': false,
      'errorKind': 'engine',
      'retryable': false,
      'message': e.toString(),
    };
  }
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
  final args = <String, dynamic>{
    'method': method,
    'url': url,
    'headers': headers,
    'timeoutMs': timeout.inMilliseconds,
    if (connectTimeout != null) 'connectMs': connectTimeout.inMilliseconds,
    if (readTimeout != null) 'readMs': readTimeout.inMilliseconds,
    if (proxy.isNotEmpty) 'proxy': proxy,
    'followRedirects': followRedirects,
    if (bodyBytes != null) 'bodyBytes': bodyBytes,
    if (bodyBytes == null && bodyText != null) 'bodyText': bodyText,
  };
  final result = await Isolate.run(() => _requestSyncInIsolate(args));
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
  final bytes = result['bodyBytes'];
  return RustHttpResponse(
    statusCode: (result['statusCode'] as num?)?.toInt() ?? 0,
    headers: headersOut,
    bodyBytes: bytes is Uint8List ? bytes : Uint8List(0),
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
