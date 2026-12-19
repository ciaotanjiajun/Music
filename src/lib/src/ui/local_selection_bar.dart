import 'package:flutter/material.dart';

/// 本地曲库多选底部操作条（续86；续87 顶部加「加入队列」）。
///
/// Material 3 纯色（surfaceContainerLow + 顶部 outlineVariant 分隔线），无渐变、
/// 不依赖 Provider / 服务，便于 widget 测试与 golden。按钮全为文字 + 已有图标，
/// 不引入新图标码位。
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

  /// 紧凑首页里底部导航与悬浮迷你条占据的高度：把操作内容抬到悬浮控件
  /// 上方，底色继续铺到底，避免操作条本身被迷你播放条 / 导航胶囊遮住。
  final double bottomInset;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final hasSelection = selectedCount > 0;
    return Container(
      key: const ValueKey('local-selection-bar'),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        border: Border(
          top: BorderSide(color: scheme.outlineVariant, width: 0.6),
        ),
      ),
      padding: EdgeInsets.fromLTRB(16, 8, 16, 10 + bottomInset),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Icon(Icons.check_circle_rounded, size: 18, color: scheme.primary),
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
              TextButton(
                key: const ValueKey('local-selection-add-queue'),
                onPressed: hasSelection ? onAddToQueue : null,
                style: TextButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  minimumSize: const Size(0, 32),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  visualDensity: VisualDensity.compact,
                ),
                child: const Text('加入队列', style: TextStyle(fontSize: 12)),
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
                  icon: const Icon(Icons.delete_outline_rounded, size: 19),
                ),
              TextButton(
                key: const ValueKey('local-selection-toggle-all'),
                onPressed: onToggleAll,
                style: TextButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  minimumSize: const Size(0, 32),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  visualDensity: VisualDensity.compact,
                ),
                child: Text(allSelected ? '取消全选' : '全选',
                    style: const TextStyle(fontSize: 12)),
              ),
              TextButton(
                key: const ValueKey('local-selection-exit'),
                onPressed: onExit,
                style: TextButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  minimumSize: const Size(0, 32),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  visualDensity: VisualDensity.compact,
                ),
                child: const Text('退出多选', style: TextStyle(fontSize: 12)),
              ),
            ],
          ),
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
  }
}
