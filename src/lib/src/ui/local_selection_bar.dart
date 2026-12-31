import 'package:flutter/material.dart';

/// 本地曲库多选底部操作条（续86；续87 顶部加「加入队列」）。
///
/// 外层使用官方 [BottomAppBar]（surfaceContainerLow、零阴影），内部保留官方
/// FilledButton / OutlinedButton / TextButton / IconButton；无渐变、不依赖
/// Provider / 服务，便于 widget 测试与 golden。按钮全为文字 + 已有图标。
class LocalSelectionBar extends StatelessWidget {
  const LocalSelectionBar({
    super.key,
    required this.selectedCount,
    required this.allSelected,
    required this.onToggleAll,
    required this.onPlayNext,
    required this.onAddToQueue,
    required this.onAddToPlaylist,
    required this.onExit,
    this.onDelete,
    this.onMatchLyricsCover,
    this.bottomInset = 0,
  });

  /// 当前可见列表里实际选中的曲目数。
  final int selectedCount;

  /// 当前可见列表是否已全选（决定显示「全选」还是「取消全选」）。
  final bool allSelected;

  final VoidCallback onToggleAll;
  final VoidCallback onPlayNext;
  final VoidCallback onAddToQueue;
  final VoidCallback onAddToPlaylist;
  final VoidCallback onExit;

  /// 删除所选本地歌曲（带确认）；为空时不显示删除入口。
  final VoidCallback? onDelete;

  /// 批量匹配所选本地歌曲的歌词与封面；为空时不显示入口。
  final VoidCallback? onMatchLyricsCover;

  /// 紧凑首页里底部导航与悬浮迷你条占据的高度：把操作内容抬到悬浮控件
  /// 上方，底色继续铺到底，避免操作条本身被迷你播放条 / 导航胶囊遮住。
  final double bottomInset;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final hasSelection = selectedCount > 0;
    final textScale = MediaQuery.textScalerOf(context).scale(1.0);
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.hasBoundedWidth
            ? constraints.maxWidth
            : MediaQuery.sizeOf(context).width;
        // 1.3 倍字体 + 窄屏时第一行放不下「已选数量 + 四个操作」，拆成两行；
        // 普通字号保持原有单行布局，不改视觉节奏。
        final dense = textScale > 1.15 && width < 380;
        final scaleExtra = ((textScale - 1).clamp(0.0, 1.0) * 48.0).toDouble();
        final barHeight = 104 +
            scaleExtra +
            (dense ? 42 : 0) +
            (onMatchLyricsCover != null ? 38 : 0) +
            bottomInset;
        final topActions = [
          TextButton(
            key: const ValueKey('local-selection-add-queue'),
            onPressed: hasSelection ? onAddToQueue : null,
            style: _topTextStyle,
            child: const Text('加入队列', style: TextStyle(fontSize: 12)),
          ),
          if (onDelete != null)
            IconButton(
              key: const ValueKey('local-selection-delete'),
              tooltip: '删除所选',
              onPressed: hasSelection ? onDelete : null,
              color: scheme.error,
              padding: EdgeInsets.zero,
              constraints: const BoxConstraints.tightFor(width: 32, height: 32),
              visualDensity: VisualDensity.compact,
              icon: const Icon(Icons.delete_outline_rounded, size: 19),
            ),
          TextButton(
            key: const ValueKey('local-selection-toggle-all'),
            onPressed: onToggleAll,
            style: _topTextStyle,
            child: Text(
              allSelected ? '取消全选' : '全选',
              style: const TextStyle(fontSize: 12),
            ),
          ),
          TextButton(
            key: const ValueKey('local-selection-exit'),
            onPressed: onExit,
            style: _topTextStyle,
            child: const Text('退出多选', style: TextStyle(fontSize: 12)),
          ),
        ];
        return BottomAppBar(
          key: const ValueKey('local-selection-bar'),
          height: barHeight,
          color: scheme.surfaceContainerLow,
          surfaceTintColor: Colors.transparent,
          elevation: 0,
          padding: EdgeInsets.fromLTRB(16, 8, 16, 10 + bottomInset),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (dense) ...[
                Row(
                  children: [
                    Icon(Icons.check_circle_rounded,
                        size: 18, color: scheme.primary),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        '已选 $selectedCount 首',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                            fontSize: 13, fontWeight: FontWeight.w700),
                      ),
                    ),
                    if (onDelete != null)
                      IconButton(
                        key: const ValueKey('local-selection-delete'),
                        tooltip: '删除所选',
                        onPressed: hasSelection ? onDelete : null,
                        color: scheme.error,
                        padding: EdgeInsets.zero,
                        constraints: const BoxConstraints.tightFor(
                            width: 32, height: 32),
                        visualDensity: VisualDensity.compact,
                        icon:
                            const Icon(Icons.delete_outline_rounded, size: 19),
                      ),
                  ],
                ),
                Row(
                  children: [
                    for (final action in topActions.where((w) {
                      if (w is IconButton) return false;
                      return true;
                    }))
                      Expanded(child: action),
                  ],
                ),
                const SizedBox(height: 4),
              ] else
                Row(
                  children: [
                    Icon(Icons.check_circle_rounded,
                        size: 18, color: scheme.primary),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        '已选 $selectedCount 首',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                            fontSize: 13, fontWeight: FontWeight.w700),
                      ),
                    ),
                    ...topActions,
                  ],
                ),
              if (onMatchLyricsCover != null) ...[
                const SizedBox(height: 4),
                SizedBox(
                  width: double.infinity,
                  height: 32,
                  child: TextButton.icon(
                    key: const ValueKey('local-selection-match'),
                    onPressed: hasSelection ? onMatchLyricsCover : null,
                    style: _topTextStyle,
                    icon: const Icon(Icons.travel_explore_rounded, size: 17),
                    label: const Text('匹配歌词封面',
                        style: TextStyle(fontSize: 12.5)),
                  ),
                ),
              ],
              const SizedBox(height: 6),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      key: const ValueKey('local-selection-play-next'),
                      onPressed: hasSelection ? onPlayNext : null,
                      style: OutlinedButton.styleFrom(
                        minimumSize: const Size(0, 40),
                        padding: const EdgeInsets.symmetric(horizontal: 12),
                        visualDensity: VisualDensity.compact,
                      ),
                      icon: const Icon(Icons.playlist_play_rounded, size: 18),
                      label: const Text('下一首播放'),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: FilledButton.icon(
                      key: const ValueKey('local-selection-add'),
                      onPressed: hasSelection ? onAddToPlaylist : null,
                      style: FilledButton.styleFrom(
                        minimumSize: const Size(0, 40),
                        padding: const EdgeInsets.symmetric(horizontal: 12),
                        visualDensity: VisualDensity.compact,
                      ),
                      icon: const Icon(Icons.playlist_add_rounded, size: 18),
                      label: const Text('加入歌单…'),
                    ),
                  ),
                ],
              ),
            ],
          ),
        );
      },
    );
  }

  static final ButtonStyle _topTextStyle = TextButton.styleFrom(
    padding: const EdgeInsets.symmetric(horizontal: 8),
    minimumSize: const Size(0, 32),
    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
    visualDensity: VisualDensity.compact,
  );
}
