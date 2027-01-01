import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

/// 网格扩展的最小可用宽度（仅用于 [adaptiveGridColumns]，不代表布局分类）。
/// 页面布局与桌面密度统一由 [appLayoutOf] / [resolveAppLayout] 判断。
const double kDesktopBreakpoint = 900;

/// 统一布局分类：手机竖屏紧凑布局、窄侧栏（NavigationRail）、常驻侧边栏。
enum AppLayoutMode { compact, rail, sidebar }

/// [resolveAppLayout] 的统一结果。HomePage、顶栏显示条件、AppDensity 与
/// showAdaptiveSheet 都读取同一个结果，避免各处再分别写 width 阈值。
@immutable
class AppLayout {
  const AppLayout({
    required this.mode,
    required this.desktopDensity,
    required this.desktopPlatform,
    required this.largeScreen,
    this.size = Size.zero,
  });

  final AppLayoutMode mode;

  /// 是否使用桌面密度档位（真实桌面平台，或 shortestSide >= 600dp 的平板）。
  /// 手机横屏即使宽度达到 840dp 以上也保持移动密度。
  final bool desktopDensity;

  final bool desktopPlatform;
  final bool largeScreen;

  /// 产生本次分类的窗口逻辑尺寸（由 [resolveAppLayout] 写入）。
  final Size size;

  bool get isCompact => mode == AppLayoutMode.compact;
  bool get isRail => mode == AppLayoutMode.rail;
  bool get isSidebar => mode == AppLayoutMode.sidebar;

  /// 手机横屏：非桌面平台、非平板（shortestSide < 600dp）且宽大于高。
  bool get phoneLandscape =>
      !desktopPlatform && !largeScreen && size.width > size.height;

  /// 播放页 PC/平板宽屏双栏：桌面平台或平板，并且宽度 >= 840dp。
  bool get playerWide =>
      (desktopPlatform || largeScreen) && size.width >= kLayoutSidebarMinWidth;

  /// 兼容语义化读取：播放页宽屏双栏分类。
  bool get wide => playerWide;
}

const double kLayoutRailMinWidth = 600;
const double kLayoutSidebarMinWidth = 840;
const double kLayoutLargeScreenShortestSide = 600;

/// 综合窗口宽高、shortestSide 与平台分类布局：
/// - 真实桌面（Windows/Linux）或平板（shortestSide >= 600dp）：
///   宽 >= 840 用 sidebar，600–840 用 rail；
/// - 手机横屏（shortestSide < 600dp，宽 >= 600 且宽大于高）：用紧凑 rail，
///   仍保持移动密度；手机竖屏继续 compact。
AppLayout resolveAppLayout(Size size, {TargetPlatform? platform}) {
  final p = platform ?? defaultTargetPlatform;
  final desktopPlatform = !kIsWeb &&
      (p == TargetPlatform.windows || p == TargetPlatform.linux);
  final largeScreen = size.shortestSide >= kLayoutLargeScreenShortestSide;
  // 真实桌面与平板走宽布局分类；手机横屏（shortestSide < 600）不能
  // 因为宽度较大被误判成常驻侧边栏，只在宽度足够时使用紧凑 rail。
  final wideLayout = desktopPlatform || largeScreen;
  final AppLayoutMode mode;
  if (wideLayout) {
    if (size.width >= kLayoutSidebarMinWidth) {
      mode = AppLayoutMode.sidebar;
    } else if (size.width >= kLayoutRailMinWidth) {
      mode = AppLayoutMode.rail;
    } else {
      mode = AppLayoutMode.compact;
    }
  } else if (size.width >= kLayoutRailMinWidth && size.width > size.height) {
    mode = AppLayoutMode.rail;
  } else {
    mode = AppLayoutMode.compact;
  }
  // 桌面密度：真实桌面平台始终启用；平板在侧边栏宽屏档启用桌面密度
  // （手机横屏、窄 rail 仍保持移动密度，桌面密度与布局分类统一来源于此）。
  final desktopDensity =
      desktopPlatform || (largeScreen && mode == AppLayoutMode.sidebar);
  return AppLayout(
    mode: mode,
    desktopDensity: desktopDensity,
    desktopPlatform: desktopPlatform,
    largeScreen: largeScreen,
    size: size,
  );
}

/// 当前 BuildContext 的统一布局分类（使用主题平台，便于测试与桌面端一致）。
AppLayout appLayoutOf(BuildContext context) => resolveAppLayout(
      MediaQuery.sizeOf(context),
      platform: Theme.of(context).platform,
    );

/// 统一的手机 / 桌面两档尺寸 token。
///
/// 页面与公共组件只通过 [AppDensity.of] 取尺寸，不在业务代码里散落
/// `Platform.isWindows` 判断；颜色、图标、字体族与 Material 3 语义保持不变。
@immutable
class AppDensity {
  const AppDensity({
    required this.isDesktop,
    required this.buttonHeight,
    required this.iconButtonSize,
    required this.listRowHeight,
    required this.cardRadius,
    required this.smallRadius,
    required this.pageGutter,
    required this.titleSize,
    required this.bodySize,
    required this.lineHeight,
    required this.gridGap,
    required this.sectionGap,
    required this.tileMinWidth,
    required this.maxListWidth,
    required this.maxReadingWidth,
    required this.maxDetailWidth,
    required this.miniPlayerMaxWidth,
  });

  final bool isDesktop;
  final double buttonHeight;
  final double iconButtonSize;
  final double listRowHeight;
  final double cardRadius;
  final double smallRadius;
  final double pageGutter;
  final double titleSize;
  final double bodySize;
  final double lineHeight;
  final double gridGap;
  final double sectionGap;
  final double tileMinWidth;
  final double maxListWidth;
  final double maxReadingWidth;
  final double maxDetailWidth;
  final double miniPlayerMaxWidth;

  static const mobile = AppDensity(
    isDesktop: false,
    buttonHeight: 48,
    iconButtonSize: 44,
    listRowHeight: 62,
    cardRadius: 24,
    smallRadius: 14,
    pageGutter: 16,
    titleSize: 28,
    bodySize: 14,
    lineHeight: 1.45,
    gridGap: 14,
    sectionGap: 16,
    tileMinWidth: 156,
    maxListWidth: double.infinity,
    maxReadingWidth: double.infinity,
    maxDetailWidth: double.infinity,
    miniPlayerMaxWidth: double.infinity,
  );

  static const desktop = AppDensity(
    isDesktop: true,
    buttonHeight: 42,
    iconButtonSize: 38,
    listRowHeight: 54,
    cardRadius: 18,
    smallRadius: 12,
    pageGutter: 28,
    titleSize: 25,
    bodySize: 13.5,
    lineHeight: 1.35,
    gridGap: 18,
    sectionGap: 14,
    tileMinWidth: 190,
    maxListWidth: 1320,
    maxReadingWidth: 840,
    maxDetailWidth: 1120,
    miniPlayerMaxWidth: 720,
  );

  /// 桌面密度 / 移动密度的唯一判据来自 [appLayoutOf]：
  /// 真实桌面或平板（shortestSide >= 600dp）用桌面档位；手机竖屏与手机
  /// 横屏（含 873×393 这类宽度较大的横屏）都保持移动档位。
  static AppDensity of(BuildContext context) =>
      appLayoutOf(context).desktopDensity ? desktop : mobile;
}

/// 播放页统一布局结果：由 [resolveAppLayout] / [appLayoutOf] 派生，
/// AppBar、主体（PC 双栏 / 手机横屏 / 竖屏）、底部控制、最大宽度、padding
/// 以及红心/添加/音量/评论入口全部读取同一份结果，不在页面内再写宽度阈值。
@immutable
class PlayerLayout {
  const PlayerLayout({
    required this.appLayout,
    required this.wide,
    required this.phoneLandscape,
    required this.landscapeCompact,
    required this.compact,
    required this.portrait,
  });

  factory PlayerLayout.fromAppLayout(AppLayout appLayout) {
    final wide = appLayout.playerWide;
    final phoneLandscape = appLayout.phoneLandscape;
    // 手机横屏强制走横向紧凑布局；桌面/平板窄窗口横屏也复用横向紧凑布局，
    // 避免矮窗口误走竖版导致封面被挤没。
    final landscapeCompact = phoneLandscape ||
        (!wide && appLayout.size.width > appLayout.size.height);
    final compact = !wide;
    final portrait = compact && !landscapeCompact;
    return PlayerLayout(
      appLayout: appLayout,
      wide: wide,
      phoneLandscape: phoneLandscape,
      landscapeCompact: landscapeCompact,
      compact: compact,
      portrait: portrait,
    );
  }

  final AppLayout appLayout;

  /// 桌面平台或平板且宽度 >= 840dp：继续使用现有 PC 宽屏双栏。
  final bool wide;

  /// 手机横屏：非桌面、非平板（shortestSide < 600dp）且宽大于高。
  final bool phoneLandscape;

  /// 横向紧凑布局（手机横屏，及窄窗口横屏）。
  final bool landscapeCompact;

  /// 紧凑布局（非 [wide]）。
  final bool compact;

  /// 竖屏紧凑页面（手机竖屏、平板竖屏）。
  final bool portrait;

  double maxContentWidth(AppDensity density) =>
      wide ? density.maxDetailWidth : 880;

  double horizontalPadding(AppDensity density) =>
      landscapeCompact ? 12 : (wide ? density.pageGutter : 20);

  double bottomPadding(AppDensity density) =>
      compact ? 10 : (density.isDesktop ? 20 : 28);
}

/// 当前 BuildContext 的播放页统一布局结果（内部复用 [appLayoutOf]）。
PlayerLayout playerLayoutOf(BuildContext context) =>
    PlayerLayout.fromAppLayout(appLayoutOf(context));

/// 按窗口尺寸与平台解析播放页布局（便于单元测试与无上下文场景）。
PlayerLayout resolvePlayerLayout(Size size, {TargetPlatform? platform}) =>
    PlayerLayout.fromAppLayout(resolveAppLayout(size, platform: platform));

/// 页面内容宽度类别：阅读/设置保持窄栏，列表/网格放宽，详情页取中间值。
enum AdaptivePageKind { reading, list, detail }

/// 统一内容宽度与居中：手机端保持原样（无额外约束），桌面端按页面类型限制
/// 最大宽度并居中，避免所有页面都挤在 1080 或单列拉满整屏。
class AdaptiveContent extends StatelessWidget {
  const AdaptiveContent({
    super.key,
    required this.child,
    this.kind = AdaptivePageKind.list,
    this.maxWidth,
  });

  final Widget child;
  final AdaptivePageKind kind;
  final double? maxWidth;

  double _resolvedMaxWidth(AppDensity density) {
    if (maxWidth != null) return maxWidth!;
    if (!density.isDesktop) return double.infinity;
    switch (kind) {
      case AdaptivePageKind.reading:
        return density.maxReadingWidth;
      case AdaptivePageKind.detail:
        return density.maxDetailWidth;
      case AdaptivePageKind.list:
        return density.maxListWidth;
    }
  }

  @override
  Widget build(BuildContext context) {
    final density = AppDensity.of(context);
    final limit = _resolvedMaxWidth(density);
    if (!limit.isFinite) return child;
    return Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: limit),
        child: child,
      ),
    );
  }
}

/// 卡片网格列数：手机端沿用原有 2 列，桌面端按可用宽度在 2–4 列之间自适应。
int adaptiveGridColumns(
  double availableWidth, {
  bool isDesktop = true,
  double minTileWidth = 190,
  int mobileColumns = 2,
}) {
  if (!isDesktop || availableWidth < kDesktopBreakpoint) {
    return mobileColumns;
  }
  final columns = (availableWidth / minTileWidth).floor();
  return columns.clamp(2, 4);
}

/// 统一的 adaptive 浮层入口。
///
/// - 手机端继续使用 [showModalBottomSheet]，参数、外观与返回语义不变；
/// - 桌面端（[AppDensity.isDesktop]）改为居中对话框或右侧面板，宽度限制在
///   360–520，最大高度不超过窗口 85%，Escape / 点击遮罩关闭，返回值一致。
///
/// 内部已经自带 `Expanded` + `ListView` 的长内容面板（队列、评论）保持
/// false；普通表单/选项面板若自身没有滚动容器，可传 true 由入口包一层滚动。
Future<T?> showAdaptiveSheet<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  bool isScrollControlled = false,
  bool useSafeArea = false,
  bool showDragHandle = false,
  Color? backgroundColor,
  ShapeBorder? shape,
  double? elevation,
  Color? barrierColor,
  double? desktopMaxWidth,
  bool desktopSidePanel = false,
  bool desktopScrollable = true,
}) {
  final density = AppDensity.of(context);
  if (!density.isDesktop) {
    return showModalBottomSheet<T>(
      context: context,
      isScrollControlled: isScrollControlled,
      useSafeArea: useSafeArea,
      showDragHandle: showDragHandle,
      backgroundColor: backgroundColor,
      elevation: elevation,
      barrierColor: barrierColor,
      shape: shape,
      builder: builder,
    );
  }
  return showDialog<T>(
    context: context,
    barrierDismissible: true,
    useSafeArea: true,
    builder: (dialogContext) {
      final theme = Theme.of(dialogContext);
      final scheme = theme.colorScheme;
      final media = MediaQuery.of(dialogContext);
      final maxWidth = (desktopMaxWidth ?? 440).clamp(360.0, 520.0).toDouble();
      final maxHeight =
          (media.size.height * 0.85).clamp(240.0, 900.0).toDouble();
      Widget content = Builder(builder: builder);
      if (desktopScrollable) {
        content = SingleChildScrollView(
          key: const ValueKey('adaptive-sheet-scroll'),
          padding: EdgeInsets.zero,
          child: content,
        );
      }
      final panel = Material(
        key: const ValueKey('adaptive-sheet-panel'),
        color: backgroundColor ?? scheme.surfaceContainerHigh,
        elevation: 12,
        shadowColor: Colors.black.withValues(alpha: 0.28),
        borderRadius: BorderRadius.circular(
            desktopSidePanel ? density.cardRadius : density.cardRadius),
        clipBehavior: Clip.antiAlias,
        child: SizedBox(
          width: maxWidth,
          child: ConstrainedBox(
            constraints: BoxConstraints(maxHeight: maxHeight),
            child: content,
          ),
        ),
      );
      return Dialog(
        key: const ValueKey('adaptive-sheet-dialog'),
        backgroundColor: Colors.transparent,
        elevation: 0,
        insetPadding: desktopSidePanel
            ? const EdgeInsets.symmetric(horizontal: 20, vertical: 20)
            : const EdgeInsets.all(24),
        alignment:
            desktopSidePanel ? Alignment.centerRight : Alignment.center,
        child: Semantics(
          explicitChildNodes: true,
          scopesRoute: true,
          namesRoute: true,
          label: '面板',
          child: panel,
        ),
      );
    },
  );
}

/// 悬停包装器：鼠标进入/离开时回调，并显示手型光标（桌面交互统一入口）。
class AdaptiveHoverRegion extends StatefulWidget {
  const AdaptiveHoverRegion({
    super.key,
    required this.builder,
    this.cursor = SystemMouseCursors.click,
  });

  final Widget Function(BuildContext context, bool hovered) builder;
  final MouseCursor cursor;

  @override
  State<AdaptiveHoverRegion> createState() => _AdaptiveHoverRegionState();
}

class _AdaptiveHoverRegionState extends State<AdaptiveHoverRegion> {
  bool _hovered = false;

  void _set(bool value) {
    if (!mounted || _hovered == value) return;
    setState(() => _hovered = value);
  }

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      cursor: widget.cursor,
      onEnter: (_) => _set(true),
      onExit: (_) => _set(false),
      child: widget.builder(context, _hovered),
    );
  }
}

/// 桌面右键菜单的统一数据项：只保留操作名与必要状态，不承载副标题说明小字。
@immutable
class ContextMenuItem {
  const ContextMenuItem({
    this.key,
    required this.label,
    this.icon,
    this.onSelected,
    this.enabled = true,
    this.destructive = false,
  });

  final Key? key;
  final String label;
  final IconData? icon;
  final VoidCallback? onSelected;
  final bool enabled;
  final bool destructive;
}

/// 把统一菜单数据构建成 Material 3 紧凑菜单项：圆角、图标 + 单行文字。
List<PopupMenuItem<ContextMenuItem>> buildContextMenuEntries(
  BuildContext context,
  List<ContextMenuItem> items,
) {
  final theme = Theme.of(context);
  final scheme = theme.colorScheme;
  final base = theme.textTheme.labelLarge ?? const TextStyle(fontSize: 14);
  return [
    for (final item in items)
      PopupMenuItem<ContextMenuItem>(
        key: item.key,
        value: item,
        enabled: item.enabled,
        height: 36,
        padding: const EdgeInsets.symmetric(horizontal: 8),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox(
              width: 22,
              height: 20,
              child: item.icon == null
                  ? null
                  : Icon(
                      item.icon,
                      size: 18,
                      color: item.enabled
                          ? (item.destructive ? scheme.error : scheme.onSurfaceVariant)
                          : scheme.onSurface.withValues(alpha: 0.38),
                    ),
            ),
            const SizedBox(width: 8),
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 260),
              child: Text(
                item.label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                softWrap: false,
                style: base.copyWith(
                  fontSize: 14,
                  height: 1.2,
                  fontWeight: item.destructive ? FontWeight.w600 : FontWeight.w500,
                  color: item.enabled
                      ? (item.destructive ? scheme.error : scheme.onSurface)
                      : scheme.onSurface.withValues(alpha: 0.38),
                ),
              ),
            ),
          ],
        ),
      ),
  ];
}

/// 桌面右键菜单区域：桌面端右键时在鼠标位置弹出统一菜单，不触发左键动作；
/// 手机端完全透传，不改变触控与长按行为。空白处由调用方不包裹区域来保证不弹菜单。
class AdaptiveContextMenuRegion extends StatelessWidget {
  const AdaptiveContextMenuRegion({
    super.key,
    required this.child,
    this.itemsBuilder,
    this.menuBuilder,
  }) : assert(itemsBuilder != null || menuBuilder != null);

  final Widget child;

  /// 旧入口：直接给 PopupMenuEntry 列表（关注页、歌单页等既有代码兼容）。
  final List<PopupMenuEntry<Object?>> Function(BuildContext context)?
      itemsBuilder;

  /// 新入口：统一 ContextMenuItem 构建器。
  final List<ContextMenuItem> Function(BuildContext context)? menuBuilder;

  @override
  Widget build(BuildContext context) {
    if (!AppDensity.of(context).isDesktop) return child;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onSecondaryTapDown: (details) {
        final menuBuilder = this.menuBuilder;
        if (menuBuilder != null) {
          final items = menuBuilder(context);
          if (items.isEmpty) return;
          showContextMenu(context, details.globalPosition, items);
          return;
        }
        final items = itemsBuilder!(context);
        if (items.isEmpty) return;
        showAdaptiveContextMenu<Object?>(
          context,
          details.globalPosition,
          items,
        );
      },
      child: child,
    );
  }
}

/// 在全局位置弹出桌面右键菜单（Material 3 紧凑样式，自动根据窗口边缘翻转）。
Future<T?> showAdaptiveContextMenu<T>(
  BuildContext context,
  Offset globalPosition,
  List<PopupMenuEntry<T>> items, {
  bool requestFocus = true,
}) {
  final overlay =
      Overlay.of(context, rootOverlay: true).context.findRenderObject() as RenderBox?;
  final size = overlay?.size ?? MediaQuery.sizeOf(context);
  final local = overlay != null ? overlay.globalToLocal(globalPosition) : globalPosition;
  final dx = local.dx.clamp(8.0, size.width - 8.0).toDouble();
  final dy = local.dy.clamp(8.0, size.height - 8.0).toDouble();
  final position = RelativeRect.fromLTRB(
    dx,
    dy,
    (size.width - dx).clamp(8.0, size.width).toDouble(),
    (size.height - dy).clamp(8.0, size.height).toDouble(),
  );
  final theme = Theme.of(context);
  final scheme = theme.colorScheme;
  return showMenu<T>(
    context: context,
    position: position,
    items: items,
    elevation: 8,
    shadowColor: scheme.shadow.withValues(alpha: 0.32),
    surfaceTintColor: Colors.transparent,
    color: scheme.surfaceContainerHigh,
    shape: RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(14),
      side: BorderSide(color: scheme.outlineVariant.withValues(alpha: 0.5)),
    ),
    menuPadding: const EdgeInsets.symmetric(vertical: 6, horizontal: 4),
    constraints: const BoxConstraints(minWidth: 168, maxWidth: 300),
    clipBehavior: Clip.antiAlias,
    popUpAnimationStyle: AnimationStyle.noAnimation,
    requestFocus: requestFocus,
    useRootNavigator: true,
  );
}

/// 用统一 ContextMenuItem 列表弹出右键菜单；选中后执行对应操作函数。
Future<void> showContextMenu(
  BuildContext context,
  Offset globalPosition,
  List<ContextMenuItem> items,
) async {
  if (items.isEmpty) return;
  final entries = buildContextMenuEntries(context, items);
  final picked = await showAdaptiveContextMenu<ContextMenuItem>(
    context,
    globalPosition,
    entries,
  );
  if (picked?.onSelected != null) picked!.onSelected!();
}

/// 统一桌面/手机正文文字样式（保留主题字体族与颜色语义）。
TextStyle adaptiveBodyStyle(BuildContext context, {Color? color}) {
  final density = AppDensity.of(context);
  final base = Theme.of(context).textTheme.bodyMedium ?? const TextStyle();
  return base.copyWith(
    fontSize: density.bodySize,
    height: density.lineHeight,
    color: color ?? base.color,
  );
}

/// 统一页面标题样式：手机 28dp / 桌面 25dp，w800，字距收紧。
TextStyle adaptiveTitleStyle(BuildContext context) {
  final density = AppDensity.of(context);
  return TextStyle(
    fontSize: density.titleSize,
    height: 1.12,
    letterSpacing: density.isDesktop ? -0.2 : -0.6,
    fontWeight: FontWeight.w800,
  );
}

/// 在共享主题上叠加桌面密度档位：按钮高度 40–44、图标按钮热区 36–40、
/// 列表行更紧凑、卡片圆角 16–20，并补 hover / focus 语义；手机端原样返回，
/// 不改动任何颜色、图标、字体族和 Material 3 语义。
final Expando<Map<String, ThemeData>> _adaptiveThemeCache =
    Expando('adaptiveTheme');

ThemeData adaptiveThemeData(BuildContext context, ThemeData base) {
  final density = AppDensity.of(context);
  if (!density.isDesktop) return base;
  final cacheKey =
      '${density.buttonHeight}|${density.iconButtonSize}|${density.cardRadius}';
  final cache = _adaptiveThemeCache[base] ??= <String, ThemeData>{};
  final cached = cache[cacheKey];
  if (cached != null) return cached;
  final s = base.colorScheme;
  final desktopRadius = BorderRadius.circular(density.cardRadius);
  final themed = base.copyWith(
    hoverColor: s.onSurface.withValues(alpha: 0.06),
    focusColor: s.primary.withValues(alpha: 0.14),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        minimumSize: Size(64, density.buttonHeight),
        shape: const StadiumBorder(),
        textStyle: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
      ),
    ),
    elevatedButtonTheme: ElevatedButtonThemeData(
      style: ElevatedButton.styleFrom(
        minimumSize: Size(64, density.buttonHeight),
        shape: const StadiumBorder(),
        elevation: 0,
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        minimumSize: Size(64, density.buttonHeight),
        shape: const StadiumBorder(),
        side: BorderSide(color: s.outline),
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(
        shape: const StadiumBorder(),
        minimumSize: const Size(44, 38),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      ),
    ),
    iconButtonTheme: IconButtonThemeData(
      style: IconButton.styleFrom(
        minimumSize: Size(density.iconButtonSize, density.iconButtonSize),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      ),
    ),
    cardTheme: base.cardTheme.copyWith(
      shape: RoundedRectangleBorder(borderRadius: desktopRadius),
    ),
    listTileTheme: base.listTileTheme.copyWith(
      dense: true,
      visualDensity: const VisualDensity(horizontal: -2, vertical: -2),
      minVerticalPadding: 4,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      mouseCursor: const WidgetStatePropertyAll(SystemMouseCursors.click),
    ),
  );
  cache[cacheKey] = themed;
  return themed;
}
