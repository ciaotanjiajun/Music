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

import 'adaptive.dart';
import 'touch_feedback.dart';

/// 页面左右统一内边距。
const double kPageGutter = 16;

/// 插件页内部的二级横滑页签与该页一级横滑手势之间的桥。
///
/// 二级 `TabBarView` 挂载时把 [TabController] 交给外层；外层在每次横向
/// 滑动结束时据此判断：滑动方向在二级页签里还有下一给时，由二级页签
/// 自己消费；已经滑到二级页签的头/尾时，才把这一次横滑交给一级页签。
class NestedTabHandle {
  TabController? _controller;

  void attach(TabController controller) {
    _controller = controller;
  }

  void detach(TabController controller) {
    if (identical(_controller, controller)) _controller = null;
  }

  bool get active => _controller != null;
  int get index => _controller?.index ?? 0;
  int get length => _controller?.length ?? 1;
}

/// 一级主页页签和页面内部横向 PageView 之间共享的边界手势快照。
///
/// 本地曲库自己用 PageView 横滑切 6 个页签；首页外层监听横滑时先看这个
/// 快照：内部还有下一给时让内部消费，已经到首/尾才切换一级大页签。
class SwipeEdgeHandle {
  int index = 0;
  int length = 1;
  bool active = false;

  void update({
    required int index,
    required int length,
    required bool active,
  }) {
    this.index = index;
    this.length = length;
    this.active = active;
  }
}

/// 紧凑布局（<600dp）里悬浮迷你播放条 + 底部导航胶囊压住内容时，滚动列表
/// 底部要额外让出的高度。迷你条自身高度约 77dp（44 封面 + 上下 8 + 3 进度 +
/// 外上 4 / 外下 10），再多留 15dp 呼吸位；底部导航高度由首页按安全区另加。
const double kHomeFloatingMiniReserve = 92;

/// 非紧凑布局（侧边栏 / NavigationRail）里根级悬浮迷你播放条的底部占位：
/// 桌面密度下播放条约 58dp 高，再留 18dp 呼吸位；手机横屏保持移动密度时
/// 继续使用 [kHomeFloatingMiniReserve]。
const double kHomeDesktopMiniReserve = 76;

/// 把悬浮迷你播放条（以及紧凑布局的底部导航）占据的底部空间传给首页内
/// 各个可滚动页面：紧凑布局里内容从悬浮控件下面滚过，非紧凑布局里迷你播放条
/// 也改为根级底部浮层；列表末尾统一补上这段 padding，最后一项能滚到悬浮控件上方。
class HomeFloatingMiniInset extends InheritedWidget {
  const HomeFloatingMiniInset({
    super.key,
    required this.bottom,
    required super.child,
  });

  final double bottom;

  static double of(BuildContext context) =>
      context
          .dependOnInheritedWidgetOfExactType<HomeFloatingMiniInset>()
          ?.bottom ??
      0;

  @override
  bool updateShouldNotify(HomeFloatingMiniInset oldWidget) =>
      oldWidget.bottom != bottom;
}

/// 根页面滚动列表的底部 padding：基础值 + 悬浮迷你条占位。
double homeScrollBottom(BuildContext context, double base) =>
    base + HomeFloatingMiniInset.of(context);

/// 独立压栈页面（带 AppBar 的详情 / 设置 / 插件管理等）的列表底部 padding。
///
/// Android 15+ 强制 edge-to-edge 后，Scaffold.body 会一直画到系统手势条背后；
/// 统一把 `MediaQuery.padding.bottom` 叠进滚动列表尾部留白，最后一行不会被手势条压住。
double pageBottomInset(BuildContext context, [double base = 24]) =>
    base + MediaQuery.paddingOf(context).bottom;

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
    final density = AppDensity.of(context);
    final gutter = density.pageGutter;
    return LayoutBuilder(
      builder: (context, constraints) {
        final compact = !density.isDesktop && constraints.maxWidth < 520;
        final titleFontSize = compact
            ? kPageTitleCompact
            : (density.isDesktop ? density.titleSize : kPageTitleWide);
        final titleWeight = FontWeight.w800;
        // 中英混排会触发系统字体回退，若行盒由字形指标决定，回退字体的更高行高
        // 会把页签栏和整页内容一起往下推。固定 strut 让所有标题只由字号和行高
        // 决定，不受实际字形和回退字体影响。
        final titleStyle = TextStyle(
          fontSize: titleFontSize,
          height: 1.12,
          letterSpacing: compact ? -0.6 : -0.3,
          fontWeight: titleWeight,
        );
        final titleStrut = StrutStyle(
          fontSize: titleFontSize,
          height: 1.12,
          leading: 0,
          forceStrutHeight: true,
          fontWeight: titleWeight,
        );
        final block = Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: titleStyle,
              strutStyle: titleStrut,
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
            padding: EdgeInsets.fromLTRB(gutter, 4, 12, 8),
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
        // 非紧凑页头统一最小行高，让没有操作按钮的页面（设置、插件）
        // 与带操作按钮的本地页标题垂直中心保持一致。
        final minRowHeight =
            density.isDesktop ? density.iconButtonSize : density.buttonHeight;
        return Padding(
          padding: EdgeInsets.fromLTRB(
              gutter, density.isDesktop ? 12 : 16, gutter, 8),
          child: ConstrainedBox(
            constraints: BoxConstraints(minHeight: minRowHeight),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.center,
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
    final density = AppDensity.of(context);
    final compact =
        !density.isDesktop && MediaQuery.sizeOf(context).width < 520;
    final actionHeight =
        density.isDesktop ? density.buttonHeight : (compact ? 46.0 : 48.0);
    return FilledButton.icon(
      onPressed: onPressed,
      style: FilledButton.styleFrom(
        backgroundColor: scheme.primaryContainer,
        foregroundColor: scheme.onPrimaryContainer,
        disabledBackgroundColor: scheme.surfaceContainerHighest,
        disabledForegroundColor: scheme.onSurface.withValues(alpha: 0.38),
        minimumSize: Size(0, actionHeight),
        padding: EdgeInsets.symmetric(horizontal: density.isDesktop ? 14 : 18),
        textStyle: TextStyle(
            fontSize: density.isDesktop ? 13.5 : 14,
            fontWeight: FontWeight.w700),
        shape: const StadiumBorder(),
      ),
      icon: Icon(icon, size: density.isDesktop ? 20 : 22),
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
    final density = AppDensity.of(context);
    final side = density.isDesktop ? density.iconButtonSize : 44.0;
    return IconButton(
      tooltip: tooltip,
      onPressed: onPressed,
      style: IconButton.styleFrom(
        backgroundColor:
            active ? scheme.primaryContainer : scheme.surfaceContainerHigh,
        foregroundColor: active ? scheme.onPrimaryContainer : scheme.onSurface,
        disabledBackgroundColor: scheme.surfaceContainerLow,
        disabledForegroundColor: scheme.onSurface.withValues(alpha: 0.38),
        minimumSize: Size(side, side),
        maximumSize: Size(side, side),
        padding: EdgeInsets.zero,
      ),
      icon: Icon(icon, size: density.isDesktop ? 20 : 22),
    );
  }
}

/// 让 PageView 的页签页在滑走 / 切走之后保持存活（不丢已加载数据与滚动位置）。
class KeepAlivePage extends StatefulWidget {
  const KeepAlivePage({super.key, required this.child});

  final Widget child;

  @override
  State<KeepAlivePage> createState() => _KeepAlivePageState();
}

class _KeepAlivePageState extends State<KeepAlivePage>
    with AutomaticKeepAliveClientMixin {
  @override
  bool get wantKeepAlive => true;

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return widget.child;
  }
}

/// 页面级滚动页签：官方 [TabBar] + [TabController]。
///
/// 横向滚动、指示块动画、快速连点与无障碍语义全部交给 Flutter SDK；
/// 外观只通过 TabBarTheme / TabBar 官方参数还原成柔和胶囊样式。
class PageTabs extends StatefulWidget {
  const PageTabs({
    super.key,
    required this.labels,
    required this.selected,
    required this.onSelected,
    this.compact = false,
    this.controller,
  });

  final List<String> labels;
  final int selected;
  final ValueChanged<int> onSelected;

  /// 紧凑样式：六项以上的移动端页签用更小的左右留白一字排开。
  final bool compact;

  /// 可选外部 [TabController]（如插件页同时驱动 TabBarView 时传入）。
  final TabController? controller;

  @override
  State<PageTabs> createState() => _PageTabsState();
}

class _PageTabsState extends State<PageTabs>
    with SingleTickerProviderStateMixin {
  TabController? _ownController;

  TabController get _controller => widget.controller ?? _ownController!;

  int _clamped(int index) {
    final max = widget.labels.length - 1;
    if (max < 0) return 0;
    return index.clamp(0, max);
  }

  void _ensureOwnController() {
    if (widget.controller != null) {
      _ownController?.dispose();
      _ownController = null;
      return;
    }
    final length = widget.labels.isEmpty ? 1 : widget.labels.length;
    final current = _ownController;
    if (current == null || current.length != length) {
      current?.dispose();
      _ownController = TabController(
        length: length,
        vsync: this,
        initialIndex: _clamped(widget.selected),
      );
    }
  }

  @override
  void initState() {
    super.initState();
    _ensureOwnController();
  }

  @override
  void didUpdateWidget(covariant PageTabs oldWidget) {
    super.didUpdateWidget(oldWidget);
    final structureChanged = oldWidget.labels.length != widget.labels.length ||
        !_sameLabels(oldWidget.labels, widget.labels);
    final externalChanged = oldWidget.controller != widget.controller;
    if (externalChanged || (widget.controller == null && structureChanged)) {
      _ensureOwnController();
      return;
    }
    if (widget.controller == null &&
        oldWidget.selected != widget.selected &&
        widget.labels.isNotEmpty) {
      final target = _clamped(widget.selected);
      if (_controller.index != target) _controller.animateTo(target);
    }
  }

  static bool _sameLabels(List<String> a, List<String> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  @override
  void dispose() {
    _ownController?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final labels = widget.labels;
    if (labels.isEmpty) return const SizedBox.shrink();
    final scheme = Theme.of(context).colorScheme;
    final height = widget.compact ? 32.0 : 38.0;
    final radius = BorderRadius.circular(widget.compact ? 14 : 18);
    final baseStyle = DefaultTextStyle.of(context).style;
    final fontSize = widget.compact ? 12.5 : 13.5;
    final selectedStyle = baseStyle.copyWith(
      fontSize: fontSize,
      fontWeight: FontWeight.w700,
      color: scheme.onSecondaryContainer,
    );
    final idleStyle = baseStyle.copyWith(
      fontSize: fontSize,
      fontWeight: FontWeight.w500,
      color: scheme.onSurfaceVariant,
    );
    final indicator = BoxDecoration(
      color: scheme.secondaryContainer,
      borderRadius: radius,
    );
    return SizedBox(
      height: height,
      child: TabBarTheme(
        data: TabBarThemeData(
          indicator: indicator,
          indicatorSize: TabBarIndicatorSize.tab,
          dividerColor: Colors.transparent,
          labelColor: scheme.onSecondaryContainer,
          unselectedLabelColor: scheme.onSurfaceVariant,
          labelStyle: selectedStyle,
          unselectedLabelStyle: idleStyle,
          overlayColor: const WidgetStatePropertyAll(Colors.transparent),
        ),
        child: TabBar(
          controller: _controller,
          isScrollable: true,
          tabAlignment: TabAlignment.start,
          labelPadding:
              EdgeInsets.symmetric(horizontal: widget.compact ? 12 : 15),
          padding: EdgeInsets.zero,
          indicator: indicator,
          indicatorSize: TabBarIndicatorSize.tab,
          indicatorPadding: EdgeInsets.zero,
          // 自定义胶囊不需要默认 2dp 下划线预留，否则文字会整体上移 1dp。
          indicatorWeight: 0,
          indicatorAnimation: TabIndicatorAnimation.linear,
          dividerColor: Colors.transparent,
          dividerHeight: 0,
          labelColor: scheme.onSecondaryContainer,
          unselectedLabelColor: scheme.onSurfaceVariant,
          labelStyle: selectedStyle,
          unselectedLabelStyle: idleStyle,
          // 只保留指示块滑动与文字选中态，不要 InkWell 按压高亮 / 水波纹。
          overlayColor: const WidgetStatePropertyAll(Colors.transparent),
          splashFactory: NoSplash.splashFactory,
          splashBorderRadius: radius,
          onTap: (i) {
            TouchFeedback.fire(TouchHaptic.selection);
            widget.onSelected(i);
          },
          tabs: [
            for (final label in labels) Tab(height: height, text: label),
          ],
        ),
      ),
    );
  }
}

/// 页面内固定二级切换与设置小切换：官方 [TabBar] + 本地 [TabController]。
///
/// 为什么不用 [SegmentedButton]：它的内部实现会把每段 shape 强制替换成无圆角的
/// RoundedRectangleBorder，SegmentedButtonTheme 的圆角对中间选中段不生效，二级
/// 页签选中块会变成方块。这里改用固定单行、等宽铺满且不横向滚动的官方 [TabBar]，
/// 通过胶囊 [BoxDecoration]、`indicatorWeight: 0` 与 [FittedBox] 还原圆角与窄屏适配。
class PageSubTabs extends StatefulWidget {
  const PageSubTabs({
    super.key,
    required this.labels,
    required this.selected,
    required this.onSelected,
    this.height = 32,
    this.radius = 14,
    this.indicatorColor,
    this.selectedTextColor,
    this.unselectedTextColor,
    this.fontSize = 12.5,
    this.labelKeys,
  });

  final List<String> labels;
  final int selected;
  final ValueChanged<int> onSelected;
  final double height;
  final double radius;
  final Color? indicatorColor;
  final Color? selectedTextColor;
  final Color? unselectedTextColor;
  final double fontSize;
  final List<Key?>? labelKeys;

  @override
  State<PageSubTabs> createState() => _PageSubTabsState();
}

class _PageSubTabsState extends State<PageSubTabs>
    with TickerProviderStateMixin {
  TabController? _controller;

  int get _length => widget.labels.isEmpty ? 1 : widget.labels.length;

  int _clamped(int index) => index.clamp(0, _length - 1);

  void _createController() {
    _controller?.dispose();
    _controller = TabController(
      length: _length,
      vsync: this,
      initialIndex: _clamped(widget.selected),
    );
  }

  @override
  void initState() {
    super.initState();
    _createController();
  }

  @override
  void didUpdateWidget(covariant PageSubTabs oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.labels.length != widget.labels.length) {
      _createController();
      return;
    }
    if (oldWidget.selected != widget.selected && widget.labels.isNotEmpty) {
      final target = _clamped(widget.selected);
      if (_controller!.index != target) _controller!.animateTo(target);
    }
  }

  @override
  void dispose() {
    _controller?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final labels = widget.labels;
    if (labels.isEmpty) return const SizedBox.shrink();
    final scheme = Theme.of(context).colorScheme;
    final baseStyle = DefaultTextStyle.of(context).style;
    final selectedStyle = baseStyle.copyWith(
      fontSize: widget.fontSize,
      fontWeight: FontWeight.w700,
      color: widget.selectedTextColor ?? scheme.onSecondaryContainer,
    );
    final idleStyle = baseStyle.copyWith(
      fontSize: widget.fontSize,
      fontWeight: FontWeight.w500,
      color: widget.unselectedTextColor ?? scheme.onSurfaceVariant,
    );
    final radius = BorderRadius.circular(widget.radius);
    final indicator = BoxDecoration(
      color: widget.indicatorColor ?? scheme.secondaryContainer,
      borderRadius: radius,
    );
    return LayoutBuilder(
      builder: (context, constraints) {
        final narrow =
            constraints.hasBoundedWidth && constraints.maxWidth < 400;
        final labelPadding =
            EdgeInsets.symmetric(horizontal: narrow ? 2.0 : 4.0);
        final bar = SizedBox(
          height: widget.height,
          child: TabBarTheme(
            data: TabBarThemeData(
              indicator: indicator,
              indicatorSize: TabBarIndicatorSize.tab,
              dividerColor: Colors.transparent,
              labelColor:
                  widget.selectedTextColor ?? scheme.onSecondaryContainer,
              unselectedLabelColor:
                  widget.unselectedTextColor ?? scheme.onSurfaceVariant,
              labelStyle: selectedStyle,
              unselectedLabelStyle: idleStyle,
              overlayColor: const WidgetStatePropertyAll(Colors.transparent),
            ),
            child: TabBar(
              controller: _controller,
              isScrollable: false,
              tabAlignment: TabAlignment.fill,
              labelPadding: labelPadding,
              padding: EdgeInsets.zero,
              indicator: indicator,
              indicatorSize: TabBarIndicatorSize.tab,
              indicatorPadding: EdgeInsets.zero,
              // 与 PageTabs 同理：自定义胶囊不需要默认下划线留白。
              indicatorWeight: 0,
              indicatorAnimation: TabIndicatorAnimation.linear,
              dividerColor: Colors.transparent,
              dividerHeight: 0,
              labelColor:
                  widget.selectedTextColor ?? scheme.onSecondaryContainer,
              unselectedLabelColor:
                  widget.unselectedTextColor ?? scheme.onSurfaceVariant,
              labelStyle: selectedStyle,
              unselectedLabelStyle: idleStyle,
              // 与 PageTabs 一致：关闭按压高亮与水波纹，避免和指示块滑动叠成两套动画。
              overlayColor: const WidgetStatePropertyAll(Colors.transparent),
              splashFactory: NoSplash.splashFactory,
              splashBorderRadius: radius,
              onTap: (i) {
                TouchFeedback.fire(TouchHaptic.selection);
                if (i != _clamped(widget.selected)) {
                  widget.onSelected(i);
                }
              },
              tabs: [
                for (var i = 0; i < labels.length; i++)
                  Tab(
                    height: widget.height,
                    child: KeyedSubtree(
                      key: widget.labelKeys != null &&
                              i < widget.labelKeys!.length
                          ? (widget.labelKeys![i] ??
                              ValueKey('page-sub-tab-$i'))
                          : ValueKey('page-sub-tab-$i'),
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Text(
                          labels[i],
                          maxLines: 1,
                          softWrap: false,
                          textAlign: TextAlign.center,
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        );
        // Row 等无界宽度场景（设置页「方形 / 圆形」小切换）给一个稳定的
        // 等宽宽度，避免非滚动 TabBar 的 Expanded 在无界约束下报错。
        if (constraints.hasBoundedWidth) return bar;
        final fallbackWidth = labels.length <= 2 ? 120.0 : labels.length * 60.0;
        return SizedBox(width: fallbackWidth, child: bar);
      },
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

/// 页面级搜索框：本地曲库与在线搜索页共用同一套外观。
///
/// 圆角胶囊、surfaceContainerHigh 填充、无描边；左右留白与 [kPageGutter] 对齐，
/// 高度、字号、图标尺寸不随页面变化。右侧操作统一走 [PageSearchAction]。
class PageSearchField extends StatelessWidget {
  const PageSearchField({
    super.key,
    required this.controller,
    required this.hintText,
    this.onChanged,
    this.onSubmitted,
    this.suffixIcon,
    this.autofocus = false,
    this.padding = const EdgeInsets.fromLTRB(kPageGutter, 2, kPageGutter, 8),
  });

  final TextEditingController controller;
  final String hintText;
  final ValueChanged<String>? onChanged;
  final ValueChanged<String>? onSubmitted;
  final Widget? suffixIcon;
  final bool autofocus;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final radius = BorderRadius.circular(26);
    final border = OutlineInputBorder(
      borderRadius: radius,
      borderSide: BorderSide.none,
    );
    return Padding(
      padding: padding,
      child: TextField(
        controller: controller,
        autofocus: autofocus,
        textInputAction: TextInputAction.search,
        onChanged: onChanged,
        onSubmitted: onSubmitted,
        style: const TextStyle(fontSize: 15),
        decoration: InputDecoration(
          isDense: true,
          hintText: hintText,
          hintStyle: TextStyle(fontSize: 14.5, color: scheme.onSurfaceVariant),
          contentPadding: const EdgeInsets.symmetric(vertical: 15),
          prefixIcon: Icon(Icons.search_rounded,
              size: 21, color: scheme.onSurfaceVariant),
          prefixIconConstraints:
              const BoxConstraints(minWidth: 46, minHeight: 46),
          suffixIcon: suffixIcon,
          suffixIconConstraints:
              const BoxConstraints(minWidth: 44, minHeight: 44),
          filled: true,
          fillColor: scheme.surfaceContainerHigh,
          border: border,
          enabledBorder: border,
          focusedBorder: border,
        ),
      ),
    );
  }
}

/// 搜索框右侧的图标按钮（清除 / 搜索语法等），两页统一 40dp 热区与 19dp 图标。
class PageSearchAction extends StatelessWidget {
  const PageSearchAction({
    super.key,
    required this.icon,
    required this.tooltip,
    required this.onPressed,
    this.iconSize = 19,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback? onPressed;
  final double iconSize;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return IconButton(
      tooltip: tooltip,
      onPressed: onPressed,
      padding: EdgeInsets.zero,
      constraints: const BoxConstraints(minWidth: 40, minHeight: 40),
      iconSize: iconSize,
      color: scheme.onSurfaceVariant,
      icon: Icon(icon, size: iconSize),
    );
  }
}

/// 页面级空态 / 无结果态：本地曲库与在线搜索页共用同一套居中排版。
///
/// 56dp 图标 + 16dp w700 标题 + 13.5dp 说明 + 可选胶囊操作按钮。
class PageEmptyState extends StatelessWidget {
  const PageEmptyState({
    super.key,
    required this.icon,
    required this.title,
    this.subtitle,
    this.actions = const <Widget>[],
  });

  final IconData icon;
  final String title;
  final String? subtitle;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 24),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 460),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 56, color: scheme.onSurfaceVariant),
              const SizedBox(height: 12),
              Text(title,
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                      fontSize: 16, fontWeight: FontWeight.w700)),
              if (subtitle != null && subtitle!.isNotEmpty) ...[
                const SizedBox(height: 6),
                Text(
                  subtitle!,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                      fontSize: 13.5,
                      height: 1.45,
                      color: scheme.onSurfaceVariant),
                ),
              ],
              if (actions.isNotEmpty) ...[
                const SizedBox(height: 18),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  alignment: WrapAlignment.center,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: actions,
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
