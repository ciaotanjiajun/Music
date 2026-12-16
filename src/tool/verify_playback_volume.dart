/// 播放音量纯规则自检（`dart run tool/verify_playback_volume.dart`）。
///
/// 覆盖：归一化/夹取/5% 取整、百分比与徽标、静音优先档位、默认判定。
library;

import 'dart:io';

import 'package:music/src/library/playback_volume.dart';

int _pass = 0;
int _fail = 0;

void check(String name, bool ok, [String extra = '']) {
  if (ok) {
    _pass++;
    stdout.writeln('PASS  $name${extra.isEmpty ? '' : '  ($extra)'}');
  } else {
    _fail++;
    stdout.writeln('FAIL  $name${extra.isEmpty ? '' : '  ($extra)'}');
  }
}

bool near(double a, double b) => (a - b).abs() < 1e-9;

void main() {
  // ------------------------------------------------ 常量
  check('consts.minMax', kVolumeMin == 0.0 && kVolumeMax == 1.0);
  check('consts.default', kVolumeDefault == 1.0);
  check('consts.step', kVolumeStep == 0.05);
  check('consts.divisions', kVolumeDivisions == 20);
  check('consts.stepTimesDiv',
      near(kVolumeStep * kVolumeDivisions, kVolumeMax - kVolumeMin));

  // ------------------------------------------------ 归一化
  check('norm.default', normalizeVolume(null) == 1.0);
  check('norm.nan', normalizeVolume(double.nan) == 1.0);
  check('norm.inf', normalizeVolume(double.infinity) == 1.0);
  check('norm.negInf', normalizeVolume(double.negativeInfinity) == 1.0);
  check('norm.zero', normalizeVolume(0) == 0.0);
  check('norm.one', normalizeVolume(1) == 1.0);
  check('norm.low', normalizeVolume(-3) == 0.0);
  check('norm.high', normalizeVolume(9) == 1.0);
  check('norm.roundDown', near(normalizeVolume(0.07), 0.05));
  check('norm.roundUp', near(normalizeVolume(0.08), 0.10));
  check('norm.halfUp', near(normalizeVolume(0.025), 0.05));
  check('norm.belowHalf', near(normalizeVolume(0.024), 0.0));
  check('norm.oneThird', near(normalizeVolume(0.333), 0.35));
  check('norm.nearOne', near(normalizeVolume(0.999), 1.0));
  check('norm.within', near(normalizeVolume(0.6), 0.60));
  check('norm.noFloatTail', normalizeVolume(0.15) == 0.15);

  // ------------------------------------------------ 百分比与徽标
  check('pct.100', volumePercent(1.0) == 100);
  check('pct.0', volumePercent(0.0) == 0);
  check('pct.50', volumePercent(0.5) == 50);
  check('pct.35', volumePercent(0.333) == 35);
  check('pct.clampLow', volumePercent(-1) == 0);
  check('pct.clampHigh', volumePercent(5) == 100);
  check('pct.nanDefault', volumePercent(double.nan) == 100);
  check('label.100', volumeLabel(1.0) == '100%');
  check('label.0', volumeLabel(0.0) == '0%');
  check('label.35', volumeLabel(0.35) == '35%');
  check('label.muted', volumeLabel(1.0, muted: true) == '已静音');
  check('label.mutedKeepsValue', volumeLabel(0.4, muted: true) == '已静音');
  check('label.null', volumeLabel(double.nan) == '100%');

  // ------------------------------------------------ 档位与静音优先
  check('level.muted', volumeLevelFor(0.8, muted: true) == VolumeLevel.muted);
  check('level.zero', volumeLevelFor(0.0) == VolumeLevel.muted);
  check('level.lowEdge', volumeLevelFor(0.30) == VolumeLevel.low);
  check('level.mediumLowEdge', volumeLevelFor(0.35) == VolumeLevel.medium);
  check('level.mediumHighEdge', volumeLevelFor(0.65) == VolumeLevel.medium);
  check('level.highEdge', volumeLevelFor(0.70) == VolumeLevel.high);
  check('level.high', volumeLevelFor(1.0) == VolumeLevel.high);
  check('level.nanDefaultsHigh', volumeLevelFor(double.nan) == VolumeLevel.high);

  // ------------------------------------------------ 默认判定
  check('default.true', isDefaultVolume(1.0));
  check('default.normalizedNearOne', isDefaultVolume(0.999));
  check('default.null', isDefaultVolume(double.nan));
  check('default.falseLower', !isDefaultVolume(0.95));
  check('default.falseZero', !isDefaultVolume(0.0));
  check('default.falseMuted', !isDefaultVolume(1.0, muted: true));

  stdout.writeln(_fail == 0
      ? '\nALL DONE  PASS=$_pass'
      : '\n$_fail CHECK(S) FAILED');
  if (_fail != 0) exitCode = 1;
}