/// 续播/统计等文件 IO 的常驻后台 worker。
///
/// UI isolate 只提交轻量请求，不在界面线程同步读写统计文件或续播文件。
/// Rust 内存态位于进程级原生库静态区，各 isolate 共享同一份状态，
/// 因此后台 worker 可以安全地执行 load/flush 并合并写盘。
library;

import 'dart:async';
import 'dart:isolate';

import 'rust_scalar.dart';

class TrackingWorker {
  TrackingWorker._();
  static final TrackingWorker instance = TrackingWorker._();

  static int debugSpawnCount = 0;

  SendPort? _commands;
  Future<SendPort>? _starting;
  int _nextId = 1;
  final Map<int, Completer<Map<String, Object?>>> _pending =
      <int, Completer<Map<String, Object?>>>{};

  Future<SendPort> _ensureStarted() {
    final existing = _commands;
    if (existing != null) return Future<SendPort>.value(existing);
    final starting = _starting;
    if (starting != null) return starting;
    final future = _start();
    _starting = future;
    return future;
  }

  Future<SendPort> _start() async {
    final replies = ReceivePort();
    final ready = Completer<SendPort>();
    replies.listen((message) {
      if (message is SendPort) {
        if (!ready.isCompleted) ready.complete(message);
        return;
      }
      if (message is String) {
        if (!ready.isCompleted) {
          ready.completeError(StateError('tracking worker $message'));
        }
        return;
      }
      if (message is Map) {
        final map = Map<String, Object?>.from(message);
        final id = (map['id'] as num?)?.toInt() ?? 0;
        final c = _pending.remove(id);
        if (c != null && !c.isCompleted) c.complete(map);
      }
    });
    await Isolate.spawn<List<Object?>>(
      _workerEntry,
      <Object?>[replies.sendPort],
      debugName: 'music-tracking-io',
    );
    debugSpawnCount++;
    try {
      final commands = await ready.future;
      _commands = commands;
      return commands;
    } finally {
      _starting = null;
    }
  }

  Future<Map<String, Object?>> _call(String op, String dir) async {
    final port = await _ensureStarted();
    final id = _nextId++;
    final completer = Completer<Map<String, Object?>>();
    _pending[id] = completer;
    port.send(<String, Object?>{'id': id, 'op': op, 'dir': dir});
    return completer.future;
  }

  /// 后台读取续播文件并返回 Rust 合并后的候选 JSON；失败返回空列表 JSON。
  Future<String> loadResume(String dir) async {
    try {
      final r = await _call('loadResume', dir);
      return (r['payload'] as String?) ?? '{"points":[]}';
    } catch (_) {
      return '{"points":[]}';
    }
  }

  Future<bool> flushResume(String dir) async {
    try {
      final r = await _call('flushResume', dir);
      return r['ok'] == true && r['payload'] != false;
    } catch (_) {
      return false;
    }
  }

  /// 后台读取统计文件并返回 Rust 合并后的统计 JSON；失败返回空表 JSON。
  Future<String> loadStats(String dir) async {
    try {
      final r = await _call('loadStats', dir);
      return (r['payload'] as String?) ?? '{"stats":{},"days":{}}';
    } catch (_) {
      return '{"stats":{},"days":{}}';
    }
  }

  Future<bool> flushStats(String dir) async {
    try {
      final r = await _call('flushStats', dir);
      return r['ok'] == true && r['payload'] != false;
    } catch (_) {
      return false;
    }
  }
}

Future<void> _workerStart(ReceivePort rx, SendPort replyCommands) async {
  // 首次触碰 RustTracking 时在后台 isolate 内加载动态库并解析全部符号，之后常驻复用。
  try {
    if (!RustTracking.available) {
      replyCommands.send('unavailable');
      rx.close();
      return;
    }
  } catch (_) {
    replyCommands.send('unavailable');
    rx.close();
    return;
  }
  replyCommands.send(rx.sendPort);
}

void _workerEntry(List<Object?> args) async {
  final mainPort = args[0] as SendPort;
  final rx = ReceivePort();
  await _workerStart(rx, mainPort);
  rx.listen((raw) {
    if (raw is! Map) return;
    final map = Map<String, Object?>.from(raw);
    final id = (map['id'] as num?)?.toInt() ?? 0;
    final op = map['op']?.toString() ?? '';
    final dir = map['dir']?.toString() ?? '';
    Object? payload;
    var ok = true;
    try {
      switch (op) {
        case 'loadResume':
          RustTracking.resumeLoad(dir);
          payload = RustTracking.resumePointsJson();
          break;
        case 'flushResume':
          payload = RustTracking.resumeFlush(dir);
          break;
        case 'loadStats':
          RustTracking.statsLoad(dir);
          payload = RustTracking.statsSnapshotJson();
          break;
        case 'flushStats':
          payload = RustTracking.statsFlush(dir);
          break;
        default:
          ok = false;
      }
    } catch (_) {
      ok = false;
    }
    mainPort.send(<String, Object?>{
      'id': id,
      'ok': ok,
      'payload': payload,
    });
  });
}
