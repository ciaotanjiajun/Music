/// 播放队列下标算术自检（纯 Dart，`dart run tool/verify_queue.dart`）。
///
/// 这段算术出错不会让声音停，只会让**高亮的那一行和真正在响的歌不是同一首**——
/// 最难被用户描述、也最难复现的一类缺陷。所以边界一条条摆出来：
/// 删当前 / 删前面 / 删后面 / 删最后一首 / 删到只剩一首 / 拖到首尾 / 拖到自己身上。
library;

import 'dart:io';

import 'package:music/src/library/queue_append.dart';
import 'package:music/src/library/queue_clear.dart';
import 'package:music/src/library/queue_order.dart';
import 'package:music/src/library/queue_trim.dart';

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
  check(
      'view.remove.items', removed.items.join() == 'BCD', removed.items.join());
  check('view.remove.index', removed.index == 0, '${removed.index}');
  check('view.remove.originalUntouched', q.join() == 'ABCD', q.join());

  final gone = removeQueueView<String>(['X'], 0, 0);
  check('view.remove.lastOne', gone.items.isEmpty && gone.index == -1,
      '${gone.index}');

  final noop = moveQueueView<String>(q, 1, 0, 9);
  check('view.move.badTargetNoop', identical(noop.items, q) && noop.index == 1);
  final empty = moveQueueView<String>(const [], -1, 0, 0);
  check('view.move.empty', empty.items.isEmpty && empty.index == -1);
  check('view.remove.empty',
      removeQueueView<String>(const [], -1, 0).index == -1);

  // ------------------------------------------------ 串联：拖两次再删一首
  var view =
      moveQueueView<String>(const ['A', 'B', 'C', 'D'], 2, 2, 0); // C 拖到最前
  check('chain.afterMove', view.items.join() == 'CABD' && view.index == 0,
      '${view.items.join()}/${view.index}');
  view = moveQueueView<String>(view.items, view.index, 3, 1); // D 拖到 C 后面
  check('chain.afterMove2', view.items.join() == 'CDAB' && view.index == 0,
      '${view.items.join()}/${view.index}');
  view = removeQueueView<String>(view.items, view.index, 2); // 删 C 后面的 A
  check('chain.afterRemove', view.items.join() == 'CDB' && view.index == 0,
      '${view.items.join()}/${view.index}');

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

  final fromEmpty =
      appendQueueView<String>(const [], -1, ['B', 'A', 'B'], sameStr);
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

  final firstChain =
      appendQueueView<String>(['A', 'B'], 1, ['Z', 'A', 'C'], sameStr);
  final secondChain = appendQueueView<String>(
      firstChain.items, firstChain.index, ['D', 'B'], sameStr);
  check('append.chain.order', secondChain.items.join() == 'ABZCD',
      secondChain.items.join());
  check(
      'append.chain.indexKept', secondChain.index == 1, '${secondChain.index}');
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
  check('notice.many', queueAppendNotice(added: 2) == '已添加到播放队列 | 2 首');
  check('notice.manySkipped',
      queueAppendNotice(added: 2, skipped: 1) == '已添加到播放队列 | 2 首，1 首已在队列中');
  check('notice.oneSkipped',
      queueAppendNotice(added: 1, skipped: 2) == '已添加到播放队列，2 首已在队列中');
  check('notice.startedOne',
      queueAppendNotice(added: 1, started: true) == '已加入播放队列并开始播放');
  check(
      'notice.startedManySkipped',
      queueAppendNotice(added: 3, skipped: 1, started: true) ==
          '已加入播放队列并开始播放 | 3 首，1 首已在队列中');

  // ------------------------------------------------ 清空队列撤销（续88）
  final noneSnap = captureQueueClear<String>(const [], -1);
  check('clear.capture.emptyNull', noneSnap == null);

  final qc = <String>['A', 'B', 'C', 'D'];
  final snap = captureQueueClear<String>(qc, 2)!;
  check('clear.capture.itemsCopy', snap.items.join() == 'ABCD',
      snap.items.join());
  check('clear.capture.notSameList', !identical(snap.items, qc));
  check('clear.capture.indexKept', snap.index == 2, '${snap.index}');
  var snapIsUnmodifiable = false;
  try {
    snap.items.add('X');
  } on UnsupportedError {
    snapIsUnmodifiable = true;
  }
  check('clear.capture.unmodifiable', snapIsUnmodifiable);
  qc.add('E');
  check('clear.capture.immuneToOriginalMutation', snap.items.join() == 'ABCD',
      snap.items.join());
  check(
      'clear.capture.indexZero', captureQueueClear<String>(qc, 0)!.index == 0);
  check('clear.capture.indexLast',
      captureQueueClear<String>(qc, qc.length - 1)!.index == qc.length - 1);
  check('clear.capture.negIndexClamps',
      captureQueueClear<String>(qc, -5)!.index == 0);
  check('clear.capture.largeIndexClamps',
      captureQueueClear<String>(qc, 99)!.index == qc.length - 1);

  final currentEmpty = <String>[];
  final nullRestore = restoreClearedQueueView<String>(null, currentEmpty, -1);
  check(
      'clear.restore.nullSnapshotBlocked',
      !nullRestore.restored &&
          identical(nullRestore.items, currentEmpty) &&
          nullRestore.index == -1 &&
          nullRestore.message == '没有可恢复的播放队列',
      nullRestore.message);

  const emptySnap = QueueClearSnapshot<String>(items: [], index: 0);
  final emptyRestore =
      restoreClearedQueueView<String>(emptySnap, currentEmpty, -1);
  check(
      'clear.restore.emptySnapshotBlocked',
      !emptyRestore.restored &&
          identical(emptyRestore.items, currentEmpty) &&
          emptyRestore.message == '没有可恢复的播放队列');

  final addedAfterClear = <String>['X', 'Y'];
  final blocked = restoreClearedQueueView<String>(snap, addedAfterClear, 1);
  check(
      'clear.restore.blockedWhenQueueNotEmpty',
      !blocked.restored &&
          identical(blocked.items, addedAfterClear) &&
          blocked.index == 1 &&
          addedAfterClear.join() == 'XY',
      '${blocked.items.join()}/${blocked.index}');
  check('clear.restore.blockedMessage', blocked.message == '队列已有内容，未撤销清空',
      blocked.message);

  final restored = restoreClearedQueueView<String>(snap, const [], -1);
  check('clear.restore.successFlag', restored.restored);
  check('clear.restore.orderKept', restored.items.join() == 'ABCD',
      restored.items.join());
  check('clear.restore.indexKept', restored.index == 2, '${restored.index}');
  check('clear.restore.message', restored.message == '已恢复播放队列 | 4 首',
      restored.message);
  restored.items.add('Z');
  check('clear.restore.newListNotSnapshot', snap.items.join() == 'ABCD',
      snap.items.join());

  const negSnap = QueueClearSnapshot<String>(items: ['A', 'B'], index: -3);
  final negRestore = restoreClearedQueueView<String>(negSnap, const [], -1);
  check('clear.restore.negIndexClamps',
      negRestore.restored && negRestore.index == 0, '${negRestore.index}');
  const bigSnap = QueueClearSnapshot<String>(items: ['A', 'B'], index: 9);
  final bigRestore = restoreClearedQueueView<String>(bigSnap, const [], -1);
  check('clear.restore.bigIndexClamps',
      bigRestore.restored && bigRestore.index == 1, '${bigRestore.index}');

  // 真实流程：快照 → 清空 → 恢复 → 再改原队列不污染快照。
  final live = <String>['第一首', '第二首', '第三首'];
  final liveSnap = captureQueueClear<String>(live, 1)!;
  live.clear();
  final liveRestore = restoreClearedQueueView<String>(liveSnap, live, -1);
  check(
      'clear.flow.emptyThenRestore',
      live.isEmpty &&
          liveRestore.restored &&
          liveRestore.items.join() == '第一首第二首第三首',
      liveRestore.items.join());
  live.addAll(liveRestore.items);
  live.add('新歌');
  final againBlocked = restoreClearedQueueView<String>(liveSnap, live, 0);
  check(
      'clear.flow.newQueueProtected',
      !againBlocked.restored &&
          identical(againBlocked.items, live) &&
          live.length == 4);
  final secondRestore = restoreClearedQueueView<String>(liveSnap, const [], -1);
  check('clear.flow.snapshotReusable',
      secondRestore.restored && secondRestore.items.join() == '第一首第二首第三首');

  // 提示文案。
  check('clear.notice.zero', queueClearedNotice(0) == '已清空播放队列 | 0 首');
  check('clear.notice.one', queueClearedNotice(1) == '已清空播放队列 | 1 首');
  check('clear.notice.many', queueClearedNotice(8) == '已清空播放队列 | 8 首');
  check('clear.notice.neg', queueClearedNotice(-2) == '已清空播放队列 | 0 首');
  check('restore.notice.zero', queueRestoredNotice(0) == '已恢复播放队列 | 0 首');
  check('restore.notice.three', queueRestoredNotice(3) == '已恢复播放队列 | 3 首');
  check('restore.notice.neg', queueRestoredNotice(-1) == '已恢复播放队列 | 0 首');

  // ------------------------------------------------ 清除已播（续89）
  final emptyTrimSource = <String>[];
  final emptyTrim = trimPlayedQueueView<String>(emptyTrimSource, -1);
  check(
      'trim.empty.noop',
      !emptyTrim.changed &&
          identical(emptyTrim.items, emptyTrimSource) &&
          emptyTrim.index == -1 &&
          emptyTrim.removed == 0);
  final trimQ = <String>['A', 'B', 'C', 'D', 'E'];
  final atZero = trimPlayedQueueView<String>(trimQ, 0);
  check(
      'trim.atZero.noop',
      !atZero.changed &&
          identical(atZero.items, trimQ) &&
          atZero.index == 0 &&
          atZero.removed == 0);
  final negCur = trimPlayedQueueView<String>(trimQ, -2);
  check(
      'trim.negCurrent.noop',
      !negCur.changed &&
          identical(negCur.items, trimQ) &&
          negCur.index == -2 &&
          negCur.removed == 0);
  final overCur = trimPlayedQueueView<String>(trimQ, 9);
  check(
      'trim.overCurrent.noop',
      !overCur.changed &&
          identical(overCur.items, trimQ) &&
          overCur.index == 9 &&
          overCur.removed == 0);
  final atEnd = trimPlayedQueueView<String>(trimQ, trimQ.length);
  check('trim.atLength.noop',
      !atEnd.changed && identical(atEnd.items, trimQ) && atEnd.removed == 0);

  final trimOne = trimPlayedQueueView<String>(trimQ, 1);
  check('trim.one.items', trimOne.items.join() == 'BCDE', trimOne.items.join());
  check('trim.one.indexResets', trimOne.index == 0, '${trimOne.index}');
  check('trim.one.removedCount', trimOne.removed == 1, '${trimOne.removed}');
  check('trim.one.changed', trimOne.changed);
  check('trim.one.originalUntouched', trimQ.join() == 'ABCDE', trimQ.join());
  check('trim.one.newList', !identical(trimOne.items, trimQ));

  final trimMid = trimPlayedQueueView<String>(trimQ, 3);
  check('trim.mid.items', trimMid.items.join() == 'DE', trimMid.items.join());
  check('trim.mid.index', trimMid.index == 0);
  check('trim.mid.removed', trimMid.removed == 3, '${trimMid.removed}');

  final trimLast = trimPlayedQueueView<String>(trimQ, 4);
  check('trim.last.keepsCurrentOnly', trimLast.items.join() == 'E');
  check('trim.last.removed', trimLast.removed == 4, '${trimLast.removed}');
  check('trim.last.index', trimLast.index == 0);

  final trimSingle = trimPlayedQueueView<String>(['Solo'], 0);
  check(
      'trim.single.atZero.noop',
      !trimSingle.changed &&
          identical(trimSingle.items.first, 'Solo') &&
          trimSingle.removed == 0);

  trimOne.items.add('Z');
  check('trim.resultMutationDoesNotLeak',
      trimQ.join() == 'ABCDE' && trimMid.items.join() == 'DE', trimQ.join());

  // 连续两次：剪过一次后当前在队首，再剪必须原地不动。
  final firstTrim = trimPlayedQueueView<String>(trimQ, 2);
  final secondTrim =
      trimPlayedQueueView<String>(firstTrim.items, firstTrim.index);
  check(
      'trim.chain.secondNoop',
      !secondTrim.changed &&
          identical(secondTrim.items, firstTrim.items) &&
          secondTrim.index == 0 &&
          secondTrim.removed == 0);
  check(
      'trim.chain.remaining',
      firstTrim.items.join() == 'CDE' && secondTrim.items.join() == 'CDE',
      secondTrim.items.join());

  // 真实流程：清除已播后当前下标重置，后续顺序原样保留。
  final liveQueue = <String>['已播1', '已播2', '正在播', '待播1', '待播2'];
  var liveIndex = 2;
  var removedTotal = 0;
  var blockedNotice = false;
  while (true) {
    final step = trimPlayedQueueView<String>(liveQueue, liveIndex);
    if (!step.changed) {
      blockedNotice = step.removed == 0 && step.index == 0;
      break;
    }
    removedTotal += step.removed;
    liveQueue
      ..clear()
      ..addAll(step.items);
    liveIndex = step.index;
  }
  check('trim.flow.totalRemoved', removedTotal == 2, '$removedTotal');
  check(
      'trim.flow.currentStaysFirst',
      liveIndex == 0 && liveQueue.first == '正在播',
      '$liveIndex/${liveQueue.first}');
  check('trim.flow.upcomingKept', liveQueue.join() == '正在播待播1待播2',
      liveQueue.join());
  check('trim.flow.secondPassNoop', blockedNotice);

  check('trim.notice.zero', queueTrimmedNotice(0) == '已清除 0 首已播曲目');
  check('trim.notice.one', queueTrimmedNotice(1) == '已清除 1 首已播曲目');
  check('trim.notice.many', queueTrimmedNotice(12) == '已清除 12 首已播曲目');
  check('trim.notice.neg', queueTrimmedNotice(-4) == '已清除 0 首已播曲目');

  stdout.writeln(
      _fail == 0 ? '\nALL DONE  PASS=$_pass' : '\n$_fail CHECK(S) FAILED');
  if (_fail != 0) exitCode = 1;
}
