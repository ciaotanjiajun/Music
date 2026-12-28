import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../state/auth_controller.dart';
import '../state/liked_controller.dart';
import 'motion.dart';
import 'touch_feedback.dart';

/// 红心按钮：喜欢 / 取消喜欢（加入 / 移出「我喜欢的音乐」）。
class LikeButton extends StatefulWidget {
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
  State<LikeButton> createState() => _LikeButtonState();
}

class _LikeButtonState extends State<LikeButton> {
  /// 同一按钮的请求进行中标记：连点只提交一次，避免重复 like/unlike。
  bool _busy = false;
  bool _pressed = false;

  Future<void> _onTap() async {
    if (_busy) return;
    final auth = context.read<AuthController>();
    final likedCtl = context.read<LikedController>();
    // 在 await 前保存 root ScaffoldMessenger；请求完成时按钮/页面可能已卸载重建。
    final messenger = ScaffoldMessenger.maybeOf(context);
    final effectiveSourceId = widget.sourceId.trim().isNotEmpty
        ? widget.sourceId.trim()
        : auth.api.id;
    final uid = auth.api.id == effectiveSourceId
        ? (auth.profile?.userId ?? 0)
        : likedCtl.activeUidForSource(effectiveSourceId);

    setState(() => _busy = true);
    try {
      // toggle 内部先同步乐观更新红心，再发请求，红心点击即变。
      final liked = await likedCtl.toggle(
        widget.songId,
        sourceId: effectiveSourceId,
        uid: uid,
      );
      messenger?.showSnackBar(
        SnackBar(content: Text(liked ? '已添加到我喜欢' : '已取消喜欢')),
      );
    } catch (_) {
      messenger?.showSnackBar(
        const SnackBar(content: Text('操作失败，请重试')),
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final auth = context.watch<AuthController>();
    // 显式声明 like 的插件即使在只读歌单模式下也允许红心；未声明 like 的
    // 旧只读插件保持原有隐藏行为。
    if (auth.api.supports('playlist.readOnly') && !auth.api.supports('like')) {
      return const SizedBox.shrink();
    }
    final loggedIn = auth.isLoggedIn;
    final likedCtl = context.watch<LikedController>();
    // 不同插件的歌曲 id 可能相同：红心状态必须按歌曲所属 sourceId 读写，
    // 当前账号与歌曲来自不同来源时沿用该来源已绑定的 uid，不跨源串状态。
    final effectiveSourceId = widget.sourceId.trim().isNotEmpty
        ? widget.sourceId.trim()
        : auth.api.id;
    final uid = auth.api.id == effectiveSourceId
        ? (auth.profile?.userId ?? 0)
        : likedCtl.activeUidForSource(effectiveSourceId);
    final isLiked =
        likedCtl.isLiked(widget.songId, sourceId: effectiveSourceId, uid: uid);
    final canUse = widget.enabled && loggedIn && !_busy;
    final target = isLiked ? 1.0 : 0.0;
    final idleColor = widget.color ?? scheme.onSurfaceVariant;
    final icon = TweenAnimationBuilder<double>(
      tween: Tween<double>(begin: target, end: target),
      duration: AppMotion.smallState,
      curve: AppCurve.decelerate,
      builder: (context, t, _) {
        final color = Color.lerp(idleColor, scheme.error, t)!;
        return AnimatedSwitcher(
          duration: AppMotion.smallState,
          switchInCurve: AppCurve.decelerate,
          switchOutCurve: AppCurve.accelerate,
          transitionBuilder: (child, animation) {
            return FadeTransition(
              opacity: animation,
              child: ScaleTransition(
                scale: Tween<double>(begin: 0.8, end: 1.0).animate(animation),
                child: child,
              ),
            );
          },
          child: Icon(
            isLiked ? Icons.favorite_rounded : Icons.favorite_outline_rounded,
            key: ValueKey(isLiked ? 'liked' : 'unliked'),
            size: widget.size,
            color: color,
          ),
        );
      },
    );
    return Listener(
      onPointerDown: (_) {
        if (canUse) setState(() => _pressed = true);
      },
      onPointerUp: (_) {
        if (_pressed) setState(() => _pressed = false);
      },
      onPointerCancel: (_) {
        if (_pressed) setState(() => _pressed = false);
      },
      child: AnimatedScale(
        scale: _pressed && canUse ? 0.96 : 1.0,
        duration: AppMotion.press,
        curve: AppCurve.press,
        child: IconButton(
          tooltip: !loggedIn
              ? authNeedLoginText(auth.phase,
                  signIn: '登录后可添加到我喜欢的音乐', offline: '离线中，暂时加不了喜欢')
              : isLiked
                  ? '取消喜欢'
                  : '添加到我喜欢的音乐',
          iconSize: widget.size,
          splashRadius: widget.size,
          icon: icon,
          onPressed: canUse
              ? TouchFeedback.onTap(_onTap, haptic: TouchHaptic.medium)
              : null,
        ),
      ),
    );
  }
}
