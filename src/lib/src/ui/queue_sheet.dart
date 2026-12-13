import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../state/player_controller.dart';
import 'net_image.dart';
import 'song_sheets.dart';

/// 播放列表（当前播放队列）面板：查看 / 切歌 / 移除 / 清空。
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
          padding: const EdgeInsets.fromLTRB(20, 4, 8, 8),
          child: Row(
            children: [
              Text('播放列表',
                  style: text.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
              const SizedBox(width: 8),
              Text('共 ${queue.length} 首',
                  style:
                      text.bodySmall?.copyWith(color: scheme.onSurfaceVariant)),
              const Spacer(),
              TextButton.icon(
                onPressed: queue.isEmpty
                    ? null
                    : () => context.read<PlayerController>().clearQueue(),
                icon: const Icon(Icons.delete_sweep_outlined, size: 18),
                label: const Text('清空'),
              ),
            ],
          ),
        ),
        Expanded(
          child: queue.isEmpty
              ? const Center(child: Text('播放列表为空'))
              : ListView.builder(
                  padding: const EdgeInsets.fromLTRB(12, 0, 12, 16),
                  itemCount: queue.length,
                  itemBuilder: (context, i) {
                    final song = queue[i];
                    final isCurrent = i == currentIndex;
                    return ListTile(
                      selected: isCurrent,
                      selectedTileColor:
                          scheme.primaryContainer.withValues(alpha: 0.25),
                      leading: ClipRRect(
                        borderRadius: BorderRadius.circular(8),
                        child: ncmImage(song.coverUrl,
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
                              fontWeight: isCurrent
                                  ? FontWeight.w700
                                  : FontWeight.w500)),
                      subtitle: Text(song.artistText,
                          maxLines: 1, overflow: TextOverflow.ellipsis),
                      trailing: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (isCurrent && player.playing)
                            Icon(Icons.equalizer_rounded,
                                size: 18, color: scheme.primary),
                          if (song.filePath == null)
                            IconButton(
                              icon: const Icon(Icons.playlist_add_rounded,
                                  size: 18),
                              tooltip: '添加到歌单',
                              onPressed: () => showAddToPlaylist(context, song),
                            ),
                          IconButton(
                            icon: const Icon(Icons.close_rounded, size: 18),
                            tooltip: '移除',
                            onPressed: () =>
                                context.read<PlayerController>().removeFromQueue(i),
                          ),
                        ],
                      ),
                      onTap: () => context.read<PlayerController>().playAt(i),
                    );
                  },
                ),
        ),
      ],
    );
  }
}
