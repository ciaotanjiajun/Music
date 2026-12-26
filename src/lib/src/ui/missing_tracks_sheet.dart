/// 「N 首暂时找不到文件」的清单，带**重新定位**、**撤销回填**与**清理**三个出口。
///
/// 为什么需要它：歌单里的路径可以长期失效（外置盘没插、文件被移走、改了名），
/// 老的实现只在页头报个数，用户既看不见是哪几首，也既不能救也不能清——坏歌单
/// 会永远拖着这些影子条目。这里把「个数」变成「可逐条查看 + 逐条重新定位 +
/// 一次性清理」。
///
/// 只做呈现：数据由调用方给（`LocalPlaylistService.missingPathsOf`），动作通过
/// [onRelink] / [onRelinkMany] / [onUndo] / [onClean] 回传，所以这个文件不 import
/// 任何服务，`flutter test` 直接可测（红线 65）。重新定位成功后就地把那一行从
/// 清单里去掉，标题数量同步递减——用户能立刻看到「少了一条」。
///
/// 续57：**提示画在清单自己顶部，不再走 SnackBar**。清单是 `showModalBottomSheet`
/// 弹出来的，Scaffold 的 SnackBar 画在它下面被挡住——续54/55 的「撤销」与失败
/// 文案（没对上 / 没改动）用户根本看不见。现在：
/// - 成功（单条或批量）：顶部常驻「已重新定位 N 首 · 撤销」，点了就**按原位置回填**，
///   回填哪几行由 `onUndo` 返回的「真的撤回的旧路径」决定，不靠猜；
/// - 撤回 0 条：明说「没撤回…」，行不回填；
/// - 失败 / 没对上 / 平台不支持多选：顶部一条 4 秒后自动收起的提示（`RelinkNotice`）。
///
/// 续58：**批量与清理拿到的是清单此刻剩下的条目，而不是打开那一刻的快照**。
/// 清单开着的时候，单条修好 / 撤销回填都会改变 `_paths`；若外部动作还用初始
/// `paths`，会把已经不在歌单里的旧路径也送去配对（同名项还会把能配的挤成
/// 「同名多份都不配」），清理确认的数量也会和清单上写的对不上。
///
/// 续59：**清理也能撤销，且取消确认不再把清单关掉**。
/// - `onClean` 改为返回 `List<RemovedTrack>?`：`null` = 用户在确认框里点了取消
///   （清单原样留着、上一条提示也不动；以前是先把清单 pop 掉再问确认，点取消
///   清单就没了）；空表 = 确认了但一条都没移掉（「没有条目被移除」，4 秒收起）；
///   非空 = 已移走的条目（带原下标 + 快照），行消失、顶部常驻「已清掉 N 首 · 撤销」；
/// - 点「撤销」走 `onUndoClean` 把它们按**原位置**放回（行也按原位置回填）；
///   恢复 0 条明说「没撤回：…」不回填。
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'adaptive.dart';

import '../library/local_playlist.dart'
    show RemovedTrack, playlistFileName, playlistParentDir;
import '../library/relink_flow.dart';

/// 可撤销提示却没有可撤销配对时的兜底停留秒数（续58）。
///
/// `RelinkNotice` 里可撤销的一份 `seconds` 是 0（常驻）；真让它常驻就会永远
/// 占着一条没有按钮的提示条，所以这里按被动提示的 4 秒收起。
const int _kPassiveFallbackSeconds = 4;

/// 打开失效条目清单。
///
/// [onRelink] 返回单条结局：`applied` 会从清单里消失并给「撤销」；`rejected`
/// 原地提示没改动；`pickedNothing` 什么都不说。
/// [onRelinkMany] 入参是**清单此刻还剩的条目**（续58），返回批量结局（见
/// [RelinkResult]）。
/// [onUndo] 撤销最近一次成功的重新定位：入参是「旧 → 新」，返回**真的撤回并
/// 恢复原路径**的旧路径（按它逐行回填）。
/// [onClean] 入参是**清单此刻还剩的条目**（续58），由调用方负责二次确认与落库；
/// 返回 `null` = 取消（清单不关）、空表 = 确认了但没移掉、非空 = 已移走的条目（续59）。
/// [onUndoClean] 撤销清理：入参是清理时带回的条目，返回真的恢复回去的路径。
Future<void> showMissingTracksSheet(
  BuildContext context, {
  required List<String> paths,
  required Future<SingleRelinkResult> Function(String oldPath) onRelink,
  Future<RelinkResult> Function(List<String> missing)? onRelinkMany,
  Future<List<String>> Function(Map<String, String> oldToNew)? onUndo,
  required Future<List<RemovedTrack>?> Function(List<String> paths) onClean,
  Future<List<String>> Function(List<RemovedTrack> removed)? onUndoClean,
}) {
  return showAdaptiveSheet<void>(
    context: context,
    desktopScrollable: false,
    useSafeArea: true,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (_) => MissingTracksSheet(
      paths: paths,
      onRelink: onRelink,
      onRelinkMany: onRelinkMany,
      onUndo: onUndo,
      onClean: onClean,
      onUndoClean: onUndoClean,
    ),
  );
}

class MissingTracksSheet extends StatefulWidget {
  const MissingTracksSheet({
    super.key,
    required this.paths,
    required this.onRelink,
    this.onRelinkMany,
    this.onUndo,
    required this.onClean,
    this.onUndoClean,
  });

  /// 失效条目的**原始路径**（顺序与歌单一致；撤销回填以它为准）。
  final List<String> paths;

  final Future<SingleRelinkResult> Function(String oldPath) onRelink;

  /// 一次选一批文件、按文件名自动配对；返回结局（`fixed` 是真正修好的旧路径）。
  ///
  /// 入参是**清单此刻还剩下的条目**（续58）：打开清单后可能已经单条修好或撤销
  /// 回填过，还拿打开那一刻的快照会把已不在歌单里的旧路径也送去配对。
  final Future<RelinkResult> Function(List<String> missing)? onRelinkMany;

  /// 撤销最近一次成功的重新定位。返回真的撤回的旧路径（空表 = 一条都没撤回来）。
  final Future<List<String>> Function(Map<String, String> oldToNew)? onUndo;

  /// 清理：入参是**清单此刻还剩下的条目**（续58）。确认框里的数量与要删的
  /// 列表必须来自同一份列表，否则会出现「清单写清理 2 首、对话框说 3 首」。
  ///
  /// 返回值（续59）：`null` = 取消（清单原样不关）；空表 = 确认了但一条都没移掉；
  /// 非空 = 真的移走的条目（带原下标 + 快照，供撤销按原位置放回）。
  final Future<List<RemovedTrack>?> Function(List<String> paths) onClean;

  /// 撤销清理（续59）：入参是 [onClean] 带回的条目，返回真的恢复回去的路径。
  final Future<List<String>> Function(List<RemovedTrack> removed)? onUndoClean;

  @override
  State<MissingTracksSheet> createState() => _MissingTracksSheetState();
}

class _MissingTracksSheetState extends State<MissingTracksSheet> {
  late List<String> _paths = List<String>.from(widget.paths);

  /// 顶部提示条（续57）：最近一次操作的结果；null = 不显示。
  RelinkNotice? _notice;

  /// 这次可撤销的「旧 → 新」；只含真的改成功的条目（`appliedPairsOf`）。
  Map<String, String> _undoPairs = const <String, String>{};

  /// 这次可撤销的清理（续59）：`onClean` 带回的条目（原下标 + 快照）。
  List<RemovedTrack> _undoCleaned = const <RemovedTrack>[];

  Timer? _hideTimer;

  @override
  void dispose() {
    _hideTimer?.cancel();
    super.dispose();
  }

  /// 换一条提示（null = 收起）。可撤销的常驻，被动提示按 `seconds` 自动收起。
  ///
  /// `canUndo` 为真但手里没有任何可撤销的东西（配对或清理条目，不该发生）时并入
  /// 被动提示处理——给一个点下去什么都不做的「撤销」比不给更糟；续58 起还要按
  /// 兜底秒数收起，不能因为可撤销提示的 `seconds == 0` 就永远占着提示条。
  void _setNotice(
    RelinkNotice? notice, {
    Map<String, String> undoPairs = const {},
    List<RemovedTrack> undoCleaned = const [],
  }) {
    _hideTimer?.cancel();
    _hideTimer = null;
    final canUndo = notice != null &&
        notice.canUndo &&
        (undoPairs.isNotEmpty || undoCleaned.isNotEmpty);
    setState(() {
      _notice = notice;
      _undoPairs = canUndo ? undoPairs : const <String, String>{};
      _undoCleaned = canUndo ? undoCleaned : const <RemovedTrack>[];
    });
    if (notice != null && !canUndo) {
      final seconds =
          notice.seconds > 0 ? notice.seconds : _kPassiveFallbackSeconds;
      _hideTimer = Timer(Duration(seconds: seconds), () {
        if (!mounted) return;
        setState(() => _notice = null);
      });
    }
  }

  Future<void> _relink(String path) async {
    final r = await widget.onRelink(path);
    if (!mounted) return;
    final spec = singleRelinkNoticeFor(r);
    if (r.outcome == SingleRelinkOutcome.applied) {
      setState(() => _paths.remove(path));
      final newPath = r.newPath;
      _setNotice(
        spec,
        undoPairs: newPath == null ? const {} : {path: newPath},
      );
      return;
    }
    // 取消（pickedNothing）什么都不说，也不动上一条还挂着的提示。
    if (spec != null) _setNotice(spec);
  }

  Future<void> _relinkMany() async {
    final many = widget.onRelinkMany;
    if (many == null) return;
    // 续58：交出去的是**此刻**清单里还剩的条目（单条修好的已移除、撤销的已回填）。
    final r = await many(List<String>.unmodifiable(_paths));
    if (!mounted) return;
    final spec = relinkNoticeFor(r);
    if (r.outcome == RelinkOutcome.applied && r.fixed.isNotEmpty) {
      setState(() {
        for (final p in r.fixed) {
          _paths.remove(p);
        }
      });
    }
    if (spec != null) {
      _setNotice(spec, undoPairs: appliedPairsOf(r));
    }
  }

  /// 清理（续59）：先问调用方（它弹确认框、落库），拿到结果再动清单。
  ///
  /// - `null`（用户在确认框里点了取消）：清单原样留着，**不关、不提示**，上一条
  ///   还挂着的提示也不动；
  /// - 空表（确认了但一条都没移掉）：「没有条目被移除」，4 秒收起，不动行；
  /// - 非空：把移走的行删掉，顶部常驻「已清掉 N 首 | 撤销」。
  Future<void> _clean() async {
    final removed = await widget.onClean(List<String>.unmodifiable(_paths));
    if (!mounted) return;
    if (removed == null) return;
    if (removed.isEmpty) {
      _setNotice(cleanNoticeFor(0));
      return;
    }
    final gone = <String>{for (final r in removed) r.path.toLowerCase()};
    setState(() {
      _paths = [
        for (final p in _paths)
          if (!gone.contains(p.toLowerCase())) p,
      ];
    });
    _setNotice(cleanNoticeFor(removed.length), undoCleaned: removed);
  }

  /// 顶部提示条上的「撤销」：要么撤最近一次重新定位，要么撤最近一次清理。
  Future<void> _undo() async {
    if (_undoCleaned.isNotEmpty) return _undoClean();
    final pairs = _undoPairs;
    if (pairs.isEmpty) return;
    final restored = await widget.onUndo?.call(pairs) ?? const <String>[];
    if (!mounted) return;
    if (restored.isNotEmpty) {
      setState(() {
        _paths = restoreMissingRows(
          originalOrder: widget.paths,
          current: _paths,
          restored: restored,
        );
      });
    }
    _setNotice(undoRelinkNoticeFor(restored));
  }

  /// 撤销清理（续59）：把 [onClean] 带回的条目按原位置放回，行按原位置回填。
  Future<void> _undoClean() async {
    final removed = _undoCleaned;
    if (removed.isEmpty) return;
    final restored = await widget.onUndoClean?.call(removed) ?? const <String>[];
    if (!mounted) return;
    if (restored.isNotEmpty) {
      setState(() {
        _paths = restoreMissingRows(
          originalOrder: widget.paths,
          current: _paths,
          restored: restored,
        );
      });
    }
    _setNotice(undoCleanNoticeFor(restored));
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final n = _paths.length;
    return SafeArea(
      child: ConstrainedBox(
        // 失效条目可能几十首，给个上限让按钮始终在视野里。
        constraints: BoxConstraints(
          maxHeight: MediaQuery.of(context).size.height * 0.7,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 4),
              child: Text(
                n == 0 ? '没有失效条目' : '$n 首暂时找不到文件',
                style: text.titleMedium?.copyWith(fontWeight: FontWeight.w700),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
              child: Text(
                '常见原因是外置盘没插、文件被移动或改名\n'
                '插回磁盘就自动恢复；「重新定位」指回新位置\n'
                '「清理」只去条目，不删文件。',
                style: TextStyle(
                    fontSize: 12, height: 1.4, color: scheme.onSurfaceVariant),
              ),
            ),
            if (_notice != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
                child: _NoticeBar(
                  notice: _notice!,
                  canUndo: _notice!.canUndo &&
                      (_undoPairs.isNotEmpty || _undoCleaned.isNotEmpty),
                  onUndo: _undo,
                ),
              ),
            if (n == 0)
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
                child: Text('目前所有条目都能播放。',
                    style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant)),
              )
            else ...[
              Flexible(
                child: ListView.builder(
                  shrinkWrap: true,
                  padding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
                  itemCount: n,
                  itemBuilder: (_, i) => _MissingRow(
                    path: _paths[i],
                    onRelink: () => _relink(_paths[i]),
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
                child: Column(
                  children: [
                    if (n > 1 && widget.onRelinkMany != null) ...[
                      SizedBox(
                        width: double.infinity,
                        child: OutlinedButton(
                          onPressed: _relinkMany,
                          child: Text('批量重新定位这 $n 首…'),
                        ),
                      ),
                      const SizedBox(height: 8),
                    ],
                    SizedBox(
                      width: double.infinity,
                      child: FilledButton.tonalIcon(
                        style: FilledButton.styleFrom(
                          backgroundColor: scheme.errorContainer,
                          foregroundColor: scheme.onErrorContainer,
                        ),
                        // 续58：交出去的是此刻清单里还剩的条目，与按钮上的数量同源。
                        // 续59：点下去先交给 onClean（确认框 + 落库），结果回来才动清单；
                        // 取消（null）时清单原样留着，不会像以前那样连带把清单关掉。
                        onPressed: _clean,
                        icon: const Icon(Icons.delete_outline_rounded, size: 18),
                        label: Text('清理这 $n 首'),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// 清单顶部的提示条（续57）：一行字 + 可选「撤销」。
///
/// 用 `secondaryContainer` 的 M3 纯色块（无渐变），整条不挡列表；「撤销」是
/// 行内唯一的文字按钮。
class _NoticeBar extends StatelessWidget {
  const _NoticeBar({
    required this.notice,
    required this.canUndo,
    required this.onUndo,
  });

  final RelinkNotice notice;
  final bool canUndo;
  final VoidCallback onUndo;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Material(
      color: scheme.secondaryContainer,
      borderRadius: BorderRadius.circular(12),
      clipBehavior: Clip.antiAlias,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 40),
        child: Padding(
          padding: EdgeInsets.fromLTRB(12, 4, canUndo ? 4 : 12, 4),
          child: Row(
            children: [
              Icon(Icons.check_circle_outline_rounded,
                  size: 18, color: scheme.onSecondaryContainer),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  notice.message,
                  style: TextStyle(
                      fontSize: 13, color: scheme.onSecondaryContainer),
                ),
              ),
              if (canUndo)
                TextButton(
                  style: TextButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                  ),
                  onPressed: onUndo,
                  child: const Text('撤销', style: TextStyle(fontSize: 12)),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _MissingRow extends StatelessWidget {
  const _MissingRow({required this.path, required this.onRelink});

  final String path;
  final VoidCallback onRelink;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final name = playlistFileName(path);
    final dir = playlistParentDir(path);
    // 尾部只放**一个**控件（红线 27/32）：这里是「重新定位」文字按钮。
    // 完整路径放到整行 tooltip，文件名撞车（每张专辑都有 01.flac）时仍能分辨。
    return Tooltip(
      message: path,
      child: ListTile(
        dense: true,
        leading: Icon(Icons.help_outline_rounded,
            size: 20, color: scheme.onSurfaceVariant),
        title: Text(
          name.isEmpty ? path : name,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        subtitle: Text(
          dir.isEmpty ? '没有目录信息' : dir,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(fontSize: 11),
        ),
        trailing: TextButton(
          style: TextButton.styleFrom(
            visualDensity: VisualDensity.compact,
            padding: const EdgeInsets.symmetric(horizontal: 8),
          ),
          onPressed: onRelink,
          child: const Text('重新定位', style: TextStyle(fontSize: 12)),
        ),
      ),
    );
  }
}