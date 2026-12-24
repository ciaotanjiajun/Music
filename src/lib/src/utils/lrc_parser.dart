/// LRC / YRC 歌词解析（逐行时间轴 + 翻译 / 罗马音合并 + 逐字/逐词时间戳）。
library;

import 'dart:math' as math;

/// 一个逐字 / 逐词片段（YRC 括号项）：绝对起始时间、持续时长与对应文字。
class LyricWord {
  const LyricWord(this.start, this.duration, this.text);

  final Duration start;
  final Duration duration;
  final String text;

  Duration get end => start + duration;

  /// 该片段自身进度 0~1。
  double progressAt(Duration position) {
    if (position >= end) return 1;
    if (position <= start) return 0;
    final span = duration.inMicroseconds;
    if (span <= 0) return 1;
    return ((position.inMicroseconds - start.inMicroseconds) / span)
        .clamp(0.0, 1.0);
  }
}

class LyricLine {
  final Duration time;
  final String text;

  /// 该行的译文（可为空字符串）。
  final String translation;

  /// 该行的罗马音（可为空字符串；网易云 `romalrc`）。
  final String romaji;

  /// 行时长（YRC 的 `[start,duration]`；普通 LRC 为空）。
  final Duration? duration;

  /// 逐字 / 逐词时间戳（YRC）；普通 LRC / 旧插件为空列表。
  final List<LyricWord> words;

  const LyricLine(this.time, this.text,
      [this.translation = '', this.romaji = ''])
      : duration = null,
        words = const [];

  const LyricLine.timed({
    required this.time,
    required this.text,
    this.translation = '',
    this.romaji = '',
    this.duration,
    this.words = const [],
  });

  /// 是否有可用的逐字时间戳；没有时 `LrcParser.lineProgress` 回退整行线性估算。
  bool get hasWordTiming => words.any((w) => w.text.isNotEmpty);

  /// 语义别名，便于调用方按「逐字时间」读取。
  List<LyricWord> get wordTimings => words;

  /// 按当前播放位置计算整行高亮进度 0~1。
  ///
  /// 将整行文字按字符数（含空格）作为视觉权重：停在词间空隙时进度保持在上一个
  /// 词的边界；处于当前词时只在当前词宽度内线性推进；最后一个词唱完即 1.0。
  double progressAt(Duration position) {
    final total = words.fold<int>(0, (sum, w) => sum + w.text.runes.length);
    if (total <= 0) return 0;
    final posUs = position.inMicroseconds;
    var before = 0;
    for (final word in words) {
      final weight = word.text.runes.length;
      if (weight <= 0) continue;
      final startUs = word.start.inMicroseconds;
      final durUs = word.duration.inMicroseconds;
      final endUs = startUs + durUs;
      if (posUs >= endUs) {
        before += weight;
        continue;
      }
      if (posUs <= startUs) {
        return (before / total).clamp(0.0, 1.0);
      }
      final fraction = durUs <= 0
          ? 1.0
          : ((posUs - startUs) / durUs).clamp(0.0, 1.0);
      return ((before + weight * fraction) / total).clamp(0.0, 1.0);
    }
    return 1;
  }

  double wordProgressAt(Duration position) => progressAt(position);
}

class _YrcLine {
  const _YrcLine({
    required this.time,
    required this.sourceStartMs,
    required this.duration,
    required this.text,
    required this.words,
  });

  /// 行激活时间：有逐字时间时取首个有效词起点，避免被偏早的 YRC 行起点带偏。
  final Duration time;

  /// YRC 原始 `[行起始ms,行时长ms]` 里的行起点，仅用于匹配译文/罗马音与普通 LRC 去重。
  final int sourceStartMs;
  final Duration duration;
  final String text;
  final List<LyricWord> words;
}

class LrcParser {
  static final _timeRe = RegExp(r'\[(\d{1,2}):(\d{2})(?:[.:](\d{1,3}))?\]');

  /// YRC 行：`[行起始ms,行时长ms]` + 若干 `(词起始ms,词时长ms,标记)文字`。
  static final _yrcLineRe = RegExp(r'^\[(\d+),(\d+)\](.*)$');
  static final _yrcWordRe = RegExp(r'\((\d+),(\d+)(?:,[^)]*)?\)');

  /// LRC 标准时间补偿元信息：`[offset:+500]`（毫秒）。
  /// 正值表示整体提前，负值表示整体延后。
  static final _offsetRe =
      RegExp(r'\[offset\s*:\s*([+-]?\d+)\s*\]', caseSensitive: false);

  /// 读取 LRC `[offset:±ms]`；没有或非法时返回 0。
  static int parseOffsetMs(String lrc) {
    if (lrc.isEmpty) return 0;
    for (final raw in lrc.split('\n')) {
      final m = _offsetRe.firstMatch(raw);
      if (m != null) return int.tryParse(m.group(1)!) ?? 0;
    }
    return 0;
  }

  /// 按 LRC 标准方向换算时间：正值整体提前（时间减 offset），负值整体延后。
  static Duration _shiftByLrcOffset(Duration time, int offsetMs) {
    if (offsetMs == 0) return time;
    final shiftedUs =
        time.inMicroseconds - offsetMs * Duration.microsecondsPerMillisecond;
    return Duration(microseconds: shiftedUs < 0 ? 0 : shiftedUs);
  }

  /// 解析 LRC 文本，返回按时间排序的歌词行。
  static List<LyricLine> parse(String lrc) =>
      _parse(lrc, const {}, const {}, offsetMs: parseOffsetMs(lrc));

  /// 解析原文歌词 + 译文 + 罗马音，并按需合并 YRC 逐字时间戳。
  ///
  /// 前三个参数与历史调用完全兼容；`yrc` / `ytlrc` / `yromalrc` 为可选扩展，
  /// 为空或解析不到逐字数据时回退普通 LRC（保留整行线性进度）。
  static List<LyricLine> parseWithTranslation(
    String lrc,
    String tlyric, [
    String romalrc = '',
    String yrc = '',
    String ytlrc = '',
    String yromalrc = '',
  ]) =>
      parseLyrics(
        lrc: lrc,
        translated: tlyric,
        romaji: romalrc,
        yrc: yrc,
        ytlrc: ytlrc,
        yromalrc: yromalrc,
      );

  /// 统一入口：支持普通 LRC（含译文/罗马音）与 YRC 逐字歌词。
  static List<LyricLine> parseLyrics({
    String lrc = '',
    String translated = '',
    String romaji = '',
    String yrc = '',
    String ytlrc = '',
    String yromalrc = '',
  }) {
    final offsetMs = parseOffsetMs(lrc);
    final baseTrans = _byTime(translated);
    final baseRoma = _byTime(romaji);
    final base = _parse(lrc, baseTrans, baseRoma, offsetMs: offsetMs);
    final yrcLines = _parseYrc(yrc);
    if (yrcLines.isEmpty) return base;

    final yt = _byTime(ytlrc);
    final yr = _byTime(yromalrc);
    final out = <LyricLine>[];
    for (final y in yrcLines) {
      // 译文/罗马音与 YRC 原始行起点对齐；即使行激活时间按首词修正，副行跟随同一句。
      final at = y.sourceStartMs;
      final translation = _pickLineText(yt, baseTrans, at);
      final romaji = _pickLineText(yr, baseRoma, at);
      out.add(_toLyricLine(y, translation, romaji, offsetMs));
    }
    // YRC 理论上覆盖整首歌；若插件只返回了部分行，则把普通 LRC 中未被
    // YRC 覆盖的行按原时间补回（这些行没有逐字数据，自动走线性回退）。
    // 网易云 YRC 与 LRC 的行起点偶尔会差几百毫秒（实测可达 ~560ms），
    // 因此同一句文本在 2.5s 内也视为已覆盖，避免把同一行重复塞回来。
    const coverWindowMs = 400;
    const sameTextWindowMs = 2500;
    String norm(String s) => s.replaceAll(RegExp(r'\s+'), '');
    for (final b in base) {
      final bAt = b.time.inMilliseconds;
      final bNorm = norm(b.text);
      final covered = yrcLines.any((y) {
        final ySourceAt = _shiftByLrcOffset(
                Duration(milliseconds: y.sourceStartMs), offsetMs)
            .inMilliseconds;
        final diff = (ySourceAt - bAt).abs();
        if (diff <= coverWindowMs) return true;
        return diff <= sameTextWindowMs && norm(y.text) == bNorm;
      });
      if (!covered) out.add(b);
    }
    out.sort((a, b) => a.time.compareTo(b.time));
    return out;
  }

  static LyricLine _toLyricLine(
      _YrcLine y, String translation, String romaji, int offsetMs) {
    final words = offsetMs == 0
        ? y.words
        : [
            for (final w in y.words)
              LyricWord(
                _shiftByLrcOffset(w.start, offsetMs),
                w.duration,
                w.text,
              ),
          ];
    return LyricLine.timed(
      time: _shiftByLrcOffset(y.time, offsetMs),
      text: y.text,
      translation: translation,
      romaji: romaji,
      duration: y.duration,
      words: words,
    );
  }

  static String _pickLineText(
      Map<int, String> preferred, Map<int, String> fallback, int atMs) {
    if (preferred.isNotEmpty) {
      final exact = preferred[atMs];
      if (exact != null && exact.isNotEmpty) return exact;
      final near = _near(preferred, atMs, tolerance: 150);
      if (near.isNotEmpty) return near;
    }
    if (fallback.isEmpty) return '';
    // 普通 tlyric/romalrc 与 YRC 行起点可能差几百毫秒（实测可达 ~280ms），
    // 这里给更宽的就近匹配窗口，避免有译文却配不上行。
    return _near(fallback, atMs, tolerance: 400);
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
      Map<int, String> romaji, {int offsetMs = 0}) {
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
          _shiftByLrcOffset(time, offsetMs),
          text,
          trans[at] ?? _near(trans, at),
          romaji[at] ?? _near(romaji, at),
        ));
      }
    }
    lines.sort((a, b) => a.time.compareTo(b.time));
    return lines;
  }

  /// 解析网易云 YRC 逐字歌词文本。
  static List<LyricLine> parseYrc(String yrc,
      {String translated = '', String romaji = '', int offsetMs = 0}) {
    final parsed = _parseYrc(yrc);
    if (parsed.isEmpty) return const [];
    final yt = _byTime(translated);
    final yr = _byTime(romaji);
    return [
      for (final y in parsed)
        _toLyricLine(
          y,
          yt[y.sourceStartMs] ??
              _near(yt, y.sourceStartMs, tolerance: 400),
          yr[y.sourceStartMs] ??
              _near(yr, y.sourceStartMs, tolerance: 400),
          offsetMs,
        ),
    ];
  }

  static List<_YrcLine> _parseYrc(String raw) {
    if (raw.trim().isEmpty) return const [];
    final out = <_YrcLine>[];
    for (final rawLine in raw.split('\n')) {
      final line = rawLine.replaceAll('\r', '').trim();
      if (line.isEmpty) continue;
      final lm = _yrcLineRe.firstMatch(line);
      if (lm == null) continue;
      final lineStartMs = int.tryParse(lm.group(1)!);
      final lineDurMs = int.tryParse(lm.group(2)!);
      if (lineStartMs == null || lineDurMs == null) continue;
      final rest = lm.group(3) ?? '';
      final matches = _yrcWordRe.allMatches(rest).toList();
      if (matches.isEmpty) {
        final text = rest.trim();
        if (text.isEmpty) continue;
        out.add(_YrcLine(
          time: Duration(milliseconds: lineStartMs),
          sourceStartMs: lineStartMs,
          duration: Duration(milliseconds: lineDurMs),
          text: text,
          words: [
            LyricWord(
              Duration(milliseconds: lineStartMs),
              Duration(milliseconds: lineDurMs),
              text,
            )
          ],
        ));
        continue;
      }

      final rawWords = <LyricWord>[];
      var leadingText = '';
      if (matches.first.start > 0) {
        leadingText = rest.substring(0, matches.first.start);
      }
      if (leadingText.trim().isNotEmpty) {
        rawWords.add(LyricWord(
          Duration(milliseconds: lineStartMs),
          Duration(milliseconds: lineDurMs),
          leadingText,
        ));
      }
      for (var i = 0; i < matches.length; i++) {
        final m = matches[i];
        final wStart = int.tryParse(m.group(1)!);
        final wDur = int.tryParse(m.group(2)!);
        if (wStart == null || wDur == null) continue;
        final textEnd =
            i + 1 < matches.length ? matches[i + 1].start : rest.length;
        final tokenText = rest.substring(m.end, textEnd);
        rawWords.add(LyricWord(
          Duration(milliseconds: wStart),
          Duration(milliseconds: wDur),
          tokenText,
        ));
      }
      if (rawWords.isEmpty) continue;

      final fullText = rawWords.map((w) => w.text).join();
      final trimmed = fullText.trim();
      if (trimmed.isEmpty) continue;
      final lead = fullText.indexOf(trimmed);
      final trailEnd = lead + trimmed.length;
      final words = <LyricWord>[];
      var cursor = 0;
      for (final w in rawWords) {
        final tokenStart = cursor;
        final tokenEnd = cursor + w.text.length;
        cursor = tokenEnd;
        final a = math.max(tokenStart, lead);
        final b = math.min(tokenEnd, trailEnd);
        if (b <= a) continue;
        final text = w.text.substring(a - tokenStart, b - tokenStart);
        if (text.isEmpty) continue;
        words.add(LyricWord(w.start, w.duration, text));
      }
      if (words.isEmpty) continue;
      // YRC 的 `[行起点,行时长]` 有时早于首词几百毫秒；当前行应按实际演唱起点激活，
      // 否则快歌会提前切到下一句。行时长同步改为从首词到原行结束。
      final activationMs = words.first.start.inMilliseconds;
      final lineEndMs = lineStartMs + lineDurMs;
      final activeDurationMs = math.max(0, lineEndMs - activationMs);
      out.add(_YrcLine(
        time: Duration(milliseconds: activationMs),
        sourceStartMs: lineStartMs,
        duration: Duration(milliseconds: activeDurationMs),
        text: trimmed,
        words: words,
      ));
    }
    out.sort((a, b) => a.time.compareTo(b.time));
    return out;
  }

  /// 译文/罗马音时间戳与原文可能差几十毫秒，做一次就近匹配。
  static String _near(Map<int, String> trans, int ms, {int tolerance = 80}) {
    var bestDiff = tolerance + 1;
    var best = '';
    for (final entry in trans.entries) {
      final diff = (entry.key - ms).abs();
      if (diff <= tolerance && diff < bestDiff) {
        bestDiff = diff;
        best = entry.value;
      }
    }
    return best;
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

  /// 当前行的演唱进度 0~1。
  ///
  /// 有 YRC 逐字/逐词时间戳时按逐字时间戳计算（停顿保持、长音/快唱不漂移）；
  /// 没有逐字数据时保留原来的整行时长线性估算回退。
  static double lineProgress(
      List<LyricLine> lines, int idx, Duration position) {
    if (idx < 0 || idx >= lines.length) return 0;
    final line = lines[idx];
    if (line.hasWordTiming) return line.progressAt(position);
    final start = line.time.inMilliseconds;
    final end = idx + 1 < lines.length
        ? lines[idx + 1].time.inMilliseconds
        : start + 5000;
    final span = (end - start).clamp(1, 1 << 30);
    return ((position.inMilliseconds - start) / span).clamp(0.0, 1.0);
  }
}