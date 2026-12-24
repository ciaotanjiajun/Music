import 'package:flutter/material.dart';

import '../library/playback_volume.dart';
import '../state/player_controller.dart';

/// 音量大图标（纯映射，图标字体由 `_setup\make_icon_font.ps1` 生成）。
IconData volumeIconFor(double volume, {bool muted = false}) {
  switch (volumeLevelFor(volume, muted: muted)) {
    case VolumeLevel.muted:
      return Icons.volume_off_rounded;
    case VolumeLevel.low:
      return Icons.volume_mute_rounded;
    case VolumeLevel.medium:
      return Icons.volume_down_rounded;
    case VolumeLevel.high:
      return Icons.volume_up_rounded;
  }
}

/// 音量设置面板：Material 3 纯色底部面板，无渐变。
///
/// 只控制本机播放输出；音量按 5% 步进，拖动滑块自动取消静音，重启后保持。
Future<void> showVolumeSheet(BuildContext context, PlayerController player) {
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
        builder: (context, _) {
          final v = normalizeVolume(player.volume);
          final muted = player.muted;
          final pct = volumePercent(v);
          final label = volumeLabel(v, muted: muted);
          final atDefault = isDefaultVolume(v, muted: muted);
          return Padding(
            padding: const EdgeInsets.fromLTRB(20, 16, 20, 16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(
                      volumeIconFor(v, muted: muted),
                      size: 28,
                      color: muted ? scheme.onSurfaceVariant : scheme.primary,
                    ),
                    const SizedBox(width: 10),
                    Text(
                      muted ? '已静音' : '音量  $label',
                      style: TextStyle(
                        fontSize: 20,
                        fontWeight: FontWeight.w700,
                        color: muted ? scheme.onSurfaceVariant : scheme.onSurface,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                Text(
                  '拖动滑块按 5% 步进调节\n拖动会自动取消静音',
                  textAlign: TextAlign.center,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                      fontSize: 12,
                      height: 1.35,
                      color: scheme.onSurfaceVariant),
                ),
                const SizedBox(height: 8),
                Slider(
                  value: v,
                  min: kVolumeMin,
                  max: kVolumeMax,
                  divisions: kVolumeDivisions,
                  label: '$pct%',
                  onChanged: (x) => player.setVolume(x),
                ),
                Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    OutlinedButton.icon(
                      onPressed: () => player.setMuted(!muted),
                      icon: Icon(
                        muted
                            ? Icons.volume_up_rounded
                            : Icons.volume_off_rounded,
                        size: 18,
                      ),
                      label: Text(muted ? '取消静音' : '静音'),
                    ),
                    const SizedBox(width: 12),
                    TextButton(
                      onPressed: atDefault
                          ? null
                          : () {
                              player.setVolume(1.0);
                              if (player.muted) player.setMuted(false);
                            },
                      child: const Text('恢复 100%'),
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                Text(
                  '只影响本机播放输出，不改变系统音量\n音量与静音状态重启后保持',
                  textAlign: TextAlign.center,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                      fontSize: 11,
                      height: 1.4,
                      color: scheme.onSurfaceVariant),
                ),
              ],
            ),
          );
        },
      ),
    ),
  );
}