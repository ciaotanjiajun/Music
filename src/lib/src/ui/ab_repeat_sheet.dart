import 'package:flutter/material.dart';

import '../library/ab_repeat.dart';
import '../state/player_controller.dart';

/// A-B 循环设置面板：Material 3 纯色底部面板，无渐变。
///
/// 设点取「当前播放位置」；只对当前歌曲生效，切歌或把进度拖出片段范围会自动解除。
Future<void> showAbRepeatSheet(
    BuildContext context, PlayerController player) {
  final scheme = Theme.of(context).colorScheme;
  return showModalBottomSheet<void>(
    context: context,
    backgroundColor: scheme.surfaceContainerHigh,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
    ),
    builder: (ctx) => SafeArea(
      child: _AbRepeatBody(player: player, scheme: scheme),
    ),
  );
}

class _AbRepeatBody extends StatefulWidget {
  const _AbRepeatBody({required this.player, required this.scheme});
  final PlayerController player;
  final ColorScheme scheme;

  @override
  State<_AbRepeatBody> createState() => _AbRepeatBodyState();
}

class _AbRepeatBodyState extends State<_AbRepeatBody> {
  String? _hint;

  @override
  Widget build(BuildContext context) {
    final scheme = widget.scheme;
    return ListenableBuilder(
      listenable: widget.player,
      builder: (context, _) {
        final player = widget.player;
        final a = player.abStartMs;
        final b = player.abEndMs;
        final active = player.abRepeatActive;
        return Padding(
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text('A-B 循环',
                  style: TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w700,
                      color: scheme.onSurface)),
              const SizedBox(height: 4),
              Text(player.current?.name ?? '当前歌曲',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style:
                      TextStyle(fontSize: 12, color: scheme.onSurfaceVariant)),
              const SizedBox(height: 14),
              Text(abSummary(a, b),
                  textAlign: TextAlign.center,
                  style: TextStyle(
                      fontSize: active ? 20 : 16,
                      fontWeight: FontWeight.w700,
                      color: a == null
                          ? scheme.onSurfaceVariant
                          : (active ? scheme.primary : scheme.onSurface))),
              const SizedBox(height: 6),
              StreamBuilder<Duration>(
                stream: player.positionStream,
                builder: (context, snap) {
                  final pos = snap.data ?? Duration.zero;
                  return Text('当前 ${formatAbTime(pos.inMilliseconds)}',
                      style: TextStyle(
                          fontSize: 12, color: scheme.onSurfaceVariant));
                },
              ),
              if (_hint != null) ...[
                const SizedBox(height: 4),
                Text(_hint!,
                    style: TextStyle(fontSize: 12, color: scheme.error)),
              ],
              const SizedBox(height: 14),
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  OutlinedButton(
                    onPressed: () {
                      final ok = player.setAbStart();
                      setState(() => _hint = ok ? null : '当前曲目太短，无法设置 A 点');
                    },
                    child: const Text('设 A 点'),
                  ),
                  const SizedBox(width: 12),
                  FilledButton(
                    onPressed: a == null
                        ? null
                        : () {
                            final ok = player.setAbEnd();
                            setState(() => _hint = ok
                                ? null
                                : 'B 点需在 A 点之后至少 1 秒');
                          },
                    child: const Text('设 B 点'),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              TextButton(
                onPressed: a == null && b == null
                    ? null
                    : () {
                        player.clearAbRepeat();
                        setState(() => _hint = null);
                      },
                child: const Text('清除 A-B'),
              ),
              Text(
                  '先设 A 点再设 B 点，播到 B 点自动跳回 A 点\n至少间隔 1 秒，切歌或把进度拖出片段范围会自动解除',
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
    );
  }
}