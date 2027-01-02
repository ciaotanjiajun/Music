/// A-B 循环规则适配层：校验、回跳、解除判定由 Rust 高频标量 C ABI 实现。
library;

import '../services/business_core.dart';
import '../services/rust_scalar.dart';

const int kAbRepeatMinGapMs = 1000;
const int kAbRepeatLoopGuardMs = 350;

int? abStartAt(int posMs, int durationMs) {
  final ms = RustScalar.abStartAt(posMs, durationMs);
  return ms < 0 ? null : ms;
}

int? abEndAt(int aMs, int posMs, int durationMs) {
  final ms = RustScalar.abEndAt(aMs, posMs, durationMs);
  return ms < 0 ? null : ms;
}

bool abLoopDue({
  required int? aMs,
  required int? bMs,
  required int posMs,
  required int nowMs,
  required int lastLoopMs,
  int guardMs = kAbRepeatLoopGuardMs,
}) =>
    RustScalar.abLoopDue(
      hasA: aMs != null,
      hasB: bMs != null,
      bMs: bMs ?? 0,
      posMs: posMs,
      nowMs: nowMs,
      lastLoopMs: lastLoopMs,
      guardMs: guardMs,
    );

bool abShouldClearOnSeek(int? aMs, int? bMs, int posMs) =>
    RustScalar.abShouldClear(
      hasA: aMs != null,
      aMs: aMs ?? 0,
      hasB: bMs != null,
      bMs: bMs ?? 0,
      posMs: posMs,
    );

String formatAbTime(int ms) {
  final env = BusinessCore.instance.command('playback', 'formatTime', {'ms': ms});
  if (env['ok'] != true) {
    throw StateError('playback.formatTime 失败：${env['error']}');
  }
  return (env['result'] as Map)['text'] as String;
}

String abSummary(int? aMs, int? bMs) {
  final env = BusinessCore.instance.command('playback', 'abSummary', {
    'aMs': aMs,
    'bMs': bMs,
  });
  if (env['ok'] != true) {
    throw StateError('playback.abSummary 失败：${env['error']}');
  }
  return (env['result'] as Map)['text'] as String;
}
