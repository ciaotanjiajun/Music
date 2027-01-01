/// Rust 平台 IO 适配薄层：日志追加、本地文件读取与封面地址规范化。
///
/// 文件读写与日志落盘放到后台 isolate，主 isolate 不做同步文件/FFI 重活；
/// 纯字符串规则（路径拼接与封面 URL 归一）直接在 Dart 内存完成。
library;

import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import '../framework/platform/platform_facts.dart';
import 'business_core.dart';

class _LogEntry {
  const _LogEntry(this.path, this.message, this.now);
  final String path;
  final String message;
  final DateTime now;
}

final Queue<_LogEntry> _pendingLogs = Queue<_LogEntry>();
bool _logDraining = false;
bool _logScheduled = false;

bool get _useIsolateForIo {
  final v = Platform.environment['FLUTTER_TEST'];
  return v != 'true' && v != '1';
}

void _scheduleLogDrain() {
  if (_logDraining || _logScheduled || _pendingLogs.isEmpty) return;
  _logScheduled = true;
  Future<void>.microtask(() {
    _logScheduled = false;
    unawaited(_drainLogs());
  });
}

Future<void> _drainLogs() async {
  if (_logDraining) return;
  _logDraining = true;
  try {
    while (_pendingLogs.isNotEmpty) {
      final batch = List<_LogEntry>.from(_pendingLogs);
      _pendingLogs.clear();
      final encoded = <List<Object?>>[
        for (final e in batch)
          [
            e.path,
            e.message,
            <String, int>{
              'year': e.now.year,
              'month': e.now.month,
              'day': e.now.day,
              'hour': e.now.hour,
              'minute': e.now.minute,
              'second': e.now.second,
              'millisecond': e.now.millisecond,
            },
          ],
      ];
      try {
        if (_useIsolateForIo) {
          await Isolate.run(() => _appendLogsInIsolate(encoded));
        } else {
          _appendLogsInIsolate(encoded);
        }
      } catch (_) {}
    }
  } finally {
    _logDraining = false;
    if (_pendingLogs.isNotEmpty) _scheduleLogDrain();
  }
}

bool _appendLogsInIsolate(List<List<Object?>> batch) {
  for (final item in batch) {
    try {
      final path = item[0] as String;
      final message = item[1] as String;
      final date = item[2] as Map;
      BusinessCore.instance.command('platform', 'appendLogLine', {
        'path': path,
        'message': message,
        'date': date,
      });
    } catch (_) {}
  }
  return true;
}

/// 追加一行诊断日志：仅入内存队列，后台 isolate 批量落盘，不阻塞主线程。
void rustAppendLogLine(String path, String message) {
  if (path.trim().isEmpty) return;
  _pendingLogs.add(_LogEntry(path, message, DateTime.now()));
  _scheduleLogDrain();
}

/// 等待所有排队日志写盘完成（测试/退出前用）。
Future<void> flushRustLogs() async {
  while (_pendingLogs.isNotEmpty || _logDraining) {
    if (!_logDraining) _scheduleLogDrain();
    await Future<void>.delayed(Duration.zero);
  }
}

/// 读取本地封面/图片字节：Rust base64 读取与解码全部在后台 isolate。
Future<Uint8List?> rustReadFileBytes(String path) async {
  final trimmed = path.trim();
  if (trimmed.isEmpty) return null;
  try {
    if (!_useIsolateForIo) {
      return _readFileBytesInIsolate(trimmed);
    }
    return await Isolate.run(() => _readFileBytesInIsolate(trimmed));
  } catch (_) {
    return null;
  }
}

Uint8List? _readFileBytesInIsolate(String path) {
  final env = BusinessCore.instance.command('platform', 'readFileBase64', {
    'path': path,
  });
  final result = env['result'];
  if (env['ok'] != true || result is! Map) return null;
  final raw = result['base64'];
  if (raw is! String || raw.isEmpty) return null;
  try {
    return base64Decode(raw);
  } catch (_) {
    return null;
  }
}

String rustJoinPath(String a, String b) {
  if (a.isEmpty) return b;
  final sep = PlatformFacts.current().pathSeparator;
  return a.endsWith(sep) ? '$a$b' : '$a$sep$b';
}

String rustNormalizeCoverUrl(String url) {
  final u = url.trim();
  if (u.isEmpty) return '';
  if (u.startsWith('//')) return 'https:${u}';
  if (u.startsWith('http://')) return 'https://${u.substring(7)}';
  return u;
}
