/// 播放队列下标算术自检（纯 Dart，`dart run tool/verify_queue.dart`）。
///
/// 这段算术出错不会让声音停，只会让**高亮的那一行和真正在响的歌不是同一首**——
/// 最难被用户描述、也最难复现的一类缺陷。所以边界一条条摆出来：
/// 删当前 / 删前面 / 删后面 / 删最后一首 / 删到只剩一首 / 拖到首尾 / 拖到自己身上。
library;

import 'dart:io';

import 'package:music/src/library/queue_append.dart';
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

  // ------------------------------------------------ 追加到队列末尾（续87）
  bool sameStr(String a, String b) => a == b;
  final qa = <String>['A', 'B'];
  final tail = appendQueueView<String>(qa, 1, ['C', 'D'], sameStr);
  check('append.tail.order', tail.items.join() == 'ABCD', tail.items.join());
  check('append.tail.indexKept', tail.index == 1, '${tail.index}');
  check('append.tail.counts', tail.added == 2 && tail.skipped == 0,
      'added=${tail.added} skipped=${tail.skipped}');
  check('append.tail.changed', tail.changed);
  check('append.tail.originalUntouched', qa.join() == 'AB', qa.join());

  final skipExisting = appendQueueView<String>(qa, 1, ['B', 'C'], sameStr);
  check(
      'append.skipExisting',
      skipExisting.items.join() == 'ABC' &&
          skipExisting.added == 1 &&
          skipExisting.skipped == 1,
      '${skipExisting.items.join()}/${skipExisting.added}/${skipExisting.skipped}');

  final skipInner = appendQueueView<String>(['A'], 0, ['B', 'B', 'C'], sameStr);
  check(
      'append.skipInnerDup',
      skipInner.items.join() == 'ABC' &&
          skipInner.added == 2 &&
          skipInner.skipped == 1,
      '${skipInner.items.join()}/${skipInner.added}/${skipInner.skipped}');

  final allThere = appendQueueView<String>(qa, 1, ['A', 'B'], sameStr);
  check('append.allThere.sameRef', identical(allThere.items, qa));
  check(
      'append.allThere.counts',
      !allThere.changed &&
          allThere.added == 0 &&
          allThere.skipped == 2 &&
          allThere.index == 1,
      '${allThere.added}/${allThere.skipped}/${allThere.index}');

  final fromEmpty = appendQueueView<String>(const [], -1, ['B', 'A', 'B'], sameStr);
  check('append.emptyQueue.order', fromEmpty.items.join() == 'BA',
      fromEmpty.items.join());
  check(
      'append.emptyQueue.indexZero',
      fromEmpty.index == 0 && fromEmpty.added == 2 && fromEmpty.skipped == 1,
      '${fromEmpty.index}/${fromEmpty.added}/${fromEmpty.skipped}');

  final emptyPicks = appendQueueView<String>(const [], -1, const [], sameStr);
  check(
      'append.emptyPicks.emptyQueue',
      emptyPicks.items.isEmpty &&
          emptyPicks.index == -1 &&
          !emptyPicks.changed &&
          emptyPicks.skipped == 0);

  final noPicks = appendQueueView<String>(qa, 0, const [], sameStr);
  check(
      'append.emptyPicks.sameRef',
      identical(noPicks.items, qa) &&
          noPicks.index == 0 &&
          noPicks.skipped == 0);

  final folded = appendQueueView<String>(
      ['a'], 0, ['A', 'b'], (a, b) => a.toLowerCase() == b.toLowerCase());
  check(
      'append.usesSame',
      folded.items.join() == 'ab' && folded.added == 1 && folded.skipped == 1,
      '${folded.items.join()}/${folded.added}/${folded.skipped}');

  final firstChain = appendQueueView<String>(['A', 'B'], 1, ['Z', 'A', 'C'], sameStr);
  final secondChain = appendQueueView<String>(
      firstChain.items, firstChain.index, ['D', 'B'], sameStr);
  check('append.chain.order', secondChain.items.join() == 'ABZCD',
      secondChain.items.join());
  check('append.chain.indexKept', secondChain.index == 1, '${secondChain.index}');
  check(
      'append.picksOrderKept',
      appendQueueView<String>(const [], -1, ['Z', 'A', 'M'], sameStr)
              .items
              .join() ==
          'ZAM');
  final sameOnlyEmpty =
      appendQueueView<String>(const [], -1, ['X', 'X', 'X'], sameStr);
  check(
      'append.emptyQueue.allDupPicks',
      sameOnlyEmpty.items.join() == 'X' &&
          sameOnlyEmpty.added == 1 &&
          sameOnlyEmpty.skipped == 2,
      '${sameOnlyEmpty.added}/${sameOnlyEmpty.skipped}');

  // 提示文案（两个入口共用，不各自拼一套）
  check('notice.none', queueAppendNotice(added: 0, skipped: 2) == '已在播放队列中');
  check('notice.one', queueAppendNotice(added: 1) == '已添加到播放队列');
  check('notice.many', queueAppendNotice(added: 2) == '已添加到播放队列（2 首）');
  check(
      'notice.manySkipped',
      queueAppendNotice(added: 2, skipped: 1) ==
          '已添加到播放队列（2 首），1 首已在队列中');
  check(
      'notice.oneSkipped',
      queueAppendNotice(added: 1, skipped: 2) == '已添加到播放队列，2 首已在队列中');
  check(
      'notice.startedOne',
      queueAppendNotice(added: 1, started: true) == '已加入播放队列并开始播放');
  check(
      'notice.startedManySkipped',
      queueAppendNotice(added: 3, skipped: 1, started: true) ==
          '已加入播放队列并开始播放（3 首），1 首已在队列中');

  stdout.writeln(_fail == 0 ? '\nALL DONE  PASS=$_pass' : '\n$_fail CHECK(S) FAILED');
  if (_fail != 0) exitCode = 1;
}
