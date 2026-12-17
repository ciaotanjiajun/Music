/// 网易云接口业务异常（插件侧副本，与主程序同名同形）。
class NcmException implements Exception {
  final int code;
  final String message;
  final Map<String, dynamic>? payload;
  NcmException(this.code, this.message, [this.payload]);

  @override
  String toString() => message;
}
