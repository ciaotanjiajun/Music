// FirstSoundProbe 自检（纯 Dart）。
//
// 这个规则只做一件事：把「发出 play 命令」到「playing 第一次为 true」的
// 时间差量出来，且**只兑现一次**。它的价值在于把「命令发出 ≠ 真的出声」
// 这件事变成日志里的一个数字，别再靠感觉猜。
//
// 跑法：cd src && dart run tool\verify_first_sound.dart

import 'dart:io';

import 'package:music/src/library/first_sound.dart';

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

void main() {
  final t0 = DateTime(2026, 12, 15, 0, 0, 0);
  DateTime at(int ms) => t0.add(Duration(milliseconds: ms));

  // ------------------------------------------------ 基本兑现
  {
    final p = FirstSoundProbe();
    p.markIssued(at(0));
    check('issue.awaiting', p.awaiting);
    final d = p.onPlaying(true, at(120));
    check('accept.firstPlaying', d == const Duration(milliseconds: 120));
    check('accept.awaitingCleared', !p.awaiting);
  }

  // ------------------------------------------------ 只兑现一次
  {
    final p = FirstSoundProbe();
    p.markIssued(at(0));
    p.onPlaying(true, at(50));
    check('reject.secondPlaying', p.onPlaying(true, at(900)) == null);
  }

  // ------------------------------------------------ 没发命令就 playing
  {
    final p = FirstSoundProbe();
    check('reject.playingWithoutIssue', p.onPlaying(true, at(10)) == null);
  }

  // ------------------------------------------------ pause 不消耗待兑现
  {
    final p = FirstSoundProbe();
    p.markIssued(at(0));
    check('ignore.playingFalse', p.onPlaying(false, at(30)) == null);
    check('keep.awaitingAfterFalse', p.awaiting);
    final d = p.onPlaying(true, at(200));
    check('accept.afterPauseFalse', d == const Duration(milliseconds: 200));
  }

  // ------------------------------------------------ 重新发命令会覆盖时刻
  {
    final p = FirstSoundProbe();
    p.markIssued(at(0));
    p.markIssued(at(500));
    final d = p.onPlaying(true, at(560));
    check('accept.reissueOverrides', d == const Duration(milliseconds: 60));
  }

  // ------------------------------------------------ 时钟回拨按 0 处理
  {
    final p = FirstSoundProbe();
    p.markIssued(at(1000));
    final d = p.onPlaying(true, at(900));
    check('accept.clockBackToZero', d == Duration.zero);
  }

  // ------------------------------------------------ reset 后不再兑现
  {
    final p = FirstSoundProbe();
    p.markIssued(at(0));
    p.reset();
    check('reject.afterReset', p.onPlaying(true, at(80)) == null);
    check('reset.awaitingFalse', !p.awaiting);
  }

  // ------------------------------------------------ 零延迟也返回 0，不是 null
  {
    final p = FirstSoundProbe();
    p.markIssued(at(0));
    check('accept.zeroLatency', p.onPlaying(true, at(0)) == Duration.zero);
  }

  stdout.writeln('\n${'=' * 56}');
  stdout.writeln('PASS_TOTAL=$_pass  FAIL=$_fail');
  if (_fail > 0) exitCode = 1;
}