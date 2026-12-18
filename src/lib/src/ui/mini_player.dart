import 'source_image.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../state/player_controller.dart';
import 'player_page.dart';

/// 迷你播放条：胶囊造型 + 细进度线，点击进全屏。
class MiniPlayer extends StatelessWidget {
  const MiniPlayer({super.key});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Consumer<PlayerController>(
      builder: (context, player, _) {
        final song = player.current;
        if (song == null) return const SizedBox.shrink();
        return Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 10),
          child: Material(
            color: scheme.surfaceContainerHigh,
            elevation: 3,
            shadowColor: Colors.black54,
            borderRadius: BorderRadius.circular(28),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: () => Navigator.push(
                context,
                MaterialPageRoute(builder: (_) => const PlayerPage()),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Padding(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                    child: Row(
                      children: [
                        ClipRRect(
                          borderRadius: BorderRadius.circular(16),
                          child: sourceImage(song.coverUrl,
                              width: 44,
                              height: 44,
                              fit: BoxFit.cover,
                              gaplessPlayback: false,
                              errorBuilder: (_, __, ___) => const Icon(
                                  Icons.music_note_rounded,
                                  size: 28)),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(song.name,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                      fontWeight: FontWeight.w700)),
                              Text(player.error ?? song.artistText,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                      fontSize: 12.5,
                                      color: player.error != null
                                          ? scheme.error
                                          : scheme.onSurfaceVariant)),
                            ],
                          ),
                        ),
                        // 圆形播放/暂停
                        GestureDetector(
                          onTap: player.toggle,
                          child: Container(
                            width: 44,
                            height: 44,
                            decoration: BoxDecoration(
                              color: scheme.primaryContainer,
                              shape: BoxShape.circle,
                            ),
                            child: Icon(
                              player.playing
                                  ? Icons.pause_rounded
                                  : Icons.play_arrow_rounded,
                              color: scheme.onPrimaryContainer,
                            ),
                          ),
                        ),
                        IconButton(
                          onPressed: player.next,
                          icon: const Icon(Icons.skip_next_rounded),
                        ),
                      ],
                    ),
                  ),
                  // 底部细进度线
                  StreamBuilder<Duration>(
                    stream: player.positionStream,
                    builder: (context, snap) {
                      final pos = snap.data ?? Duration.zero;
                      final total = player.player.duration ?? song.duration;
                      final maxMs = total.inMilliseconds.toDouble();
                      final value = maxMs > 0
                          ? (pos.inMilliseconds / maxMs).clamp(0.0, 1.0)
                          : 0.0;
                      return LinearProgressIndicator(
                        value: value,
                        minHeight: 3,
                        backgroundColor: Colors.transparent,
                        color: scheme.primary,
                        borderRadius: BorderRadius.circular(999),
                      );
                    },
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}
