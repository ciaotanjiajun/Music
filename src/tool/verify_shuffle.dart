/// 随机播放历史自检（纯 Dart，`dart run tool/verify_shuffle.dart`）。
///
/// 这里错的后果很隐蔽：**随机模式下按「上一首」又跳了一首新的**。
/// 声音一直在放，界面也正常，用户只会觉得「这播放器有点不听话」。
/// 所以把「浏览器后退/前进」那套边界全部摆出来：
/// 空历史 / 只有一首 / 连续 back 到底 / back 后再 back /
/// 中间插入新歌截断 redo / 重复 record / 满栈裁头 / reset 与 clear。
library;

import 'dart:io';

import 'package:music/src/library/shuffle_history.dart';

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

String dump(PlayHistory h) =>
    'entries=${h.entries} cursor=${h.cursor} depth=${h.depth}';

void main() {
  // ------------------------------------------------ 空历史
  {
    final h = PlayHistory();
    check('empty.depth', h.depth == 0);
    check('empty.cursor', h.cursor == -1);
    check('empty.current', h.current == null);
    check('empty.canBack', h.canBack == false);
    check('empty.canForward', h.canForward == false);
    check('empty.back', h.back() == null);
    check('empty.forward', h.forward() == null);
    check('empty.forwardEntry', h.forwardEntry == null);
  }

  // ------------------------------------------------ 起步：只有一首
  {
    final h = PlayHistory();
    h.reset(3);
    check('seed.depth', h.depth == 1, dump(h));
    check('seed.current', h.current == 3);
    check('seed.canBack', h.canBack == false, '第一首就是历史的头，退无可退');
    check('seed.backIsNull', h.back() == null);
    check('seed.canForward', h.canForward == false);
  }

  // ------------------------------------------------ 正常前进 + 回退
  {
    final h = PlayHistory();
    h.reset(3);
    h.record(5);
    check('play.depth', h.depth == 2, dump(h));
    check('play.current', h.current == 5);
    check('play.canBack', h.canBack);
    check('back.returns3', h.back() == 3, dump(h));
    check('back.cursor0', h.cursor == 0);
    check('back.canForward', h.canForward);
    check('back.forwardEntry5', h.forwardEntry == 5, '只看不动');
    check('back.againNull', h.back() == null, '到头再按不越界');
    check('back.again.cursorStays', h.cursor == 0);
    check('fwd.returns5', h.forward() == 5);
    check('fwd.cursorEnd', h.cursor == 1);
    check('fwd.againNull', h.forward() == null);
    check('fwd.again.cursorStays', h.cursor == 1);
  }

  // ------------------------------------------------ 重复 record 不重复入栈
  {
    final h = PlayHistory();
    h.reset(1);
    h.record(2);
    h.record(2);
    h.record(2);
    check('dedupe.depth', h.depth == 2, dump(h));
    check('dedupe.current', h.current == 2);
  }

  // ------------------------------------------------ back 之后播新歌：截断 redo
  {
    final h = PlayHistory();
    h.reset(3);
    h.record(5);
    h.record(7);
    h.back();
    h.back();
    check('trunc.before', h.entries.join(',') == '3,5,7', dump(h));
    h.record(9);
    check('trunc.entries', h.entries.join(',') == '3,9', dump(h));
    check('trunc.cursor', h.cursor == 1);
    check('trunc.canForward', h.canForward == false, '浏览器输入新地址后「前进」失效');
    check('trunc.backTo3', h.back() == 3);
  }

  // ------------------------------------------------ 三段历史，逐格后退再逐格前进
  {
    final h = PlayHistory();
    h.reset(0);
    h.record(1);
    h.record(2);
    check('chain.back2', h.back() == 1);
    check('chain.back1', h.back() == 0);
    check('chain.endNull', h.back() == null);
    check('chain.fwd1', h.forward() == 1);
    check('chain.fwd2', h.forward() == 2);
    check('chain.fwdEnd', h.forward() == null);
    check('chain.cursorEnd', h.cursor == 2);
  }

  // ------------------------------------------------ 满栈裁头（maxDepth=3）
  {
    final h = PlayHistory(maxDepth: 3);
    h.reset(1);
    h.record(2);
    h.record(3);
    h.record(4);
    check('trim.depth', h.depth == 3, dump(h));
    check('trim.entries', h.entries.join(',') == '2,3,4', dump(h));
    check('trim.cursorEnd', h.cursor == 2);
    check('trim.back3', h.back() == 3);
    check('trim.back2', h.back() == 2);
    check('trim.backNull', h.back() == null, '被裁掉的 1 不该再出现');
  }

  // ------------------------------------------------ maxDepth=2 边界
  {
    final h = PlayHistory(maxDepth: 2);
    h.reset(1);
    h.record(2);
    h.record(3);
    check('tiny.entries', h.entries.join(',') == '2,3', dump(h));
    check('tiny.back', h.back() == 2);
  }

  // ------------------------------------------------ 非法输入
  {
    final h = PlayHistory();
    h.record(-1);
    check('neg.ignored', h.depth == 0, dump(h));
    h.reset(-5);
    check('seed.neg.ignored', h.depth == 0, dump(h));
    h.reset(0);
    check('seed.zero.ok', h.current == 0, '0 是合法下标，别跟「没给」混为一谈');
  }

  // ------------------------------------------------ reset / clear
  {
    final h = PlayHistory();
    h.reset(3);
    h.record(4);
    h.record(5);
    h.reset(5);
    check('reset.depth', h.depth == 1, dump(h));
    check('reset.current', h.current == 5);
    check('reset.canBack', h.canBack == false, '队列变了，历史清零只留当前');
    h.reset();
    check('reset.empty', h.depth == 0 && h.cursor == -1);
    h.record(2);
    check('clear.thenRecord', h.depth == 1 && h.current == 2);
    h.clear();
    check('clear.empty', h.depth == 0 && h.current == null);
  }

  // ------------------------------------------------ entries 是快照，外部改不动
  {
    final h = PlayHistory();
    h.reset(1);
    h.record(2);
    final snap = h.entries;
    check('snap.len', snap.length == 2);
    try {
      snap.add(99);
      check('snap.immutable', false, '外部居然改到了内部栈');
    } on UnsupportedError {
      check('snap.immutable', true);
    }
    check('snap.internalIntact', h.entries.join(',') == '1,2', dump(h));
  }

  // ------------------------------------------------ 「上一首」的真实语义
  // 场景：随机会话 随机抽到 4，再抽到 9，再抽到 1；用户听到 1 时按「上一首」。
  {
    final h = PlayHistory();
    h.reset(4);
    h.record(9);
    h.record(1);
    check('shuffle.prev.returns9', h.back() == 9, '不是再随机抽一首，而是真的上一首');
    // 用户接着又按「下一首」：应该回到 1（redo），而不是新抽。
    check('shuffle.next.redo', h.forward() == 1);
    // 用户按了「下一首」到位后继续听，自然播完再切：尾部无 redo → 该抽新的。
    check('shuffle.next.fromEnd', h.forwardEntry == null);
  }

  stdout.writeln('');
  stdout.writeln('TOTAL $_pass PASS / $_fail FAIL');
  if (_fail > 0) exitCode = 1;
}
