import 'dart:math';

import 'network_router.dart';
import 'rust_core.dart';

/// 本机回环 MV 请求头转发适配层：监听、登记表、请求头补全、Range 透传与
/// 上游请求全部由 Rust `relay` 模块唯一实现；这里只生成一次性 token、
/// 解析当前路由代理并把本地地址交给系统播放器。
class MvHeaderRelay {
  MvHeaderRelay._();

  static final MvHeaderRelay instance = MvHeaderRelay._();

  final Random _rand = Random.secure();
  int? _port;

  /// 登记一个带请求头的视频地址，返回可交给系统播放器的本机地址；失败返回 null。
  Future<String?> wrap(String url, Map<String, String> headers) async {
    final target = url.trim();
    if (target.isEmpty) return null;
    final start = RustCore.coreCommand('relay', 'start', const {});
    final port = (start['result'] is Map) ? (start['result'] as Map)['port'] : null;
    if (start['ok'] != true || port is! num) return null;
    var proxy = '';
    try {
      await NetworkRouter.instance.ensureDetected();
      final purpose = NetworkRouter.instance.purposeForUrl(target);
      final find = NetworkRouter.instance.findProxyFor(purpose, Uri.parse(target));
      if (find.trim().toUpperCase() != 'DIRECT') proxy = find;
    } catch (_) {}
    final token = _newToken();
    final out = RustCore.coreCommand('relay', 'register', {
      'token': token,
      'url': target,
      'headers': headers,
      'proxy': proxy,
    });
    if (out['ok'] != true) return null;
    _port = port.toInt();
    return 'http://127.0.0.1:$_port/mv/$token.mp4';
  }

  /// 当前监听端口（未启动或启动失败返回 null；测试与诊断用）。
  int? get port => _port;

  /// 关闭监听并清空登记（测试隔离用；生产进程内保持常驻）。
  Future<void> close() async {
    _port = null;
    RustCore.coreCommand('relay', 'close', const {});
  }

  String _newToken() {
    final bytes = List<int>.generate(16, (_) => _rand.nextInt(256));
    final sb = StringBuffer();
    for (final b in bytes) {
      sb.write(b.toRadixString(16).padLeft(2, '0'));
    }
    return sb.toString();
  }
}
