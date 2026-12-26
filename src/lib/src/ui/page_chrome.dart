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

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart';

import 'adaptive.dart';
import 'theme.dart' show AppCurve, AppMotion;
import 'touch_feedback.dart';

/// 页面左右统一内边距。
const double kPageGutter = 16;

/// 一级 / 二级页签切换时长与曲线：与登录方式分段滑块保持同一动效口径。
const Duration kPageTabSwitchDuration = AppMotion.tab;

/// 把连续页位置（如 `PageController.page`）适配成 [Animation<double>]，
/// 供 [PageTabs]/[PageSubTabs] 的滑块与文字高亮逐帧跟手。
class PageIndexAnimation extends ChangeNotifier implements Animation<double> {
  PageIndexAnimation([double initial = 0]) : _value = initial;

  double _value;

  @override
  double get value => _value;

  @override
  AnimationStatus get status => AnimationStatus.completed;

  @override
  bool get isAnimating => false;

  @override
  bool get isCompleted => true;

  @override
  bool get isDismissed => false;

  @override
  bool get isForwardOrCompleted => true;

  @override
  void addStatusListener(AnimationStatusListener listener) {}

  @override
  void removeStatusListener(AnimationStatusListener listener) {}

  @override
  Animation<U> drive<U>(Animatable<U> child) => child.animate(this);

  @override
  String toStringDetails() => 'PageIndexAnimation(${_value.toStringAsFixed(3)})';

  void setValue(double next) {
    if (next.isNaN || next.isInfinite) return;
    if ((next - _value).abs() < 0.0005) return;
    _value = next;
    notifyListeners();
  }
}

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
        final block = Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: compact
                    ? kPageTitleCompact
                    : (density.isDesktop ? density.titleSize : kPageTitleWide),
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
        return Padding(
          padding: EdgeInsets.fromLTRB(
              gutter, density.isDesktop ? 12 : 16, gutter, 8),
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
    final density = AppDensity.of(context);
    final compact = !density.isDesktop && MediaQuery.sizeOf(context).width < 520;
    final actionHeight = density.isDesktop
        ? density.buttonHeight
        : (compact ? 46.0 : 48.0);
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
            fontSize: density.isDesktop ? 13.5 : 14, fontWeight: FontWeight.w700),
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

/// 页面级分段导航（本地曲库的六个页签、插件页的发现/歌单/播客/搜索）。
///
/// 2026-12-19：去掉 SegmentedButton 的外框与竖分割线，改成无边框胶囊页签，
/// 选中只铺一层柔和底色，避免把页面「切开」。窄屏横向滚动，不做省略号。
class PageTabs extends StatelessWidget {
  const PageTabs({
    super.key,
    required this.labels,
    required this.selected,
    required this.onSelected,
    this.compact = false,
    this.animation,
  });

  final List<String> labels;
  final int selected;
  final ValueChanged<int> onSelected;

  /// 可选的外部连续位置动画（如 `TabController.animation` 或
  /// `PageController.page` 适配器），值域为 `0..labels.length-1`。
  /// 传入后滑块与文字高亮都由同一进度驱动，横滑时连续跟手。
  final Animation<double>? animation;

  /// 紧凑样式：六项以上的移动端页签（如本地曲库）用更小的左右留白一字排开，
  /// 避免最后一项被屏幕右缘切成半个字。仍可横向滚动兜底窄屏。
  final bool compact;

  @override
  Widget build(BuildContext context) => _SlidingSoftTabs(
        labels: labels,
        selected: selected,
        onSelected: onSelected,
        compact: compact,
        animation: animation,
        gap: 4,
        indicatorKey: const ValueKey('page-tabs-indicator'),
      );
}

/// 页面内二级分段（歌单页的收藏歌手/收藏专辑、播客页的播客/听书）与设置页
/// 小切换共用。固定单行、固定顺序、固定左对齐，不横向滚动也不自动居中；
/// 选中时只移动高亮指示块，标签位置和宽度不变。
class PageSubTabs extends StatelessWidget {
  const PageSubTabs({
    super.key,
    required this.labels,
    required this.selected,
    required this.onSelected,
    this.animation,
  });

  final List<String> labels;
  final int selected;
  final ValueChanged<int> onSelected;

  /// 可选的外部连续位置动画（如 `TabController.animation`）。
  final Animation<double>? animation;

  @override
  Widget build(BuildContext context) => _FixedSoftTabs(
        labels: labels,
        selected: selected,
        onSelected: onSelected,
        animation: animation,
        indicatorKey: const ValueKey('page-sub-tabs-indicator'),
      );
}

/// 无边框胶囊页签 + 独立定位指示滑块。
///
/// 选中态先在本地同步提交，再通知父级；即使父级要等接口加载完才重建，
/// 文字高亮也会在点击当帧立即切换，滑块从当前位置以 240ms 平滑过渡到
/// 目标页签。首次布局和标签数量变化直接定位，不播放位移动画。
/// 横向滚动只把当前项直接定位到视口中间，不参与高亮和滑块定位。
class _SlidingSoftTabs extends StatefulWidget {
  const _SlidingSoftTabs({
    required this.labels,
    required this.selected,
    required this.onSelected,
    required this.compact,
    required this.gap,
    required this.indicatorKey,
    this.animation,
  });

  final List<String> labels;
  final int selected;
  final ValueChanged<int> onSelected;
  final bool compact;
  final double gap;
  final Key indicatorKey;
  final Animation<double>? animation;

  @override
  State<_SlidingSoftTabs> createState() => _SlidingSoftTabsState();
}

class _SlidingSoftTabsState extends State<_SlidingSoftTabs>
    with SingleTickerProviderStateMixin {
  final ScrollController _scroll = ScrollController();
  final GlobalKey _viewportKey = GlobalKey();
  final GlobalKey _stackKey = GlobalKey();
  List<GlobalKey> _keys = const [];
  List<GlobalKey> _tabKeys = const [];
  late final AnimationController _anim;
  int _visualIndex = 0;
  Rect? _fromRect;
  Rect? _toRect;
  List<double> _fromWeights = const [];
  List<double> _toWeights = const [];
  List<Rect?> _cachedRects = const [];
  bool _disableAnimations = false;

  int _clamp(int i) {
    final max = widget.labels.length - 1;
    if (max < 0) return 0;
    return i.clamp(0, max);
  }

  double get _eased => AppCurve.decelerate.transform(_anim.value);

  List<double> _targetWeights(int index) => List<double>.generate(
      widget.labels.length, (i) => i == index ? 1.0 : 0.0);

  double _internalWeightAt(int i) {
    if (i < 0) return 0.0;
    if (i >= _fromWeights.length || i >= _toWeights.length) {
      return i == _visualIndex ? 1.0 : 0.0;
    }
    final t = _eased;
    return _fromWeights[i] + (_toWeights[i] - _fromWeights[i]) * t;
  }

  double _externalPosition() {
    final max = (widget.labels.length - 1).toDouble();
    if (max <= 0) return 0;
    final raw = widget.animation?.value ?? widget.selected.toDouble();
    if (raw.isNaN || raw.isInfinite) return _clamp(widget.selected).toDouble();
    return raw.clamp(0.0, max).toDouble();
  }

  /// 滑块与文字高亮共用同一个进度值；外部动画（TabController / PageController）
  /// 直接按连续位置取值，内部模式按单控制器插值。
  double _weightAt(int i) {
    if (_disableAnimations) return _clamp(widget.selected) == i ? 1.0 : 0.0;
    if (widget.animation != null) {
      final p = _externalPosition();
      return (1.0 - (p - i).abs()).clamp(0.0, 1.0);
    }
    return _internalWeightAt(i);
  }

  Rect? _rectAtPosition(double p) {
    final rects = _cachedRects;
    if (rects.isEmpty || rects.length != widget.labels.length) return null;
    if (rects.any((r) => r == null)) return null;
    if (p <= 0) return rects.first;
    final maxIndex = rects.length - 1;
    if (p >= maxIndex) return rects.last;
    final i = p.floor().clamp(0, maxIndex - 1);
    final t = p - i;
    return Rect.lerp(rects[i], rects[i + 1], t);
  }

  Rect? get _internalIndicatorRect {
    final from = _fromRect;
    final to = _toRect;
    if (from == null) return to;
    if (to == null) return from;
    return Rect.lerp(from, to, _eased);
  }

  Rect? get _indicatorRect {
    if (_disableAnimations) {
      return _measureTab(_clamp(widget.selected)) ??
          _rectAtPosition(_clamp(widget.selected).toDouble());
    }
    if (widget.animation != null) return _rectAtPosition(_externalPosition());
    return _internalIndicatorRect;
  }

  @override
  void initState() {
    super.initState();
    _anim = AnimationController(
      vsync: this,
      duration: AppMotion.tab,
      value: 1.0,
    );
    _visualIndex = _clamp(widget.selected);
    _syncKeys();
    _fromWeights = _toWeights = _targetWeights(_visualIndex);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _syncIndicator(snap: true);
      _reveal(animate: false);
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final disable = MediaQuery.maybeOf(context)?.disableAnimations ?? false;
    if (disable != _disableAnimations) {
      _disableAnimations = disable;
      if (disable) {
        _anim.stop();
        _anim.value = 1.0;
        _fromRect = null;
        _toRect = null;
        _fromWeights = _toWeights = _targetWeights(_clamp(widget.selected));
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _syncIndicator(snap: true);
        });
      }
    }
  }

  @override
  void didUpdateWidget(covariant _SlidingSoftTabs oldWidget) {
    super.didUpdateWidget(oldWidget);
    final structureChanged = oldWidget.labels.length != widget.labels.length ||
        !listEquals(oldWidget.labels, widget.labels);
    _syncKeys();
    if (structureChanged) {
      _snapToSelection();
      return;
    }
    if (!identical(widget.animation, oldWidget.animation)) {
      _visualIndex = _clamp(widget.selected);
      _anim.stop();
      _anim.value = 1.0;
      _fromRect = null;
      _toRect = null;
      _fromWeights = _toWeights = _targetWeights(_visualIndex);
      _cachedRects = const [];
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _syncIndicator(snap: true);
      });
      _reveal(animate: false);
      return;
    }
    // 只有父级明确改变了 selected 才同步外部选择。父级为了显示 loading
    // 重建但 selected 还没更新时，不能把已经点亮的页签和滑块拽回旧位置。
    if (widget.selected != oldWidget.selected) {
      final target = _clamp(widget.selected);
      if (widget.animation != null) {
        _visualIndex = target;
        _reveal(animate: true);
      } else if (target != _visualIndex) {
        _startTransition(target);
        _reveal(animate: true);
      }
    }
  }

  void _syncKeys() {
    if (_keys.length == widget.labels.length) return;
    _keys = List.generate(widget.labels.length, (_) => GlobalKey());
    _tabKeys = List.generate(widget.labels.length, (_) => GlobalKey());
  }

  Rect? _measureTab(int i) {
    if (i < 0 || i >= _tabKeys.length) return null;
    final stackBox = _stackKey.currentContext?.findRenderObject() as RenderBox?;
    final tabBox = _tabKeys[i].currentContext?.findRenderObject() as RenderBox?;
    if (stackBox == null || tabBox == null || !tabBox.hasSize) return null;
    final offset = tabBox.localToGlobal(Offset.zero, ancestor: stackBox);
    return offset & tabBox.size;
  }

  List<Rect?> _measureAllTabs() => [
        for (var i = 0; i < widget.labels.length; i++) _measureTab(i),
      ];

  bool _rectsDiffer(List<Rect?> a, List<Rect?> b) {
    if (a.length != b.length) return true;
    for (var i = 0; i < a.length; i++) {
      final x = a[i];
      final y = b[i];
      if (x == null || y == null) {
        if (x != y) return true;
      } else if ((x.left - y.left).abs() > 0.01 ||
          (x.top - y.top).abs() > 0.01 ||
          (x.width - y.width).abs() > 0.01 ||
          (x.height - y.height).abs() > 0.01) {
        return true;
      }
    }
    return false;
  }

  void _snapToSelection() {
    _visualIndex = _clamp(widget.selected);
    _anim.stop();
    _anim.value = 1.0;
    _fromRect = null;
    _toRect = null;
    _fromWeights = _toWeights = _targetWeights(_visualIndex);
    _cachedRects = const [];
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _syncIndicator(snap: true);
      _reveal(animate: false);
    });
  }

  void _startTransition(int target) {
    if (target < 0 || target >= widget.labels.length) return;
    final targetRect = _measureTab(target);
    if (_disableAnimations || targetRect == null) {
      _snapToSelection();
      return;
    }
    final currentRect = _internalIndicatorRect ?? targetRect;
    final fromWeights = [
      for (var i = 0; i < widget.labels.length; i++) _internalWeightAt(i),
    ];
    setState(() {
      _visualIndex = target;
      _fromRect = currentRect;
      _toRect = targetRect;
      _fromWeights = fromWeights;
      _toWeights = _targetWeights(target);
    });
    _anim.forward(from: 0.0);
  }

  /// 校准指示块矩形。[snap] 为真时直接落位，首次布局/标签结构变化不播动画。
  void _syncIndicator({bool snap = false}) {
    if (widget.animation != null || _disableAnimations) {
      final rects = _measureAllTabs();
      if (!_rectsDiffer(_cachedRects, rects)) return;
      setState(() => _cachedRects = rects);
      return;
    }
    final rect = _measureTab(_visualIndex);
    if (rect == null) return;
    if (snap) {
      _anim.stop();
      _anim.value = 1.0;
      final weights = _targetWeights(_visualIndex);
      final same = _fromRect == rect &&
          _toRect == rect &&
          listEquals(_fromWeights, weights) &&
          listEquals(_toWeights, weights);
      if (!same) {
        setState(() {
          _fromRect = rect;
          _toRect = rect;
          _fromWeights = weights;
          _toWeights = weights;
        });
      }
      return;
    }
    if (_anim.isAnimating) {
      if (_toRect != rect) setState(() => _toRect = rect);
      return;
    }
    final weights = _targetWeights(_visualIndex);
    if (_fromRect != rect ||
        _toRect != rect ||
        !listEquals(_fromWeights, weights) ||
        !listEquals(_toWeights, weights)) {
      setState(() {
        _fromRect = rect;
        _toRect = rect;
        _fromWeights = weights;
        _toWeights = weights;
      });
    }
  }

  void _handleTap(int i) {
    if (i < 0 || i >= widget.labels.length) return;
    if (widget.animation != null) {
      _visualIndex = i;
      widget.onSelected(i);
      _reveal(animate: true, target: i);
      return;
    }
    if (i != _visualIndex) {
      _startTransition(i);
    } else if (_internalIndicatorRect == null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _syncIndicator(snap: true);
      });
    }
    // 先同步启动本地滑块与文字过渡，再通知父级切换页面/Tab；
    // 数据加载只影响内容区，不阻塞或不同步动画。
    widget.onSelected(i);
    _reveal(animate: true, target: i);
  }

  /// 只滚动页签条自己的 ScrollController，把选中项平滑滚入视口中间。
  /// 首次布局直接定位；后续使用与滑块一致的 240ms decelerate 动画，不再整行瞬移。
  /// 不能使用 Scrollable.ensureVisible，避免带动外层首页 PageView。
  void _reveal({bool animate = true, int? target}) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || widget.labels.isEmpty || !_scroll.hasClients) return;
      final index = (target ?? _visualIndex).clamp(0, _keys.length - 1);
      final tabBox =
          _keys[index].currentContext?.findRenderObject() as RenderBox?;
      final viewportBox =
          _viewportKey.currentContext?.findRenderObject() as RenderBox?;
      if (tabBox == null || viewportBox == null) return;
      final viewportLeft = viewportBox.localToGlobal(Offset.zero).dx;
      final tabLeft = tabBox.localToGlobal(Offset.zero).dx;
      final position = _scroll.position;
      final destination = (_scroll.offset +
              (tabLeft - viewportLeft) +
              tabBox.size.width / 2 -
              viewportBox.size.width / 2)
          .clamp(0.0, position.maxScrollExtent)
          .toDouble();
      if ((destination - position.pixels).abs() < 0.5) return;
      if (!animate || _disableAnimations) {
        _scroll.jumpTo(destination);
      } else {
        _scroll.animateTo(
          destination,
          duration: AppMotion.tab,
          curve: AppCurve.decelerate,
        );
      }
    });
  }

  @override
  void dispose() {
    _anim.dispose();
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final labels = widget.labels;
    if (labels.isEmpty) return const SizedBox.shrink();
    final scheme = Theme.of(context).colorScheme;
    final radius = BorderRadius.circular(widget.compact ? 14 : 18);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _syncIndicator();
    });
    return SingleChildScrollView(
      key: _viewportKey,
      controller: _scroll,
      scrollDirection: Axis.horizontal,
      child: AnimatedBuilder(
        animation: Listenable.merge([
          _anim,
          if (widget.animation != null) widget.animation!,
        ]),
        builder: (context, _) {
          final indicator = _indicatorRect;
          return Stack(
            key: _stackKey,
            children: [
              if (indicator != null)
                Positioned(
                  left: indicator.left,
                  top: indicator.top,
                  width: indicator.width,
                  height: indicator.height,
                  child: IgnorePointer(
                    key: widget.indicatorKey,
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: scheme.secondaryContainer,
                        borderRadius: radius,
                      ),
                    ),
                  ),
                ),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (var i = 0; i < labels.length; i++)
                    Padding(
                      key: _keys[i],
                      padding: EdgeInsets.only(
                          right: i == labels.length - 1 ? 0 : widget.gap),
                      child: _SoftTab(
                        key: _tabKeys[i],
                        label: labels[i],
                        highlight: _weightAt(i),
                        compact: widget.compact,
                        onTap: () => _handleTap(i),
                        foreground: scheme.onSecondaryContainer,
                        idleForeground: scheme.onSurfaceVariant,
                      ),
                    ),
                ],
              ),
            ],
          );
        },
      ),
    );
  }
}

class _FixedSoftTabs extends StatefulWidget {
  const _FixedSoftTabs({
    required this.labels,
    required this.selected,
    required this.onSelected,
    required this.indicatorKey,
    this.animation,
  });

  final List<String> labels;
  final int selected;
  final ValueChanged<int> onSelected;
  final Key indicatorKey;
  final Animation<double>? animation;

  @override
  State<_FixedSoftTabs> createState() => _FixedSoftTabsState();
}

class _FixedSoftTabsState extends State<_FixedSoftTabs>
    with SingleTickerProviderStateMixin {
  final GlobalKey _stackKey = GlobalKey();
  List<GlobalKey> _tabKeys = const [];
  late final AnimationController _anim;
  int _visualIndex = 0;
  Rect? _fromRect;
  Rect? _toRect;
  List<double> _fromWeights = const [];
  List<double> _toWeights = const [];
  List<Rect?> _cachedRects = const [];
  bool _disableAnimations = false;

  int _clamp(int i) {
    final max = widget.labels.length - 1;
    if (max < 0) return 0;
    return i.clamp(0, max);
  }

  double get _eased => AppCurve.decelerate.transform(_anim.value);

  List<double> _targetWeights(int index) => List<double>.generate(
      widget.labels.length, (i) => i == index ? 1.0 : 0.0);

  double _externalPosition() {
    final max = (widget.labels.length - 1).toDouble();
    if (max <= 0) return 0;
    final raw = widget.animation?.value ?? widget.selected.toDouble();
    if (raw.isNaN || raw.isInfinite) return _clamp(widget.selected).toDouble();
    return raw.clamp(0.0, max).toDouble();
  }

  double _weightAt(int i) {
    if (i < 0) return 0.0;
    if (_disableAnimations) return _clamp(widget.selected) == i ? 1.0 : 0.0;
    if (widget.animation != null) {
      final p = _externalPosition();
      return (1.0 - (p - i).abs()).clamp(0.0, 1.0);
    }
    if (i >= _fromWeights.length || i >= _toWeights.length) {
      return i == _visualIndex ? 1.0 : 0.0;
    }
    final t = _eased;
    return _fromWeights[i] + (_toWeights[i] - _fromWeights[i]) * t;
  }

  Rect? _rectAtPosition(double p) {
    final rects = _cachedRects;
    if (rects.isEmpty || rects.length != widget.labels.length) return null;
    if (rects.any((r) => r == null)) return null;
    if (p <= 0) return rects.first;
    final maxIndex = rects.length - 1;
    if (p >= maxIndex) return rects.last;
    final i = p.floor().clamp(0, maxIndex - 1);
    final t = p - i;
    return Rect.lerp(rects[i], rects[i + 1], t);
  }

  /// 滑块当前位置与文字高亮共用同一个动画进度：始终从当前插值状态出发，
  /// 避免连续点击时回跳，也避免文字先于滑块完成切换。
  Rect? get _indicatorRect {
    if (_disableAnimations) {
      return _measureTab(_clamp(widget.selected)) ??
          _rectAtPosition(_clamp(widget.selected).toDouble());
    }
    if (widget.animation != null) return _rectAtPosition(_externalPosition());
    final from = _fromRect;
    final to = _toRect;
    if (from == null) return to;
    if (to == null) return from;
    return Rect.lerp(from, to, _eased);
  }

  @override
  void initState() {
    super.initState();
    _anim = AnimationController(
      vsync: this,
      duration: AppMotion.tab,
      value: 1.0,
    );
    _visualIndex = _clamp(widget.selected);
    _syncKeys();
    _fromWeights = _toWeights = _targetWeights(_visualIndex);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _syncIndicator(snap: true);
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final disable = MediaQuery.maybeOf(context)?.disableAnimations ?? false;
    if (disable != _disableAnimations) {
      _disableAnimations = disable;
      if (disable) {
        _anim.stop();
        _anim.value = 1.0;
        _fromRect = null;
        _toRect = null;
        _fromWeights = _toWeights = _targetWeights(_clamp(widget.selected));
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _syncIndicator(snap: true);
        });
      }
    }
  }

  @override
  void didUpdateWidget(covariant _FixedSoftTabs oldWidget) {
    super.didUpdateWidget(oldWidget);
    final structureChanged = oldWidget.labels.length != widget.labels.length ||
        !listEquals(oldWidget.labels, widget.labels);
    _syncKeys();
    if (structureChanged) {
      _visualIndex = _clamp(widget.selected);
      _anim.stop();
      _anim.value = 1.0;
      _fromRect = null;
      _toRect = null;
      _fromWeights = _toWeights = _targetWeights(_visualIndex);
      _cachedRects = const [];
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _syncIndicator(snap: true);
      });
      return;
    }
    if (!identical(widget.animation, oldWidget.animation)) {
      _visualIndex = _clamp(widget.selected);
      _anim.stop();
      _anim.value = 1.0;
      _fromRect = null;
      _toRect = null;
      _fromWeights = _toWeights = _targetWeights(_visualIndex);
      _cachedRects = const [];
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _syncIndicator(snap: true);
      });
      return;
    }
    // 父级为了显示 loading 重建但 selected 还没更新时，保留本地已提交的
    // 选择与滑块/文字动画，避免把正在进行的过渡拽回旧位置。
    if (widget.selected != oldWidget.selected) {
      final target = _clamp(widget.selected);
      if (widget.animation != null) {
        _visualIndex = target;
      } else if (target != _visualIndex) {
        _startTransition(target, notify: false);
      }
    }
  }

  void _syncKeys() {
    if (_tabKeys.length == widget.labels.length) return;
    _tabKeys = List.generate(widget.labels.length, (_) => GlobalKey());
  }

  Rect? _measureTab(int i) {
    if (i < 0 || i >= _tabKeys.length) return null;
    final stackBox = _stackKey.currentContext?.findRenderObject() as RenderBox?;
    final tabBox = _tabKeys[i].currentContext?.findRenderObject() as RenderBox?;
    if (stackBox == null || tabBox == null || !tabBox.hasSize) return null;
    final offset = tabBox.localToGlobal(Offset.zero, ancestor: stackBox);
    return offset & tabBox.size;
  }

  List<Rect?> _measureAllTabs() => [
        for (var i = 0; i < widget.labels.length; i++) _measureTab(i),
      ];

  bool _rectsDiffer(List<Rect?> a, List<Rect?> b) {
    if (a.length != b.length) return true;
    for (var i = 0; i < a.length; i++) {
      final x = a[i];
      final y = b[i];
      if (x == null || y == null) {
        if (x != y) return true;
      } else if ((x.left - y.left).abs() > 0.01 ||
          (x.top - y.top).abs() > 0.01 ||
          (x.width - y.width).abs() > 0.01 ||
          (x.height - y.height).abs() > 0.01) {
        return true;
      }
    }
    return false;
  }

  /// 从当前滑块位置与文字高亮权重出发，平滑转向 [target]。
  /// 点击、外部 selected 变化与快速连点都复用同一入口。
  void _startTransition(int target, {bool notify = true}) {
    if (target < 0 || target >= widget.labels.length) return;
    if (_disableAnimations) {
      _visualIndex = target;
      _anim.stop();
      _anim.value = 1.0;
      _fromRect = null;
      _toRect = null;
      _fromWeights = _toWeights = _targetWeights(target);
      if (notify) setState(() {});
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _syncIndicator(snap: true);
      });
      return;
    }
    final targetRect = _measureTab(target);
    final currentRect = _indicatorRect;
    final fromWeights = [
      for (var i = 0; i < widget.labels.length; i++) _weightAt(i),
    ];
    void apply() {
      _visualIndex = target;
      _fromRect = currentRect;
      _toRect = targetRect;
      _fromWeights = fromWeights;
      _toWeights = _targetWeights(target);
    }

    if (notify) {
      setState(apply);
    } else {
      apply();
    }
    if (currentRect != null && targetRect != null) {
      _anim.forward(from: 0.0);
    } else {
      // 极少数布局尚未完成的场景：下一帧直接落位到目标。
      _anim.stop();
      _anim.value = 1.0;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _syncIndicator(snap: true);
      });
    }
  }

  /// 校准指示块目标矩形。[snap] 为真时直接落位，不播放过渡动画；
  /// 首次布局与标签结构变化走 snap，普通布局变化只在空闲时校准。
  void _syncIndicator({bool snap = false}) {
    if (widget.animation != null || _disableAnimations) {
      final rects = _measureAllTabs();
      if (!_rectsDiffer(_cachedRects, rects)) return;
      setState(() => _cachedRects = rects);
      return;
    }
    final rect = _measureTab(_visualIndex);
    if (rect == null) return;
    final targetWeights = _targetWeights(_visualIndex);
    if (snap) {
      _anim.stop();
      _anim.value = 1.0;
      final same = _fromRect == rect &&
          _toRect == rect &&
          listEquals(_fromWeights, targetWeights) &&
          listEquals(_toWeights, targetWeights);
      if (same) return;
      setState(() {
        _fromRect = rect;
        _toRect = rect;
        _fromWeights = targetWeights;
        _toWeights = targetWeights;
      });
      return;
    }
    if (_anim.isAnimating) {
      if (_toRect != rect) {
        setState(() {
          _toRect = rect;
        });
      }
      return;
    }
    final weights = _targetWeights(_visualIndex);
    if (_fromRect != rect ||
        _toRect != rect ||
        !listEquals(_fromWeights, weights) ||
        !listEquals(_toWeights, weights)) {
      setState(() {
        _fromRect = rect;
        _toRect = rect;
        _fromWeights = weights;
        _toWeights = weights;
      });
    }
  }

  void _handleTap(int i) {
    if (i < 0 || i >= widget.labels.length) return;
    if (widget.animation != null) {
      _visualIndex = i;
      widget.onSelected(i);
      return;
    }
    if (i != _visualIndex) {
      _startTransition(i);
    } else if (_indicatorRect == null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _syncIndicator(snap: true);
      });
    }
    // 先同步启动本地滑块与文字过渡，再通知父级切换页面/Tab；
    // 数据加载只影响内容区，不阻塞或不同步动画。
    widget.onSelected(i);
  }

  _SubTabsMetrics _resolveMetrics(
      BuildContext context, List<String> labels, double maxWidth) {
    final baseStyle = DefaultTextStyle.of(context).style;
    final scaler = MediaQuery.textScalerOf(context);
    double measure(String label, double fontSize) {
      final painter = TextPainter(
        text: TextSpan(
          text: label,
          style: baseStyle.copyWith(
            fontSize: fontSize,
            fontWeight: FontWeight.w700,
          ),
        ),
        maxLines: 1,
        textDirection: TextDirection.ltr,
        textScaler: scaler,
      )..layout();
      return painter.width;
    }

    const baseFont = 12.5;
    const basePadding = 12.0;
    const baseGap = 6.0;
    final baseTextWidths = [
      for (final label in labels) measure(label, baseFont)
    ];
    var naturalWidth = 0.0;
    for (final width in baseTextWidths) {
      naturalWidth += width + basePadding * 2;
    }
    naturalWidth += baseGap * (labels.length - 1);
    if (!maxWidth.isFinite || naturalWidth <= maxWidth + 0.01) {
      return _SubTabsMetrics(
        fontSize: baseFont,
        horizontalPadding: basePadding,
        gap: baseGap,
        fillWidth: false,
        totalWidth: naturalWidth,
        textWidths: baseTextWidths,
      );
    }

    // 常见 360dp 下 4~5 个中文页签放不进自然宽度：整行等宽排布，并统一
    // 缩小字号与水平内边距，保证每个标签完整显示、不裁字也不省略。
    final gap = labels.length <= 1 ? 0.0 : 2.0;
    final slotWidth = (maxWidth - gap * (labels.length - 1)) / labels.length;
    const candidates = <double>[
      12.5,
      12.0,
      11.5,
      11.0,
      10.5,
      10.0,
      9.5,
      9.0,
    ];
    for (var c = 0; c < candidates.length; c++) {
      final fontSize = candidates[c];
      var maxText = 0.0;
      for (final label in labels) {
        final width = measure(label, fontSize);
        if (width > maxText) maxText = width;
      }
      final minPadding = c == candidates.length - 1 ? 1.0 : 3.0;
      if (maxText + minPadding * 2 <= slotWidth + 0.01) {
        final padding =
            ((slotWidth - maxText) / 2).clamp(minPadding, basePadding);
        return _SubTabsMetrics(
          fontSize: fontSize,
          horizontalPadding: padding,
          gap: gap,
          fillWidth: true,
          totalWidth: maxWidth,
          textWidths: const [],
        );
      }
    }
    return _SubTabsMetrics(
      fontSize: 9.0,
      horizontalPadding: 1.0,
      gap: gap,
      fillWidth: true,
      totalWidth: maxWidth,
      textWidths: const [],
    );
  }

  @override
  void dispose() {
    _anim.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final labels = widget.labels;
    if (labels.isEmpty) return const SizedBox.shrink();
    final scheme = Theme.of(context).colorScheme;
    final radius = BorderRadius.circular(14);
    // 宽度变化会改变等宽页签的槽位，布局完成后校准一次滑块矩形。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _syncIndicator();
    });
    return LayoutBuilder(
      builder: (context, constraints) {
        final metrics = _resolveMetrics(context, labels, constraints.maxWidth);
        final progress = Listenable.merge([
          _anim,
          if (widget.animation != null) widget.animation!,
        ]);
        return SizedBox(
          width: metrics.fillWidth ? constraints.maxWidth : metrics.totalWidth,
          child: Stack(
            key: _stackKey,
            children: [
              // 滑块与文字共用同一进度与曲线重建。
              AnimatedBuilder(
                animation: progress,
                builder: (context, _) {
                  final indicator = _indicatorRect;
                  if (indicator == null) return const SizedBox.shrink();
                  return Positioned(
                    left: indicator.left,
                    top: indicator.top,
                    width: indicator.width,
                    height: indicator.height,
                    child: IgnorePointer(
                      key: widget.indicatorKey,
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          color: scheme.secondaryContainer,
                          borderRadius: radius,
                        ),
                      ),
                    ),
                  );
                },
              ),
              AnimatedBuilder(
                animation: progress,
                builder: (context, _) {
                  final row = Row(
                    mainAxisSize:
                        metrics.fillWidth ? MainAxisSize.max : MainAxisSize.min,
                    children: [
                      for (var i = 0; i < labels.length; i++) ...[
                        if (i > 0) SizedBox(width: metrics.gap),
                        if (metrics.fillWidth)
                          Expanded(
                            child: KeyedSubtree(
                              key: ValueKey('page-sub-tab-$i'),
                              child: _FixedSoftTab(
                                key: _tabKeys[i],
                                label: labels[i],
                                highlight: _weightAt(i),
                                fontSize: metrics.fontSize,
                                horizontalPadding: metrics.horizontalPadding,
                                onTap: () => _handleTap(i),
                                foreground: scheme.onSecondaryContainer,
                                idleForeground: scheme.onSurfaceVariant,
                              ),
                            ),
                          )
                        else
                          SizedBox(
                            key: ValueKey('page-sub-tab-$i'),
                            width: metrics.textWidths[i] +
                                metrics.horizontalPadding * 2,
                            child: _FixedSoftTab(
                              key: _tabKeys[i],
                              label: labels[i],
                              highlight: _weightAt(i),
                              fontSize: metrics.fontSize,
                              horizontalPadding: metrics.horizontalPadding,
                              onTap: () => _handleTap(i),
                              foreground: scheme.onSecondaryContainer,
                              idleForeground: scheme.onSurfaceVariant,
                            ),
                          ),
                      ],
                    ],
                  );
                  return row;
                },
              ),
            ],
          ),
        );
      },
    );
  }
}

class _SubTabsMetrics {
  const _SubTabsMetrics({
    required this.fontSize,
    required this.horizontalPadding,
    required this.gap,
    required this.fillWidth,
    required this.totalWidth,
    required this.textWidths,
  });

  final double fontSize;
  final double horizontalPadding;
  final double gap;
  final bool fillWidth;
  final double totalWidth;
  final List<double> textWidths;
}

class _FixedSoftTab extends StatefulWidget {
  const _FixedSoftTab({
    super.key,
    required this.label,
    required this.highlight,
    required this.fontSize,
    required this.horizontalPadding,
    required this.onTap,
    required this.foreground,
    required this.idleForeground,
  });

  final String label;

  /// 0 = 未选中，1 = 选中；切换动画期间由滑块同一进度插值得到中间值。
  final double highlight;
  final double fontSize;
  final double horizontalPadding;
  final VoidCallback onTap;
  final Color foreground;
  final Color idleForeground;

  @override
  State<_FixedSoftTab> createState() => _FixedSoftTabState();
}

class _FixedSoftTabState extends State<_FixedSoftTab> {
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final radius = BorderRadius.circular(14);
    final style = TextStyle.lerp(
      TextStyle(
        fontSize: widget.fontSize,
        fontWeight: FontWeight.w500,
        color: widget.idleForeground,
      ),
      TextStyle(
        fontSize: widget.fontSize,
        fontWeight: FontWeight.w700,
        color: widget.foreground,
      ),
      widget.highlight.clamp(0.0, 1.0),
    )!;
    return Material(
      color: Colors.transparent,
      borderRadius: radius,
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: TouchFeedback.onTap(widget.onTap),
        borderRadius: radius,
        // 自绘选中块与文字高亮共用同一个动画进度；禁用 InkWell 默认按压灰块、
        // splash、highlight 与 hover 覆盖，避免点击时出现「先灰块、后色块」。
        overlayColor: kSelfDrawnSelectionOverlay,
        splashFactory: NoSplash.splashFactory,
        splashColor: Colors.transparent,
        highlightColor: Colors.transparent,
        hoverColor: Colors.transparent,
        focusColor: Colors.transparent,
        onFocusChange: (value) {
          if (mounted && _focused != value) setState(() => _focused = value);
        },
        child: Container(
          foregroundDecoration: _focused
              ? BoxDecoration(
                  borderRadius: radius,
                  border: Border.all(
                    color: scheme.primary.withValues(alpha: 0.75),
                    width: 1.5,
                  ),
                )
              : null,
          padding: EdgeInsets.symmetric(
            horizontal: widget.horizontalPadding,
            vertical: 7,
          ),
          child: Center(
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(
                widget.label,
                maxLines: 1,
                softWrap: false,
                style: style,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _SoftTab extends StatefulWidget {
  const _SoftTab({
    super.key,
    required this.label,
    required this.highlight,
    required this.onTap,
    required this.foreground,
    required this.idleForeground,
    this.compact = false,
  });

  final String label;

  /// 0 = 未选中，1 = 选中；与滑块共用同一进度，中途为连续插值。
  final double highlight;
  final VoidCallback onTap;
  final Color foreground;
  final Color idleForeground;
  final bool compact;

  @override
  State<_SoftTab> createState() => _SoftTabState();
}

class _SoftTabState extends State<_SoftTab> {
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final radius = BorderRadius.circular(widget.compact ? 14 : 18);
    final baseStyle = DefaultTextStyle.of(context).style;
    final fontSize = widget.compact ? 12.5 : 13.5;
    final idleStyle = baseStyle.copyWith(
      fontSize: fontSize,
      fontWeight: FontWeight.w500,
      color: widget.idleForeground,
    );
    final activeStyle = baseStyle.copyWith(
      fontSize: fontSize,
      fontWeight: FontWeight.w700,
      color: widget.foreground,
    );
    final style = TextStyle.lerp(
      idleStyle,
      activeStyle,
      widget.highlight.clamp(0.0, 1.0),
    )!;
    // 用选中态字重预先量出固定文本宽度，动画期间字重/颜色插值不会让
    // 标签自身及相邻标签产生横向抖动。
    final painter = TextPainter(
      text: TextSpan(text: widget.label, style: activeStyle),
      maxLines: 1,
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
    )..layout();
    return Material(
      color: Colors.transparent,
      borderRadius: radius,
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: TouchFeedback.onTap(widget.onTap),
        borderRadius: radius,
        // 与 _FixedSoftTab 相同：页签只由滑块与文字共享的进度做视觉反馈，
        // 不叠加即时出现的 Material 默认按压覆盖层。
        overlayColor: kSelfDrawnSelectionOverlay,
        splashFactory: NoSplash.splashFactory,
        splashColor: Colors.transparent,
        highlightColor: Colors.transparent,
        hoverColor: Colors.transparent,
        focusColor: Colors.transparent,
        onFocusChange: (value) {
          if (mounted && _focused != value) setState(() => _focused = value);
        },
        child: Container(
          foregroundDecoration: _focused
              ? BoxDecoration(
                  borderRadius: radius,
                  border: Border.all(
                    color: scheme.primary.withValues(alpha: 0.75),
                    width: 1.5,
                  ),
                )
              : null,
          padding: EdgeInsets.symmetric(
            horizontal: widget.compact ? 12 : 15,
            vertical: widget.compact ? 7 : 10,
          ),
          child: SizedBox(
            width: painter.width,
            child: Text(
              widget.label,
              maxLines: 1,
              softWrap: false,
              textAlign: TextAlign.center,
              style: style,
            ),
          ),
        ),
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
