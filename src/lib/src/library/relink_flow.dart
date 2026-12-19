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

  /// 这个平台不支持一次选多个文件（`PlatformShell.hasNativeFileDialog` 为假）。
  ///
  /// 续57：以前是页面里单独弹一句 SnackBar——在清单（modal bottom sheet）里
  /// 看不见，现在收进结局里，由清单内提示条统一显示。
  unsupported,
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
      return '没对上：选中的文件名和失效条目不匹配 | 同名多份或扩展名不同时需逐条指定';
    case RelinkOutcome.unsupported:
      return '这个平台暂不支持一次选多个文件，请逐条重新定位';
    case RelinkOutcome.applied:
      if (r.fixed.isEmpty) {
        return '没改成：这些条目都会与歌单里已有条目重复';
      }
      return r.skipped == 0
          ? '已重新定位 ${r.fixed.length} 首'
          : '已重新定位 ${r.fixed.length} 首，${r.skipped} 首被跳过 | 会与歌单里已有条目重复';
  }
}

/// 单条重新定位的结局（续57）。
///
/// 清单要靠它区分「用户取消（什么都别说）」与「落库被拒（要明说没改动）」——
/// 以前 `_relinkOne` 只回 bool，这两种在界面看来一模一样。
enum SingleRelinkOutcome {
  /// 用户没选文件 / 取消了选择框。
  pickedNothing,

  /// 落库被拒：新路径已经指向歌单里另一条（`replaceTrackPath` 的拒绝规则）。
  rejected,

  /// 已改：`newPath` 是新位置。
  applied,
}

class SingleRelinkResult {
  const SingleRelinkResult(this.outcome, {this.newPath});

  final SingleRelinkOutcome outcome;

  /// 只在 [SingleRelinkOutcome.applied] 时有值。
  final String? newPath;
}

/// 清单内一条提示的规格（续57，由续55 的 `RelinkToast` 升级而来）。
///
/// 为什么不再走 SnackBar：清单是 `showModalBottomSheet` 弹出来的，Scaffold 的
/// SnackBar 画在 sheet **下面**被挡住——续54/55 的「撤销」在清单里根本点不到，
/// 失败文案（没对上 / 没改动）用户也看不见。提示必须画在清单自己顶部。
class RelinkNotice {
  const RelinkNotice(this.message, {this.canUndo = false, this.seconds = 0});

  final String message;

  /// 是否带「撤销」按钮。
  final bool canUndo;

  /// 被动提示自动收起的秒数；0 = 常驻。
  ///
  /// 可撤销的提示一律常驻（不催用户按）：在清单里它不挡任何操作，
  /// 「8 秒来不及看清 N 首再找按钮」的问题也就不存在了。
  final int seconds;
}

/// 批量结局 → 清单内提示规格；null 表示**什么都不提示**（没选文件、取消）。
///
/// 只有「真的改成功了至少一条」才给「撤销」——给 0 条弹一个撤销按钮，
/// 点下去只会撤不到东西，比不弹更让人怀疑数据被动了。
RelinkNotice? relinkNoticeFor(RelinkResult r) {
  switch (r.outcome) {
    case RelinkOutcome.pickedNothing:
    case RelinkOutcome.cancelled:
      return null;
    case RelinkOutcome.noMatch:
    case RelinkOutcome.unsupported:
      return RelinkNotice(relinkOutcomeMessage(r), seconds: 4);
    case RelinkOutcome.applied:
      final applied = r.fixed.length;
      if (applied == 0) {
        return RelinkNotice(relinkOutcomeMessage(r), seconds: 4);
      }
      return RelinkNotice(relinkOutcomeMessage(r), canUndo: true);
  }
}

/// 单条结局 → 清单内提示规格；null 表示不提示（没选文件 / 取消）。
RelinkNotice? singleRelinkNoticeFor(SingleRelinkResult r) {
  switch (r.outcome) {
    case SingleRelinkOutcome.pickedNothing:
      return null;
    case SingleRelinkOutcome.rejected:
      return const RelinkNotice('没改动：这个路径已经指向歌单里的另一条', seconds: 4);
    case SingleRelinkOutcome.applied:
      return const RelinkNotice('已重新定位 1 首', canUndo: true);
  }
}

/// 「撤销」点完之后 → 清单内提示规格（续57）。
///
/// 撤回 0 条必须明说没撤成（与续54 的文案口径一致），不能把失败写成成功。
RelinkNotice undoRelinkNoticeFor(List<String> restored) => restored.isEmpty
    ? const RelinkNotice('没撤回：这些条目已经不在新位置上了', seconds: 4)
    : RelinkNotice('已撤销 ${restored.length} 首，恢复原路径', seconds: 4);

/// 清理成功 → 清单内提示规格（续59）。
///
/// 移掉了至少一条：可撤销（常驻）；确认了却一条都没移掉（返回空表）→ 4 秒
/// 被动提示，不给一个点下去只会撤不到东西的「撤销」。
RelinkNotice cleanNoticeFor(int removed) => removed > 0
    ? RelinkNotice('已清掉 $removed 首', canUndo: true)
    : const RelinkNotice('没有条目被移除', seconds: 4);

/// 「撤销清理」点完之后 → 清单内提示规格（续59）。
///
/// 恢复 0 条必须明说没撤成（口径同 [undoRelinkNoticeFor]）：常见原因是这些条目
/// 已经被重新加回歌单里了，此时不回填、也不该写「已恢复」。
RelinkNotice undoCleanNoticeFor(List<String> restored) => restored.isEmpty
    ? const RelinkNotice('没撤回：这些条目已经回到歌单里了', seconds: 4)
    : RelinkNotice('已撤销清理，恢复 ${restored.length} 首', seconds: 4);

/// 歌单页「从歌单移除」（单条 / 多选）成功 → SnackBar 提示规格（续60）。
///
/// 与清单里的清理分开写：清单那条常驻在清单顶部（`seconds == 0`），这里是
/// 页面级 SnackBar，停留时长由 [snackSecondsFor] 换算。移掉了至少一条才给
/// 「撤销」；一条都没移掉（返回空表）→ 4 秒被动提示，不给空撤销按钮。
RelinkNotice removeNoticeFor(int removed) => removed > 0
    ? RelinkNotice('已移除 $removed 首', canUndo: true)
    : const RelinkNotice('没有条目被移除', seconds: 4);

/// 「撤销移除」点完之后 → 提示规格（续60）。
///
/// 恢复 0 条必须明说没撤成（口径同 [undoRelinkNoticeFor]）：常见原因是这些
/// 条目已经被重新加回歌单里了，此时不改歌单、也不该写「已恢复」。
RelinkNotice undoRemoveNoticeFor(List<String> restored) => restored.isEmpty
    ? const RelinkNotice('没撤回：这些条目已经不在歌单里了', seconds: 4)
    : RelinkNotice('已撤销移除，恢复 ${restored.length} 首', seconds: 4);

/// 页面级 SnackBar 的停留秒数（续60）。
///
/// [RelinkNotice.seconds] == 0 是给清单内常驻提示条用的（「不催用户按」），
/// SnackBar 不能常驻：可撤销的给 [undoSeconds]（与续54 的 8 秒同口径），
/// 被动提示给 `notice.seconds`，缺省回落 [passiveSeconds]（同续57 的 4 秒）。
int snackSecondsFor(
  RelinkNotice notice, {
  int undoSeconds = 8,
  int passiveSeconds = 4,
}) {
  if (notice.canUndo) return undoSeconds;
  return notice.seconds > 0 ? notice.seconds : passiveSeconds;
}

/// 歌单页排序（拖拽 / 上移 / 下移）成功 → SnackBar 提示规格（续61）。
///
/// 排序没有「条数」可报，只说「已调整顺序」；`canUndo` 让 [snackSecondsFor]
/// 给足 8 秒让用户点得到「撤销」。
RelinkNotice reorderNoticeFor() =>
    const RelinkNotice('已调整顺序', canUndo: true);

/// 「撤销排序」点完之后 → 提示规格（续61）。
///
/// [restored] false 说明排序之后歌单里的歌又变了（同一批条目对不上），数据层
/// 拒绝整表覆盖——此时必须明说没撤成，不能假装恢复了原顺序。
RelinkNotice undoReorderNoticeFor(bool restored) => restored
    ? const RelinkNotice('已撤销排序，恢复原来的顺序', seconds: 4)
    : const RelinkNotice('没撤回：歌单里的歌已经变了', seconds: 4);

/// 删除歌单成功 → SnackBar 提示规格（续62）。
///
/// 文案沿用原来那句「已删除「name」· 磁盘文件没动」——磁盘上的音频从来不归
/// 歌单管，删歌单只是删掉这份路径清单；现在多给一个「撤销」（SnackBar 8 秒）。
RelinkNotice deletePlaylistNoticeFor(String name) =>
    RelinkNotice('已删除「$name」 | 磁盘文件没动', canUndo: true);

/// 「撤销删除歌单」点完之后 → 提示规格（续62）。
///
/// 恢复成功报歌单名（让用户确认回来的是哪一张）；[restored] false 说明列表里
/// 已经有同 id 的歌单（多半是已经撤回过一次），明说没撤成、不假装成功。
RelinkNotice undoDeletePlaylistNoticeFor(bool restored, String name) => restored
    ? RelinkNotice('已恢复歌单「$name」', seconds: 4)
    : const RelinkNotice('没撤回：这张歌单已经在列表里了', seconds: 4);

/// 歌单改名成功 → SnackBar 提示规格（续63）。
///
/// 文案沿用原来自动飘过的那句「已重命名为「name」」，现在多给一个「撤销」
/// （可撤销 → SnackBar 8 秒）。
RelinkNotice renameNoticeFor(String name) =>
    RelinkNotice('已重命名为「$name」', canUndo: true);

/// 「撤销改名」点完之后 → 提示规格（续63）。
///
/// 恢复成功报原名（让用户确认改回去的是哪个名字）；[restored] false 说明
/// 歌单不在或名字之后又被改过，明说没撤成、不假装成功。
RelinkNotice undoRenameNoticeFor(bool restored, String oldName) => restored
    ? RelinkNotice('已恢复原名「$oldName」', seconds: 4)
    : const RelinkNotice('没撤回：歌单的名字又改过了', seconds: 4);

/// 把歌加进已有歌单成功 → SnackBar 提示规格（续64）。
///
/// 两个入口（歌单页多选「加入其他歌单」、曲目「⋯」菜单「添加到歌单…」）统一口径：
/// [added] > 0 → 「已加入 N 首到「name」」+（有跳过的）「，M 首已在里面」，可撤销
/// 常驻（SnackBar 8 秒）；一条都没新增 → 「「name」里已经有这些歌」4 秒无撤销——
/// 什么都没改，不该给一个点了也没用的「撤销」。
RelinkNotice addTracksNoticeFor(int added, String name, {int skipped = 0}) =>
    added > 0
        ? RelinkNotice(
            '已加入 $added 首到「$name」${skipped > 0 ? '，$skipped 首已在里面' : ''}',
            canUndo: true)
        : RelinkNotice('「$name」里已经有这些歌', seconds: 4);

/// 「撤销添加」点完之后 → 提示规格（续64）。
///
/// [removed] 是真的从目标歌单移出的路径（仍留在歌单里的那些）；空表 = 一条都
/// 没移出（比如添加后已经被用户手动移除，或歌单已不在），明说没撤成、不假装成功。
RelinkNotice undoAddTracksNoticeFor(List<String> removed) => removed.isEmpty
    ? const RelinkNotice('没撤回：这些歌已经不在歌单里了', seconds: 4)
    : RelinkNotice('已撤销添加，移出 ${removed.length} 首', seconds: 4);

/// 新建歌单（并加入）成功 → SnackBar 提示规格（续65）。
///
/// 两个入口（曲目「⋯」菜单「新建歌单并添加」、歌单页多选「加入其他歌单…」→
/// 「新建歌单…」）统一口径：有歌一起加进去 →「已新建「name」· N 首」（沿用
/// 曲目菜单原来那句），空歌单 →「已新建「name」」。可撤销（SnackBar 8 秒）——
/// 「撤销」= 把刚建好的整张歌单删掉（前提是建完没再动过，见 [undoCreatedPlaylist]）。
RelinkNotice createPlaylistNoticeFor(String name, int count) => RelinkNotice(
    count > 0 ? '已新建「$name」 | $count 首' : '已新建「$name」',
    canUndo: true);

/// 「撤销新建」点完之后 → SnackBar 提示规格（续65）。
///
/// 真删掉了才说「已撤销新建，歌单已删掉」；歌单后来被改过 → 明说没撤回、
/// 不替用户删掉后续改动；已经不在了 → 明说没撤回。均 4 秒无撤销。
RelinkNotice undoCreatePlaylistNoticeFor(CreateUndoOutcome outcome) {
  switch (outcome) {
    case CreateUndoOutcome.undone:
      return const RelinkNotice('已撤销新建，歌单已删掉', seconds: 4);
    case CreateUndoOutcome.changed:
      return const RelinkNotice('没撤回：这张歌单后来改过了', seconds: 4);
    case CreateUndoOutcome.missing:
      return const RelinkNotice('没撤回：这张歌单已经不在了', seconds: 4);
  }
}

/// 撤销成功后把失效行按**原位置**回填（续57）。
///
/// 不能直接追加到末尾：歌单里的顺序是用户排过的，一条「本来在第 2 行」的
/// 失效条目被修好又撤销后必须回到第 2 行，而不是掉到结尾让用户重新找。
/// 以 `originalOrder`（弹清单那一刻的原始顺序）为准过滤：当前还在的 + 这次撤回来的。
/// `restored` 里若有原清单没有的路径（不该发生），按传入顺序补在末尾，不能丢。
List<String> restoreMissingRows({
  required List<String> originalOrder,
  required List<String> current,
  required List<String> restored,
}) {
  final keep = current.toSet();
  final back = restored.toSet();
  final orig = originalOrder.toSet();
  final out = <String>[
    for (final p in originalOrder)
      if (keep.contains(p) || back.contains(p)) p,
  ];
  for (final p in restored) {
    if (!orig.contains(p)) out.add(p);
  }
  return out;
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