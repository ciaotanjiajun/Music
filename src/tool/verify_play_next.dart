// 「下一首播放」队列算术自检（纯 Dart）。
//
// 这段规则只在回答一件事：把若干首歌钉到「当前曲之后」时，队列变成什么样、
// 正在播放的那首跑到第几位。它最容易错的地方不是排序，而是**下标**——
// 把前面的歌抽走，当前曲的位置会左移；算错的表现是「声音没错，但高亮错歌」，
// 和 S1.11 拖动排序踩过的是同一个坑。
//
// 跑法：cd src && dart run tool\verify_play_next.dart

import 'dart:io';

import 'package:music/src/library/queue_order.dart';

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

bool sameInt(int a, int b) => a == b;
bool sameStr(String a, String b) => a == b;

/// 用列表内容 + 当前下标一起比，避免只比内容漏掉「高亮错位」。
bool viewIs(QueueView<String> v, List<String> items, int index) =>
    v.items.join(',') == items.join(',') && v.index == index;

void main() {
  // ------------------------------------------------ 空队列：直接成为队列并开播
  {
    final v = movePicksNextView<String>(const [], -1, const ['Z'], sameStr);
    check('empty.pickBecomesQueue', viewIs(v, ['Z'], 0));

    final d = movePicksNextView<String>(
        const [], -1, const ['Z', 'Z', 'Y'], sameStr);
    check('empty.dedupe', viewIs(d, ['Z', 'Y'], 0));

    final none = movePicksNextView<String>(const [], -1, const [], sameStr);
    check('empty.noPicks', none.items.isEmpty && none.index == -1);
  }

  // ------------------------------------------------ 插入不存在于队列的歌
  {
    final v = movePicksNextView<String>(
        const ['A', 'B', 'C'], 0, const ['Z'], sameStr);
    check('insert.afterFirst', viewIs(v, ['A', 'Z', 'B', 'C'], 0));
  }
  {
    final v = movePicksNextView<String>(
        const ['A', 'B', 'C'], 1, const ['Z'], sameStr);
    check('insert.middle', viewIs(v, ['A', 'B', 'Z', 'C'], 1));
  }
  {
    final v = movePicksNextView<String>(
        const ['A', 'B', 'C'], 2, const ['Z'], sameStr);
    check('insert.atEnd', viewIs(v, ['A', 'B', 'C', 'Z'], 2));
  }

  // ------------------------------------------------ 已在队列：移动而不是复制
  {
    final v = movePicksNextView<String>(
        const ['A', 'B', 'C', 'D'], 1, const ['D'], sameStr);
    check('move.laterToNext', viewIs(v, ['A', 'B', 'D', 'C'], 1));
  }
  {
    final v = movePicksNextView<String>(
        const ['A', 'B', 'C', 'D'], 2, const ['A'], sameStr);
    check('move.earlierToNext', viewIs(v, ['B', 'C', 'A', 'D'], 1));
  }
  {
    final v = movePicksNextView<String>(
        const ['A', 'B', 'C'], 2, const ['A'], sameStr);
    check('move.toEnd', viewIs(v, ['B', 'C', 'A'], 1));
  }
  {
    final v = movePicksNextView<String>(
        const ['A', 'B', 'C'], 0, const ['A'], sameStr);
    check('move.currentOnlyUnchanged', viewIs(v, ['A', 'B', 'C'], 0));
  }

  // ------------------------------------------------ 多选与当前曲
  {
    final v = movePicksNextView<String>(
        const ['A', 'B', 'C', 'D'], 0, const ['D', 'B'], sameStr);
    check('multi.keepGivenOrder', viewIs(v, ['A', 'D', 'B', 'C'], 0));
  }
  {
    final v = movePicksNextView<String>(
        const ['A', 'B', 'C', 'D'], 2, const ['A', 'C', 'D'], sameStr);
    check('multi.skipCurrent', viewIs(v, ['B', 'C', 'A', 'D'], 1));
  }
  {
    final v = movePicksNextView<String>(
        const ['A', 'B', 'C'], 1, const ['Z', 'Z', 'Y'], sameStr);
    check('multi.dedupePicks', viewIs(v, ['A', 'B', 'Z', 'Y', 'C'], 1));
  }

  // ------------------------------------------------ 边界与不变式
  {
    final v = movePicksNextView<String>(
        const ['A', 'B'], 5, const ['Z'], sameStr);
    check('guard.currentOutOfRange', viewIs(v, ['A', 'B'], 5));
  }
  {
    final v = movePicksNextView<String>(
        const ['A', 'B'], -1, const ['Z'], sameStr);
    check('guard.currentNegative', viewIs(v, ['A', 'B'], -1));
  }
  {
    final v = movePicksNextView<String>(
        const ['A', 'B'], 0, const [], sameStr);
    check('guard.noPicks', viewIs(v, ['A', 'B'], 0));
  }
  {
    // 当前曲本身不能丢，且始终等于 items[index]。
    final v = movePicksNextView<String>(
        const ['A', 'B', 'C', 'D'], 3, const ['A', 'B'], sameStr);
    check('invariant.currentPreserved',
        v.index >= 0 && v.index < v.items.length && v.items[v.index] == 'D');
  }
  {
    // 抽走前面的歌后，当前曲下标必须左移：这是最容易错的一条。
    final v = movePicksNextView<int>(
        const [10, 20, 30, 40], 2, const [10], sameInt);
    check('index.shiftAfterRemovalBefore',
        v.items.join(',') == '20,30,10,40' && v.index == 1);
  }
  {
    // 纯函数不得修改入参。
    final src = ['A', 'B', 'C'];
    movePicksNextView<String>(src, 0, const ['C'], sameStr);
    check('pure.inputUntouched', src.join(',') == 'A,B,C');
  }

  stdout.writeln('PASS_TOTAL=$_pass FAIL=$_fail');
  if (_fail > 0) exitCode = 1;
}