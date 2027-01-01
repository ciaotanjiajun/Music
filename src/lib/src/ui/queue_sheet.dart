import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../framework/source/music_source.dart';
import '../library/queue_clear.dart';
import '../library/library_service.dart';
import '../library/local_track.dart';
import '../models/models.dart';
import '../state/player_controller.dart';
import 'source_image.dart';
import 'adaptive.dart';
import 'touch_feedback.dart';
import 'song_sheets.dart';
import 'local_track_menu.dart';
import 'song_tags.dart';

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
  showAdaptiveSheet<void>(
    context: context,
    useSafeArea: true,
    showDragHandle: true,
    isScrollControlled: true,
    desktopScrollable: false,
    desktopSidePanel: true,
    desktopMaxWidth: 480,
    builder: (_) => FractionallySizedBox(
      heightFactor: 0.8,
      child: const _PlayQueueSheet(),
    ),
  );
}

bool _canAddToPlaylist(BuildContext context) {
  try {
    return !context.read<MusicSource>().isPlaylistReadOnly;
  } catch (_) {
    // 单测/独立预览可能没有注入 MusicSource；保持原有显示行为。
    return true;
  }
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

    return SafeArea(
      top: false,
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 4, 8, 0),
            child: Row(
              children: [
                Text('播放列表',
                    style: text.titleMedium
                        ?.copyWith(fontWeight: FontWeight.w700)),
                const SizedBox(width: 8),
                Text('共 ${queue.length} 首',
                    style: text.bodySmall
                        ?.copyWith(color: scheme.onSurfaceVariant)),
                const Spacer(),
                TextButton(
                  key: const ValueKey('queue-clear'),
                  onPressed:
                      queue.isEmpty ? null : () => _clearWithUndo(context),
                  child: const Text('清空队列'),
                ),
              ],
            ),
          ),
          if (queue.length > 1)
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 8, 6),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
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
                    padding: const EdgeInsets.fromLTRB(12, 6, 12, 16),
                    buildDefaultDragHandles: false,
                    itemCount: queue.length,
                    onReorder: (oldIndex, newIndex) {
                      // ReorderableListView 的 newIndex 是「移除前」的插入位，
                      // moveInQueue 要的是「移除后」的——差一位就错位。
                      var to = newIndex;
                      if (oldIndex < newIndex) to -= 1;
                      context
                          .read<PlayerController>()
                          .moveInQueue(oldIndex, to);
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
                          onTap: () =>
                              context.read<PlayerController>().playAt(i),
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
                          onRemove: () => context
                              .read<PlayerController>()
                              .removeFromQueue(i),
                        ),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }
}

/// 清空队列并收起面板，再在 App 级 ScaffoldMessenger 弹 8 秒可撤销提示（续88）。
///
/// 必须先 pop 再弹 SnackBar：底部面板占 80% 高度，留在面板里弹会被面板盖住。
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
  const _QueueAction({
    super.key,
    required this.label,
    required this.onPressed,
    this.padding = const EdgeInsets.symmetric(horizontal: 8),
  });

  final String label;
  final VoidCallback? onPressed;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) {
    return TextButton(
      onPressed: TouchFeedback.onTap(onPressed,
          haptic: label == '移除' ? TouchHaptic.heavy : TouchHaptic.selection),
      style: TextButton.styleFrom(
        padding: padding,
        minimumSize: const Size(0, 32),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        visualDensity: VisualDensity.compact,
      ),
      child: Text(label,
          style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600)),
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
    final density = AppDensity.of(context);
    const actionPadding = EdgeInsets.fromLTRB(0, 0, 16, 0);
    final row = Padding(
      padding: EdgeInsets.symmetric(vertical: density.isDesktop ? 2 : 3),
      child: Material(
        color: isCurrent
            ? scheme.primaryContainer.withValues(alpha: 0.25)
            : Colors.transparent,
        borderRadius: BorderRadius.circular(density.isDesktop ? 12 : 16),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          hoverColor: scheme.surfaceContainerHighest.withValues(alpha: 0.45),
          focusColor: scheme.primary.withValues(alpha: 0.14),
          mouseCursor: SystemMouseCursors.click,
          onTap: TouchFeedback.onTap(onTap),
          child: Padding(
            padding: EdgeInsets.fromLTRB(
                10, density.isDesktop ? 5 : 8, 8, density.isDesktop ? 4 : 6),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                ClipRRect(
                  borderRadius: BorderRadius.circular(10),
                  child: sourceImage(song.coverUrl,
                      width: 46, height: 46, fit: BoxFit.cover),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const SizedBox(height: 1),
                      SongTitle(
                          song: song,
                          style: TextStyle(
                              fontSize: 14.5,
                              fontWeight: isCurrent
                                  ? FontWeight.w700
                                  : FontWeight.w600)),
                      const SizedBox(height: 2),
                      Text(
                        isCurrent
                            ? (playing
                                ? '正在播放 | ${song.artistText}'
                                : '已暂停 | ${song.artistText}')
                            : song.artistText,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12.5,
                          color: isCurrent
                              ? scheme.primary
                              : scheme.onSurfaceVariant,
                        ),
                      ),
                      const SizedBox(height: 2),
                      // 操作按钮单独一行，标题不再被按钮挤成两三个字；
                      // 当前曲不显示「下一首」，其余按钮从标题左缘起排。
                      Row(
                        children: [
                          if (!isCurrent)
                            _QueueAction(
                              label: '下一首',
                              padding: actionPadding,
                              onPressed: onPlayNext,
                            ),
                          if (song.filePath == null &&
                              _canAddToPlaylist(context))
                            _QueueAction(
                              label: '加入歌单',
                              padding: actionPadding,
                              onPressed: () => showAddToPlaylist(context, song),
                            ),
                          _QueueAction(
                            label: '移除',
                            padding: actionPadding,
                            onPressed: onRemove,
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    return AdaptiveContextMenuRegion(
      menuBuilder: (ctx) {
        final path = song.filePath;
        LocalTrack? local;
        if (path != null && path.isNotEmpty) {
          final indexed = LibraryService.instance.trackOf(path);
          local = indexed ??
              LocalTrack(
                path: path,
                title: song.name,
                artists: song.artists,
                album: song.album,
                durationMs: song.durationMs,
                coverPath: song.coverUrl,
              );
        }
        final items = <ContextMenuItem>[
          ContextMenuItem(
            label: '播放',
            icon: Icons.play_arrow_rounded,
            onSelected: onTap,
          ),
          if (local != null)
            ...buildLocalTrackContextMenuItems(ctx, [local])
          else
            ...buildOnlineSongContextMenuItems(ctx, song),
          ContextMenuItem(
            label: '从队列移除',
            icon: Icons.remove_circle_outline_rounded,
            destructive: true,
            onSelected: onRemove,
          ),
        ];
        // 本地/在线菜单已含下一首与加歌单动作，避免重复项。
        final seen = <String>{};
        return [
          for (final item in items)
            if (seen.add(item.label)) item,
        ];
      },
      child: row,
    );
  }
}

