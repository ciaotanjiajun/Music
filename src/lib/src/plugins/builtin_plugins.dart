import 'dart:async';

import '../framework/ipc/json_rpc.dart';
import '../framework/plugin/plugin_manifest.dart';
import '../framework/plugin/plugin_process.dart';
import 'netease/errors.dart';
import 'netease/netease_plugin_core.dart';

/// 一个随主程序编译的跨平台内置插件。
///
/// 与桌面端外部可执行插件保持同一份协议与远程调用形状，
/// 区别只是传输层不走子进程 / stdio，因此 Android 也能直接运行。
class BuiltinPlugin {
  const BuiltinPlugin({
    required this.manifest,
    required this.createProcess,
  });

  final PluginManifest manifest;
  final PluginProcessHandle Function() createProcess;
}

final List<BuiltinPlugin> _builtins = [
  BuiltinPlugin(
    manifest: PluginManifest(
      id: NeteasePluginCore.id,
      name: NeteasePluginCore.name,
      version: NeteasePluginCore.version,
      entry: 'builtin:netease',
      protocol: NeteasePluginCore.protocol,
      capabilities: NeteasePluginCore.capabilities.toSet(),
      description: '网易云音乐在线源（跨平台内置插件）',
    ),
    createProcess: () => _EmbeddedNeteaseProcess(),
  ),
];

List<BuiltinPlugin> get builtinPlugins => List.unmodifiable(_builtins);

BuiltinPlugin? builtinPluginById(String id) {
  for (final b in _builtins) {
    if (b.manifest.id == id) return b;
  }
  return null;
}

bool isBuiltinPluginId(String id) => builtinPluginById(id) != null;

/// 进程内适配器：把 [NeteasePluginCore] 包装成与外部插件相同的调用形状。
class _EmbeddedNeteaseProcess implements PluginProcessHandle {
  final NeteasePluginCore _core = NeteasePluginCore();
  PluginState _state = PluginState.discovered;
  String? _lastError;

  @override
  PluginState get state => _state;
  @override
  String? get lastError => _lastError;
  @override
  bool get isRunning => _state == PluginState.ready;
  @override
  int? get pid => null;

  @override
  Future<Map<String, Object?>> start({
    Duration timeout = const Duration(seconds: 20),
    String? dataDir,
  }) async {
    _state = PluginState.starting;
    _lastError = null;
    try {
      await _core.init(dataDir ?? '.');
      final hello = await _core.dispatch('handshake', {
        'protocol': kPluginProtocolVersion,
        'app': 'music',
      });
      _state = PluginState.ready;
      return hello is Map
          ? Map<String, Object?>.from(hello)
          : <String, Object?>{};
    } catch (e) {
      _state = PluginState.failed;
      _lastError = '$e';
      throw RpcException(RpcErrorCode.internalError, _lastError!);
    }
  }

  @override
  Future<Object?> call(
    String method, [
    Map<String, Object?>? params,
    Duration timeout = const Duration(seconds: 30),
  ]) async {
    if (_state != PluginState.ready) {
      throw RpcException(
        RpcErrorCode.internalError,
        '内置插件未运行：${NeteasePluginCore.id}',
      );
    }
    try {
      final result = await _core.dispatch(
        method,
        Map<String, dynamic>.from(params ?? const <String, Object?>{}),
      ).timeout(timeout);
      return result;
    } on RpcUnknownMethod catch (e) {
      throw RpcException(
          RpcErrorCode.methodNotFound, 'method not found: ${e.name}');
    } on NcmException catch (e) {
      final payload = e.payload;
      final redirect =
          (payload?['redirectUrl'] ?? payload?['url'])?.toString();
      if (redirect != null && redirect.isNotEmpty) {
        throw RpcException(1005, e.message, {
          'redirectUrl': redirect,
          'sourceCode': e.code,
        });
      }
      if (e.code == 301) {
        throw RpcException(RpcErrorCode.notLoggedIn, '需要登录',
            {'sourceCode': e.code});
      }
      throw RpcException(
          RpcErrorCode.upstreamError, e.message, {'sourceCode': e.code});
    } on TimeoutException {
      throw RpcException(RpcErrorCode.internalError, '调用超时：$method');
    } on RpcException {
      rethrow;
    } catch (e) {
      throw RpcException(RpcErrorCode.internalError, '$e');
    }
  }

  @override
  Future<void> stop({bool graceful = true}) async {
    _state = PluginState.stopped;
  }
}