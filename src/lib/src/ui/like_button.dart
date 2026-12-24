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
    final likedCtl = context.watch<LikedController>();
    // 不同插件的歌曲 id 可能相同：红心状态必须按歌曲所属 sourceId 读写，
    // 当前账号与歌曲来自不同来源时沿用该来源已绑定的 uid，不跨源串状态。
    final effectiveSourceId =
        sourceId.trim().isNotEmpty ? sourceId.trim() : auth.api.id;
    final uid = auth.api.id == effectiveSourceId
        ? (auth.profile?.userId ?? 0)
        : likedCtl.activeUidForSource(effectiveSourceId);
    final isLiked =
        likedCtl.isLiked(songId, sourceId: effectiveSourceId, uid: uid);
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
                await context.read<LikedController>().toggle(
                      songId,
                      sourceId: effectiveSourceId,
                      uid: uid,
                    );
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
