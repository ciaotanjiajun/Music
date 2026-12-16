/// 播放淡入淡出包络（纯 Dart，可离线自检）。
///
/// 参考简音 `AudioFader` 的设计（只借鉴思路，不复制 GPL 代码）：
/// - 进度由「真实经过时间」算，不按固定步数累加，定时器抖动/卡顿不会拖长包络；
/// - 单轨淡入淡出支持等功率（energy interpolation）、smoothstep、线性三条曲线；
/// - 交叠过渡用 cos/sin 等功率交叉，瞬时功率之和恒为 1（中点 -3 dB）；
/// - 调用方每次从**当前实际增益**续接新目标，任何时刻打断都不跳变。
library;

import 'dart:math' as math;

/// 淡入淡出曲线。
enum FadeCurve {
  /// 等功率（能量插值 + smoothstep 整形）：中点增益 1/√2 ≈ -3 dB，
  /// 听感平滑、无响度凹陷，适合淡入与静音过渡。
  equalPower,

  /// smoothstep：3t² - 2t³，只做 S 形时间整形、增益按线性插值。
  smooth,

  /// 线性：t。
  linear,
}

/// 经过时间 → 归一化进度 0~1。
///
/// `durationMs <= 0` 直接视为完成（1.0）；`elapsedMs` 夹到 `[0, durationMs]`；
/// 非有限值按「尚未开始」处理（返回 0；duration 非法仍返回 1）。
double fadeProgress(int elapsedMs, int durationMs) {
  if (durationMs <= 0) return 1.0;
  if (elapsedMs <= 0) return 0.0;
  if (elapsedMs >= durationMs) return 1.0;
  return elapsedMs / durationMs;
}

/// 下一帧的定时器间隔：默认 16ms（约 60fps），末段收紧到剩余毫秒。
///
/// 返回 0 表示已走完、调用方应收尾。`elapsedMs`/`durationMs` 非正时
/// 已走完（0）；剩余不足 1ms 按 1ms。
int fadeTickMs(int elapsedMs, int durationMs, {int frameMs = 16}) {
  if (durationMs <= 0 || elapsedMs >= durationMs) return 0;
  final remain = durationMs - (elapsedMs < 0 ? 0 : elapsedMs);
  final frame = frameMs < 1 ? 1 : frameMs;
  return remain < frame ? remain : frame;
}

double _unit(double v, {double fallback = 0.0}) {
  if (v.isNaN) return fallback;
  return v.clamp(0.0, 1.0).toDouble();
}

double _smoothstep(double p) => p * p * (3.0 - 2.0 * p);

/// 单轨增益包络：从 [from] 到 [to]（0~1），按 [progress] 0~1 取当前增益。
///
/// - `equalPower`：`sqrt(from²·(1-s) + to²·s)`，`s = smoothstep(p)`；
///   `from=0,to=1,p=0.5` 时为 0.70710678（-3 dB）。
/// - `smooth`：`from + (to-from)·smoothstep(p)`。
/// - `linear`：`from + (to-from)·p`。
///
/// 入参越界夹取；progress 为 NaN 按 0 处理。
double fadeGain({
  required double from,
  required double to,
  required double progress,
  FadeCurve curve = FadeCurve.equalPower,
}) {
  final f = _unit(from);
  final t = _unit(to);
  final p = _unit(progress);
  final shaped = switch (curve) {
    FadeCurve.linear => p,
    FadeCurve.smooth || FadeCurve.equalPower => _smoothstep(p),
  };
  if (curve == FadeCurve.equalPower) {
    return math.sqrt(f * f * (1.0 - shaped) + t * t * shaped);
  }
  return f + (t - f) * shaped;
}

/// 交叠两端增益。
class CrossfadeGains {
  const CrossfadeGains(this.outgoing, this.incoming);

  /// 旧曲（正在淡出）增益。
  final double outgoing;

  /// 新曲（正在淡入）增益。
  final double incoming;

  @override
  String toString() => 'CrossfadeGains(outgoing=$outgoing, incoming=$incoming)';
}

/// 交叠等功率交叉：旧 `cos(p·π/2)`、新 `sin(p·π/2)`，二者平方和恒为 1。
///
/// 与普通的「线性交叉」相比，中点两端各 0.7071，叠加功率仍等于 1，
/// 不会在交叠中段出现明显响度凹陷。progress 夹到 `[0,1]`。
CrossfadeGains crossfadeGains(double progress) {
  final p = _unit(progress);
  if (p <= 0.0) return const CrossfadeGains(1.0, 0.0);
  if (p >= 1.0) return const CrossfadeGains(0.0, 1.0);
  final angle = p * math.pi / 2.0;
  return CrossfadeGains(
    _unit(math.cos(angle)),
    _unit(math.sin(angle)),
  );
}
