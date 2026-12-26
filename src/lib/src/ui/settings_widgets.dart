import 'adaptive.dart';
import 'package:flutter/material.dart';

import 'touch_feedback.dart';

/// 设置页统一分组卡片：无描边 tonal 卡，标题与列表共用左右 20dp 内边线。
/// 所有设置行的行高、图标底座与文字基线在这里统一，避免排布忽高忽低。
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
    return Container(
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(density.cardRadius),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: EdgeInsets.fromLTRB(density.isDesktop ? 16 : 20,
                density.isDesktop ? 14 : 18, density.isDesktop ? 16 : 20, 6),
            child: Text(title,
                style: TextStyle(
                    fontSize: density.isDesktop ? 14 : 15,
                    fontWeight: FontWeight.w700)),
          ),
          Padding(
            padding: EdgeInsets.fromLTRB(
                density.isDesktop ? 8 : 12, 0, density.isDesktop ? 8 : 12, 10),
            child: child,
          ),
        ],
      ),
    );
  }
}

/// 设置项统一的图标底座（柔和中性底 + 主题色图标，不再用大块彩底切割列表）。
class SettingsIconBox extends StatelessWidget {
  const SettingsIconBox(this.icon, {super.key, this.color, this.size = 38});

  final IconData icon;
  final Color? color;
  final double size;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest,
        shape: BoxShape.circle,
      ),
      alignment: Alignment.center,
      child: Icon(icon, size: size * 0.50, color: color ?? scheme.primary),
    );
  }
}

/// 主设置页的二级菜单入口行：固定行高、同一左右内边线、无分隔线。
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
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: InkWell(
        borderRadius: BorderRadius.circular(density.isDesktop ? 12 : 16),
        hoverColor: scheme.surfaceContainerHighest.withValues(alpha: 0.55),
        focusColor: scheme.primary.withValues(alpha: 0.14),
        onTap: TouchFeedback.onTap(onTap),
        child: ConstrainedBox(
          constraints: BoxConstraints(
            minHeight: density.isDesktop ? density.listRowHeight : 0,
          ),
          child: Padding(
            padding: EdgeInsets.symmetric(
                horizontal: density.isDesktop ? 10 : 8,
                vertical: density.isDesktop ? 4 : 9),
            child: Row(
              children: [
                SettingsIconBox(icon),
                SizedBox(width: density.isDesktop ? 12 : 14),
                Expanded(
                  child: Text(title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: density.isDesktop ? 13.5 : 15)),
                ),
                if (value != null)
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 132),
                    child: Text(value!,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                            fontSize: density.isDesktop ? 12.5 : 13,
                            color: scheme.onSurfaceVariant)),
                  ),
                if (trailing != null) ...[
                  const SizedBox(width: 6),
                  trailing!,
                ] else ...[
                  const SizedBox(width: 4),
                  Icon(Icons.chevron_right_rounded,
                      size: 20, color: scheme.onSurfaceVariant),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 设置页行内开关：与 [SettingsNavRow] 同一高度节奏，不再堆副标题小字。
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
    return Padding(
      padding: EdgeInsets.symmetric(
          horizontal: density.isDesktop ? 10 : 8,
          vertical: density.isDesktop ? 1 : 3),
      child: ConstrainedBox(
        constraints: BoxConstraints(
          minHeight: density.isDesktop ? density.listRowHeight : 0,
        ),
        child: Row(
          children: [
            SettingsIconBox(icon),
            SizedBox(width: density.isDesktop ? 12 : 14),
            Expanded(
              child: Text(title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: density.isDesktop ? 13.5 : 15)),
            ),
            Switch(
              value: value,
              onChanged: TouchFeedback.onChanged(onChanged),
            ),
          ],
        ),
      ),
    );
  }
}