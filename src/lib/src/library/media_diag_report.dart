/// 媒体会话诊断报告纯规则（续78，补齐 P0 阶段 2 的可观测性导出）。
///
/// 不依赖 Flutter / dart:io，方便 `tool/verify_media_diag_report.dart` 直接断言；
/// 界面只负责收集当前状态并交给 [buildMediaDiagReport] 生成文本。
library;

/// 两位补零。
String _two(int n) => n.toString().padLeft(2, '0');

/// 报告内的时间戳：`2026-12-16 15:30:05`（本地时间，显式到秒）。
String formatDiagTimestamp(DateTime t) =>
    '${t.year}-${_two(t.month)}-${_two(t.day)} '
    '${_two(t.hour)}:${_two(t.minute)}:${_two(t.second)}';

/// 建议文件名：`music-media-diag-20261216-153005.txt`。
String diagReportFileName(DateTime t) =>
    'music-media-diag-${t.year}${_two(t.month)}${_two(t.day)}-'
    '${_two(t.hour)}${_two(t.minute)}${_two(t.second)}.txt';

/// 截取日志尾部：最多保留最后 [max] 行；不改原列表、不做 trim。
List<String> tailDiagLogLines(List<String> lines, {int max = 40}) {
  if (max <= 0) return const [];
  if (lines.length <= max) return List<String>.from(lines);
  return lines.sublist(lines.length - max);
}

/// 32 位无符号大写十六进制：`0x00000000`。
String formatDiagHex(int v) =>
    '0x${(v & 0xFFFFFFFF).toRadixString(16).toUpperCase().padLeft(8, '0')}';

String _yesNo(bool b) => b ? '是' : '否';

/// 生成完整诊断纯文本报告。报告只含运行状态，不含 cookie / 令牌 / 文件内容。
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
  final ready = (diag['ready'] ?? 0) == 1;
  final lastHr = diag['lastHr'] ?? 0;
  final ok = diag['ok'] ?? 0;
  final fail = diag['fail'] ?? 0;
  final buttons = diag['buttons'] ?? 0;
  final tail = tailDiagLogLines(logLines, max: maxLogLines);
  final b = StringBuffer()
    ..writeln('音乐 媒体会话诊断报告')
    ..writeln('生成时间: ${formatDiagTimestamp(now)}')
    ..writeln('应用版本: $appVersion')
    ..writeln('平台壳: $shellId')
    ..writeln('原生核: ${_yesNo(hasNativeCore)}')
    ..writeln('媒体会话能力: ${_yesNo(hasMediaSession)}')
    ..writeln('托盘能力: ${_yesNo(hasTray)}')
    ..writeln('悬浮歌词能力: ${_yesNo(hasFloatLyric)}')
    ..writeln('系统空闲能力: ${_yesNo(hasSystemIdle)}')
    ..writeln('')
    ..writeln('[会话状态]')
    ..writeln('会话就绪: ${ready ? '是' : '否'} (ready=${ready ? 1 : 0})')
    ..writeln('主窗句柄: ${formatDiagHex(hwnd)}')
    ..writeln('最近 HRESULT: ${formatDiagHex(lastHr)}')
    ..writeln('上报成功/失败: $ok / $fail')
    ..writeln('媒体键事件: $buttons')
    ..writeln('托盘存活: ${_yesNo(trayAlive)}')
    ..writeln('主窗可见: ${_yesNo(mainVisible)}')
    ..writeln('')
    ..writeln('[当前曲目]')
    ..writeln('歌名: ${(songName ?? '').isEmpty ? '（无）' : songName}')
    ..writeln('歌手: ${(songArtist ?? '').isEmpty ? '（无）' : songArtist}')
    ..writeln('专辑: ${(songAlbum ?? '').isEmpty ? '（无）' : songAlbum}')
    ..writeln('时长: ${durationMs == null ? '（无）' : '${(durationMs / 1000).round()} s'}')
    ..writeln('封面地址: ${(coverUrl ?? '').isEmpty ? '（无）' : coverUrl}')
    ..writeln('')
    ..writeln('[smtc.log 尾部 ${tail.length} 行]');
  if (tail.isEmpty) {
    b.writeln('（无日志）');
  } else {
    for (final line in tail) {
      b.writeln(line);
    }
  }
  return b.toString();
}