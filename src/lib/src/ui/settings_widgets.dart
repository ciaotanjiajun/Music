import 'package:flutter/material.dart';

import 'adaptive.dart';
import 'touch_feedback.dart';

/// 设置页统一分组卡片：官方 [Card]（走全局 CardTheme，按密度覆盖圆角）。
/// 标题与列表共用左右 20dp 内边线，避免排布忽高忽低。
class SettingsSectionCard extends StatelessWidget {
  const SettingsSectionCard({
    super.key,
    required this.title,
    required this.child,
  });

  final String title;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final density = AppDensity.of(context);
    return Card(
      margin: EdgeInsets.zero,
      color: scheme.surfaceContainerLow,
      elevation: 0,
      surfaceTintColor: Colors.transparent,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(density.cardRadius),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: EdgeInsets.fromLTRB(
              density.isDesktop ? 16 : 20,
              density.isDesktop ? 14 : 18,
              density.isDesktop ? 16 : 20,
              6,
            ),
            child: Text(
              title,
              style: TextStyle(
                fontSize: density.isDesktop ? 14 : 15,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
          Padding(
            padding: EdgeInsets.fromLTRB(
              density.isDesktop ? 8 : 12,
              0,
              density.isDesktop ? 8 : 12,
              10,
            ),
            child: child,
          ),
        ],
      ),
    );
  }
}

/// 设置项统一的图标底座：官方 [CircleAvatar]，柔和中性底 + 主题色图标。
class SettingsIconBox extends StatelessWidget {
  const SettingsIconBox(this.icon, {super.key, this.color, this.size = 38});

  final IconData icon;
  final Color? color;
  final double size;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return CircleAvatar(
      radius: size / 2,
      backgroundColor: scheme.surfaceContainerHighest,
      child: Icon(
        icon,
        size: size * 0.50,
        color: color ?? scheme.primary,
      ),
    );
  }
}

/// 主设置页的二级菜单入口行：官方 [ListTile]，行高、左右内边线与点击反馈
/// 统一交给 ListTileTheme 和 TouchFeedback。
class SettingsNavRow extends StatelessWidget {
  const SettingsNavRow({
    super.key,
    required this.icon,
    required this.title,
    this.value,
    required this.onTap,
    this.trailing,
  });

  final IconData icon;
  final String title;
  final String? value;
  final VoidCallback? onTap;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final density = AppDensity.of(context);
    final trailingWidget = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (value != null)
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 132),
            child: Text(
              value!,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: density.isDesktop ? 12.5 : 13,
                color: scheme.onSurfaceVariant,
              ),
            ),
          ),
        if (trailing != null) ...[
          if (value != null) const SizedBox(width: 6),
          trailing!,
        ] else ...[
          const SizedBox(width: 4),
          Icon(
            Icons.chevron_right_rounded,
            size: 20,
            color: scheme.onSurfaceVariant,
          ),
        ],
      ],
    );
    // ListTile 需要最近的 Material 祖先才能绘制背景/水波纹；部分设置面板外层
    // 只提供 DecoratedBox，这里补一层透明 Material，不改变卡片底色。
    return Material(
      type: MaterialType.transparency,
      child: ListTile(
        contentPadding: EdgeInsets.symmetric(
          horizontal: density.isDesktop ? 10 : 8,
        ),
        minTileHeight: density.isDesktop ? density.listRowHeight : 56,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(density.isDesktop ? 12 : 16),
        ),
        leading: SettingsIconBox(icon),
        horizontalTitleGap: density.isDesktop ? 12 : 14,
        title: Text(
          title,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(fontSize: density.isDesktop ? 13.5 : 15),
        ),
        trailing: trailingWidget,
        onTap: TouchFeedback.onTap(onTap),
      ),
    );
  }
}

/// 设置页行内开关：官方 [SwitchListTile]，与 [SettingsNavRow] 同一高度节奏。
class SettingsSwitchRow extends StatelessWidget {
  const SettingsSwitchRow({
    super.key,
    required this.icon,
    required this.title,
    required this.value,
    required this.onChanged,
  });

  final IconData icon;
  final String title;
  final bool value;
  final ValueChanged<bool>? onChanged;

  @override
  Widget build(BuildContext context) {
    final density = AppDensity.of(context);
    return Material(
      type: MaterialType.transparency,
      child: SwitchListTile(
        contentPadding: EdgeInsets.symmetric(
          horizontal: density.isDesktop ? 10 : 8,
        ),
        minTileHeight: density.isDesktop ? density.listRowHeight : 56,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(density.isDesktop ? 12 : 16),
        ),
        secondary: SettingsIconBox(icon),
        title: Text(
          title,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(fontSize: density.isDesktop ? 13.5 : 15),
        ),
        value: value,
        onChanged: TouchFeedback.onChanged(onChanged),
      ),
    );
  }
}
