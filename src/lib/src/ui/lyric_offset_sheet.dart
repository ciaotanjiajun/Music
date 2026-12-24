import 'package:flutter/material.dart';

import '../library/lyric_offset.dart';
import '../state/lyric_controller.dart';

/// 歌词偏移调整面板：底部弹出、Material 3 纯色、无渐变。
///
/// 只影响当前歌曲（按歌曲键记忆，存 `music.json`）；按住面板可连续点 ±0.1s，
/// 每次调整都由 [LyricController.setLyricOffsetMs] 立即重算当前行并刷新悬浮歌词。
Future<void> showLyricOffsetSheet(
    BuildContext context, LyricController lyric) {
  final scheme = Theme.of(context).colorScheme;
  return showModalBottomSheet<void>(
    context: context,
    backgroundColor: scheme.surfaceContainerHigh,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
    ),
    builder: (ctx) => SafeArea(
      child: ListenableBuilder(
        listenable: lyric,
        builder: (ctx, _) {
          final offset = normalizeLyricOffsetMs(lyric.offsetMs);
          final title = lyric.current?.name ?? '当前歌曲';
          return Padding(
            padding: const EdgeInsets.fromLTRB(20, 12, 20, 16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text('歌词偏移',
                    style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w700,
                        color: scheme.onSurface)),
                const SizedBox(height: 4),
                Text(title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style:
                        TextStyle(fontSize: 12, color: scheme.onSurfaceVariant)),
                const SizedBox(height: 14),
                Text(lyricOffsetLabel(offset),
                    style: TextStyle(
                        fontSize: 28,
                        fontWeight: FontWeight.w800,
                        color: offset == 0
                            ? scheme.onSurface
                            : scheme.primary)),
                const SizedBox(height: 2),
                Text(lyricOffsetDescription(offset),
                    style:
                        TextStyle(fontSize: 12, color: scheme.onSurfaceVariant)),
                const SizedBox(height: 16),
                Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    OutlinedButton.icon(
                      onPressed: offset <= kLyricOffsetMinMs
                          ? null
                          : () => lyric.setLyricOffsetMs(
                              adjustLyricOffsetMs(offset, -kLyricOffsetStepMs)),
                      icon: const Icon(Icons.remove_rounded),
                      label: const Text('提前 0.1s'),
                    ),
                    const SizedBox(width: 16),
                    OutlinedButton.icon(
                      onPressed: offset >= kLyricOffsetMaxMs
                          ? null
                          : () => lyric.setLyricOffsetMs(
                              adjustLyricOffsetMs(offset, kLyricOffsetStepMs)),
                      icon: const Icon(Icons.add_rounded),
                      label: const Text('延后 0.1s'),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                TextButton(
                  onPressed: offset == 0
                      ? null
                      : () => lyric.setLyricOffsetMs(0),
                  child: const Text('恢复默认'),
                ),
                Text('仅对当前歌曲生效，重启后保持\n正偏移让歌词更晚出现',
                    textAlign: TextAlign.center,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                        fontSize: 11,
                        height: 1.4,
                        color: scheme.onSurfaceVariant)),
              ],
            ),
          );
        },
      ),
    ),
  );
}