import 'package:flutter/material.dart';

import '../library/playback_speed.dart';
import '../state/player_controller.dart';

/// 播放倍速选择面板：底部弹出、Material 3 纯色、无渐变。
///
/// 选中即生效；倍速由 [PlayerController.setPlaybackSpeed] 写入偏好并同步到
/// 活动播放器与预载播放器，所以关闭面板后当前曲目与后续切歌都保持一致。
Future<void> showPlaybackSpeedSheet(
    BuildContext context, PlayerController player) {
  final scheme = Theme.of(context).colorScheme;
  return showModalBottomSheet<void>(
    context: context,
    backgroundColor: scheme.surfaceContainerHigh,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
    ),
    builder: (ctx) => SafeArea(
      child: ListenableBuilder(
        listenable: player,
        builder: (ctx, _) {
          final current = normalizePlaybackSpeed(player.playbackSpeed);
          return Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const SizedBox(height: 10),
              Text('播放倍速',
                  style: TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w700,
                      color: scheme.onSurface)),
              const SizedBox(height: 4),
              Text('人声自动保持音高 · 重启后继续生效',
                  textAlign: TextAlign.center,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                      fontSize: 12,
                      height: 1.35,
                      color: scheme.onSurfaceVariant)),
              const SizedBox(height: 8),
              for (final speed in kPlaybackSpeedPresets)
                ListTile(
                  title: Text(
                    speed == kPlaybackSpeedDefault
                        ? '${playbackSpeedLabel(speed)} | 原速'
                        : playbackSpeedLabel(speed),
                    style: TextStyle(
                      fontWeight: speed == current
                          ? FontWeight.w700
                          : FontWeight.w400,
                    ),
                  ),
                  trailing: speed == current
                      ? Icon(Icons.check_rounded, color: scheme.primary)
                      : null,
                  selected: speed == current,
                  selectedColor: scheme.primary,
                  onTap: () async {
                    await player.setPlaybackSpeed(speed);
                    if (ctx.mounted) Navigator.of(ctx).pop();
                  },
                ),
              const SizedBox(height: 10),
            ],
          );
        },
      ),
    ),
  );
}