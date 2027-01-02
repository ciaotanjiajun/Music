/// 播放音量规则适配层：归一化、档位、徽标与默认静音判定由 Rust 高频标量 C ABI 实现。
library;

import '../services/rust_scalar.dart';

const double kVolumeMin = 0.0;
const double kVolumeMax = 1.0;
const double kVolumeDefault = 1.0;
const double kVolumeStep = 0.05;
const int kVolumeDivisions = 20;

double _safe(double? raw) => raw != null && raw.isFinite ? raw : 1.0;

double normalizeVolume(double? raw) =>
    RustScalar.normalizeVolume(raw != null && raw.isFinite ? raw : double.nan);

int volumePercent(double raw) => (normalizeVolume(raw) * 100).round();

enum VolumeLevel { muted, low, medium, high }

VolumeLevel volumeLevelFor(double raw, {bool muted = false}) =>
    VolumeLevel.values[RustScalar.volumeLevelIndex(_safe(raw), muted).clamp(0, 3)];

String volumeLabel(double raw, {bool muted = false}) =>
    RustScalar.volumeLabel(_safe(raw), muted);

bool isDefaultVolume(double raw, {bool muted = false}) =>
    RustScalar.isDefaultVolume(_safe(raw), muted);
