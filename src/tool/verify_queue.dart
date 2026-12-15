/// 播放队列下标算术自检（纯 Dart，`dart run tool/verify_queue.dart`）。
///
/// 这段算术出错不会让声音停，只会让**高亮的那一行和真正在响的歌不是同一首**——
/// 最难被用户描述、也最难复现的一类缺陷。所以边界一条条摆出来：
/// 删当前 / 删前面 / 删后面 / 删最后一首 / 删到只剩一首 / 拖到首尾 / 拖到自己身上。
library;

import 'dart:io';

import 'package:music/src/library/queue_order.dart';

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
  // ------------------------------------------------ 移除
  // n=3, cur=0, 删第 0 首（当前）：原地接住下一首。
  check('remove.current.isNext', indexAfterRemove(0, 0, 3) == 0);
  // n=3, cur=2（末位）, 删第 2 首：落到新的末位 1。
  check('remove.current.lastClamps', indexAfterRemove(2, 2, 3) == 1);
  // 删前面：下标左移。
  check('remove.before', indexAfterRemove(1, 0, 3) == 0);
  check('remove.before.multi', indexAfterRemove(2, 0, 3) == 1);
  // 删后面：下标不动。
  check('remove.after', indexAfterRemove(0, 2, 3) == 0);
  check('remove.after.mid', indexAfterRemove(1, 2, 4) == 1);
  // 只剩一首再删：队列空了。
  check('remove.lastOne', indexAfterRemove(0, 0, 2) == 0);
  check('remove.toEmpty', indexAfterRemove(0, 0, 1) == -1);
  check('remove.emptyQueue', indexAfterRemove(-1, 0, 0) == -1);
  // 越界不了。
  check('remove.outOfRange', indexAfterRemove(1, 9, 3) == 1);
  check('remove.negAt', indexAfterRemove(1, -1, 3) == 1);
  // cur=-1（队列里没有当前曲）：给个合法起点。
  check('remove.noCurrent', indexAfterRemove(-1, 1, 3) == 0);

  // ------------------------------------------------ 重排
  check('move.sameNoop', indexAfterMove(1, 2, 2) == 1);
  // 把当前曲自己拖到别处：下标跟着歌走。
  check('move.current.toFront', indexAfterMove(2, 2, 0) == 0);
  check('move.current.toEnd', indexAfterMove(0, 0, 2) == 2);
  // 拖别人：在当前曲前面抽出/插入要分别抵消。
  check('move.otherForward', indexAfterMove(0, 2, 0) == 1);
  check('move.otherBackward', indexAfterMove(3, 1, 3) == 2);
  check('move.otherCrossBefore', indexAfterMove(1, 3, 0) == 2);
  // 拖到当前曲的前一位/后一位。
  check('move.pastCurrentBefore', indexAfterMove(2, 0, 2) == 1);
  check('move.pastCurrentAfter', indexAfterMove(1, 3, 1) == 2);
  // 越界由 moveQueueView 挡（纯下标函数不持有长度，不该假装知道）。
  check('move.negTo', indexAfterMove(1, 0, -1) == 1);
  check('move.negFrom', indexAfterMove(1, -1, 0) == 1);

  // ------------------------------------------------ 值版本（不改入参）
  final q = <String>['A', 'B', 'C', 'D'];
  final moved = moveQueueView<String>(q, 1, 3, 0);
  check('view.move.items', moved.items.join() == 'DABC', moved.items.join());
  check('view.move.index', moved.index == 2, '${moved.index}');
  check('view.move.originalUntouched', q.join() == 'ABCD', q.join());

  final removed = removeQueueView<String>(q, 1, 0);
  check('view.remove.items', removed.items.join() == 'BCD', removed.items.join());
  check('view.remove.index', removed.index == 0, '${removed.index}');
  check('view.remove.originalUntouched', q.join() == 'ABCD', q.join());

  final gone = removeQueueView<String>(['X'], 0, 0);
  check('view.remove.lastOne', gone.items.isEmpty && gone.index == -1,
      '${gone.index}');

  final noop = moveQueueView<String>(q, 1, 0, 9);
  check('view.move.badTargetNoop',
      identical(noop.items, q) && noop.index == 1);
  final empty = moveQueueView<String>(const [], -1, 0, 0);
  check('view.move.empty', empty.items.isEmpty && empty.index == -1);
  check('view.remove.empty', removeQueueView<String>(const [], -1, 0).index == -1);

  // ------------------------------------------------ 串联：拖两次再删一首
  var view = moveQueueView<String>(const ['A', 'B', 'C', 'D'], 2, 2, 0); // C 拖到最前
  check('chain.afterMove', view.items.join() == 'CABD' && view.index == 0,
      '${view.items.join()}/${view.index}');
  view = moveQueueView<String>(view.items, view.index, 3, 1); // D 拖到 C 后面
  check('chain.afterMove2', view.items.join() == 'CDAB' && view.index == 0,
      '${view.items.join()}/${view.index}');
  view = removeQueueView<String>(view.items, view.index, 2); // 删 C 后面的 A
  check('chain.afterRemove',
      view.items.join() == 'CDB' && view.index == 0, '${view.items.join()}/${view.index}');

  stdout.writeln(_fail == 0 ? '\nALL DONE  PASS=$_pass' : '\n$_fail CHECK(S) FAILED');
  if (_fail != 0) exitCode = 1;
}
