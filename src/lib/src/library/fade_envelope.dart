/// 播放淡入淡出包络适配层：进度、定时器间隔与各曲线增益由 Rust 高频标量 C ABI 实现。
library;

import '../services/rust_scalar.dart';

enum FadeCurve { equalPower, smooth, linear }

double fadeProgress(int elapsedMs, int durationMs) =>
    RustScalar.fadeProgress(elapsedMs, durationMs);

int fadeTickMs(int elapsedMs, int durationMs, {int frameMs = 16}) =>
    RustScalar.fadeTickMs(elapsedMs, durationMs, frameMs: frameMs);

int fadeCurveCode(FadeCurve curve) {
  switch (curve) {
    case FadeCurve.equalPower:
      return 0;
    case FadeCurve.smooth:
      return 1;
    case FadeCurve.linear:
      return 2;
  }
}

double fadeGain({
  required double from,
  required double to,
  required double progress,
  FadeCurve curve = FadeCurve.equalPower,
}) =>
    RustScalar.fadeGain(from, to, progress, fadeCurveCode(curve));

class CrossfadeGains {
  const CrossfadeGains(this.outgoing, this.incoming);
  final double outgoing;
  final double incoming;
  @override
  String toString() => 'CrossfadeGains(outgoing=$outgoing, incoming=$incoming)';
}

CrossfadeGains crossfadeGains(double progress) => CrossfadeGains(
      RustScalar.crossfadeOutgoing(progress),
      RustScalar.crossfadeIncoming(progress),
    );
