/// 媒体会话诊断报告纯规则适配层；格式化与报告文本由 Rust `platform` 实现。
library;

import '../services/business_core.dart';

Map<String, dynamic> _call(String action, Map<String, dynamic> payload) {
  final env = BusinessCore.instance.command('platform', action, payload);
  final result = env['result'];
  if (env['ok'] == true && result is Map) {
    return Map<String, dynamic>.from(result);
  }
  throw StateError('platform.$action 失败：${env['error']}');
}

Map<String, dynamic> _datePayload(DateTime t) => {
      'year': t.year,
      'month': t.month,
      'day': t.day,
      'hour': t.hour,
      'minute': t.minute,
      'second': t.second,
    };

String formatDiagTimestamp(DateTime t) =>
    _call('diagTimestamp', {'date': _datePayload(t)})['text'].toString();

String diagReportFileName(DateTime t) =>
    _call('diagFileName', {'date': _datePayload(t)})['name'].toString();

List<String> tailDiagLogLines(List<String> lines, {int max = 40}) {
  final r = _call('diagTail', {'lines': lines, 'max': max});
  return ((r['lines'] as List?) ?? const [])
      .map((e) => e.toString())
      .toList(growable: true);
}

String formatDiagHex(int v) =>
    _call('diagHex', {'value': v})['text'].toString();

String buildMediaDiagReport({
  required DateTime now,
  required String appVersion,
  required String shellId,
  required bool hasNativeCore,
  required bool hasMediaSession,
  required bool hasTray,
  required bool hasFloatLyric,
  required bool hasSystemIdle,
  required Map<String, int> diag,
  required int hwnd,
  required bool trayAlive,
  required bool mainVisible,
  String? songName,
  String? songArtist,
  String? songAlbum,
  String? coverUrl,
  int? durationMs,
  List<String> logLines = const [],
  int maxLogLines = 40,
}) {
  final r = _call('diagReport', {
    'now': _datePayload(now),
    'appVersion': appVersion,
    'shellId': shellId,
    'hasNativeCore': hasNativeCore,
    'hasMediaSession': hasMediaSession,
    'hasTray': hasTray,
    'hasFloatLyric': hasFloatLyric,
    'hasSystemIdle': hasSystemIdle,
    'diag': diag,
    'hwnd': hwnd,
    'trayAlive': trayAlive,
    'mainVisible': mainVisible,
    'songName': songName,
    'songArtist': songArtist,
    'songAlbum': songAlbum,
    'coverUrl': coverUrl,
    'durationMs': durationMs,
    'logLines': logLines,
    'maxLogLines': maxLogLines,
  });
  return r['report'].toString();
}
