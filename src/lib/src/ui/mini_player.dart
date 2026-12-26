import 'source_image.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../state/player_controller.dart';
import 'adaptive.dart';
import 'player_page.dart';
import 'touch_feedback.dart';

/// 迷你播放条：胶囊造型 + 细进度线，点击进全屏。
///
/// [maxWidth] 为空时使用 [AppDensity.miniPlayerMaxWidth]（桌面 720、手机无上限）；
/// 主页非紧凑布局在侧栏 / rail 上方通过根级浮层传入更严格的上限，仍相对整个
/// 窗口水平居中，与推入详情页 [PushedMiniPlayerBar] 的居中基准保持一致。
class MiniPlayer extends StatelessWidget {
  const MiniPlayer({super.key, this.maxWidth});

  final double? maxWidth;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final density = AppDensity.of(context);
    final desktop = density.isDesktop;
    final effectiveMaxWidth = maxWidth ?? density.miniPlayerMaxWidth;
    return Consumer<PlayerController>(
      builder: (context, player, _) {
        final song = player.current;
        if (song == null) return const SizedBox.shrink();
        final bar = Padding(
          padding: desktop
              ? const EdgeInsets.fromLTRB(16, 2, 16, 6)
              : const EdgeInsets.fromLTRB(16, 4, 16, 10),
          child: Material(
            color: scheme.surfaceContainerHigh,
            elevation: 3,
            shadowColor: Colors.black54,
            borderRadius:
                BorderRadius.circular(desktop ? density.cardRadius : 28),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              hoverColor: scheme.surfaceContainerHighest.withValues(alpha: 0.45),
              focusColor: scheme.primary.withValues(alpha: 0.14),
              onTap: TouchFeedback.onTap(() => Navigator.push(
                    context,
                    MaterialPageRoute(builder: (_) => const PlayerPage()),
                  )),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Padding(
                    padding: desktop
                        ? const EdgeInsets.symmetric(
                            horizontal: 12, vertical: 5)
                        : const EdgeInsets.symmetric(
                            horizontal: 12, vertical: 8),
                    child: Row(
                      children: [
                        ClipRRect(
                          borderRadius:
                              BorderRadius.circular(desktop ? 10 : 16),
                          child: sourceImage(song.coverUrl,
                              width: desktop ? 38 : 44,
                              height: desktop ? 38 : 44,
                              fit: BoxFit.cover),
                        ),
                        SizedBox(width: desktop ? 10 : 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(song.name,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                      fontSize: desktop ? 13 : 14,
                                      fontWeight: FontWeight.w700)),
                              Text(player.error ?? song.artistText,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                      fontSize: desktop ? 11.5 : 12.5,
                                      color: player.error != null
                                          ? scheme.error
                                          : scheme.onSurfaceVariant)),
                            ],
                          ),
                        ),
                        // 圆形播放/暂停：Material InkWell 水波纹 + 按压缩放 + 中等震动
                        AppPressable(
                          key: const ValueKey('mini-player-play'),
                          shape: const CircleBorder(),
                          haptic: TouchHaptic.medium,
                          splashColor:
                              scheme.onPrimaryContainer.withValues(alpha: 0.16),
                          onTap: player.toggle,
                          child: Container(
                            width: desktop ? 36 : 44,
                            height: desktop ? 36 : 44,
                            decoration: BoxDecoration(
                              color: scheme.primaryContainer,
                              shape: BoxShape.circle,
                            ),
                            child: Icon(
                              player.playing
                                  ? Icons.pause_rounded
                                  : Icons.play_arrow_rounded,
                              size: desktop ? 20 : 24,
                              color: scheme.onPrimaryContainer,
                            ),
                          ),
                        ),
                        IconButton(
                          tooltip: '下一首',
                          constraints: desktop
                              ? BoxConstraints.tightFor(
                                  width: density.iconButtonSize,
                                  height: density.iconButtonSize)
                              : null,
                          padding: desktop ? EdgeInsets.zero : null,
                          onPressed: TouchFeedback.onTap(player.next,
                              haptic: TouchHaptic.medium),
                          icon: Icon(Icons.skip_next_rounded,
                              size: desktop ? 20 : 24),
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
                        minHeight: desktop ? 2 : 3,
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
        return MouseRegion(
          cursor: SystemMouseCursors.click,
          child: Center(
            heightFactor: 1,
            child: ConstrainedBox(
              key: const ValueKey('mini-player-shell'),
              constraints: BoxConstraints(maxWidth: effectiveMaxWidth),
              child: bar,
            ),
          ),
        );
      },
    );
  }
}

/// 推入路由（歌单 / 专辑 / 歌手 / 账号 / 排行榜等）共用的底部播放条容器。
///
/// 只在这个底部栏内监听 [PlayerController]，当前歌曲或播放状态变化时不会
/// 重建整页、也不会打断列表滚动。批量操作条存在时播放条在上、批量条在下，
/// 一起交给 Scaffold.bottomNavigationBar，由 Scaffold 自动给正文让出高度。
/// 找不到 PlayerController 的独立测试/预览环境保持只显示批量条或留空。
class PushedMiniPlayerBar extends StatelessWidget {
  const PushedMiniPlayerBar({super.key, this.batchBar});

  final Widget? batchBar;

  @override
  Widget build(BuildContext context) {
    PlayerController? player;
    try {
      player = Provider.of<PlayerController>(context);
    } catch (_) {
      player = null;
    }
    final hasSong = player?.current != null;
    if (!hasSong) return batchBar ?? const SizedBox.shrink();
    final mini = SafeArea(top: false, child: const MiniPlayer());
    if (batchBar == null) return mini;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [mini, batchBar!],
    );
  }
}
