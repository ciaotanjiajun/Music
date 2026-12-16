/// 播放音量纯规则（续77）：0.0–1.0，按 5% 步进取整，默认满音量 1.0。
///
/// 只描述「用户音量」与静音态的显示口径；真正把音量乘到播放器上是
/// `PlayerController` 的职责（淡入淡出 / 交叠 / 预载静音都在这层之下）。
library;

/// 音量下限（0%）。
const double kVolumeMin = 0.0;

/// 音量上限（100%）。
const double kVolumeMax = 1.0;

/// 默认音量（100%）。
const double kVolumeDefault = 1.0;

/// 步进（5%）。
const double kVolumeStep = 0.05;

/// 滑杆分档数（100% / 5% = 20）。
const int kVolumeDivisions = 20;

/// 归一化：null/NaN/Inf → 默认 1.0；夹到 [0,1] 后按 5% 步进取整。
///
/// 用 `(c * 20).round() / 20` 避免 0.05 的浮点尾差（如 0.30000000000000004）。
double normalizeVolume(double? raw) {
  if (raw == null || raw.isNaN || raw.isInfinite) return kVolumeDefault;
  final c = raw.clamp(kVolumeMin, kVolumeMax).toDouble();
  return (c * 20).round() / 20;
}

/// 百分比整数（0–100）。
int volumePercent(double raw) => (normalizeVolume(raw) * 100).round();

/// 音量档位（只用于选图标，不含任何 UI 依赖）。
enum VolumeLevel { muted, low, medium, high }

/// 档位：静音或 0% → muted；1%–33% → low；34%–66% → medium；67%–100% → high。
VolumeLevel volumeLevelFor(double raw, {bool muted = false}) {
  final v = normalizeVolume(raw);
  if (muted || v <= 0.0) return VolumeLevel.muted;
  final pct = volumePercent(v);
  if (pct <= 33) return VolumeLevel.low;
  if (pct <= 66) return VolumeLevel.medium;
  return VolumeLevel.high;
}

/// 徽标：静音时「已静音」，否则「100%」这类百分比；非法值按默认 100%。
String volumeLabel(double raw, {bool muted = false}) =>
    muted ? '已静音' : '${volumePercent(raw)}%';

/// 是否默认满音量且未静音（由调用方传 muted；此处只判音量）。
bool isDefaultVolume(double raw, {bool muted = false}) =>
    !muted && normalizeVolume(raw) == kVolumeDefault;