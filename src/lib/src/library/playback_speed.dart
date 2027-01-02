/// 播放倍速：常量与 Rust 高频标量 C ABI 规则适配层。
/// 归一化、展示文案与原速判定由 Rust 唯一实现。
library;

import '../services/rust_scalar.dart';

const double kPlaybackSpeedMin = 0.5;
const double kPlaybackSpeedMax = 2.0;
const double kPlaybackSpeedDefault = 1.0;
const List<double> kPlaybackSpeedPresets = <double>[
  0.5, 0.75, 1.0, 1.25, 1.5, 2.0,
];

double normalizePlaybackSpeed(double? raw) =>
    RustScalar.normalizeSpeed(raw == null || !raw.isFinite ? double.nan : raw);

String playbackSpeedLabel(double speed) =>
    RustScalar.speedLabel(speed.isFinite ? speed : double.nan);

bool isDefaultPlaybackSpeed(double speed) =>
    RustScalar.isDefaultSpeed(speed.isFinite ? speed : double.nan);
