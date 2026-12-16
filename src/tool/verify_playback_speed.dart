/// 播放倍速纯规则自检（`dart run tool/verify_playback_speed.dart`）。
///
/// 覆盖：异常输入归一、上下界夹取、两位小数取整、档位表顺序与默认档、
/// 徽标文案格式（至少一位小数且不出现 0.50x / 2.00x 这类尾巴）。
library;

import 'dart:io';

import 'package:music/src/library/playback_speed.dart';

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

void main() {
  // ------------------------------------------------ 异常输入 → 原速
  check('normalize.null', normalizePlaybackSpeed(null) == 1.0);
  check('normalize.nan', normalizePlaybackSpeed(double.nan) == 1.0);
  check('normalize.inf', normalizePlaybackSpeed(double.infinity) == 1.0);
  check('normalize.negInf', normalizePlaybackSpeed(double.negativeInfinity) == 1.0);
  check('normalize.zero', normalizePlaybackSpeed(0) == 1.0);
  check('normalize.negative', normalizePlaybackSpeed(-1.5) == 1.0);

  // ------------------------------------------------ 上下界夹取
  check('clamp.low', normalizePlaybackSpeed(0.1) == kPlaybackSpeedMin);
  check('clamp.high', normalizePlaybackSpeed(9.0) == kPlaybackSpeedMax);
  check('clamp.exactLow', normalizePlaybackSpeed(0.5) == 0.5);
  check('clamp.exactHigh', normalizePlaybackSpeed(2.0) == 2.0);

  // ------------------------------------------------ 两位小数
  check('round.down', normalizePlaybackSpeed(1.234) == 1.23,
      '${normalizePlaybackSpeed(1.234)}');
  check('round.up', normalizePlaybackSpeed(1.236) == 1.24,
      '${normalizePlaybackSpeed(1.236)}');
  check('round.keep', normalizePlaybackSpeed(1.25) == 1.25);

  // ------------------------------------------------ 档位表
  check('presets.count', kPlaybackSpeedPresets.length == 6);
  check('presets.sorted',
      List<double>.generate(
              kPlaybackSpeedPresets.length - 1,
              (i) => kPlaybackSpeedPresets[i + 1] - kPlaybackSpeedPresets[i])
          .every((d) => d > 0));
  check('presets.hasDefault', kPlaybackSpeedPresets.contains(kPlaybackSpeedDefault));
  check('presets.allInRange', kPlaybackSpeedPresets.every((s) =>
      s >= kPlaybackSpeedMin && s <= kPlaybackSpeedMax));
  check('presets.allStable',
      kPlaybackSpeedPresets.every((s) => normalizePlaybackSpeed(s) == s));

  // ------------------------------------------------ 文案
  check('label.1.0', playbackSpeedLabel(1.0) == '1.0x');
  check('label.0.5', playbackSpeedLabel(0.5) == '0.5x');
  check('label.0.75', playbackSpeedLabel(0.75) == '0.75x');
  check('label.1.25', playbackSpeedLabel(1.25) == '1.25x');
  check('label.1.5', playbackSpeedLabel(1.5) == '1.5x');
  check('label.2.0', playbackSpeedLabel(2.0) == '2.0x');
  check('label.rawClampedHigh', playbackSpeedLabel(3.0) == '2.0x');
  check('label.rawInvalid', playbackSpeedLabel(-2) == '1.0x');
  check('label.rounded', playbackSpeedLabel(1.236) == '1.24x',
      playbackSpeedLabel(1.236));

  // ------------------------------------------------ 原速判定
  check('default.true', isDefaultPlaybackSpeed(1.0));
  check('default.rawNear', isDefaultPlaybackSpeed(1.004));
  check('default.falseFast', !isDefaultPlaybackSpeed(1.25));
  check('default.falseSlow', !isDefaultPlaybackSpeed(0.75));

  stdout.writeln(_fail == 0 ? '\nALL DONE  PASS=$_pass' : '\n$_fail CHECK(S) FAILED');
  if (_fail != 0) exitCode = 1;
}