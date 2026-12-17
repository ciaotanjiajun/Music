import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../library/queue_clear.dart';
import '../models/models.dart';
import '../state/player_controller.dart';
import 'source_image.dart';
import 'song_sheets.dart';

/// 播放列表（当前播放队列）面板：查看 / 切歌 / 长按拖动排序 / 移除 / 清空。
///
/// 交互口径（S1.11）：**所有按钮都是文字**。红线上写着「release 下 `Row(Icon,Text)`
/// 与 `IconButton` 在这类行内控件里可能只画得出一半」，这一页以前正是
/// `trailing: Row(IconButton, IconButton)`——真机上「移除」那个 × 看不见，
/// 用户只能靠猜。改成文字之后，最差情况也只是样式朴素，不会消失。
///
/// 拖拽用 `ReorderableDelayedDragStartListener`（长按起拖）而不是默认手柄：
/// 默认手柄本身是个图标，同一条红线管着。长按整行起拖虽然没有抓手明显，
/// 但至少不会「看不见但能拖」。
void showPlayQueue(BuildContext context) {
  showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (_) => FractionallySizedBox(
      heightFactor: 0.72,
      child: const _PlayQueueSheet(),
    ),
  );
}

class _PlayQueueSheet extends StatelessWidget {
  const _PlayQueueSheet();

  @override
  Widget build(BuildContext context) {
    final player = context.watch<PlayerController>();
    final queue = player.queue;
    final currentIndex = player.index;
    final text = Theme.of(context).textTheme;
    final scheme = Theme.of(context).colorScheme;

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 4, 8, 0),
          child: Row(
            children: [
              Text('播放列表',
                  style:
                      text.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
              const SizedBox(width: 8),
              Text('共 ${queue.length} 首',
                  style:
                      text.bodySmall?.copyWith(color: scheme.onSurfaceVariant)),
              const Spacer(),
              TextButton(
                key: const ValueKey('queue-clear'),
                onPressed: queue.isEmpty ? null : () => _clearWithUndo(context),
                child: const Text('清空队列'),
              ),
            ],
          ),
        ),
        if (queue.length > 1)
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 8, 6),
            child: Row(
              children: [
                Expanded(
                  child: Text('长按任意一首可拖动调整顺序',
                      style: text.bodySmall
                          ?.copyWith(color: scheme.onSurfaceVariant)),
                ),
                _QueueAction(
                  key: const ValueKey('queue-clear-played'),
                  label: '清除已播',
                  onPressed: currentIndex > 0
                      ? () =>
                          context.read<PlayerController>().clearPlayedQueue()
                      : null,
                ),
              ],
            ),
          ),
        Expanded(
          child: queue.isEmpty
              ? const Center(child: Text('播放列表为空'))
              : ReorderableListView.builder(
                  padding: const EdgeInsets.fromLTRB(12, 0, 12, 16),
                  buildDefaultDragHandles: false,
                  itemCount: queue.length,
                  onReorder: (oldIndex, newIndex) {
                    // ReorderableListView 的 newIndex 是「移除前」的插入位，
                    // moveInQueue 要的是「移除后」的——差一位就错位。
                    var to = newIndex;
                    if (oldIndex < newIndex) to -= 1;
                    context.read<PlayerController>().moveInQueue(oldIndex, to);
                  },
                  itemBuilder: (context, i) {
                    final song = queue[i];
                    final isCurrent = i == currentIndex;
                    return ReorderableDelayedDragStartListener(
                      key: ObjectKey(song),
                      index: i,
                      child: QueueRow(
                        song: song,
                        isCurrent: isCurrent,
                        playing: player.playing,
                        onTap: () => context.read<PlayerController>().playAt(i),
                        onPlayNext: () async {
                          final ok = await context
                              .read<PlayerController>()
                              .playNext([song]);
                          if (!context.mounted) return;
                          final m = ScaffoldMessenger.maybeOf(context);
                          m
                            ?..hideCurrentSnackBar()
                            ..showSnackBar(SnackBar(
                              content: Text(ok ? '已设为下一首' : '这首正在播放'),
                              behavior: SnackBarBehavior.floating,
                              duration: const Duration(seconds: 2),
                            ));
                        },
                        onRemove: () =>
                            context.read<PlayerController>().removeFromQueue(i),
                      ),
                    );
                  },
                ),
        ),
      ],
    );
  }
}

/// 清空队列并收起面板，再在 App 级 ScaffoldMessenger 弹 8 秒可撤销提示（续88）。
///
/// 必须先 pop 再弹 SnackBar：底部面板占 72% 高度，留在面板里弹会被面板盖住。
/// 撤销只通过 [PlayerController.undoClearQueue] 走纯规则——队列仍为空才恢复，
/// 清空后用户已加新歌时不覆盖，只提示「队列已有内容，未撤销清空」。
Future<void> _clearWithUndo(BuildContext context) async {
  final player = context.read<PlayerController>();
  final messenger = ScaffoldMessenger.maybeOf(context);
  final navigator = Navigator.of(context);
  final snapshot = await player.clearQueue();
  if (snapshot == null || !context.mounted) return;
  navigator.pop();
  if (messenger == null || !messenger.mounted) return;
  messenger
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(
      behavior: SnackBarBehavior.floating,
      duration: const Duration(seconds: 8),
      content: Text(queueClearedNotice(snapshot.items.length)),
      action: SnackBarAction(
        label: '撤销',
        onPressed: () async {
          final view = await player.undoClearQueue(snapshot);
          if (!messenger.mounted) return;
          messenger
            ..hideCurrentSnackBar()
            ..showSnackBar(SnackBar(
              behavior: SnackBarBehavior.floating,
              duration: const Duration(seconds: 2),
              content: Text(view.message),
            ));
        },
      ),
    ));
}

class _QueueAction extends StatelessWidget {
  const _QueueAction({super.key, required this.label, required this.onPressed});

  final String label;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    return TextButton(
      onPressed: onPressed,
      style: TextButton.styleFrom(
        padding: const EdgeInsets.symmetric(horizontal: 8),
        minimumSize: const Size(0, 32),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        visualDensity: VisualDensity.compact,
      ),
      child: Text(label, style: const TextStyle(fontSize: 12)),
    );
  }
}

class QueueRow extends StatelessWidget {
  const QueueRow({
    required this.song,
    required this.isCurrent,
    required this.playing,
    required this.onTap,
    required this.onPlayNext,
    required this.onRemove,
  });

  final Song song;
  final bool isCurrent;
  final bool playing;
  final VoidCallback onTap;
  final Future<void> Function() onPlayNext;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return ListTile(
      selected: isCurrent,
      selectedTileColor: scheme.primaryContainer.withValues(alpha: 0.25),
      leading: ClipRRect(
        borderRadius: BorderRadius.circular(8),
        child: sourceImage(song.coverUrl,
            width: 44,
            height: 44,
            fit: BoxFit.cover,
            errorBuilder: (_, __, ___) => Container(
                  width: 44,
                  height: 44,
                  color: scheme.surfaceContainerHighest,
                  child: const Icon(Icons.music_note, size: 22),
                )),
      ),
      title: Text(song.name,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
              fontWeight: isCurrent ? FontWeight.w700 : FontWeight.w500)),
      subtitle: Text(
        isCurrent
            ? (playing
                ? '正在播放 · ${song.artistText}'
                : '已暂停 · ${song.artistText}')
            : song.artistText,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style:
            isCurrent ? TextStyle(fontSize: 12, color: scheme.primary) : null,
      ),
      // 只有一个 trailing 控件（Row 也算一个），里面全是文字——
      // 图标在这类位置丢过一次，不再赌。
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (!isCurrent)
            _QueueAction(
              label: '下一首',
              onPressed: onPlayNext,
            ),
          if (song.filePath == null)
            _QueueAction(
              label: '加入歌单',
              onPressed: () => showAddToPlaylist(context, song),
            ),
          _QueueAction(label: '移除', onPressed: onRemove),
        ],
      ),
      onTap: onTap,
    );
  }
}
