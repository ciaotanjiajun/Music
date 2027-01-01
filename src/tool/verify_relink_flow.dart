/// 批量重新定位**流程编排**自检（纯 Dart）：`dart run tool/verify_relink_flow.dart`。
///
/// 这里不碰磁盘、不弹窗、不认识播放器：`RelinkFlow` 的五个外部动作全是注入的假函数，
/// 所以能逐条断言**顺序与闸门**——「没选到文件就别弹确认」「没确认就别落库」
/// 「落库拿到的就是用户刚看过的那份配对」。这些约束以前只存在于页面代码的 if 里，
/// 而页面测不了（红线 65），等于没有证据。
library;

import 'dart:io';

import 'package:music/src/library/local_playlist.dart';
import 'package:music/src/services/rust_core.dart';
import 'package:music/src/library/relink_flow.dart';

int _fail = 0;

void check(String name, bool ok, [String extra = '']) {
  if (ok) {
    stdout.writeln('PASS  $name${extra.isEmpty ? '' : '  ($extra)'}');
  } else {
    _fail++;
    stdout.writeln('FAIL  $name${extra.isEmpty ? '' : '  ($extra)'}');
  }
}

/// 记录每次外部动作收到了什么。
class Rec {
  String? pickDir;
  int pickCalls = 0;
  List<RelinkPreviewItem>? confirmed;
  int confirmCalls = 0;
  Map<String, String>? applied;
  int applyCalls = 0;
  final List<String> sizedPaths = <String>[];
  final List<String> snapshotPaths = <String>[];
  final List<String> order = <String>[];
}

RelinkFlow flowWith(
  Rec rec, {
  List<String> pickResult = const <String>[],
  bool confirmResult = true,
  List<String>? fixed,
  int Function(String)? sizeOf,
  TrackSnapshot? Function(String)? snapshotOf,
}) {
  return RelinkFlow(
    pick: (dir) async {
      rec.pickCalls++;
      rec.pickDir = dir;
      return pickResult;
    },
    sizeOf: (path) {
      rec.sizedPaths.add(path);
      return sizeOf == null ? 1000 : sizeOf(path);
    },
    snapshotOf: (path) {
      rec.snapshotPaths.add(path);
      return snapshotOf?.call(path);
    },
    confirm: (items) async {
      rec.confirmCalls++;
      rec.order.add('confirm');
      rec.confirmed = items;
      return confirmResult;
    },
    apply: (pairs) async {
      rec.applyCalls++;
      rec.order.add('apply');
      rec.applied = pairs;
      return fixed ?? pairs.values.toList();
    },
  );
}

Future<void> main() async {
  RustCore.ensureCoreAvailable();
  const oldA = r'D:\Old\专辑甲\01 第一首.flac';
  const oldB = r'D:\Old\专辑甲\02 第二首.flac';
  const newA = r'E:\New\专辑甲\01 第一首.flac';
  const newB = r'E:\New\专辑甲\02 第二首.flac';

  // ---------------------------------------------------------- 选文件
  var rec = Rec();
  var r = await flowWith(rec).run(missing: [oldA, oldB], existing: [oldA, oldB]);
  check('选文件拿到失效条目所在目录',
      rec.pickDir == r'D:\Old\专辑甲', '${rec.pickDir}');
  check('没选到文件就停在第一步', r.outcome == RelinkOutcome.pickedNothing);
  check('没选到文件不弹确认', rec.confirmCalls == 0);
  check('没选到文件不落库', rec.applyCalls == 0);

  rec = Rec();
  r = await flowWith(rec).run(missing: const [], existing: const []);
  check('失效清单为空时初始目录为 null', rec.pickDir == null);

  // ---------------------------------------------------------- 配对失败
  rec = Rec();
  r = await flowWith(rec, pickResult: [r'F:\Other\不相干.mp3'])
      .run(missing: [oldA], existing: [oldA]);
  check('文件名对不上 → noMatch', r.outcome == RelinkOutcome.noMatch);
  check('对不上不弹确认', rec.confirmCalls == 0);
  check('对不上不落库', rec.applyCalls == 0);

  rec = Rec();
  r = await flowWith(rec, pickResult: [r'E:\New\专辑甲\01 第一首.mp3'])
      .run(missing: [oldA], existing: [oldA]);
  check('扩展名不同 → noMatch', r.outcome == RelinkOutcome.noMatch);

  rec = Rec();
  r = await flowWith(rec, pickResult: [oldA]).run(missing: [oldA], existing: [oldA]);
  check('新路径已在歌单里 → noMatch', r.outcome == RelinkOutcome.noMatch);

  // ---------------------------------------------------------- 预览内容
  rec = Rec();
  r = await flowWith(
    rec,
    pickResult: [newA, newB],
    sizeOf: (p) => p == newA ? 111 : 222,
    snapshotOf: (p) => p == oldA
        ? const TrackSnapshot(sizeBytes: 100, durationMs: 2000, title: '一')
        : null,
  ).run(missing: [oldA, oldB], existing: [oldA, oldB]);
  check('配对成功会弹确认', rec.confirmCalls == 1);
  final items = rec.confirmed ?? const <RelinkPreviewItem>[];
  check('预览条数等于配对数', items.length == 2, '${items.length}');
  check('预览带原路径与目标路径',
      items[0].oldPath == oldA && items[0].newPath == newA);
  check('预览带新文件大小', items[0].newSizeBytes == 111 && items[1].newSizeBytes == 222);
  check('预览带旧基线（没有则为 null）',
      items[0].snapshot?.sizeBytes == 100 && items[1].snapshot == null);
  check('量大小量的是新路径',
      rec.sizedPaths.contains(newA) && rec.sizedPaths.contains(newB));
  check('取基线取的是旧路径',
      rec.snapshotPaths.contains(oldA) && rec.snapshotPaths.contains(oldB));
  check('预览顺序与失效清单一致', items[0].oldPath == oldA && items[1].oldPath == oldB);
  check('落库发生在确认之后',
      rec.order.indexOf('confirm') >= 0 &&
          rec.order.indexOf('apply') > rec.order.indexOf('confirm'));

  // ---------------------------------------------------------- 取消
  rec = Rec();
  r = await flowWith(
    rec,
    pickResult: [newA],
    confirmResult: false,
  ).run(missing: [oldA], existing: [oldA]);
  check('用户取消 → cancelled', r.outcome == RelinkOutcome.cancelled);
  check('取消后不落库', rec.applyCalls == 0);
  check('取消也带回配对（便于说明没改动）', r.pairs.length == 1);

  // ---------------------------------------------------------- 落库
  rec = Rec();
  r = await flowWith(rec, pickResult: [newA, newB], fixed: [oldA])
      .run(missing: [oldA, oldB], existing: [oldA, oldB]);
  check('确认后 outcome 是 applied', r.outcome == RelinkOutcome.applied);
  check('落库拿到的就是预览过的那份配对',
      rec.applied != null &&
          rec.applied!.length == 2 &&
          rec.applied![oldA] == newA &&
          rec.applied![oldB] == newB);
  check('落库只调一次', rec.applyCalls == 1);
  check('fixed 原样带回', r.fixed.length == 1 && r.fixed.first == oldA);
  check('skipped = 配对 - 修好', r.skipped == 1, '${r.skipped}');

  // 同一个 flow 连续跑两次：不共享状态，闸门仍然生效。
  rec = Rec();
  final flow = flowWith(rec, pickResult: [newA]);
  await flow.run(missing: [oldA], existing: [oldA]);
  await flow.run(missing: [oldA], existing: [oldA]);
  check('同一 flow 跑两次各自独立', rec.confirmCalls == 2 && rec.applyCalls == 2);

  // ---------------------------------------------------------- 结局文案（续54）
  check('没选到文件不提示',
      relinkOutcomeMessage(
              const RelinkResult(outcome: RelinkOutcome.pickedNothing)) ==
          '');
  check('取消不提示',
      relinkOutcomeMessage(
              const RelinkResult(outcome: RelinkOutcome.cancelled)) ==
          '');
  check('对不上有一句明确的提示',
      relinkOutcomeMessage(const RelinkResult(outcome: RelinkOutcome.noMatch))
          .startsWith('没对上：'));
  check('全部成功：只说数量',
      relinkOutcomeMessage(const RelinkResult(
              outcome: RelinkOutcome.applied,
              pairs: {'a': 'b', 'c': 'd'},
              fixed: ['a', 'c'])) ==
          '已重新定位 2 首');
  check('有跳过：把被跳过的条数写清楚',
      relinkOutcomeMessage(const RelinkResult(
              outcome: RelinkOutcome.applied,
              pairs: {'a': 'b', 'c': 'd'},
              fixed: ['a'])) ==
          '已重新定位 1 首，1 首被跳过 | 会与歌单里已有条目重复');

  final undo = appliedPairsOf(const RelinkResult(
    outcome: RelinkOutcome.applied,
    pairs: {'a': 'b', 'c': 'd'},
    fixed: ['a'],
  ));
  check('撤销只用真的改成功的那几条',
      undo.length == 1 && undo['a'] == 'b', '$undo');

  // -------------------------------------- 清单内提示规格（续55 起，续57 改为 RelinkNotice）
  check('批量 | 没选到文件：不提示',
      relinkNoticeFor(const RelinkResult(outcome: RelinkOutcome.pickedNothing)) ==
          null);
  check('批量 | 取消：不提示',
      relinkNoticeFor(const RelinkResult(outcome: RelinkOutcome.cancelled)) ==
          null);
  final noMatchNotice =
      relinkNoticeFor(const RelinkResult(outcome: RelinkOutcome.noMatch));
  check('批量 | 对不上：被动提示、4 秒、无撤销',
      noMatchNotice != null &&
          noMatchNotice.message.startsWith('没对上：') &&
          !noMatchNotice.canUndo &&
          noMatchNotice.seconds == 4);
  final unsupportedNotice =
      relinkNoticeFor(const RelinkResult(outcome: RelinkOutcome.unsupported));
  check('批量 | 平台不支持多选：明说原因、无撤销',
      unsupportedNotice != null &&
          unsupportedNotice.message == '这个平台暂不支持一次选多个文件，请逐条重新定位' &&
          !unsupportedNotice.canUndo &&
          unsupportedNotice.seconds == 4);
  final fullNotice = relinkNoticeFor(const RelinkResult(
    outcome: RelinkOutcome.applied,
    pairs: {'a': 'b', 'c': 'd'},
    fixed: ['a', 'c'],
  ));
  check('批量 | 全部成功：带撤销、常驻（不自动收起）',
      fullNotice != null &&
          fullNotice.canUndo &&
          fullNotice.seconds == 0 &&
          fullNotice.message == '已重新定位 2 首');
  final partNotice = relinkNoticeFor(const RelinkResult(
    outcome: RelinkOutcome.applied,
    pairs: {'a': 'b', 'c': 'd'},
    fixed: ['a'],
  ));
  check('批量 | 部分成功：撤销仍在，文案带跳过数',
      partNotice != null &&
          partNotice.canUndo &&
          partNotice.message.contains('1 首被跳过'));
  final noneNotice = relinkNoticeFor(const RelinkResult(
    outcome: RelinkOutcome.applied,
    pairs: {'a': 'b', 'c': 'd'},
    fixed: [],
  ));
  check('批量 | 一条都没改成：不给撤销，明说没改',
      noneNotice != null &&
          !noneNotice.canUndo &&
          noneNotice.message.startsWith('没改成：') &&
          noneNotice.seconds == 4);

  // -------------------------------------- 单条结局（续57）
  check('单条 | 没选文件：不提示',
      singleRelinkNoticeFor(
              const SingleRelinkResult(SingleRelinkOutcome.pickedNothing)) ==
          null);
  final rejectedNotice = singleRelinkNoticeFor(
      const SingleRelinkResult(SingleRelinkOutcome.rejected));
  check('单条 | 被拒：明说没改动、被动提示、无撤销',
      rejectedNotice != null &&
          rejectedNotice.message == '没改动：这个路径已经指向歌单里的另一条' &&
          !rejectedNotice.canUndo &&
          rejectedNotice.seconds == 4);
  final singleApplied = singleRelinkNoticeFor(const SingleRelinkResult(
      SingleRelinkOutcome.applied,
      newPath: r'E:\New\01.flac'));
  check('单条 | 成功：给撤销、常驻、文案是「已重新定位 1 首」',
      singleApplied != null &&
          singleApplied.canUndo &&
          singleApplied.seconds == 0 &&
          singleApplied.message == '已重新定位 1 首');

  // -------------------------------------- 撤销之后的提示（续57）
  final undoNone = undoRelinkNoticeFor(const <String>[]);
  check('撤销 | 一条都没撤回来：明说没撤成',
      undoNone.message == '没撤回：这些条目已经不在新位置上了' &&
          !undoNone.canUndo &&
          undoNone.seconds == 4);
  final undoTwo = undoRelinkNoticeFor(const ['a', 'b']);
  check('撤销 | 撤回来两条：报条数、不再带撤销',
      undoTwo.message == '已撤销 2 首，恢复原路径' &&
          !undoTwo.canUndo &&
          undoTwo.seconds == 4);

  // -------------------------------------- 清理与撤销清理的提示（续59）
  final cleanTwo = cleanNoticeFor(2);
  check('清理 | 清掉两条：给撤销、常驻、文案「已清掉 2 首」',
      cleanTwo.message == '已清掉 2 首' && cleanTwo.canUndo && cleanTwo.seconds == 0);
  final cleanNone = cleanNoticeFor(0);
  check('清理 | 确认了却没移掉：被动提示「没有条目被移除」、无撤销',
      cleanNone.message == '没有条目被移除' &&
          !cleanNone.canUndo &&
          cleanNone.seconds == 4);
  final undoCleanNone = undoCleanNoticeFor(const <String>[]);
  check('撤销清理 | 一条都没恢复：明说没撤成',
      undoCleanNone.message == '没撤回：这些条目已经回到歌单里了' &&
          !undoCleanNone.canUndo &&
          undoCleanNone.seconds == 4);
  final undoCleanTwo = undoCleanNoticeFor(const ['a', 'b']);
  check('撤销清理 | 恢复两条：报条数、不再带撤销',
      undoCleanTwo.message == '已撤销清理，恢复 2 首' &&
          !undoCleanTwo.canUndo &&
          undoCleanTwo.seconds == 4);

  // -------------------------------------- 撤销后按原位置回填（续57）
  const o1 = r'D:\旧\1.flac';
  const o2 = r'D:\旧\2.flac';
  const o3 = r'D:\旧\3.flac';
  final backMid = restoreMissingRows(
      originalOrder: const [o1, o2, o3], current: const [o2], restored: const [o1]);
  check('回填 | 中间那条回到原位置（不是追加到末尾）',
      backMid.length == 2 && backMid[0] == o1 && backMid[1] == o2, '$backMid');
  final backTail = restoreMissingRows(
      originalOrder: const [o1, o2, o3], current: const [o2], restored: const [o3]);
  check('回填 | 末尾那条回到末尾',
      backTail.length == 2 && backTail[0] == o2 && backTail[1] == o3, '$backTail');
  final backAll = restoreMissingRows(
      originalOrder: const [o1, o2, o3],
      current: const [],
      restored: const [o1, o3]);
  check('回填 | 清单清空后也能按原序放回',
      backAll.length == 2 && backAll[0] == o1 && backAll[1] == o3, '$backAll');
  final backFront = restoreMissingRows(
      originalOrder: const [o1, o2, o3],
      current: const [o2, o3],
      restored: const [o1]);
  check('回填 | 其余行顺序不变',
      backFront.length == 3 &&
          backFront[0] == o1 &&
          backFront[1] == o2 &&
          backFront[2] == o3,
      '$backFront');
  final backExtra = restoreMissingRows(
      originalOrder: const [o1, o2],
      current: const [o2],
      restored: const [o1, r'Z:\不在原清单.flac']);
  check('回填 | 原清单里没有的路径补在末尾不丢',
      backExtra.length == 3 &&
          backExtra[0] == o1 &&
          backExtra[1] == o2 &&
          backExtra[2] == r'Z:\不在原清单.flac',
      '$backExtra');
  final backNone = restoreMissingRows(
      originalOrder: const [o1, o2, o3],
      current: const [o2, o3],
      restored: const []);
  check('回填 | 一条没撤回来时清单原样不动',
      backNone.length == 2 && backNone[0] == o2 && backNone[1] == o3,
      '$backNone');

  // -------------------------------------- 移除与撤销移除的提示（续60）
  final rmTwo = removeNoticeFor(2);
  check('移除 | 移走两条：给撤销、常驻、文案「已移除 2 首」',
      rmTwo.message == '已移除 2 首' && rmTwo.canUndo && rmTwo.seconds == 0);
  final rmNone = removeNoticeFor(0);
  check('移除 | 一条都没移掉：被动提示「没有条目被移除」、无撤销',
      rmNone.message == '没有条目被移除' &&
          !rmNone.canUndo &&
          rmNone.seconds == 4);
  final undoRmNone = undoRemoveNoticeFor(const <String>[]);
  check('撤销移除 | 一条都没恢复：明说没撤成',
      undoRmNone.message == '没撤回：这些条目已经不在歌单里了' &&
          !undoRmNone.canUndo &&
          undoRmNone.seconds == 4);
  final undoRmTwo = undoRemoveNoticeFor(const ['a', 'b']);
  check('撤销移除 | 恢复两条：报条数、不再带撤销',
      undoRmTwo.message == '已撤销移除，恢复 2 首' &&
          !undoRmTwo.canUndo &&
          undoRmTwo.seconds == 4);
  check('SnackBar 时长 | 可撤销 8 秒（seconds==0 不能常驻）',
      snackSecondsFor(rmTwo) == 8);
  check('SnackBar 时长 | 被动提示按自身秒数', snackSecondsFor(rmNone) == 4);
  check('SnackBar 时长 | 被动且没写秒数回落 4 秒',
      snackSecondsFor(const RelinkNotice('x')) == 4);
  check('SnackBar 时长 | 被动写了 3 秒就 3 秒',
      snackSecondsFor(const RelinkNotice('x', seconds: 3)) == 3);

  // -------------------------------------- 排序与撤销排序的提示（续61）
  final rd = reorderNoticeFor();
  check('排序 | 给撤销、常驻、文案「已调整顺序」',
      rd.message == '已调整顺序' && rd.canUndo && rd.seconds == 0);
  check('排序 | SnackBar 时长 8 秒', snackSecondsFor(rd) == 8);
  final undoRdOk = undoReorderNoticeFor(true);
  check('撤销排序 | 恢复成功：报「已撤销排序，恢复原来的顺序」、4 秒无撤销',
      undoRdOk.message == '已撤销排序，恢复原来的顺序' &&
          !undoRdOk.canUndo &&
          undoRdOk.seconds == 4);
  final undoRdNo = undoReorderNoticeFor(false);
  check('撤销排序 | 歌变了没撤成：明说没撤回、4 秒无撤销',
      undoRdNo.message == '没撤回：歌单里的歌已经变了' &&
          !undoRdNo.canUndo &&
          undoRdNo.seconds == 4);

  // -------------------------------------- 删除与撤销删除歌单的提示（续62）
  final delN = deletePlaylistNoticeFor('夜跑');
  check('删除歌单 | 给撤销、常驻、文案保留「已删除「夜跑」 | 磁盘文件没动」',
      delN.message == '已删除「夜跑」 | 磁盘文件没动' &&
          delN.canUndo &&
          delN.seconds == 0);
  check('删除歌单 | SnackBar 时长 8 秒', snackSecondsFor(delN) == 8);
  final undoDelOk = undoDeletePlaylistNoticeFor(true, '夜跑');
  check('撤销删除 | 恢复成功：报歌单名、4 秒无撤销',
      undoDelOk.message == '已恢复歌单「夜跑」' &&
          !undoDelOk.canUndo &&
          undoDelOk.seconds == 4);
  final undoDelNo = undoDeletePlaylistNoticeFor(false, '夜跑');
  check('撤销删除 | 已在列表里没撤成：明说没撤回、4 秒',
      undoDelNo.message == '没撤回：这张歌单已经在列表里了' &&
          !undoDelNo.canUndo &&
          undoDelNo.seconds == 4);

  // -------------------------------------- 改名与撤销改名的提示（续63）
  final rn = renameNoticeFor('夜跑');
  check('改名 | 给撤销、常驻、文案「已重命名为「夜跑」」',
      rn.message == '已重命名为「夜跑」' && rn.canUndo && rn.seconds == 0);
  check('改名 | SnackBar 时长 8 秒', snackSecondsFor(rn) == 8);
  final undoRnOk = undoRenameNoticeFor(true, '旧名');
  check('撤销改名 | 成功：报回原名、4 秒无撤销',
      undoRnOk.message == '已恢复原名「旧名」' &&
          !undoRnOk.canUndo &&
          undoRnOk.seconds == 4);
  final undoRnNo = undoRenameNoticeFor(false, '旧名');
  check('撤销改名 | 又改过名没撤成：明说没撤回、4 秒',
      undoRnNo.message == '没撤回：歌单的名字又改过了' &&
          !undoRnNo.canUndo &&
          undoRnNo.seconds == 4);

  // -------------------------------------- 加入歌单与撤销添加的提示（续64）
  final addN = addTracksNoticeFor(3, '夜跑');
  check('加歌 | 给撤销、常驻、文案「已加入 3 首到「夜跑」」',
      addN.message == '已加入 3 首到「夜跑」' && addN.canUndo && addN.seconds == 0);
  final addSkip = addTracksNoticeFor(2, '夜跑', skipped: 1);
  check('加歌 | 有跳过的会补「1 首已在里面」，仍可撤销',
      addSkip.message == '已加入 2 首到「夜跑」，1 首已在里面' && addSkip.canUndo);
  check('加歌 | SnackBar 时长 8 秒', snackSecondsFor(addN) == 8);
  final addZero = addTracksNoticeFor(0, '夜跑');
  check('加歌 | 一条没新增：明说已经在里面、4 秒无撤销',
      addZero.message == '「夜跑」里已经有这些歌' &&
          !addZero.canUndo &&
          addZero.seconds == 4);
  final undoAddOk = undoAddTracksNoticeFor(['b.mp3', 'c.mp3']);
  check('撤销添加 | 移出 2 首：报数、4 秒无撤销',
      undoAddOk.message == '已撤销添加，移出 2 首' &&
          !undoAddOk.canUndo &&
          undoAddOk.seconds == 4);
  final undoAddNo = undoAddTracksNoticeFor(const []);
  check('撤销添加 | 一条没移出：明说没撤回、4 秒',
      undoAddNo.message == '没撤回：这些歌已经不在歌单里了' &&
          !undoAddNo.canUndo &&
          undoAddNo.seconds == 4);

  // -------------------------------------- 新建歌单与撤销新建的提示（续65）
  final crN = createPlaylistNoticeFor('夜跑', 3);
  check('新建歌单 | 给撤销、常驻、文案「已新建「夜跑」 | 3 首」',
      crN.message == '已新建「夜跑」 | 3 首' && crN.canUndo && crN.seconds == 0);
  final crZero = createPlaylistNoticeFor('夜跑', 0);
  check('新建空歌单 | 不报首数、仍可撤销',
      crZero.message == '已新建「夜跑」' && crZero.canUndo);
  check('新建歌单 | SnackBar 时长 8 秒', snackSecondsFor(crN) == 8);
  final undoCrOk = undoCreatePlaylistNoticeFor(CreateUndoOutcome.undone);
  check('撤销新建 | 真删掉：报「已撤销新建，歌单已删掉」、4 秒无撤销',
      undoCrOk.message == '已撤销新建，歌单已删掉' &&
          !undoCrOk.canUndo &&
          undoCrOk.seconds == 4);
  final undoCrChanged =
      undoCreatePlaylistNoticeFor(CreateUndoOutcome.changed);
  check('撤销新建 | 后来改过：明说没撤回、4 秒',
      undoCrChanged.message == '没撤回：这张歌单后来改过了' &&
          !undoCrChanged.canUndo &&
          undoCrChanged.seconds == 4);
  final undoCrMissing =
      undoCreatePlaylistNoticeFor(CreateUndoOutcome.missing);
  check('撤销新建 | 已经不在了：明说没撤回、4 秒',
      undoCrMissing.message == '没撤回：这张歌单已经不在了' &&
          !undoCrMissing.canUndo &&
          undoCrMissing.seconds == 4);

  stdout.writeln(_fail == 0 ? '\nALL DONE' : '\n$_fail CHECK(S) FAILED');
  if (_fail != 0) exitCode = 1;
}