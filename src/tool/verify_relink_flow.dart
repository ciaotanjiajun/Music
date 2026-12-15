/// 批量重新定位**流程编排**自检（纯 Dart）：`dart run tool/verify_relink_flow.dart`。
///
/// 这里不碰磁盘、不弹窗、不认识播放器：`RelinkFlow` 的五个外部动作全是注入的假函数，
/// 所以能逐条断言**顺序与闸门**——「没选到文件就别弹确认」「没确认就别落库」
/// 「落库拿到的就是用户刚看过的那份配对」。这些约束以前只存在于页面代码的 if 里，
/// 而页面测不了（红线 65），等于没有证据。
library;

import 'dart:io';

import 'package:music/src/library/local_playlist.dart';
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
          '已重新定位 1 首，1 首被跳过（会与歌单里已有条目重复）');

  final undo = appliedPairsOf(const RelinkResult(
    outcome: RelinkOutcome.applied,
    pairs: {'a': 'b', 'c': 'd'},
    fixed: ['a'],
  ));
  check('撤销只用真的改成功的那几条',
      undo.length == 1 && undo['a'] == 'b', '$undo');

  // ------------------------------------------------------ 提示规格（续55）
  check('没选到文件：连提示都不弹',
      relinkToastFor(const RelinkResult(outcome: RelinkOutcome.pickedNothing)) ==
          null);
  check('取消：不弹',
      relinkToastFor(const RelinkResult(outcome: RelinkOutcome.cancelled)) ==
          null);
  final noMatchToast =
      relinkToastFor(const RelinkResult(outcome: RelinkOutcome.noMatch));
  check('对不上：弹、无动作、3 秒',
      noMatchToast != null &&
          noMatchToast.message.startsWith('没对上：') &&
          noMatchToast.actionLabel == null &&
          noMatchToast.seconds == 3);
  final fullToast = relinkToastFor(const RelinkResult(
    outcome: RelinkOutcome.applied,
    pairs: {'a': 'b', 'c': 'd'},
    fixed: ['a', 'c'],
  ));
  check('全部成功：带撤销、8 秒',
      fullToast != null &&
          fullToast.actionLabel == '撤销' &&
          fullToast.seconds == 8 &&
          fullToast.message == '已重新定位 2 首');
  final partToast = relinkToastFor(const RelinkResult(
    outcome: RelinkOutcome.applied,
    pairs: {'a': 'b', 'c': 'd'},
    fixed: ['a'],
  ));
  check('部分成功：撤销仍在，文案带跳过数',
      partToast != null &&
          partToast.actionLabel == '撤销' &&
          partToast.message.contains('1 首被跳过'));
  final noneToast = relinkToastFor(const RelinkResult(
    outcome: RelinkOutcome.applied,
    pairs: {'a': 'b', 'c': 'd'},
    fixed: [],
  ));
  check('一条都没改成：不给撤销，明说没改',
      noneToast != null &&
          noneToast.actionLabel == null &&
          noneToast.message.startsWith('没改成：'));

  stdout.writeln(_fail == 0 ? '\nALL DONE' : '\n$_fail CHECK(S) FAILED');
  if (_fail != 0) exitCode = 1;
}