/// 本地歌词文件关联规则适配层：路径、扩展名校验、文案与绑定映射由 Rust `lyrics` 唯一实现。
library;

import 'dart:convert';
import 'dart:io';

import '../services/business_core.dart';

const Set<String> kLyricFileExtensions = {'.lrc', '.txt'};
const int kLyricFileMaxBytes = 2 * 1024 * 1024;

enum LyricFileIssue {
  none,
  emptyAudio,
  emptyPath,
  unsupportedFormat,
  missingFile,
  isDirectory,
  emptyFile,
  tooLarge,
  unreadable,
  blankText,
}

Map<String, dynamic> _call(String action, Map<String, dynamic> payload) {
  final env = BusinessCore.instance.command('lyrics', action, payload);
  if (env['ok'] != true) {
    throw StateError('lyrics.$action 失败：${env['error']}');
  }
  return Map<String, dynamic>.from(env['result'] as Map);
}

String lyricFileIssueMessage(LyricFileIssue issue) =>
    _call('fileIssueMessage', {'issue': issue.name})['text'] as String;

enum LyricOrigin { custom, sidecar, embedded, none }

String lyricOriginLabel(LyricOrigin origin) =>
    _call('originLabel', {'origin': origin.name})['text'] as String;

String lyricFileName(String path) =>
    _call('fileName', {'path': path})['name'] as String;

String lyricFileExtension(String path) =>
    _call('fileExtension', {'path': path})['ext'] as String;

String lyricParentDir(String path) =>
    _call('parentDir', {'path': path})['dir'] as String;

bool isSupportedLyricPath(String path) =>
    _call('supportedPath', {'path': path})['supported'] == true;

String sidecarLyricPath(String audioPath) =>
    _call('sidecarPath', {'path': audioPath})['path'] as String;

/// 容错解码歌词字节：UTF-8 BOM / UTF-16 LE BOM / UTF-16 BE BOM / 普通 UTF-8。
String decodeLyricBytes(List<int> bytes) {
  if (bytes.isEmpty) return '';
  if (bytes.length >= 2 && bytes[0] == 0xFF && bytes[1] == 0xFE) {
    return _decodeUtf16(bytes, 2, littleEndian: true);
  }
  if (bytes.length >= 2 && bytes[0] == 0xFE && bytes[1] == 0xFF) {
    return _decodeUtf16(bytes, 2, littleEndian: false);
  }
  if (bytes.length >= 3 &&
      bytes[0] == 0xEF &&
      bytes[1] == 0xBB &&
      bytes[2] == 0xBF) {
    return utf8.decode(bytes.sublist(3), allowMalformed: true);
  }
  return utf8.decode(bytes, allowMalformed: true);
}

String _decodeUtf16(List<int> bytes, int start, {required bool littleEndian}) {
  final units = <int>[];
  for (var i = start; i + 1 < bytes.length; i += 2) {
    final a = bytes[i];
    final b = bytes[i + 1];
    units.add(littleEndian ? (a | (b << 8)) : ((a << 8) | b));
  }
  return String.fromCharCodes(units);
}

class LyricFileReadResult {
  final LyricFileIssue issue;
  final String text;
  final int sizeBytes;

  const LyricFileReadResult({
    required this.issue,
    this.text = '',
    this.sizeBytes = 0,
  });
}

Future<LyricFileReadResult> readLyricFile(String path) async {
  final p = path.trim();
  if (p.isEmpty) {
    return const LyricFileReadResult(issue: LyricFileIssue.emptyPath);
  }
  if (!isSupportedLyricPath(p)) {
    return const LyricFileReadResult(issue: LyricFileIssue.unsupportedFormat);
  }
  final f = File(p);
  try {
    final st = await f.stat();
    if (st.type == FileSystemEntityType.notFound) {
      return const LyricFileReadResult(issue: LyricFileIssue.missingFile);
    }
    if (st.type == FileSystemEntityType.directory) {
      return const LyricFileReadResult(issue: LyricFileIssue.isDirectory);
    }
    final size = st.size;
    if (size == 0) {
      return const LyricFileReadResult(issue: LyricFileIssue.emptyFile);
    }
    if (size > kLyricFileMaxBytes) {
      return LyricFileReadResult(
        issue: LyricFileIssue.tooLarge,
        sizeBytes: size,
      );
    }
    final bytes = await f.readAsBytes();
    if (bytes.length > kLyricFileMaxBytes) {
      return LyricFileReadResult(
        issue: LyricFileIssue.tooLarge,
        sizeBytes: bytes.length,
      );
    }
    final text = decodeLyricBytes(bytes);
    if (text.trim().isEmpty) {
      return LyricFileReadResult(
        issue: LyricFileIssue.blankText,
        sizeBytes: bytes.length,
      );
    }
    return LyricFileReadResult(
      issue: LyricFileIssue.none,
      text: text,
      sizeBytes: bytes.length,
    );
  } on FileSystemException {
    return const LyricFileReadResult(issue: LyricFileIssue.unreadable);
  } catch (_) {
    return const LyricFileReadResult(issue: LyricFileIssue.unreadable);
  }
}

String lyricBindingKey(String audioPath) =>
    _call('bindingKey', {'path': audioPath})['key'] as String;

Map<String, String> decodeLyricBindings(String? raw) {
  final r = _call('decodeBindings', {'raw': raw});
  return Map<String, String>.from(r['bindings'] as Map);
}

String encodeLyricBindings(Map<String, String> bindings) =>
    _call('encodeBindings', {'bindings': bindings})['json'] as String;

String lyricPathForBinding(Map<String, String> bindings, String audioPath) =>
    _call('pathForBinding', {
      'bindings': bindings,
      'path': audioPath,
    })['path'] as String;

Map<String, String> withLyricBinding(
  Map<String, String> bindings,
  String audioPath,
  String lyricPath,
) {
  final r = _call('withBinding', {
    'bindings': bindings,
    'audioPath': audioPath,
    'lyricPath': lyricPath,
  });
  return Map<String, String>.from(r['bindings'] as Map);
}

Map<String, String> withoutLyricBinding(
  Map<String, String> bindings,
  String audioPath,
) {
  final r = _call('withoutBinding', {
    'bindings': bindings,
    'audioPath': audioPath,
  });
  return Map<String, String>.from(r['bindings'] as Map);
}

class LyricSourceInfo {
  final LyricOrigin origin;
  final String path;
  final String customPath;
  final LyricFileIssue? customIssue;

  const LyricSourceInfo({
    required this.origin,
    this.path = '',
    this.customPath = '',
    this.customIssue,
  });

  bool get hasCustomBinding => customPath.trim().isNotEmpty;
}
