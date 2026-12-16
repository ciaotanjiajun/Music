/// 播放音量纯规则自检（`dart run tool/verify_playback_volume.dart`）。
///
/// 覆盖：归一化/夹取/5% 取整、百分比与徽标、静音优先档位、默认判定。
library;

import 'dart:io';
import 'dart:math' as math;

import 'package:music/src/library/fade_envelope.dart';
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
  check(
      'level.nanDefaultsHigh', volumeLevelFor(double.nan) == VolumeLevel.high);

  // ------------------------------------------------ 默认判定
  check('default.true', isDefaultVolume(1.0));
  check('default.normalizedNearOne', isDefaultVolume(0.999));
  check('default.null', isDefaultVolume(double.nan));
  check('default.falseLower', !isDefaultVolume(0.95));
  check('default.falseZero', !isDefaultVolume(0.0));
  check('default.falseMuted', !isDefaultVolume(1.0, muted: true));

  // ------------------------------------------------ 续90 淡入淡出包络
  check('fade.progress.zero', fadeProgress(0, 1500) == 0.0);
  check('fade.progress.half', near(fadeProgress(750, 1500), 0.5));
  check('fade.progress.full', fadeProgress(1500, 1500) == 1.0);
  check('fade.progress.over', fadeProgress(9999, 1500) == 1.0);
  check('fade.progress.negElapsed', fadeProgress(-5, 1500) == 0.0);
  check('fade.progress.zeroDuration', fadeProgress(0, 0) == 1.0);
  check('fade.progress.negDuration', fadeProgress(0, -10) == 1.0);

  check('fade.tick.done', fadeTickMs(1500, 1500) == 0);
  check('fade.tick.over', fadeTickMs(1600, 1500) == 0);
  check('fade.tick.remain5', fadeTickMs(1495, 1500) == 5);
  check('fade.tick.default16', fadeTickMs(0, 1500) == 16);
  check('fade.tick.custom8', fadeTickMs(10, 1500, frameMs: 8) == 8);
  check('fade.tick.frameMin1', fadeTickMs(10, 1500, frameMs: 0) == 1);

  check(
      'fade.gain.linearStart',
      fadeGain(from: 0.2, to: 0.8, progress: 0, curve: FadeCurve.linear) ==
          0.2);
  check(
      'fade.gain.linearEnd',
      fadeGain(from: 0.2, to: 0.8, progress: 1, curve: FadeCurve.linear) ==
          0.8);
  check(
      'fade.gain.linearHalf',
      near(fadeGain(from: 0.2, to: 0.8, progress: 0.5, curve: FadeCurve.linear),
          0.5));
  check(
      'fade.gain.smoothQuarter',
      near(fadeGain(from: 0, to: 1, progress: 0.25, curve: FadeCurve.smooth),
          0.15625));
  check(
      'fade.gain.smoothHalf',
      near(fadeGain(from: 0, to: 1, progress: 0.5, curve: FadeCurve.smooth),
          0.5));
  check('fade.gain.equalStart', fadeGain(from: 0, to: 1, progress: 0) == 0.0);
  check('fade.gain.equalEnd', fadeGain(from: 0, to: 1, progress: 1) == 1.0);
  check('fade.gain.equalHalf',
      near(fadeGain(from: 0, to: 1, progress: 0.5), math.sqrt(0.5)));
  check('fade.gain.equalQuarter',
      near(fadeGain(from: 0, to: 1, progress: 0.25), math.sqrt(0.15625)));
  check('fade.gain.equalFromHalfMid',
      near(fadeGain(from: 0.5, to: 1, progress: 0.5), math.sqrt(0.625)));
  check('fade.gain.clamps', fadeGain(from: 5, to: -2, progress: 1) == 0.0);
  check('fade.gain.nanProgress',
      near(fadeGain(from: 0.3, to: 0.9, progress: double.nan), 0.3));
  var mono = true;
  var prev = -1.0;
  for (var i = 0; i <= 20; i++) {
    final g = fadeGain(from: 0, to: 1, progress: i / 20);
    if (g < prev - 1e-12) mono = false;
    prev = g;
  }
  check('fade.gain.monotonic', mono);

  final c0 = crossfadeGains(0);
  check('fade.cross.start', near(c0.outgoing, 1.0) && c0.incoming == 0.0);
  final c1 = crossfadeGains(1);
  check('fade.cross.end', c1.outgoing == 0.0 && near(c1.incoming, 1.0));
  final ch = crossfadeGains(0.5);
  check('fade.cross.half',
      near(ch.outgoing, math.sqrt(0.5)) && near(ch.incoming, math.sqrt(0.5)));
  var powerConstant = true;
  var outDesc = true;
  var inAsc = true;
  var lastOut = 2.0;
  var lastIn = -1.0;
  for (var i = 0; i <= 10; i++) {
    final g = crossfadeGains(i / 10);
    if ((g.outgoing * g.outgoing + g.incoming * g.incoming - 1.0).abs() >
        1e-9) {
      powerConstant = false;
    }
    if (g.outgoing > lastOut + 1e-12) outDesc = false;
    if (g.incoming < lastIn - 1e-12) inAsc = false;
    lastOut = g.outgoing;
    lastIn = g.incoming;
  }
  check('fade.cross.powerSum', powerConstant);
  check('fade.cross.monotonic', outDesc && inAsc);
  final cl = crossfadeGains(-2);
  final chh = crossfadeGains(3);
  check(
      'fade.cross.clamp',
      near(cl.outgoing, 1.0) &&
          cl.incoming == 0.0 &&
          chh.outgoing == 0.0 &&
          near(chh.incoming, 1.0));

  stdout.writeln(
      _fail == 0 ? '\nALL DONE  PASS=$_pass' : '\n$_fail CHECK(S) FAILED');
  if (_fail != 0) exitCode = 1;
}
