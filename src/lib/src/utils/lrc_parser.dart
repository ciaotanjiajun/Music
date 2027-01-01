/// LRC / YRC 歌词模型与 Rust 解析结果适配层。
///
/// 解析、翻译与罗马音合并、逐词时间、整句高亮判定、偏移都由 Rust `lyrics`
/// 模块唯一实现；这里只保存解析后的界面模型，并把进度计算转发给 Rust。
library;

import 'dart:isolate';

import '../services/business_core.dart';

Map<String, dynamic> _lyricsCall(String action, Map<String, dynamic> payload) {
  final env = BusinessCore.instance.command('lyrics', action, payload);
  if (env['ok'] != true) {
    throw StateError('lyrics.$action 失败：${env['error']}');
  }
  return Map<String, dynamic>.from(env['result'] as Map);
}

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

  Map<String, Object?> toCore() => <String, Object?>{
        'startMs': start.inMilliseconds,
        'durationMs': duration.inMilliseconds,
        'text': text,
      };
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

  factory LyricLine.fromCore(Map<dynamic, dynamic> raw) {
    final timeMs = (raw['timeMs'] as num?)?.toInt() ?? 0;
    final durationRaw = raw['durationMs'];
    final rawWords = raw['words'];
    final parsedWords = <LyricWord>[];
    if (rawWords is List) {
      for (final w in rawWords.whereType<Map>()) {
        parsedWords.add(LyricWord(
          Duration(milliseconds: (w['startMs'] as num?)?.toInt() ?? 0),
          Duration(milliseconds: (w['durationMs'] as num?)?.toInt() ?? 0),
          (w['text'] ?? '').toString(),
        ));
      }
    }
    return LyricLine.timed(
      time: Duration(milliseconds: timeMs),
      text: (raw['text'] ?? '').toString(),
      translation: (raw['translation'] ?? '').toString(),
      romaji: (raw['romaji'] ?? '').toString(),
      duration: durationRaw is num
          ? Duration(milliseconds: durationRaw.toInt())
          : null,
      words: parsedWords,
    );
  }

  /// 是否有可用的逐字时间戳；没有时 `LrcParser.lineProgress` 返回 1 表示整句高亮。
  bool get hasWordTiming => words.any((w) => w.text.isNotEmpty);

  /// 语义别名，便于调用方按「逐字时间」读取。
  List<LyricWord> get wordTimings => words;

  /// 按当前播放位置计算整行高亮进度 0~1，逐词权重由 Rust 计算。
  double progressAt(Duration position) =>
      LrcParser._wordProgress(words, position);

  double wordProgressAt(Duration position) => progressAt(position);
}

class LrcParser {
  /// 读取 LRC `[offset:±ms]`；没有或非法时返回 0。
  static int parseOffsetMs(String lrc) =>
      (_lyricsCall('parseOffsetMs', {'raw': lrc})['offsetMs'] as num).toInt();

  /// 解析 LRC 文本，返回按时间排序的歌词行。
  static List<LyricLine> parse(String lrc) => _fromCore(_lyricsCall('parseLyrics', {
        'lrc': lrc,
      }));

  /// 解析原文歌词 + 译文 + 罗马音，并按需合并 YRC 逐字时间戳。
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
  }) =>
      _fromCore(_lyricsCall('parseLyrics', {
        'lrc': lrc,
        'translated': translated,
        'romaji': romaji,
        'yrc': yrc,
        'ytlrc': ytlrc,
        'yromalrc': yromalrc,
      }));

  /// 解析网易云 YRC 逐字歌词文本。
  static List<LyricLine> parseYrc(String yrc,
      {String translated = '', String romaji = '', int offsetMs = 0}) {
    return _fromCore(_lyricsCall('parseYrc', {
      'yrc': yrc,
      'translated': translated,
      'romaji': romaji,
      'offsetMs': offsetMs,
    }));
  }

  /// 大段歌词（含译文/罗马音）解析放到后台 isolate，主 isolate 只接收结果。
  static Future<List<LyricLine>> parseLyricsAsync({
    String lrc = '',
    String translated = '',
    String romaji = '',
    String yrc = '',
    String ytlrc = '',
    String yromalrc = '',
  }) async {
    final payload = <String, dynamic>{
      'lrc': lrc,
      'translated': translated,
      'romaji': romaji,
      'yrc': yrc,
      'ytlrc': ytlrc,
      'yromalrc': yromalrc,
    };
    final raw = await Isolate.run(() => _lyricsCall('parseLyrics', payload));
    return _fromCore(raw);
  }

  static List<LyricLine> _fromCore(Map<String, dynamic> result) {
    final raw = result['lines'];
    if (raw is! List) return const [];
    return [
      for (final e in raw.whereType<Map>()) LyricLine.fromCore(e),
    ];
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
  /// 有 YRC 逐字/逐词时间戳时按逐字时间戳计算；没有逐字数据时返回 1.0
  /// 表示整句高亮，避免按整行时长匀速扫过的假逐字动画。
  static double lineProgress(
      List<LyricLine> lines, int idx, Duration position) {
    if (idx < 0 || idx >= lines.length) return 0;
    final line = lines[idx];
    if (!line.hasWordTiming) return 1;
    return line.progressAt(position);
  }

  static double _wordProgress(List<LyricWord> words, Duration position) {
    if (words.isEmpty) return 0;
    final positionUs = position.inMicroseconds;
    var total = 0;
    final weights = List<int>.generate(words.length, (i) {
      final w = words[i].text.runes.length;
      total += w;
      return w;
    });
    if (total <= 0) return 0;
    var before = 0;
    for (var i = 0; i < words.length; i++) {
      final weight = weights[i];
      if (weight <= 0) continue;
      final startUs = words[i].start.inMicroseconds;
      final durUs = words[i].duration.inMicroseconds;
      final endUs = startUs + durUs;
      if (positionUs >= endUs) {
        before += weight;
        continue;
      }
      if (positionUs <= startUs) {
        return (before / total).clamp(0.0, 1.0);
      }
      final fraction = durUs <= 0
          ? 1.0
          : ((positionUs - startUs) / durUs).clamp(0.0, 1.0);
      return ((before + weight * fraction) / total).clamp(0.0, 1.0);
    }
    return 1.0;
  }
}

