/// 歌词偏移适配层：归一化、步进、文案与时间轴换算由 Rust `lyrics` 唯一实现。
library;

import '../services/business_core.dart';

const int kLyricOffsetMinMs = -10000;
const int kLyricOffsetMaxMs = 10000;
const int kLyricOffsetStepMs = 100;

Map<String, dynamic> _call(String action, Map<String, dynamic> payload) {
  final env = BusinessCore.instance.command('lyrics', action, payload);
  if (env['ok'] != true) {
    throw StateError('lyrics.$action 失败：${env['error']}');
  }
  return Map<String, dynamic>.from(env['result'] as Map);
}

int normalizeLyricOffsetMs(int? raw) =>
    (_call('normalizeOffset', {'offsetMs': raw})['offsetMs'] as num).toInt();

int adjustLyricOffsetMs(int current, int deltaMs) =>
    (_call('adjustOffset', {'current': current, 'deltaMs': deltaMs})['offsetMs']
            as num)
        .toInt();

String lyricOffsetLabel(int offsetMs) =>
    _call('offsetLabel', {'offsetMs': offsetMs})['text'] as String;

String lyricOffsetDescription(int offsetMs) =>
    _call('offsetDescription', {'offsetMs': offsetMs})['text'] as String;

Duration shiftedLyricPosition(Duration playbackPos, int offsetMs) => Duration(
    milliseconds: (_call('shiftedPosition', {
  'playbackMs': playbackPos.inMilliseconds,
  'offsetMs': offsetMs,
})['positionMs'] as num)
        .toInt());
