/// 三大页（本地曲库 / 在线插件 / 设置）共用的页面骨骼。
///
/// 之前每个页面各写一套：本地曲库是 30px 大标题 + 右侧 tonal 圆钮 + 胶囊分段，
/// 插件页只有一行 TabBar（连页面标题都没有），设置页又是 24/28px 标题 + 卡片。
/// 切页签时字号、边距、按钮形状全变，观感像三个 App 拼在一起。
///
/// 这里把「标题 / 说明 / 主操作 / 分段导航 / 内容边距」定成一套规格：
/// - 标题：手机 28dp、宽屏 22dp，w800，字距收紧；
/// - 说明：12.5dp，onSurfaceVariant；
/// - 主操作：primaryContainer 胶囊（[PagePrimaryAction]）与 44dp tonal 圆钮
///   （[PageTonalAction]）；
/// - 分段：统一 [PageTabs]（页面级）/ [PageSubTabs]（页面内二级）；
/// - 边距：一律 16dp（[kPageGutter]）。
///
/// 新增页面直接复用这些组件，别再自己拼一套 TextStyle 和按钮。
library;

import 'package:flutter/material.dart';

/// 页面左右统一内边距。
const double kPageGutter = 16;

/// 页面标题字号（手机 / 宽屏）。
const double kPageTitleCompact = 28;
const double kPageTitleWide = 22;

/// 分段导航的纵向占位（内容区起始线一致）。
const double kPageTabsGap = 8;

/// 页面头部：标题 + 可选说明 + 可选操作。
///
/// 手机（< 520dp）：标题独占一行，操作折到第二行横向滚动——360dp 竖屏放不下
/// 「播放 + 随机 + 扫描 + 刷新」四个控件，硬挤会把尾部按钮画丢（红线 27）。
/// 宽屏：标题与操作同一行，操作右对齐。
class PageHeader extends StatelessWidget {
  const PageHeader({
    super.key,
    required this.title,
    this.subtitle,
    this.actions = const <Widget>[],
    this.leading,
  });

  final String title;
  final String? subtitle;
  final List<Widget> actions;

  /// 左侧返回（文件夹页内下钻这类场景）。
  final Widget? leading;

  /// 操作之间统一 8dp 间距，调用方不用自己插 SizedBox。
  static List<Widget> _spaced(List<Widget> items) => [
        for (var i = 0; i < items.length; i++) ...[
          if (i > 0) const SizedBox(width: 8),
          items[i],
        ],
      ];

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return LayoutBuilder(
      builder: (context, constraints) {
        final compact = constraints.maxWidth < 520;
        final block = Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: compact ? kPageTitleCompact : kPageTitleWide,
                height: 1.12,
                letterSpacing: compact ? -0.6 : -0.3,
                fontWeight: FontWeight.w800,
              ),
            ),
            if (subtitle != null && subtitle!.isNotEmpty) ...[
              SizedBox(height: compact ? 4 : 2),
              Text(
                subtitle!,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: compact ? 12.5 : 12,
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ],
          ],
        );
        if (compact) {
          return Padding(
            padding: const EdgeInsets.fromLTRB(kPageGutter, 4, 12, 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (leading != null)
                  Row(
                    children: [
                      leading!,
                      const SizedBox(width: 10),
                      Expanded(child: block),
                    ],
                  )
                else
                  block,
                if (actions.isNotEmpty) ...[
                  const SizedBox(height: 12),
                  SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: _spaced(actions),
                    ),
                  ),
                ],
              ],
            ),
          );
        }
        return Padding(
          padding: const EdgeInsets.fromLTRB(kPageGutter, 16, kPageGutter, 8),
          child: Row(
            children: [
              if (leading != null)
                Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: leading!,
                ),
              Flexible(child: block),
              if (actions.isNotEmpty) ...[
                const SizedBox(width: 12),
                ..._spaced(actions),
              ],
            ],
          ),
        );
      },
    );
  }
}

/// 主操作：primaryContainer 胶囊，比次级操作高一档。
class PagePrimaryAction extends StatelessWidget {
  const PagePrimaryAction({
    super.key,
    required this.label,
    required this.onPressed,
    this.icon = Icons.play_arrow_rounded,
  });

  final String label;
  final VoidCallback? onPressed;
  final IconData icon;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final compact = MediaQuery.sizeOf(context).width < 520;
    return FilledButton.icon(
      onPressed: onPressed,
      style: FilledButton.styleFrom(
        backgroundColor: scheme.primaryContainer,
        foregroundColor: scheme.onPrimaryContainer,
        disabledBackgroundColor: scheme.surfaceContainerHighest,
        disabledForegroundColor: scheme.onSurface.withValues(alpha: 0.38),
        minimumSize: Size(0, compact ? 46 : 48),
        padding: const EdgeInsets.symmetric(horizontal: 18),
        textStyle: const TextStyle(fontSize: 14, fontWeight: FontWeight.w700),
        shape: const StadiumBorder(),
      ),
      icon: Icon(icon, size: 22),
      label: Text(label),
    );
  }
}

/// 次级操作：44dp tonal 圆钮。整页所有图标操作都走它，避免有的方有的圆。
class PageTonalAction extends StatelessWidget {
  const PageTonalAction({
    super.key,
    required this.icon,
    required this.tooltip,
    required this.onPressed,
    this.active = false,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback? onPressed;
  final bool active;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return IconButton(
      tooltip: tooltip,
      onPressed: onPressed,
      style: IconButton.styleFrom(
        backgroundColor:
            active ? scheme.primaryContainer : scheme.surfaceContainerHigh,
        foregroundColor: active ? scheme.onPrimaryContainer : scheme.onSurface,
        disabledBackgroundColor: scheme.surfaceContainerLow,
        disabledForegroundColor: scheme.onSurface.withValues(alpha: 0.38),
        minimumSize: const Size(44, 44),
        maximumSize: const Size(44, 44),
        padding: EdgeInsets.zero,
      ),
      icon: Icon(icon, size: 22),
    );
  }
}

/// 页面级分段导航（本地曲库的六个页签、插件页的发现/歌单/播客/搜索）。
///
/// 用与页面按钮同族的胶囊语汇；窄屏放不下时横向滚动，不做省略号。
class PageTabs extends StatelessWidget {
  const PageTabs({
    super.key,
    required this.labels,
    required this.selected,
    required this.onSelected,
  });

  final List<String> labels;
  final int selected;
  final ValueChanged<int> onSelected;

  @override
  Widget build(BuildContext context) {
    if (labels.isEmpty) return const SizedBox.shrink();
    final index = selected.clamp(0, labels.length - 1);
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: SegmentedButton<int>(
        showSelectedIcon: false,
        segments: [
          for (var i = 0; i < labels.length; i++)
            ButtonSegment<int>(value: i, label: Text(labels[i])),
        ],
        selected: {index},
        onSelectionChanged: (s) => onSelected(s.first),
      ),
    );
  }
}

/// 页面内二级分段（歌单页的四组、播客页的播客/听书）。
///
/// 比 [PageTabs] 小一号：用小胶囊 chips，和页面级分段拉开层级，
/// 不会出现两排一样重的控件抢视线。
class PageSubTabs extends StatelessWidget {
  const PageSubTabs({
    super.key,
    required this.labels,
    required this.selected,
    required this.onSelected,
  });

  final List<String> labels;
  final int selected;
  final ValueChanged<int> onSelected;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final labelStyle =
        Theme.of(context).textTheme.labelLarge?.copyWith(fontSize: 13);
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        children: [
          for (var i = 0; i < labels.length; i++)
            Padding(
              padding: EdgeInsets.only(right: i == labels.length - 1 ? 0 : 8),
              child: ChoiceChip(
                label: Text(labels[i]),
                selected: i == selected,
                showCheckmark: false,
                labelStyle: labelStyle,
                visualDensity: VisualDensity.compact,
                padding: const EdgeInsets.symmetric(horizontal: 10),
                selectedColor: scheme.secondaryContainer,
                backgroundColor: scheme.surfaceContainerHigh,
                side: BorderSide.none,
                shape: const StadiumBorder(),
                onSelected: (_) => onSelected(i),
              ),
            ),
        ],
      ),
    );
  }
}

/// 内容区小节标题（「推荐歌单」「歌曲」这类）。
///
/// 统一 17dp w800；右侧可挂一个轻量的「全部」入口。
class PageSectionTitle extends StatelessWidget {
  const PageSectionTitle(this.title, {super.key, this.trailing});

  final String title;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Expanded(
          child: Text(
            title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              fontSize: 17,
              fontWeight: FontWeight.w800,
              letterSpacing: -0.2,
            ),
          ),
        ),
        if (trailing != null) trailing!,
      ],
    );
  }
}