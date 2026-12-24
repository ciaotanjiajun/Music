/// 歌词偏移：取值归一化、展示文案与时间轴换算（纯 Dart，可被自检脚本直接 import）。
///
/// 口径：`offsetMs` 为**歌词显示偏移**——
/// - 正值 = 歌词相对原时间轴**延后**出现（查询时间 = 播放位置 - 偏移）
/// - 负值 = 歌词相对原时间轴**提前**出现
/// 按歌曲维度记忆（本地曲目按路径、在线曲目按 id），存 `music.json`。
library;

/// 允许的最小偏移（歌词提前 10 秒）。
const int kLyricOffsetMinMs = -10000;

/// 允许的最大偏移（歌词延后 10 秒）。
const int kLyricOffsetMaxMs = 10000;

/// 面板每次调整的步长（0.1 秒）。
const int kLyricOffsetStepMs = 100;

/// 把任意输入夹到合法范围；null 视为 0。
int normalizeLyricOffsetMs(int? raw) {
  if (raw == null) return 0;
  return raw.clamp(kLyricOffsetMinMs, kLyricOffsetMaxMs).toInt();
}

/// 在当前偏移上增减 [deltaMs]，结果仍夹在合法范围。
int adjustLyricOffsetMs(int current, int deltaMs) =>
    normalizeLyricOffsetMs(normalizeLyricOffsetMs(current) + deltaMs);

/// 偏移徽标文案：`0.0s` / `+0.5s` / `-1.0s` / `+10.0s`。
String lyricOffsetLabel(int offsetMs) {
  final ms = normalizeLyricOffsetMs(offsetMs);
  if (ms == 0) return '0.0s';
  final sec = (ms.abs() / 1000).toStringAsFixed(1);
  return ms > 0 ? '+${sec}s' : '-${sec}s';
}

/// 给用户看的语义说明（避免只看到正负号猜方向）。
String lyricOffsetDescription(int offsetMs) {
  final ms = normalizeLyricOffsetMs(offsetMs);
  if (ms == 0) return '按原时间轴';
  final sec = (ms.abs() / 1000).toStringAsFixed(1);
  return ms > 0 ? '歌词延后 $sec 秒' : '歌词提前 $sec 秒';
}

/// 把播放位置换算成用于查歌词的时间轴位置。
///
/// 正偏移（歌词延后）→ 用更早的时间查歌词；负偏移（歌词提前）→ 用更晚的时间查。
Duration shiftedLyricPosition(Duration playbackPos, int offsetMs) =>
    playbackPos - Duration(milliseconds: normalizeLyricOffsetMs(offsetMs));