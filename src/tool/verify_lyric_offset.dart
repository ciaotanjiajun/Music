/// 歌词偏移纯规则自检（`dart run tool/verify_lyric_offset.dart`）。
///
/// 覆盖：归一化/夹取、步进调整、徽标与语义文案、时间轴换算（正偏移延后 /
/// 负偏移提前）以及与 `LrcParser.indexAt` 的联动。
library;

import 'dart:io';

import 'package:music/src/library/lyric_offset.dart';
import 'package:music/src/utils/lrc_parser.dart';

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
  // ------------------------------------------------ 归一化 / 夹取
  check('normalize.null', normalizeLyricOffsetMs(null) == 0);
  check('normalize.zero', normalizeLyricOffsetMs(0) == 0);
  check('normalize.inRange', normalizeLyricOffsetMs(-1500) == -1500);
  check('normalize.lowClamp',
      normalizeLyricOffsetMs(-99999) == kLyricOffsetMinMs);
  check('normalize.highClamp',
      normalizeLyricOffsetMs(99999) == kLyricOffsetMaxMs);

  // ------------------------------------------------ 步进
  check('adjust.up', adjustLyricOffsetMs(0, 100) == 100);
  check('adjust.down', adjustLyricOffsetMs(100, -100) == 0);
  check('adjust.neg', adjustLyricOffsetMs(0, -100) == -100);
  check('adjust.clampHigh',
      adjustLyricOffsetMs(kLyricOffsetMaxMs, 100) == kLyricOffsetMaxMs);
  check('adjust.clampLow',
      adjustLyricOffsetMs(kLyricOffsetMinMs, -100) == kLyricOffsetMinMs);
  check('adjust.fromOutOfRange',
      adjustLyricOffsetMs(99999, -100) == kLyricOffsetMaxMs - 100);
  check('step.constant', kLyricOffsetStepMs == 100);

  // ------------------------------------------------ 文案
  check('label.zero', lyricOffsetLabel(0) == '0.0s');
  check('label.plus500', lyricOffsetLabel(500) == '+0.5s');
  check('label.minus500', lyricOffsetLabel(-500) == '-0.5s');
  check('label.plus1000', lyricOffsetLabel(1000) == '+1.0s');
  check('label.minus1500', lyricOffsetLabel(-1500) == '-1.5s');
  check('label.clamped', lyricOffsetLabel(99999) == '+10.0s');
  check('desc.zero', lyricOffsetDescription(0) == '按原时间轴');
  check('desc.plus', lyricOffsetDescription(500) == '歌词延后 0.5 秒');
  check('desc.minus', lyricOffsetDescription(-1000) == '歌词提前 1.0 秒');

  // ------------------------------------------------ 时间轴换算
  const pos = Duration(seconds: 10);
  check('shift.zero', shiftedLyricPosition(pos, 0) == pos);
  check('shift.plus',
      shiftedLyricPosition(pos, 500) == const Duration(milliseconds: 9500));
  check('shift.minus',
      shiftedLyricPosition(pos, -500) == const Duration(milliseconds: 10500));
  check('shift.clamp',
      shiftedLyricPosition(pos, 99999) == Duration.zero);

  // ------------------------------------------------ 与 LrcParser 联动
  final lines = LrcParser.parse('[00:05.00]第一句\n[00:10.00]第二句\n');
  final effPlus = shiftedLyricPosition(const Duration(seconds: 10), 500);
  check('parse.index.normal',
      LrcParser.indexAt(lines, const Duration(seconds: 10)) == 1);
  check('parse.index.plusDelayed', LrcParser.indexAt(lines, effPlus) == 0);
  final effMinus = shiftedLyricPosition(const Duration(seconds: 9), -1500);
  check('parse.index.minusEarly', LrcParser.indexAt(lines, effMinus) == 1);
  // 无逐词时间时整句高亮：lineProgress 返回 1.0，不做匀速假逐字动画。
  check('parse.progress.plus',
      LrcParser.lineProgress(lines, 1, effPlus) == 1.0);
  check('parse.progress.shifted',
      LrcParser.lineProgress(
              lines, 0, shiftedLyricPosition(const Duration(seconds: 5), -500)) ==
          1.0);

  stdout.writeln(_fail == 0 ? '\nALL DONE  PASS=$_pass' : '\n$_fail CHECK(S) FAILED');
  if (_fail != 0) exitCode = 1;
}