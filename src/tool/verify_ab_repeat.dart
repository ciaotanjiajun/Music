/// A-B 循环纯规则自检（`dart run tool/verify_ab_repeat.dart`）。
///
/// 覆盖：A/B 设点夹取与最短间隔、回跳判定与防抖、手动 seek 解除条件、
/// 时间与片段文案。
library;

import 'dart:io';

import 'package:music/src/library/ab_repeat.dart';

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
  // ------------------------------------------------ A 点
  check('start.normal', abStartAt(5000, 30000) == 5000);
  check('start.negClamp', abStartAt(-100, 30000) == 0);
  check('start.overClamp', abStartAt(99999, 30000) == 29000);
  check('start.shortTrack', abStartAt(0, 999) == null);
  check('start.exactMinTrack', abStartAt(0, 1000) == 0);
  check('start.zeroTrack', abStartAt(0, 0) == null);

  // ------------------------------------------------ B 点
  check('end.normal', abEndAt(5000, 6000, 30000) == 6000);
  check('end.lessThanGap', abEndAt(5000, 5999, 30000) == null);
  check('end.exactGap', abEndAt(5000, 6000, 6000) == 6000);
  check('end.clampDuration', abEndAt(5000, 99999, 30000) == 30000);
  check('end.negativeA', abEndAt(-1, 9000, 30000) == null);
  check('end.zeroDur', abEndAt(0, 1000, 0) == null);

  // ------------------------------------------------ 回跳判定 + 防抖
  bool due(int? a, int? b, int pos, int now, int last) => abLoopDue(
      aMs: a, bMs: b, posMs: pos, nowMs: now, lastLoopMs: last);
  check('due.noA', !due(null, 10000, 10000, 5000, -1000000));
  check('due.noB', !due(5000, null, 10000, 5000, -1000000));
  check('due.beforeB', !due(5000, 10000, 9999, 5000, -1000000));
  check('due.atB', due(5000, 10000, 10000, 5000, -1000000));
  check('due.afterB', due(5000, 10000, 12000, 5000, -1000000));
  check('due.guardBlocks', !due(5000, 10000, 10000, 1200, 1000));
  check('due.guardExact', due(5000, 10000, 10000, 1350, 1000));
  check('due.guardCustom',
      !abLoopDue(aMs: 0, bMs: 1000, posMs: 1000, nowMs: 599, lastLoopMs: 0, guardMs: 600));

  // ------------------------------------------------ 手动 seek 是否解除
  check('seek.noA', !abShouldClearOnSeek(null, null, 0));
  check('seek.onlyA', !abShouldClearOnSeek(5000, null, 0));
  check('seek.belowA', abShouldClearOnSeek(5000, 10000, 4999));
  check('seek.atA', !abShouldClearOnSeek(5000, 10000, 5000));
  check('seek.inside', !abShouldClearOnSeek(5000, 10000, 9999));
  check('seek.atB', abShouldClearOnSeek(5000, 10000, 10000));
  check('seek.aboveB', abShouldClearOnSeek(5000, 10000, 12000));

  // ------------------------------------------------ 文案
  check('time.zero', formatAbTime(0) == '0:00');
  check('time.subSecond', formatAbTime(999) == '0:00');
  check('time.oneSecond', formatAbTime(1000) == '0:01');
  check('time.minute', formatAbTime(65000) == '1:05');
  check('time.hourBoundary', formatAbTime(3599999) == '59:59');
  check('time.hour', formatAbTime(3600000) == '1:00:00');
  check('time.hourMinSec', formatAbTime(3661500) == '1:01:01');
  check('time.negative', formatAbTime(-5) == '0:00');
  check('summary.empty', abSummary(null, null) == '未设置片段');
  check('summary.onlyA', abSummary(5000, null) == 'A 0:05 | 等待设置 B 点');
  check('summary.full', abSummary(5000, 17500) == 'A 0:05 → B 0:17 | 12.5 秒');
  check('summary.oneSecond', abSummary(0, 1000) == 'A 0:00 → B 0:01 | 1.0 秒');
  check('consts', kAbRepeatMinGapMs == 1000 && kAbRepeatLoopGuardMs == 350);

  stdout.writeln(_fail == 0
      ? '\nALL DONE  PASS=$_pass'
      : '\n$_fail CHECK(S) FAILED');
  if (_fail != 0) exitCode = 1;
}