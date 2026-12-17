/// 在线源调用失败（通用异常，与任何具体音乐源无关）。
///
/// 插件进程返回的 JSON-RPC error 会被适配层统一翻译成这个异常：
/// `message` 是给人看的错误文案；`code` 是协议/上游错误码；`data` 保留
/// 协议约定的结构化附加信息（例如人机验证地址）。
class SourceException implements Exception {
  const SourceException(this.message, {this.code = -1, this.data});

  final String message;
  final int code;
  final Map<String, Object?>? data;

  /// 是否需要用户完成人机验证（协议 `data.redirectUrl`）。
  String? get verificationUrl {
    final url = data?['redirectUrl'];
    return url is String && url.isNotEmpty ? url : null;
  }

  @override
  String toString() => message;
}