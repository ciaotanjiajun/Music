import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../state/auth_controller.dart';
import '../state/liked_controller.dart';
import 'touch_feedback.dart';

/// 红心按钮：喜欢 / 取消喜欢（加入 / 移出「我喜欢的音乐」）。
class LikeButton extends StatelessWidget {
  const LikeButton({
    super.key,
    required this.songId,
    this.sourceId = '',
    this.size = 24,
    this.color,
    this.enabled = true,
  });

  final int songId;

  /// 歌曲所属插件 id；非空时喜欢请求按来源路由。
  final String sourceId;
  final double size;
  final Color? color;

  /// 仅对在线歌曲生效；本地歌曲（无在线 id）请传 false。
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final auth = context.watch<AuthController>();
    if (auth.api.supports('playlist.readOnly')) {
      return const SizedBox.shrink();
    }
    final loggedIn = auth.isLoggedIn;
    final isLiked = context.watch<LikedController>().isLiked(songId);
    final canUse = enabled && loggedIn;
    return IconButton(
      tooltip: !loggedIn
          ? authNeedLoginText(auth.phase,
              signIn: '登录后可添加到我喜欢的音乐', offline: '离线中，暂时加不了喜欢')
          : isLiked
              ? '取消喜欢'
              : '添加到我喜欢的音乐',
      iconSize: size,
      splashRadius: size,
      icon: Icon(
        isLiked ? Icons.favorite_rounded : Icons.favorite_outline_rounded,
        color: isLiked ? scheme.error : (color ?? scheme.onSurfaceVariant),
      ),
      onPressed: canUse
          ? TouchFeedback.onTap(() async {
              final messenger = ScaffoldMessenger.of(context);
              try {
                await context
                    .read<LikedController>()
                    .toggle(songId, sourceId: sourceId);
              } catch (_) {
                messenger.showSnackBar(
                  const SnackBar(content: Text('操作失败，请重试')),
                );
              }
            }, haptic: TouchHaptic.medium)
          : null,
    );
  }
}
