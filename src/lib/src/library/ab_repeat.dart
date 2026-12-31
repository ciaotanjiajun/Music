/// A-B 循环规则适配层：校验、回跳、解除判定与展示文案由 Rust `playback` 唯一实现。
library;

import '../services/business_core.dart';

const int kAbRepeatMinGapMs = 1000;
const int kAbRepeatLoopGuardMs = 350;

Map<String, dynamic> _call(String action, Map<String, dynamic> payload) {
  final env = BusinessCore.instance.command('playback', action, payload);
  if (env['ok'] != true) {
    throw StateError('playback.$action 失败：${env['error']}');
  }
  return Map<String, dynamic>.from(env['result'] as Map);
}

int? abStartAt(int posMs, int durationMs) =>
    _call('abStartAt', {'posMs': posMs, 'durationMs': durationMs})['ms']
        as int?;

int? abEndAt(int aMs, int posMs, int durationMs) =>
    _call('abEndAt', {'aMs': aMs, 'posMs': posMs, 'durationMs': durationMs})['ms']
        as int?;

bool abLoopDue({
  required int? aMs,
  required int? bMs,
  required int posMs,
  required int nowMs,
  required int lastLoopMs,
  int guardMs = kAbRepeatLoopGuardMs,
}) =>
    _call('abLoopDue', {
      'aMs': aMs,
      'bMs': bMs,
      'posMs': posMs,
      'nowMs': nowMs,
      'lastLoopMs': lastLoopMs,
      'guardMs': guardMs,
    })['due'] ==
    true;

bool abShouldClearOnSeek(int? aMs, int? bMs, int posMs) =>
    _call('abShouldClearOnSeek', {'aMs': aMs, 'bMs': bMs, 'posMs': posMs})['clear'] ==
    true;

String formatAbTime(int ms) =>
    _call('formatTime', {'ms': ms})['text'] as String;

String abSummary(int? aMs, int? bMs) =>
    _call('abSummary', {'aMs': aMs, 'bMs': bMs})['text'] as String;
