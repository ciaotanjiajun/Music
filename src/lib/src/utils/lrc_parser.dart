/// 简易 LRC 歌词解析（支持逐行时间轴 + 翻译 / 罗马音合并）。
library;

class LyricLine {
  final Duration time;
  final String text;

  /// 该行的译文（可为空字符串）。
  final String translation;

  /// 该行的罗马音（可为空字符串；网易云 `romalrc`）。
  final String romaji;

  const LyricLine(this.time, this.text,
      [this.translation = '', this.romaji = '']);
}

class LrcParser {
  static final _timeRe = RegExp(r'\[(\d{1,2}):(\d{2})(?:[.:](\d{1,3}))?\]');

  /// 解析 LRC 文本，返回按时间排序的歌词行。
  static List<LyricLine> parse(String lrc) => _parse(lrc, const {}, const {});

  /// 解析原文歌词 + 译文歌词，按时间戳合并成双语行。
  static List<LyricLine> parseWithTranslation(String lrc, String tlyric,
      [String romalrc = '']) {
    final trans = _byTime(tlyric);
    final romaji = _byTime(romalrc);
    return _parse(lrc, trans, romaji);
  }

  static Map<int, String> _byTime(String raw) {
    final out = <int, String>{};
    if (raw.trim().isEmpty) return out;
    for (final line in _parse(raw, const {}, const {})) {
      out[line.time.inMilliseconds] = line.text;
    }
    return out;
  }

  static List<LyricLine> _parse(String lrc, Map<int, String> trans,
      Map<int, String> romaji) {
    final lines = <LyricLine>[];
    for (final raw in lrc.split('\n')) {
      final matches = _timeRe.allMatches(raw).toList();
      if (matches.isEmpty) continue;
      final text = raw.substring(matches.last.end).trim();
      if (text.isEmpty) continue;
      for (final m in matches) {
        final min = int.parse(m.group(1)!);
        final sec = int.parse(m.group(2)!);
        final msRaw = m.group(3) ?? '0';
        // .xx 按百分之一秒，.xxx 按毫秒。
        final ms = msRaw.length <= 2
            ? int.parse(msRaw.padRight(2, '0')) * 10
            : int.parse(msRaw.padRight(3, '0'));
        final time = Duration(minutes: min, seconds: sec, milliseconds: ms);
        final at = time.inMilliseconds;
        lines.add(LyricLine(
          time,
          text,
          trans[at] ?? _near(trans, at),
          romaji[at] ?? _near(romaji, at),
        ));
      }
    }
    lines.sort((a, b) => a.time.compareTo(b.time));
    return lines;
  }

  /// 译文/罗马音时间戳与原文可能差几十毫秒，做一次就近匹配（±80ms）。
  static String _near(Map<int, String> trans, int ms) {
    for (final key in trans.keys) {
      if ((key - ms).abs() <= 80) return trans[key]!;
    }
    return '';
  }

  /// 返回 [position] 对应的歌词行下标；无歌词返回 -1。
  static int indexAt(List<LyricLine> lines, Duration position) {
    var idx = -1;
    for (var i = 0; i < lines.length; i++) {
      if (lines[i].time <= position) {
        idx = i;
      } else {
        break;
      }
    }
    return idx;
  }

  /// 当前行的演唱进度 0~1（用于逐行进度填充）。
  static double lineProgress(
      List<LyricLine> lines, int idx, Duration position) {
    if (idx < 0 || idx >= lines.length) return 0;
    final start = lines[idx].time.inMilliseconds;
    final end = idx + 1 < lines.length
        ? lines[idx + 1].time.inMilliseconds
        : start + 5000;
    final span = (end - start).clamp(1, 1 << 30);
    return ((position.inMilliseconds - start) / span).clamp(0.0, 1.0);
  }
}