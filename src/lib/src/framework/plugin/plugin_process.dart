import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../ipc/json_rpc.dart';
import 'plugin_manifest.dart';

/// 插件运行句柄：外部可执行进程（桌面端）或进程内跨平台插件模块都用这一接口。
abstract interface class PluginProcessHandle {
  PluginState get state;
  String? get lastError;
  bool get isRunning;
  int? get pid;

  Future<Map<String, Object?>> start({
    Duration timeout,
    String? dataDir,
  });

  Future<Object?> call(
    String method, [
    Map<String, Object?>? params,
    Duration timeout,
  ]);

  Future<void> stop({bool graceful});
}

/// 一个插件进程 + 一条 stdio JSON-RPC 通道。
///
/// 桌面端外部插件以可执行文件形式分发，由宿主拉起并走 stdio 通信；
/// Android 无法运行外部 exe，内置在线源改用进程内适配器（见 BuiltinPlugin）。
class PluginProcess implements PluginProcessHandle {
  PluginProcess(this.manifest, {this.onLog, this.onEvent});

  final PluginManifest manifest;
  final void Function(String line)? onLog;
  final void Function(String method, Object? params)? onEvent;

  static const RpcCodec _codec = RpcCodec();

  Process? _proc;
  int _nextId = 0;
  final Map<int, Completer<Object?>> _pending = {};
  final List<StreamSubscription<Object?>> _subs = [];
  PluginState _state = PluginState.discovered;
  String? _lastError;

  PluginState get state => _state;
  String? get lastError => _lastError;
  bool get isRunning => _proc != null && _state == PluginState.ready;

  /// 插件子进程 PID，未启动时为 null（诊断与日志用）。
  int? get pid => _proc?.pid;

  /// 启动并完成握手。失败抛 [RpcException]，状态置 failed。
  Future<Map<String, Object?>> start({
    Duration timeout = const Duration(seconds: 20),
    String? dataDir,
  }) async {
    if (_proc != null) return {'alreadyRunning': true};
    _state = PluginState.starting;
    _lastError = null;

    final entry = manifest.entryPath;
    if (!File(entry).existsSync()) {
      _state = PluginState.failed;
      _lastError = '入口不存在：$entry';
      throw RpcException(RpcErrorCode.invalidRequest, _lastError!);
    }

    try {
      _proc = await Process.start(
        entry,
        manifest.args,
        workingDirectory: manifest.dir?.path,
        environment: {
          if (dataDir != null) 'MUSIC_DATA_DIR': dataDir,
          'MUSIC_PLUGIN_ID': manifest.id,
          'MUSIC_PROTOCOL': '$kPluginProtocolVersion',
        },
        runInShell: false,
      );
    } catch (e) {
      _state = PluginState.failed;
      _lastError = '无法启动进程：$e';
      throw RpcException(RpcErrorCode.internalError, _lastError!);
    }

    _subs.add(_proc!.stdout
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen(_handleLine, onError: (Object e) => _log('stdout error: $e')));

    _subs.add(_proc!.stderr
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen((l) => _log('[${manifest.id}] $l')));

    unawaited(_proc!.exitCode.then((code) {
      _failAllPending('插件进程退出 | code=$code');
      _proc = null;
      if (_state != PluginState.stopped) {
        _state = PluginState.failed;
        _lastError = '进程异常退出 | code=$code';
      }
      _log('exit code=$code');
    }));

    final hello = await call(
      'handshake',
      {
        'protocol': kPluginProtocolVersion,
        'app': 'music',
      },
      timeout,
    );
    _state = PluginState.ready;
    return (hello is Map) ? hello.cast<String, Object?>() : <String, Object?>{};
  }

  Future<Object?> call(
    String method, [
    Map<String, Object?>? params,
    Duration timeout = const Duration(seconds: 30),
  ]) {
    final proc = _proc;
    if (proc == null) {
      return Future.error(
          RpcException(RpcErrorCode.internalError, '插件未运行：${manifest.id}'));
    }
    final id = ++_nextId;
    final completer = Completer<Object?>();
    _pending[id] = completer;
    try {
      proc.stdin.writeln(_codec.request(id, method, params));
    } catch (e) {
      _pending.remove(id);
      return Future.error(RpcException(RpcErrorCode.internalError, '写入失败：$e'));
    }
    return completer.future.timeout(timeout, onTimeout: () {
      _pending.remove(id);
      throw RpcException(RpcErrorCode.internalError, '调用超时：$method');
    });
  }

  Future<void> stop({bool graceful = true}) async {
    _state = PluginState.stopped;
    final proc = _proc;
    if (graceful && proc != null) {
      try {
        await call('shutdown', null, const Duration(seconds: 2));
      } catch (_) {
        // 插件不实现 shutdown 也允许，下面强杀。
      }
    }
    for (final s in _subs) {
      await s.cancel();
    }
    _subs.clear();
    _failAllPending('插件已停止');
    if (proc != null) {
      // kill 是异步的：必须等进程真正退出，Windows 才会释放 exe 的映像锁。
      // 不等就删目录会拿到 errno=5（拒绝访问）。
      try {
        proc.kill();
      } catch (_) {}
      try {
        await proc.exitCode.timeout(const Duration(seconds: 3));
      } on TimeoutException {
        try {
          proc.kill(ProcessSignal.sigkill);
        } catch (_) {}
      } catch (_) {}
    }
    _proc = null;
  }

  void _handleLine(String line) {
    final msg = _codec.decodeLine(line);
    if (msg == null) {
      // 插件往 stdout 打了非协议内容，只记日志，不中断。
      _log('[${manifest.id}] 非协议输出: ${line.length > 200 ? '${line.substring(0, 200)}…' : line}');
      return;
    }
    if (msg.isResponse) {
      final c = _pending.remove(msg.id);
      if (c == null || c.isCompleted) return;
      if (msg.error != null) {
        c.completeError(msg.error!);
      } else {
        c.complete(msg.result);
      }
      return;
    }
    if (msg.isNotification) {
      onEvent?.call(msg.method!, msg.params);
    }
  }

  void _failAllPending(String reason) {
    for (final c in _pending.values) {
      if (!c.isCompleted) {
        c.completeError(RpcException(RpcErrorCode.internalError, reason));
      }
    }
    _pending.clear();
  }

  void _log(String line) => onLog?.call(line);
}
