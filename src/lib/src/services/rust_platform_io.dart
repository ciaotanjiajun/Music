/// Rust 平台 IO 适配薄层：日志追加、本地文件读取与封面地址规范化。
///
/// 所有文件读写、时间格式化与 URL 规则都在 Rust `platform` 模块实现；
/// Dart 只负责传递当前时间分量和把 base64 还原为字节交给系统桥接。
library;

import 'dart:convert';
import 'dart:typed_data';

import '../framework/platform/platform_facts.dart';
import 'business_core.dart';

void rustAppendLogLine(String path, String message) {
  final now = DateTime.now();
  BusinessCore.instance.command('platform', 'appendLogLine', {
    'path': path,
    'message': message,
    'date': {
      'year': now.year,
      'month': now.month,
      'day': now.day,
      'hour': now.hour,
      'minute': now.minute,
      'second': now.second,
      'millisecond': now.millisecond,
    },
  });
}

Uint8List? rustReadFileBytes(String path) {
  if (path.trim().isEmpty) return null;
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
  final env = BusinessCore.instance.command('platform', 'join', {
    'a': a,
    'b': b,
    'pathSeparator': PlatformFacts.current().pathSeparator,
  });
  final result = env['result'];
  if (env['ok'] == true && result is Map) {
    return result['path']?.toString() ?? '';
  }
  return b;
}

String rustNormalizeCoverUrl(String url) {
  final env = BusinessCore.instance
      .command('platform', 'normalizeCoverUrl', {'url': url});
  final result = env['result'];
  if (env['ok'] == true && result is Map) {
    return result['url']?.toString() ?? '';
  }
  return url.trim();
}
