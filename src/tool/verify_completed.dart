// 「曲末完成事件该不该当真」自检（纯 Dart，不需要音频后端）。
//
// 覆盖的是 2026-12-14 取证到的真实缺陷：快速连点切歌时，上一首的 completed
// 会穿透到当前曲把歌跳走。判据在 lib\src\library\completed_gate.dart。
//
// 2026-12-15 修正：本机 media_kit 后端在 eof 时 position 归 0，第一版「位置必须在
// 末尾」的判据会把真播完判成旧事件（实测日志 `completed ... pos=0 dur=30000`）。
// 现在改为「起播时长 + 位置中段」两条否决判据，本文件同步覆盖新边界。
//
// 跑法：cd src && dart run tool\verify_completed.dart

import 'dart:io';

import 'package:music/src/library/completed_gate.dart';
import 'package:music/src/services/rust_core.dart';

int _pass = 0;
int _fail = 0;

void check(String name, bool ok) {
  if (ok) {
    _pass++;
    stdout.writeln('  PASS  $name');
  } else {
    _fail++;
    stdout.writeln('  FAIL  $name');
  }
}

Duration s(double sec) => Duration(milliseconds: (sec * 1000).round());

CompletedVerdict gate({
  bool loading = false,
  bool handoff = false,
  Duration? elapsed,
  required Duration pos,
  required Duration dur,
  Duration? slack,
  Duration? minElapsed,
}) =>
    gateCompleted(
      loading: loading,
      handoffBusy: handoff,
      elapsed: elapsed ?? const Duration(seconds: 30),
      position: pos,
      duration: dur,
      slack: slack ?? kCompletedSlack,
      minElapsed: minElapsed ?? kCompletedMinElapsed,
    );

void main() {
  RustCore.ensureCoreAvailable();
  // ------------------------------------------------ 正常播完（本机形态：pos=0）
  check('accept.eofPosZero', gate(pos: s(0), dur: s(30)).accepts);
  check('accept.atEnd', gate(pos: s(240), dur: s(240)).accepts);
  check('accept.overshoot', gate(pos: s(240.4), dur: s(240)).accepts);
  check('accept.nearEnd300ms', gate(pos: s(239.7), dur: s(240)).accepts);

  // 末尾容差边界：默认 600 ms
  check('accept.exactlySlack', gate(pos: s(239.4), dur: s(240)).accepts);
  check('reject.justOutsideSlack', !gate(pos: s(239.3), dur: s(240)).accepts);
  check('slackZero.atEndOnly',
      gate(pos: s(240), dur: s(240), slack: Duration.zero).accepts);
  check('slackZero.justBefore',
      !gate(pos: s(239.9), dur: s(240), slack: Duration.zero).accepts);

  // ------------------------------------------------ 旧事件：位置停在中段
  check('reject.midTrack10s', gate(pos: s(10), dur: s(240)).verdictIs(
      CompletedVerdict.notAtEnd));
  check('reject.halfTrack', gate(pos: s(120), dur: s(240)).verdictIs(
      CompletedVerdict.notAtEnd));

  // ------------------------------------------------ 旧事件：起播太短
  check('reject.tooEarly100ms',
      gate(pos: s(0), dur: s(30), elapsed: s(0.1)).verdictIs(
          CompletedVerdict.tooEarly));
  check('reject.tooEarly399ms',
      gate(pos: s(29.9), dur: s(30), elapsed: s(0.399)).verdictIs(
          CompletedVerdict.tooEarly));
  check('accept.exactly400ms',
      gate(pos: s(29.9), dur: s(30), elapsed: s(0.4)).accepts);
  check('accept.minElapsedZero',
      gate(pos: s(0), dur: s(30), elapsed: Duration.zero,
              minElapsed: Duration.zero)
          .accepts);

  // ------------------------------------------------ 优先级：装载 / 换手先否决
  check('reject.loadingWins',
      gate(loading: true, pos: s(0), dur: s(30), elapsed: s(0.1)).verdictIs(
          CompletedVerdict.loading));
  check('reject.handoffWins',
      gate(handoff: true, pos: s(0), dur: s(30), elapsed: s(0.1)).verdictIs(
          CompletedVerdict.handoffBusy));
  check('reject.loadingBeforeHandoff',
      gate(loading: true, handoff: true, pos: s(0), dur: s(30))
          .verdictIs(CompletedVerdict.loading));

  // ------------------------------------------------ 时长未知
  check('accept.durUnknownPosZeroLate',
      gate(pos: s(0), dur: Duration.zero).accepts);
  check('reject.durUnknownTooEarly',
      gate(pos: s(0), dur: Duration.zero, elapsed: s(0.2)).verdictIs(
          CompletedVerdict.tooEarly));
  check('accept.durUnknownPosForward',
      gate(pos: s(5), dur: Duration.zero).accepts);

  // ------------------------------------------------ 短曲（4 s）边界
  check('accept.shortTrackEofZero', gate(pos: s(0), dur: s(4)).accepts);
  check('accept.shortTrackNearEnd',
      gate(pos: s(3.6), dur: s(4)).accepts);
  check('reject.shortTrackMid',
      gate(pos: s(2), dur: s(4)).verdictIs(CompletedVerdict.notAtEnd));

  // ------------------------------------------------ 结论唯一来源
  check('accepts.onlyAccept',
      CompletedVerdict.accept.accepts &&
          !CompletedVerdict.loading.accepts &&
          !CompletedVerdict.handoffBusy.accepts &&
          !CompletedVerdict.tooEarly.accepts &&
          !CompletedVerdict.notAtEnd.accepts);

  stdout.writeln('\n${'=' * 56}');
  stdout.writeln('PASS_TOTAL=$_pass  FAIL=$_fail');
  if (_fail > 0) exitCode = 1;
}

extension on CompletedVerdict {
  bool verdictIs(CompletedVerdict other) => this == other;
}