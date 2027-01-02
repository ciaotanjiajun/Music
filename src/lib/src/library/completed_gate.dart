/// 「曲末完成事件」判定适配层：规则由 Rust 高频标量 C ABI 唯一实现。
library;

import '../services/rust_scalar.dart';

enum CompletedVerdict { accept, loading, handoffBusy, tooEarly, notAtEnd }

extension CompletedVerdictX on CompletedVerdict {
  bool get accepts => this == CompletedVerdict.accept;
}

const Duration kCompletedSlack = Duration(milliseconds: 600);
const Duration kCompletedMinElapsed = Duration(milliseconds: 400);

CompletedVerdict gateCompleted({
  required bool loading,
  required bool handoffBusy,
  required Duration elapsed,
  required Duration position,
  required Duration duration,
  Duration slack = kCompletedSlack,
  Duration minElapsed = kCompletedMinElapsed,
}) {
  final code = RustScalar.gateCompleted(
    loading: loading,
    handoffBusy: handoffBusy,
    elapsedMs: elapsed.inMilliseconds,
    positionMs: position.inMilliseconds,
    durationMs: duration.inMilliseconds,
    slackMs: slack.inMilliseconds,
    minElapsedMs: minElapsed.inMilliseconds,
  );
  return CompletedVerdict.values[code.clamp(0, 4)];
}
