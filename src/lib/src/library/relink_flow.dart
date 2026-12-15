/// 批量重新定位的**流程编排**（续53 从歌单页抽出，纯 Dart、不依赖 Flutter）。
///
/// 这条链路有四步：选文件 → 按文件名配对 → 用户确认 → 落库。以前四步全写在
/// `local_playlist_page.dart` 的一个方法里，而那个页面 import 播放器与平台插件，
/// widget test 一碰就拖进在线侧（红线 65），于是「没配上就不该弹确认」「没确认就
/// 绝不能落库」这类顺序约束**从来没有被自动验证过**。
///
/// 这里把外部动作全部做成注入的函数：
/// - [pick]：选文件（真机是 `pickFiles`，测试里是假函数，能断言初始目录）；
/// - [sizeOf]：量新文件大小（页面层用 `File.lengthSync`，读不到返回 0）；
/// - [snapshotOf]：取旧基线（页面层查歌单快照）；
/// - [confirm]：应用前确认（真机弹对话框，测试里直接给 true/false）；
/// - [apply]：落库（真机是 `relinkTracks`，测试里记录收到什么）。
///
/// 这样测试不碰磁盘、不弹窗、不认识播放器，却能把**调用顺序与闸门**钉死。
library;

import 'local_playlist.dart';

/// 一条待确认的重定位（给预览对话框用的数据，不含任何 UI）。
class RelinkPreviewItem {
  const RelinkPreviewItem({
    required this.oldPath,
    required this.newPath,
    required this.newSizeBytes,
    this.snapshot,
  });

  final String oldPath;
  final String newPath;

  /// 新文件字节数；0 表示读不到（界面写「读不到大小」，不假装知道）。
  final int newSizeBytes;

  /// 加入歌单时（或首次补记时）留下的基线；没有就只显示新位置。
  final TrackSnapshot? snapshot;
}

/// 结局。页面据此决定 toast 文案；测试据此断言「哪一步停住了」。
enum RelinkOutcome {
  /// 用户没选文件 / 取消了选择框。
  pickedNothing,

  /// 选中的文件名和失效条目对不上（同名多份、扩展名不同）。
  noMatch,

  /// 预览弹出来了，用户点了取消 / 关掉。
  cancelled,

  /// 已调用落库（`fixed` 里是真正改掉的旧路径，可能少于配对数）。
  applied,
}

class RelinkResult {
  const RelinkResult({
    required this.outcome,
    this.pairs = const <String, String>{},
    this.fixed = const <String>[],
  });

  final RelinkOutcome outcome;
  final Map<String, String> pairs;
  final List<String> fixed;

  /// 配对成功但落库被拒的条数（例如新路径已指向歌单里另一条）。
  int get skipped => pairs.length - fixed.length;
}

/// 结局 → 给用户看的一句话（续54）。
///
/// 文案集中在流程层，页面不再各写一份：单条与批量、有跳过与没跳过，措辞必须一致，
/// 否则用户看到的数量与实际落库对不上时无法判断哪句是真的。空串表示「不提示」。
String relinkOutcomeMessage(RelinkResult r) {
  switch (r.outcome) {
    case RelinkOutcome.pickedNothing:
    case RelinkOutcome.cancelled:
      return '';
    case RelinkOutcome.noMatch:
      return '没对上：选中的文件名和失效条目不匹配（同名多份或扩展名不同时需逐条指定）';
    case RelinkOutcome.applied:
      if (r.fixed.isEmpty) {
        return '没改成：这些条目都会与歌单里已有条目重复';
      }
      return r.skipped == 0
          ? '已重新定位 ${r.fixed.length} 首'
          : '已重新定位 ${r.fixed.length} 首，${r.skipped} 首被跳过（会与歌单里已有条目重复）';
  }
}

/// 一条提示的完整规格（续55）：文案 + 可选动作 + 停留秒数。
///
/// 抽出来的理由是「什么时候给撤销、给多久」以前散在页面里，页面测不了（红线 65），
/// 等于「跳过 0 条也弹撤销」「取消也弹一句」这类错没有任何东西拦。现在规格是纯函数，
/// 页面只负责照着画。
class RelinkToast {
  const RelinkToast(this.message, {this.actionLabel, this.seconds = 3});

  final String message;

  /// null = 不给动作按钮。
  final String? actionLabel;

  /// 停留秒数。带动作时给 8 秒：批量改完要看清「N 首」和目录，3 秒来不及按。
  final int seconds;
}

/// 结局 → 提示规格；null 表示**什么都不弹**（没选文件、取消）。
///
/// 只有「真的改成功了至少一条」才给「撤销」——给 0 条弹一个撤销按钮，
/// 点下去只会撤不到东西，比不弹更让人怀疑数据被动了。
RelinkToast? relinkToastFor(RelinkResult r) {
  switch (r.outcome) {
    case RelinkOutcome.pickedNothing:
    case RelinkOutcome.cancelled:
      return null;
    case RelinkOutcome.noMatch:
      return RelinkToast(relinkOutcomeMessage(r));
    case RelinkOutcome.applied:
      final applied = r.fixed.length;
      if (applied == 0) return RelinkToast(relinkOutcomeMessage(r));
      return RelinkToast(relinkOutcomeMessage(r), actionLabel: '撤销', seconds: 8);
  }
}

/// 只挑**真正改成功**的那些配对，供「撤销」用（旧 → 新）。
///
/// 不能直接把 `pairs` 交给撤销：里面有被拒绝的条目，反向撤回会把没动过的路径改坏。
Map<String, String> appliedPairsOf(RelinkResult r) => <String, String>{
      for (final old in r.fixed)
        if (r.pairs.containsKey(old)) old: r.pairs[old]!,
    };

class RelinkFlow {
  const RelinkFlow({
    required this.pick,
    required this.sizeOf,
    required this.snapshotOf,
    required this.confirm,
    required this.apply,
  });

  /// 选文件；参数是建议的初始目录（失效条目的原目录），可为 null。
  final Future<List<String>> Function(String? initialDir) pick;

  /// 量新文件字节数；读不到返回 0。
  final int Function(String newPath) sizeOf;

  /// 取旧路径的基线。
  final TrackSnapshot? Function(String oldPath) snapshotOf;

  /// 应用前确认；返回 true 才继续落库。
  final Future<bool> Function(List<RelinkPreviewItem> items) confirm;

  /// 落库；返回真正改掉的旧路径。
  final Future<List<String>> Function(Map<String, String> pairs) apply;

  /// 跑完整条流程。
  ///
  /// 顺序不变量（测试逐条守着）：
  /// 1. 没有候选文件 → 停，**不弹确认、不落库**；
  /// 2. 没有无歧义配对 → 停，**不弹确认、不落库**；
  /// 3. 预览里的每一条都必须带齐「原路径 / 新路径 / 新大小 / 基线」；
  /// 4. 用户没确认 → 停，**不落库**；
  /// 5. 只有确认之后才调用 [apply]，且传进去的就是预览过的那份 pairs。
  Future<RelinkResult> run({
    required List<String> missing,
    required List<String> existing,
  }) async {
    final picked = await pick(
      missing.isEmpty ? null : playlistParentDir(missing.first),
    );
    if (picked.isEmpty) {
      return const RelinkResult(outcome: RelinkOutcome.pickedNothing);
    }

    final pairs = matchRelinkTargets(missing, picked, existing: existing);
    if (pairs.isEmpty) {
      return const RelinkResult(outcome: RelinkOutcome.noMatch);
    }

    final items = <RelinkPreviewItem>[
      for (final e in pairs.entries)
        RelinkPreviewItem(
          oldPath: e.key,
          newPath: e.value,
          newSizeBytes: sizeOf(e.value),
          snapshot: snapshotOf(e.key),
        ),
    ];
    final ok = await confirm(items);
    if (!ok) {
      return RelinkResult(outcome: RelinkOutcome.cancelled, pairs: pairs);
    }

    final fixed = await apply(pairs);
    return RelinkResult(
      outcome: RelinkOutcome.applied,
      pairs: pairs,
      fixed: fixed,
    );
  }
}