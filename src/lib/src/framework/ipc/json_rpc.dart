/// JSON-RPC 2.0 · 按行分隔（NDJSON）。
///
/// 传输约定（主程序 ↔ 插件进程）：
/// - 一行一条完整 JSON，`\n` 结尾，UTF-8 编码；
/// - 插件 **stdout 只能写协议数据**，日志一律写 stderr（宿主会转发到 logs/plugins.log）；
/// - 请求/响应严格用 `id` 配对，`id` 为整数，主程序单调递增；
/// - 插件可以主动发 `method: "event"` 的通知（无 id），用于推送登录态、播放进度等。
library;

import 'dart:convert';

/// 协议版本。主程序只接受同主版本号的插件。
const int kPluginProtocolVersion = 1;

/// 标准错误码。
abstract final class RpcErrorCode {
  static const int parseError = -32700;
  static const int invalidRequest = -32600;
  static const int methodNotFound = -32601;
  static const int invalidParams = -32602;
  static const int internalError = -32603;

  /// 插件自定义错误段。
  static const int notLoggedIn = 1001;
  static const int notSupported = 1002;
  static const int rateLimited = 1003;
  static const int upstreamError = 1004;
}

class RpcException implements Exception {
  const RpcException(this.code, this.message, [this.data]);

  final int code;
  final String message;
  final Object? data;

  bool get isNotLoggedIn => code == RpcErrorCode.notLoggedIn;

  @override
  String toString() => 'RpcException($code): $message';
}

/// 从插件读到的一条消息。
class RpcIncoming {
  const RpcIncoming({
    this.id,
    this.result,
    this.error,
    this.method,
    this.params,
  });

  /// 响应才有 id。
  final int? id;
  final Object? result;
  final RpcException? error;

  /// 通知才有 method。
  final String? method;
  final Object? params;

  bool get isResponse => id != null;
  bool get isNotification => id == null && method != null;
}

class RpcCodec {
  const RpcCodec();

  String request(int id, String method, [Map<String, Object?>? params]) =>
      jsonEncode({
        'jsonrpc': '2.0',
        'id': id,
        'method': method,
        if (params != null) 'params': params,
      });

  String notification(String method, [Map<String, Object?>? params]) =>
      jsonEncode({
        'jsonrpc': '2.0',
        'method': method,
        if (params != null) 'params': params,
      });

  /// 解析一行；非法行返回 null（调用方记日志后丢弃，不能让脏数据打断协议）。
  RpcIncoming? decodeLine(String line) {
    final s = line.trim();
    if (s.isEmpty) return null;
    Object? raw;
    try {
      raw = jsonDecode(s);
    } catch (_) {
      return null;
    }
    if (raw is! Map) return null;

    final idRaw = raw['id'];
    final id = idRaw is num ? idRaw.toInt() : (int.tryParse('${idRaw ?? ''}'));

    final err = raw['error'];
    if (err is Map) {
      return RpcIncoming(
        id: id,
        error: RpcException(
          (err['code'] as num?)?.toInt() ?? RpcErrorCode.internalError,
          (err['message'] ?? 'unknown').toString(),
          err['data'],
        ),
      );
    }

    if (id != null) {
      return RpcIncoming(id: id, result: raw['result']);
    }

    final method = raw['method']?.toString();
    if (method != null) {
      return RpcIncoming(method: method, params: raw['params']);
    }
    return null;
  }
}
