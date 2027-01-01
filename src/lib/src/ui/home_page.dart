import 'dart:async';
import 'dart:math' as math;

import 'source_image.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../app_version.dart';
import '../framework/plugin/plugin_host.dart';
import '../framework/plugin/plugin_manifest.dart';
import '../framework/source/music_source.dart';
import '../services/profile_store.dart';
import '../services/app_settings.dart';
import '../services/update_service.dart';
import '../state/auth_controller.dart';
import '../state/liked_controller.dart';
import '../state/player_controller.dart';
import '../state/sleep_timer_controller.dart';
import 'auth_route.dart';
import 'local_library_page.dart';
import 'mini_player.dart';
import 'adaptive.dart';
import 'motion.dart';
import 'page_chrome.dart';
import 'plugin_page.dart';
import 'settings_page.dart';
import 'sleep_timer_sheet.dart';
import 'touch_feedback.dart';

/// 桌面侧边栏 / 窄侧栏统一宽度：MiniPlayer 宽度约束与布局共用同一来源。
const double _kSidebarWidth = 216;
const double _kRailWidth = 80;

/// 主页：MD3 自适应布局（统一走 [appLayoutOf] 分类，不再各自判断宽度）。
///
/// - Compact：单栏 + 底部 NavigationBar（手机竖屏继续走原布局）。
/// - Rail：左侧可滚动 NavigationRail（平板窄宽或手机横屏，保持移动密度）。
/// - Sidebar：左侧常驻侧边栏（真实桌面或平板宽屏）+ 内容区。
///
/// 导航结构：桌面侧边栏保留「本地曲库 / 流媒体插件分组 / 设置」；
/// 手机底部导航固定为「本地 / 音源 / 设置」三个入口，当前插件通过顶部
/// 音源下拉或「音源」页签里的音源列表切换，插件数量增加也不会挤爆底栏。
class HomePage extends StatefulWidget {
  const HomePage({super.key});

  @override
  State<HomePage> createState() => _HomePageState();
}

class _NavItemData {
  const _NavItemData(this.key, this.icon, this.activeIcon, this.label);
  final String key;
  final IconData icon;
  final IconData activeIcon;
  final String label;
}

/// 手机端固定底部导航：本地 / 音源 / 设置。
///
/// 「音源」是一个入口分组，当前选中任一插件页时都高亮它；具体插件切换由
/// 顶部下拉或点按「音源」弹出的音源列表完成，避免 N 个插件撑爆底栏。
class HomeBottomNav extends StatelessWidget {
  const HomeBottomNav({
    super.key,
    required this.selectedKey,
    required this.hasPlugins,
    required this.onLocalTap,
    required this.onSourceTap,
    required this.onSettingsTap,
  });

  final String selectedKey;
  final bool hasPlugins;
  final VoidCallback onLocalTap;
  final VoidCallback onSourceTap;
  final VoidCallback onSettingsTap;

  static int selectedIndexFor(String key, {required bool hasPlugins}) {
    if (key == _HomePageState._localKey) return 0;
    if (key == _HomePageState._settingsKey) return 2;
    return hasPlugins ? 1 : 0;
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final selected = selectedIndexFor(selectedKey, hasPlugins: hasPlugins);
    return SafeArea(
      top: false,
      minimum: const EdgeInsets.fromLTRB(16, 0, 16, 8),
      child: Material(
        color: scheme.surfaceContainerHigh,
        elevation: 0,
        borderRadius: BorderRadius.circular(28),
        clipBehavior: Clip.antiAlias,
        child: NavigationBar(
          height: 68,
          elevation: 0,
          backgroundColor: Colors.transparent,
          surfaceTintColor: Colors.transparent,
          selectedIndex: selected,
          onDestinationSelected: (i) {
            TouchFeedback.fire(TouchHaptic.selection);
            switch (i) {
              case 0:
                onLocalTap();
              case 1:
                onSourceTap();
              case 2:
                onSettingsTap();
            }
          },
          destinations: const [
            NavigationDestination(
              icon: Icon(Icons.folder_copy_outlined),
              selectedIcon: Icon(Icons.folder_copy_rounded),
              label: '本地',
            ),
            NavigationDestination(
              icon: Icon(Icons.queue_music_outlined),
              selectedIcon: Icon(Icons.queue_music_rounded),
              label: '音源',
            ),
            NavigationDestination(
              icon: Icon(Icons.settings_outlined),
              selectedIcon: Icon(Icons.settings_rounded),
              label: '设置',
            ),
          ],
        ),
      ),
    );
  }
}

/// 顶部音源下拉按钮：展示当前插件音源并列出全部就绪插件供切换。
///
/// 弹层由官方 [MenuAnchor] + [MenuItemButton] 承载；触发胶囊只保留
/// StadiumBorder 与按压缩放反馈，位置计算、边界避让和外部点击关闭均交给 SDK。
class HomeSourceMenuButton extends StatefulWidget {
  const HomeSourceMenuButton({
    super.key,
    required this.items,
    required this.currentKey,
    required this.onSelected,
  });

  /// (key, 显示名称)，按主程序统一插件排序给出。
  final List<(String, String)> items;
  final String? currentKey;
  final ValueChanged<String> onSelected;

  @override
  State<HomeSourceMenuButton> createState() => _HomeSourceMenuButtonState();
}

/// 顶部音源菜单：官方 [MenuAnchor] + [MenuItemButton]。
///
/// 定位、屏幕边界避让、外部点击关闭与键盘导航均由 Flutter SDK 负责；
/// 菜单 `animated: false` 直接出现和收起，不做渐显、缩放或位移动画；
/// 这里只保留触发胶囊的按压反馈与音源切换回调。
class _HomeSourceMenuButtonState extends State<HomeSourceMenuButton> {
  final MenuController _menuController = MenuController();
  final GlobalKey _triggerKey = GlobalKey();
  bool _menuOpen = false;
  bool _pressed = false;
  double _triggerWidth = 0;
  double _triggerRight = 0;

  void _syncTriggerGeometry() {
    if (!mounted) return;
    final box = _triggerKey.currentContext?.findRenderObject();
    if (box is! RenderBox || !box.hasSize) return;
    final width = box.size.width;
    final right = box.localToGlobal(Offset.zero).dx + width;
    if ((width - _triggerWidth).abs() > 0.01 ||
        (right - _triggerRight).abs() > 0.5) {
      setState(() {
        _triggerWidth = width;
        _triggerRight = right;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    WidgetsBinding.instance.addPostFrameCallback((_) => _syncTriggerGeometry());
    final scheme = Theme.of(context).colorScheme;
    String? currentLabel;
    for (final item in widget.items) {
      if (item.$1 == widget.currentKey) {
        currentLabel = item.$2;
        break;
      }
    }
    final label = currentLabel ?? '选择音源';
    final screenHeight = MediaQuery.sizeOf(context).height;
    final maxHeight = (screenHeight * 0.62).clamp(140.0, 420.0);
    const menuWidth = 212.0;
    // SDK 的 bottomEnd 在 LTR 下以锚点右缘为左起点向右展开，不会贴齐胶囊右缘；
    // 这里以胶囊左缘为起点再按胶囊实际宽度左移，空间足够时让菜单右缘贴齐胶囊，
    // 不足时退回左对齐由 MenuAnchor 做屏幕边界避让。
    final canRightAlign = _triggerWidth > 0 && _triggerRight >= menuWidth;
    final alignX = canRightAlign ? _triggerWidth - menuWidth : 0.0;
    return MenuAnchor(
      controller: _menuController,
      consumeOutsideTap: true,
      // 音源菜单要求直接弹开，关闭官方渐显 / 缩放动画。
      animated: false,
      alignmentOffset: Offset(alignX, 8),
      onOpen: () {
        if (mounted) setState(() => _menuOpen = true);
      },
      onClose: () {
        if (mounted) setState(() => _menuOpen = false);
      },
      style: MenuStyle(
        alignment: AlignmentDirectional.bottomStart,
        backgroundColor: WidgetStatePropertyAll(scheme.surfaceContainerHigh),
        surfaceTintColor: const WidgetStatePropertyAll(Colors.transparent),
        shadowColor: WidgetStatePropertyAll(
          Colors.black.withValues(alpha: 0.24),
        ),
        elevation: const WidgetStatePropertyAll(6),
        padding: const WidgetStatePropertyAll(EdgeInsets.zero),
        minimumSize: const WidgetStatePropertyAll(Size(menuWidth, 0)),
        maximumSize: WidgetStatePropertyAll(Size(menuWidth, maxHeight)),
        shape: WidgetStatePropertyAll(
          RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
            side: BorderSide(
              color: scheme.outlineVariant.withValues(alpha: 0.55),
              width: 1,
            ),
          ),
        ),
      ),
      menuChildren: [
        _SourceMenuList(
          key: const ValueKey('home-source-menu-panel'),
          items: widget.items,
          currentKey: widget.currentKey,
          maxHeight: maxHeight,
          onSelected: (key) {
            TouchFeedback.fire(TouchHaptic.selection);
            widget.onSelected(key);
          },
        ),
      ],
      builder: (context, controller, child) {
        return AnimatedScale(
          scale: _pressed ? 0.96 : 1,
          duration: AppMotion.press,
          curve: AppCurve.press,
          child: Material(
            key: _triggerKey,
            color: _menuOpen
                ? scheme.surfaceContainerHighest
                : scheme.surfaceContainerHigh,
            shape: const StadiumBorder(),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              key: const ValueKey('home-source-menu-trigger'),
              customBorder: const StadiumBorder(),
              overlayColor: WidgetStatePropertyAll(
                scheme.primary.withValues(alpha: 0.10),
              ),
              onHighlightChanged: (value) {
                if (mounted && _pressed != value) {
                  setState(() => _pressed = value);
                }
              },
              onTap: () {
                TouchFeedback.fire(TouchHaptic.selection);
                final box = _triggerKey.currentContext?.findRenderObject();
                if (box is RenderBox && box.hasSize) {
                  final width = box.size.width;
                  final right = box.localToGlobal(Offset.zero).dx + width;
                  if ((width - _triggerWidth).abs() > 0.01 ||
                      (right - _triggerRight).abs() > 0.5) {
                    // 首次点击时先记录胶囊实际位置，下一帧用右对齐偏移打开菜单。
                    setState(() {
                      _triggerWidth = width;
                      _triggerRight = right;
                    });
                    WidgetsBinding.instance.addPostFrameCallback((_) {
                      if (!mounted) return;
                      controller.open();
                    });
                    return;
                  }
                }
                if (controller.isOpen) {
                  controller.close();
                } else {
                  controller.open();
                }
              },
              child: SizedBox(
                height: 36,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(12, 0, 8, 0),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Flexible(
                        child: Text(
                          label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12.5,
                            fontWeight:
                                _menuOpen ? FontWeight.w700 : FontWeight.w600,
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                      const SizedBox(width: 2),
                      Icon(
                        _menuOpen
                            ? Icons.keyboard_arrow_up_rounded
                            : Icons.keyboard_arrow_down_rounded,
                        size: 18,
                        color: scheme.onSurfaceVariant,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

/// 菜单内容：固定 212 宽的 MenuItemButton 列表（行内圆角 12），长列表可滚动，
/// 打开时自动定位到当前选中项。面板圆角 16、描边与阴影由 MenuAnchor / MenuStyle 负责。
class _SourceMenuList extends StatefulWidget {
  const _SourceMenuList({
    super.key,
    required this.items,
    required this.currentKey,
    required this.maxHeight,
    required this.onSelected,
  });

  final List<(String, String)> items;
  final String? currentKey;
  final double maxHeight;
  final ValueChanged<String> onSelected;

  @override
  State<_SourceMenuList> createState() => _SourceMenuListState();
}

class _SourceMenuListState extends State<_SourceMenuList> {
  static const double _panelPadding = 6;
  static const double _rowHeight = 48;
  final ScrollController _scroll = ScrollController();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _revealSelected());
  }

  void _revealSelected() {
    if (!mounted || !_scroll.hasClients) return;
    final index = widget.items.indexWhere((e) => e.$1 == widget.currentKey);
    if (index < 0) return;
    final selectedTop = _panelPadding + index * _rowHeight;
    final selectedBottom = selectedTop + _rowHeight;
    final viewport = _scroll.position.viewportDimension;
    double target = _scroll.offset;
    if (selectedTop < target) {
      target = selectedTop;
    } else if (selectedBottom > target + viewport) {
      target = selectedBottom - viewport;
    }
    final max = _scroll.position.maxScrollExtent;
    if (target > max) target = max;
    if (target < 0) target = 0;
    if ((target - _scroll.offset).abs() > 0.5) _scroll.jumpTo(target);
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return SizedBox(
      width: 212,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: widget.maxHeight),
        child: SingleChildScrollView(
          controller: _scroll,
          padding: const EdgeInsets.all(_panelPadding),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final item in widget.items) _buildRow(context, scheme, item),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildRow(
    BuildContext context,
    ColorScheme scheme,
    (String, String) item,
  ) {
    final selected = item.$1 == widget.currentKey;
    return MenuItemButton(
      key: ValueKey('home-source-menu-item-${item.$1}'),
      onPressed: () => widget.onSelected(item.$1),
      style: ButtonStyle(
        minimumSize: const WidgetStatePropertyAll(Size(200, _rowHeight)),
        maximumSize: const WidgetStatePropertyAll(Size(200, _rowHeight)),
        padding: const WidgetStatePropertyAll(
          EdgeInsets.symmetric(horizontal: 12),
        ),
        shape: WidgetStatePropertyAll(
          RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        ),
        backgroundColor: WidgetStateProperty.resolveWith(
          (states) => selected
              ? scheme.primaryContainer
              : states.contains(WidgetState.hovered) ||
                      states.contains(WidgetState.pressed) ||
                      states.contains(WidgetState.focused)
                  ? scheme.onSurface.withValues(alpha: 0.06)
                  : Colors.transparent,
        ),
        foregroundColor: WidgetStatePropertyAll(
          selected ? scheme.onPrimaryContainer : scheme.onSurface,
        ),
        textStyle: WidgetStatePropertyAll(
          TextStyle(
            fontSize: 14,
            fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
          ),
        ),
        overlayColor: WidgetStatePropertyAll(
          selected
              ? scheme.onPrimaryContainer.withValues(alpha: 0.08)
              : scheme.primary.withValues(alpha: 0.08),
        ),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        visualDensity: VisualDensity.standard,
        alignment: Alignment.centerLeft,
      ),
      trailingIcon: selected
          ? Icon(
              Icons.check_rounded,
              key: ValueKey('home-source-menu-check-${item.$2}'),
              size: 20,
              color: scheme.onPrimaryContainer,
            )
          : null,
      child: Text(item.$2, maxLines: 1, overflow: TextOverflow.ellipsis),
    );
  }
}

/// 菜单行与底部音源列表共用：48 高、左右内边距 12、圆角 12；
/// 选中整行 primaryContainer + 加粗 + 对勾，未选中悬停/按压使用圆角高亮。
class _SourceMenuRow extends StatelessWidget {
  const _SourceMenuRow({
    super.key,
    required this.label,
    required this.selected,
    required this.onTap,
    this.itemKey,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;
  final Key? itemKey;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Material(
      key: itemKey,
      color: selected ? scheme.primaryContainer : Colors.transparent,
      borderRadius: BorderRadius.circular(12),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: TouchFeedback.onTap(onTap),
        hoverColor: selected
            ? scheme.onPrimaryContainer.withValues(alpha: 0.06)
            : scheme.onSurface.withValues(alpha: 0.06),
        splashColor: selected
            ? scheme.onPrimaryContainer.withValues(alpha: 0.10)
            : scheme.primary.withValues(alpha: 0.10),
        highlightColor: selected
            ? scheme.onPrimaryContainer.withValues(alpha: 0.08)
            : scheme.primary.withValues(alpha: 0.08),
        child: SizedBox(
          height: 48,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                      color: selected
                          ? scheme.onPrimaryContainer
                          : scheme.onSurface,
                    ),
                  ),
                ),
                if (selected) ...[
                  const SizedBox(width: 8),
                  Icon(
                    Icons.check_rounded,
                    key: ValueKey('home-source-menu-check-$label'),
                    size: 20,
                    color: scheme.onPrimaryContainer,
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _HomePageState extends State<HomePage> with WidgetsBindingObserver {
  static const _localKey = 'local';
  static const _settingsKey = 'settings';
  static const _pluginPrefix = 'plugin:';

  String _tabKey = _localKey;
  String? _lastPluginKey;
  final PageController _page = PageController();
  final SwipeEdgeHandle _localTabs = SwipeEdgeHandle();
  int? _swipePointer;
  Offset? _swipeStart;
  int _swipeSubIndex = 0;
  int _swipeSubCount = 1;
  bool _swipeNestedActive = false;

  StreamSubscription<List<PluginEntry>>? _pluginSub;
  final Map<String, AuthController> _authControllers = {};
  final List<AuthController> _retiredAuth = [];
  bool _retiredDisposeScheduled = false;

  void _scheduleDisposeRetired() {
    if (_retiredDisposeScheduled || _retiredAuth.isEmpty) return;
    _retiredDisposeScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _retiredDisposeScheduled = false;
      if (!mounted) return;
      final retired = List<AuthController>.from(_retiredAuth);
      _retiredAuth.clear();
      for (final c in retired) {
        c.dispose();
      }
    });
  }

  /// 侧边栏 / 音源菜单统一使用的可见插件集合：
  /// - 已启用插件在 scan() 完成后立即全部出现（discovered / starting / ready / failed）；
  /// - 已停用或被显式停止（state=stopped）的插件不占导航入口；
  /// - 固定按显示名称稳定排序，状态变化不重排。
  bool _pluginEntryVisible(PluginEntry e) =>
      e.enabled && e.state != PluginState.stopped;

  List<PluginEntry> _visiblePlugins() => sortPluginEntries(
        PluginHost.instance.entries.where(_pluginEntryVisible),
      );

  /// 每个支持账号能力的 ready 插件拥有自己的 AuthController，互不串源。
  AuthController? _authForEntry(PluginEntry e) {
    if (e.state != PluginState.ready) return null;
    final source = e.source;
    if (source == null || !source.supports('auth')) return null;
    final existing = _authControllers[e.id];
    if (existing != null && identical(existing.api, source)) return existing;
    if (existing != null) {
      _retiredAuth.add(existing);
      _scheduleDisposeRetired();
    }
    final controller = AuthController(source);
    _authControllers[e.id] = controller;
    unawaited(controller.init());
    return controller;
  }

  void _syncAuthControllers(List<PluginEntry> plugins) {
    // 只给 ready 且有 source 的插件创建账号控制器；starting / failed 不创建空 source。
    final current = <String, MusicSource>{
      for (final e in plugins)
        if (e.state == PluginState.ready && e.source != null)
          e.id: e.source!,
    };
    final stale = <String>[];
    _authControllers.forEach((id, ctrl) {
      final source = current[id];
      if (source == null || !identical(source, ctrl.api)) stale.add(id);
    });
    if (stale.isEmpty) return;
    for (final id in stale) {
      final ctrl = _authControllers.remove(id);
      if (ctrl != null) _retiredAuth.add(ctrl);
    }
    _scheduleDisposeRetired();
  }

  PluginEntry? _currentPluginEntry(List<PluginEntry> plugins) {
    if (!_tabKey.startsWith(_pluginPrefix)) return null;
    final id = _tabKey.substring(_pluginPrefix.length);
    for (final e in plugins) {
      if (e.id == id) return e;
    }
    return null;
  }

  AuthController? _currentPluginAuth(List<PluginEntry> plugins) {
    final e = _currentPluginEntry(plugins);
    return e == null ? null : _authForEntry(e);
  }

  /// 切换插件音源时主动确保目标来源的喜欢集合已加载（已就绪/在途自动去重）。
  void _syncLikedForPluginKey(String key) {
    if (!key.startsWith(_pluginPrefix)) return;
    final id = key.substring(_pluginPrefix.length);
    for (final e in PluginHost.instance.ready) {
      if (e.id != id || e.source == null) continue;
      final auth = _authForEntry(e);
      if (auth == null || !auth.isLoggedIn) return;
      final uid = auth.profile?.userId ?? 0;
      if (uid <= 0) return;
      try {
        unawaited(
            context.read<LikedController>().syncAccount(e.source!.id, uid));
      } catch (_) {}
      return;
    }
  }

  /// 点底部导航 / 音源菜单切大页签时立即跳转：选中态与目标页内容同一帧
  /// 切换，页面保活不重载；不加整页淡入，避免切换音源时短暂空帧和掉帧。
  void _select(String key) {
    if (key == _tabKey) return;
    final items = _buildNavItems(_visiblePlugins());
    final target = items.indexWhere((n) => n.key == key);
    if (target < 0) return;
    setState(() {
      _tabKey = key;
      if (key.startsWith(_pluginPrefix)) _lastPluginKey = key;
    });
    // 喜欢列表同步涉及全局通知与网络请求，放到切换帧之后，避免阻塞
    // 音源切换的第一帧。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _syncLikedForPluginKey(key);
    });
    if (_page.hasClients) {
      _page.jumpToPage(target);
    } else {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _page.hasClients) _page.jumpToPage(target);
      });
    }
  }

  void _syncPageToTab() {
    if (!mounted || !_page.hasClients) return;
    final items = _buildNavItems(_visiblePlugins());
    final target = items.indexWhere((n) => n.key == _tabKey);
    if (target < 0) return;
    if ((_page.page?.round() ?? 0) != target) _page.jumpToPage(target);
  }

  void _selectRelative(int delta) {
    final items = _buildNavItems(_visiblePlugins());
    final cur = items.indexWhere((n) => n.key == _tabKey);
    if (cur < 0) return;
    final next = (cur + delta).clamp(0, items.length - 1);
    if (next == cur) return;
    _select(items[next].key);
  }

  void _onTopPointerDown(PointerDownEvent e) {
    // 插件页内部的一级/二级页签有自己的边界手势，滑到边界后通过回调
    // onSwipePrevious/onSwipeNext 通知首页，这里不重复处理。
    if (_tabKey.startsWith(_pluginPrefix)) return;
    if (_swipePointer != null) return;
    _swipePointer = e.pointer;
    _swipeStart = e.position;
    if (_tabKey == _localKey) {
      _swipeNestedActive = _localTabs.active;
      _swipeSubIndex = _localTabs.index;
      _swipeSubCount = _localTabs.length;
    } else {
      _swipeNestedActive = false;
      _swipeSubIndex = 0;
      _swipeSubCount = 1;
    }
  }

  void _onTopPointerUp(PointerUpEvent e) {
    if (e.pointer != _swipePointer) return;
    _swipePointer = null;
    final start = _swipeStart;
    _swipeStart = null;
    if (start == null || _tabKey.startsWith(_pluginPrefix)) return;
    final dx = e.position.dx - start.dx;
    final dy = e.position.dy - start.dy;
    if (dx.abs() < 64 || dx.abs() < dy.abs() * 1.5) return;
    if (dx < 0) {
      // 本地曲库内部横向 PageView 还没滑到最后一页时归内部消费。
      if (_swipeNestedActive && _swipeSubIndex < _swipeSubCount - 1) return;
      _selectRelative(1);
    } else {
      if (_swipeNestedActive && _swipeSubIndex > 0) return;
      _selectRelative(-1);
    }
  }

  void _onTopPointerCancel(PointerCancelEvent e) {
    if (e.pointer != _swipePointer) return;
    _swipePointer = null;
    _swipeStart = null;
  }

  static String _pluginKey(PluginEntry e) => '$_pluginPrefix${e.id}';

  List<_NavItemData> _pluginNavItems(List<PluginEntry> plugins) => [
        for (final e in sortPluginEntries(plugins))
          _NavItemData(_pluginKey(e), Icons.queue_music_outlined,
              Icons.queue_music_rounded, e.manifest.name),
      ];

  List<_NavItemData> _buildNavItems(List<PluginEntry> plugins) => [
        const _NavItemData('local', Icons.folder_copy_outlined,
            Icons.folder_copy_rounded, '本地曲库'),
        ..._pluginNavItems(plugins),
        const _NavItemData(
            'settings', Icons.settings_outlined, Icons.settings_rounded, '设置'),
      ];

  List<(String, String)> _sourceMenuItems(List<PluginEntry> plugins) => [
        for (final item in _pluginNavItems(plugins)) (item.key, item.label),
      ];

  String? _currentPluginKey(List<PluginEntry> plugins) {
    if (_tabKey.startsWith(_pluginPrefix)) return _tabKey;
    final last = _lastPluginKey;
    if (last != null && plugins.any((e) => _pluginKey(e) == last)) return last;
    return null;
  }

  /// 点底部「音源」：还没进插件页时进入上次/第一个音源；已在插件页时
  /// 弹出音源列表供切换。
  void _onSourceTabTap() {
    if (!mounted) return;
    final plugins = _visiblePlugins();
    final items = _pluginNavItems(plugins);
    if (items.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('暂无可用音源，请先到设置安装插件'),
          behavior: SnackBarBehavior.floating,
        ),
      );
      return;
    }
    if (_tabKey.startsWith(_pluginPrefix)) {
      _showSourceSheet(items);
      return;
    }
    final last = _lastPluginKey;
    final target = (last != null && items.any((n) => n.key == last))
        ? last
        : items.first.key;
    _select(target);
  }

  Future<void> _showSourceSheet(List<_NavItemData> items) async {
    final current = _tabKey;
    final picked = await showAdaptiveSheet<String>(
      context: context,
      desktopScrollable: false,
      showDragHandle: true,
      builder: (sheetCtx) {
        return SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.only(bottom: 12),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(24, 0, 24, 8),
                  child: Text('选择音源',
                      style: Theme.of(sheetCtx)
                          .textTheme
                          .titleMedium
                          ?.copyWith(fontWeight: FontWeight.w700)),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      for (final item in items)
                        _SourceMenuRow(
                          key: ValueKey('source-sheet-row-${item.key}'),
                          itemKey: ValueKey('source-sheet-item-${item.key}'),
                          label: item.label,
                          selected: item.key == current,
                          onTap: () => Navigator.of(sheetCtx).pop(item.key),
                        ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
    if (picked != null && mounted) _select(picked);
  }

  Widget _pageFor(
    _NavItemData item,
    List<PluginEntry> plugins, {
    Widget? pluginHeaderTrailing,
  }) {
    if (item.key == _localKey) {
      return LocalLibraryPage(swipeHandle: _localTabs);
    }
    if (item.key == _settingsKey) {
      return SettingsPage(pendingUpdate: _pendingUpdate);
    }
    final id = item.key.substring(_pluginPrefix.length);
    for (final e in plugins) {
      if (e.id != id) continue;
      final source = e.source;
      if (e.state == PluginState.ready && source != null) {
        return PluginPage(
          key: ValueKey(
              'page:${e.id}:${e.manifest.version}:${identityHashCode(source)}'),
          source: source,
          auth: _authForEntry(e),
          headerTrailing: pluginHeaderTrailing,
          onSwipePrevious: () => _selectRelative(-1),
          onSwipeNext: () => _selectRelative(1),
        );
      }
      if (e.state == PluginState.failed) {
        return _PluginFailedPage(entry: e, onRetry: () => _retryPlugin(e));
      }
      return _PluginLoadingPage(entry: e);
    }
    return const SizedBox.shrink();
  }

  void _retryPlugin(PluginEntry entry) {
    if (!mounted) return;
    unawaited(() async {
      try {
        await PluginHost.instance.start(entry);
      } catch (_) {
        // start 内部已切到 failed 并广播重试入口。
      }
    }());
  }

  Timer? _updateTimer;

  /// 启动更新弹窗点「去更新」带进设置页的新版本，设置页据此直接显示可更新。
  UpdateInfo? _pendingUpdate;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    // 启动后延迟静默检查一次主程序更新；失败不打扰用户。
    // 插件自动同步改为插件宿主 ready 后立即执行（见 main.dart），不再等这 10 秒。
    _updateTimer = Timer(const Duration(seconds: 10), () {
      unawaited(_silentUpdateCheck());
    });
    // 插件启停/安装/卸载/状态变化时立即重算主导航；所有已启用插件固定占位，
    // 状态切换只原地更新页面内容，不新增、消失或重排导航项。
    _pluginSub = PluginHost.instance.changes.listen((_) {
      if (!mounted) return;
      final plugins = _visiblePlugins();
      _syncAuthControllers(plugins);
      for (final e in plugins) {
        if (e.state == PluginState.ready && e.source != null) {
          // 会话同步完成或登录态变化后通知对应账号控制器刷新界面。
          _authControllers[e.id]?.refreshSession();
        }
      }
      final valid = <String>{
        _localKey,
        _settingsKey,
        for (final e in plugins) _pluginKey(e),
      };
      setState(() {
        if (!valid.contains(_tabKey)) _tabKey = _localKey;
        if (_lastPluginKey != null && !valid.contains(_lastPluginKey)) {
          _lastPluginKey = null;
        }
      });
      WidgetsBinding.instance.addPostFrameCallback((_) => _syncPageToTab());
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _pluginSub?.cancel();
    _updateTimer?.cancel();
    _page.dispose();
    for (final c in _authControllers.values) {
      c.dispose();
    }
    for (final c in _retiredAuth) {
      c.dispose();
    }
    _authControllers.clear();
    _retiredAuth.clear();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      unawaited(_resumePluginSync());
    }
  }

  /// 应用从后台回到前台时检查插件自动更新：宿主侧按 1 小时间隔节流，
  /// 距离上次检查超过 1 小时才会真正请求；失败原因记录在插件条目上。
  Future<void> _resumePluginSync() async {
    try {
      await PluginHost.instance.syncOfficialPlugin();
    } catch (_) {}
  }

  /// 启动时检查主程序自身更新（渠道规则不变：稳定版只看正式版，测试版含
  /// Pre-release）。发现新版本且用户开启了「接收更新通知」时弹更新弹窗；
  /// 关闭通知时照常检查但静默不打扰（也不消耗去重记录，重新开启后仍会提示）；
  /// 同一版本只提示一次；网络失败静默放弃。
  Future<void> _silentUpdateCheck() async {
    try {
      final info = await UpdateService.instance
          .fetchLatest(channel: AppSettings.instance.updateChannel);
      if (!mounted || info == null) return;
      if (!UpdateService.isNewer(info.version, AppVersion.full)) return;
      // 关闭「接收更新通知」：静默不打扰，设置里手动「检查更新」不受影响。
      if (!AppSettings.instance.updateNotifications) return;
      // 同一版本只提示一次，避免每次启动都弹。
      final seen = ProfileStore.instance.getString('app_update_seen') ?? '';
      if (seen == info.version) return;
      ProfileStore.instance.setString('app_update_seen', info.version);
      _showAppUpdateDialog(info);
    } catch (_) {
      // 网络不可用 / 限流时静默放弃。
    }
  }

  /// 软件更新弹窗：写清新版本号与当前版本；「去更新」进入设置页的现有更新
  /// 流程（直接显示该版本可更新），「暂不更新」只关闭弹窗。
  void _showAppUpdateDialog(UpdateInfo info) {
    showDialog<void>(
      context: context,
      builder: (dialogCtx) {
        final scheme = Theme.of(dialogCtx).colorScheme;
        return AlertDialog(
          icon: const Icon(Icons.system_update_alt_rounded),
          title: Text('发现新版本 ${info.version}'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('新版本：${info.version}',
                  style: const TextStyle(fontWeight: FontWeight.w600)),
              const SizedBox(height: 4),
              Text('当前版本：${AppVersion.full}',
                  style:
                      TextStyle(fontSize: 13, color: scheme.onSurfaceVariant)),
              const SizedBox(height: 10),
              Text('可到「设置 → 关于与更新」下载并安装新版本。',
                  style:
                      TextStyle(fontSize: 13, color: scheme.onSurfaceVariant)),
            ],
          ),
          actions: [
            TextButton(
              onPressed:
                  TouchFeedback.onTap(() => Navigator.of(dialogCtx).pop()),
              child: const Text('暂不更新'),
            ),
            FilledButton(
              onPressed: TouchFeedback.onTap(() {
                Navigator.of(dialogCtx).pop();
                if (!mounted) return;
                setState(() => _pendingUpdate = info);
                _select(_settingsKey);
              }),
              child: const Text('去更新'),
            ),
          ],
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final layout = appLayoutOf(context);
    final plugins = _visiblePlugins();
    _syncAuthControllers(plugins);
    final navItems = _buildNavItems(plugins);

    if (layout.isCompact) {
      final scheme = Theme.of(context).colorScheme;
      final safeBottom = MediaQuery.paddingOf(context).bottom;
      final bottomPad = safeBottom < 8 ? 8.0 : safeBottom;
      // 与 _bottomNav 的实际高度一致：68dp 胶囊 + 底部安全区（至少 8dp）。
      final navReserve = 68.0 + bottomPad;
      return Scaffold(
        // Android 15+ 强制 edge-to-edge：系统栏透明、内容画到屏幕边缘。
        // 顶部安全区交给 SafeArea，状态栏区域由 Scaffold 的 surface 底色充当
        // scrim，页面标题与操作按钮一律落在状态栏下方；底部用悬浮胶囊
        // NavigationBar（对齐简音 / Apple Music / YouTube Music 的移动端布局）。
        //
        // 迷你播放条与底部导航胶囊都绝对定位悬浮在页面内容之上，内容从它们
        // 下面滚过（和网易云 / Apple Music 的层叠关系一致）；底部渐隐层压住
        // 导航背后的列表，避免露出半截行。播放条出现时通过 HomeFloatingMiniInset
        // 给各根页面列表补底部滚动留白，最后一项能滚到悬浮控件上方。
        body: SafeArea(
          bottom: false,
          child: Consumer<PlayerController>(
            builder: (context, player, _) {
              final hasSong = player.current != null;
              return HomeFloatingMiniInset(
                bottom: navReserve + (hasSong ? kHomeFloatingMiniReserve : 0),
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    _content(navItems, plugins, layout: layout),
                    // 底部渐隐层：同时盖住悬浮迷你播放条与底部导航的高度，
                    // 列表从它们背后滑过时在整块悬浮区上沿柔和淡出，
                    // 不会在迷你播放条上方或两侧露出半截行/硬切口。
                    Positioned(
                      left: 0,
                      right: 0,
                      bottom: 0,
                      height: navReserve +
                          (hasSong ? kHomeFloatingMiniReserve : 0) +
                          20,
                      child: IgnorePointer(
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            gradient: LinearGradient(
                              begin: Alignment.topCenter,
                              end: Alignment.bottomCenter,
                              colors: [
                                scheme.surface.withValues(alpha: 0),
                                scheme.surface.withValues(alpha: 0.94),
                                scheme.surface,
                              ],
                              stops: const [0.0, 0.35, 0.65],
                            ),
                          ),
                        ),
                      ),
                    ),
                    Positioned(
                      left: 0,
                      right: 0,
                      bottom: 0,
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (hasSong) const MiniPlayer(),
                          KeyedSubtree(
                            key: const ValueKey('home-bottom-nav'),
                            child: _bottomNav(context, plugins),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              );
            },
          ),
        ),
      );
    }
    final density = AppDensity.of(context);
    final miniMaxWidth = _homeMiniPlayerMaxWidth(context, layout);
    final miniReserve =
        density.isDesktop ? kHomeDesktopMiniReserve : kHomeFloatingMiniReserve;
    return Scaffold(
      // 非紧凑布局：侧栏 / rail 与内容区同处 SafeArea；迷你播放条提升到
      // 根级底部浮层，相对整个窗口水平居中，与推入详情页的 PushedMiniPlayerBar
      // 使用同一套居中基准与底部安全区；内容区通过 HomeFloatingMiniInset
      // 获得底部占位，最后一项可以滚到播放条上方。
      body: Consumer<PlayerController>(
        builder: (context, player, _) {
          final hasSong = player.current != null;
          return HomeFloatingMiniInset(
            bottom: hasSong ? miniReserve : 0,
            child: Stack(
              fit: StackFit.expand,
              children: [
                SafeArea(
                  child: Row(
                    children: [
                      if (layout.isRail)
                        _rail(context, navItems)
                      else
                        _sidebar(context, navItems, plugins),
                      Expanded(
                        child: _content(navItems, plugins, layout: layout),
                      ),
                    ],
                  ),
                ),
                if (hasSong)
                  Positioned(
                    left: 0,
                    right: 0,
                    bottom: 0,
                    child: SafeArea(
                      top: false,
                      child: MiniPlayer(maxWidth: miniMaxWidth),
                    ),
                  ),
              ],
            ),
          );
        },
      ),
    );
  }

  /// 根级悬浮迷你播放条的最大宽度：桌面上限与「不压住左侧导航」同时满足，
  /// 水平方向仍由 MiniPlayer 相对整个窗口居中。
  double _homeMiniPlayerMaxWidth(BuildContext context, AppLayout layout) {
    final density = AppDensity.of(context);
    final viewportWidth = MediaQuery.sizeOf(context).width;
    final navWidth = layout.isSidebar ? _kSidebarWidth : _kRailWidth;
    final safeWidth =
        (viewportWidth - 2 * (navWidth + 16)).clamp(0.0, double.infinity);
    return math.min(density.miniPlayerMaxWidth, safeWidth).toDouble();
  }

  /// 内容区：顶栏 + 页面；非紧凑布局的迷你播放条已提升到根级底部浮层。
  Widget _content(
    List<_NavItemData> navItems,
    List<PluginEntry> plugins, {
    required AppLayout layout,
  }) {
    final currentAuth = _currentPluginAuth(plugins);
    final showTopAccount =
        currentAuth != null && currentAuth.api.supports('auth');
    final density = AppDensity.of(context);
    final compact = layout.isCompact;
    final sourceItems = _sourceMenuItems(plugins);
    final onPluginPage = _tabKey.startsWith(_pluginPrefix) &&
        _currentPluginEntry(plugins) != null;
    final showSourceMenu = compact && onPluginPage && sourceItems.isNotEmpty;
    final pageKind = _tabKey == _settingsKey
        ? AdaptivePageKind.reading
        : AdaptivePageKind.list;
    final maxSourceWidth = math.min(
      150.0,
      MediaQuery.sizeOf(context).width * 0.40,
    );
    // 长音源名在胶囊内省略；页签栏在剩余宽度内横滑，不挤压顶栏右侧入口。
    final sourceMenuButton = showSourceMenu
        ? ConstrainedBox(
            constraints: BoxConstraints(maxWidth: maxSourceWidth),
            child: HomeSourceMenuButton(
              items: sourceItems,
              currentKey: _currentPluginKey(plugins),
              onSelected: _select,
            ),
          )
        : null;
    return Column(
      children: [
        // 统一的顶栏：固定 36dp 高度，左侧留空，右侧只放账号头像与定时入口。
        // 音源切换胶囊属于当前插件页，放到页面页签栏右侧，避免顶栏右侧堆叠三枚控件。
        Padding(
          padding: EdgeInsets.fromLTRB(
              density.isDesktop ? density.pageGutter : 16, 4, 8, 0),
          child: SizedBox(
            height: 36,
            child: Row(
              key: const ValueKey('home-top-bar'),
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                const Spacer(),
                // 移动/无侧栏（含 rail 与手机横屏）时顶部补账号入口；宽屏侧边栏
                // 已有用户卡片。账号属于当前在线插件的 auth 能力；哔哩哔哩这类
                // 未登录插件不显示网易云的头像与账号入口。
                if (showTopAccount && !layout.isSidebar) ...[
                  ChangeNotifierProvider<AuthController>.value(
                    value: currentAuth,
                    child: const _TopAccount(),
                  ),
                  const SizedBox(width: 2),
                ],
                const SleepTimerButton(),
              ],
            ),
          ),
        ),
        Expanded(
          child: Listener(
            behavior: HitTestBehavior.translucent,
            onPointerDown: _onTopPointerDown,
            onPointerUp: _onTopPointerUp,
            onPointerCancel: _onTopPointerCancel,
            child: Align(
              alignment: Alignment.topCenter,
              child: AdaptiveContent(
                kind: pageKind,
                child: ClipRect(
                  child: PageView(
                    controller: _page,
                    // PageView 本身按视口懒构建，开 allowImplicitScrolling 后相邻页（首页 +
                    // 第一个插件）会提前建好并保活：插件页在本地页停留时就开始拉
                    // 发现页数据，首次点进插件页不再现建页面等网络转圈。
                    allowImplicitScrolling: true,
                    physics: const NeverScrollableScrollPhysics(),
                    children: [
                      for (final item in navItems)
                        KeepAlivePage(
                          key: ValueKey('slot:${item.key}'),
                          child: _pageFor(
                            item,
                            plugins,
                            pluginHeaderTrailing:
                                item.key == _tabKey && showSourceMenu
                                    ? sourceMenuButton
                                    : null,
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  // —— Compact：固定 3 项悬浮胶囊底部导航（本地 / 音源 / 设置）——
  Widget _bottomNav(BuildContext context, List<PluginEntry> plugins) {
    return HomeBottomNav(
      selectedKey: _tabKey,
      hasPlugins: plugins.isNotEmpty,
      onLocalTap: () => _select(_localKey),
      onSourceTap: _onSourceTabTap,
      onSettingsTap: () => _select(_settingsKey),
    );
  }

  // —— Rail：可滚动的紧凑 NavigationRail（本地 + 每个插件一个入口 + 设置）——
  Widget _rail(BuildContext context, List<_NavItemData> navItems) {
    final selected = navItems.indexWhere((n) => n.key == _tabKey);
    final scheme = Theme.of(context).colorScheme;
    // 宽度锁定为统一的 _kRailWidth：标签用 FittedBox 缩放适配，不因插件名
    // 或 150% 字体把 rail 撑宽，这样根级迷你播放条的避让计算与实际 rail 宽度
    // 始终一致，也不会在窄窗口压住左侧导航。
    return SizedBox(
      key: const ValueKey('home-rail'),
      width: _kRailWidth,
      child: NavigationRailTheme(
        data: NavigationRailThemeData(
          backgroundColor: scheme.surfaceContainerLow,
          indicatorColor: scheme.secondaryContainer,
          selectedLabelTextStyle: TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w700,
            color: scheme.onSecondaryContainer,
          ),
          unselectedLabelTextStyle: TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w500,
            color: scheme.onSurfaceVariant,
          ),
          labelType: NavigationRailLabelType.all,
        ),
        child: NavigationRail(
          minWidth: _kRailWidth,
          labelType: NavigationRailLabelType.all,
          backgroundColor: scheme.surfaceContainerLow,
          // 插件数量增加或字体缩放 150% 时，导航项整体可滚动，
          // 设置也始终可以通过滚动到达，绝不出现 RenderFlex overflow 裁切。
          scrollable: true,
          selectedIndex: selected < 0 ? 0 : selected,
          onDestinationSelected: (i) {
            TouchFeedback.fire(TouchHaptic.selection);
            _select(navItems[i].key);
          },
          extended: false,
          destinations: [
            for (final item in navItems) _railDestination(item, 'rail-nav'),
          ],
        ),
      ),
    );
  }

  // —— Sidebar：常驻侧边栏（本地曲库 / 流媒体分组），官方 NavigationRail extended ——
  Widget _sidebar(BuildContext context, List<_NavItemData> navItems,
      List<PluginEntry> plugins) {
    final scheme = Theme.of(context).colorScheme;
    final selected = navItems.indexWhere((n) => n.key == _tabKey);
    final sideAuth = _currentPluginAuth(plugins);
    final showSideAccount = sideAuth != null && sideAuth.api.supports('auth');
    final density = AppDensity.of(context);
    return SizedBox(
      key: const ValueKey('home-sidebar'),
      width: _kSidebarWidth,
      child: NavigationRailTheme(
        data: NavigationRailThemeData(
          backgroundColor: scheme.surfaceContainerLow,
          indicatorColor: scheme.secondaryContainer,
          indicatorShape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
          ),
          selectedIconTheme: IconThemeData(
            color: scheme.onSecondaryContainer,
            size: 22,
          ),
          unselectedIconTheme: IconThemeData(
            color: scheme.onSurfaceVariant,
            size: 22,
          ),
          selectedLabelTextStyle: TextStyle(
            fontSize: density.isDesktop ? 13.5 : 14,
            fontWeight: FontWeight.w700,
            color: scheme.onSecondaryContainer,
          ),
          unselectedLabelTextStyle: TextStyle(
            fontSize: density.isDesktop ? 13.5 : 14,
            fontWeight: FontWeight.w500,
            color: scheme.onSurfaceVariant,
          ),
          labelType: NavigationRailLabelType.none,
        ),
        child: NavigationRail(
          extended: true,
          labelType: NavigationRailLabelType.none,
          minWidth: 72,
          minExtendedWidth: _kSidebarWidth,
          backgroundColor: scheme.surfaceContainerLow,
          // 标题固定顶部；导航项、账号卡与设置整体在各自区域滚动：
          // 插件增多或 150% 字体缩放时不会用 Spacer 硬撑溢出。
          scrollable: true,
          leadingAtTop: true,
          trailingAtBottom: true,
          selectedIndex: selected < 0 ? 0 : selected,
          onDestinationSelected: (i) {
            TouchFeedback.fire(TouchHaptic.selection);
            _select(navItems[i].key);
          },
          leading: SizedBox(
            width: _kSidebarWidth,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 22, 20, 14),
              child: SizedBox(
                height: 28,
                child: Row(
                  children: [
                    Text(
                      '音乐',
                      key: const ValueKey('home-sidebar-title'),
                      style: Theme.of(context)
                          .textTheme
                          .titleMedium
                          ?.copyWith(fontWeight: FontWeight.w800),
                    ),
                  ],
                ),
              ),
            ),
          ),
          trailing: SizedBox(
            width: _kSidebarWidth,
            child: Padding(
              padding: EdgeInsets.fromLTRB(16, 4, 16, showSideAccount ? 16 : 8),
              child: showSideAccount
                  ? ChangeNotifierProvider<AuthController>.value(
                      value: sideAuth,
                      child: const _SideUser(
                        key: ValueKey('side-user-card'),
                      ),
                    )
                  : const SizedBox(height: 8),
            ),
          ),
          destinations: [
            for (final item in navItems) _railDestination(item, 'side-nav'),
          ],
        ),
      ),
    );
  }

  NavigationRailDestination _railDestination(
    _NavItemData item,
    String keyPrefix,
  ) {
    final extended = keyPrefix == 'side-nav';
    final label = Text(
      item.label,
      maxLines: 1,
      overflow: extended ? TextOverflow.ellipsis : TextOverflow.visible,
      softWrap: false,
    );
    return NavigationRailDestination(
      icon: Icon(item.icon),
      selectedIcon: Icon(item.activeIcon),
      label: KeyedSubtree(
        key: ValueKey('$keyPrefix-${item.key}'),
        child: extended
            ? label
            : FittedBox(
                fit: BoxFit.scaleDown,
                child: label,
              ),
      ),
    );
  }
}

/// 侧边栏底部用户卡片：点击登录/查看。
class _SideUser extends StatelessWidget {
  const _SideUser({super.key});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Consumer<AuthController>(
      builder: (context, auth, _) {
        final profile = auth.profile;
        final phase = auth.phase;
        final canAuth = auth.api.supports('auth');
        final title = canAuth
            ? authChipTitle(phase, nickname: profile?.nickname)
            : (profile?.nickname ?? '未登录');
        final subtitle = canAuth ? authChipSubtitle(phase) : '当前在线源不支持账号登录';
        final hasAvatar = profile?.avatarUrl.isNotEmpty ?? false;
        return InkWell(
          borderRadius: BorderRadius.circular(16),
          onTap: canAuth
              ? TouchFeedback.onTap(() {
                  final auth = context.read<AuthController>();
                  _onTap(context, auth, phase);
                })
              : TouchFeedback.onTap(
                  () => ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(
                      content: Text('当前在线源暂不支持账号登录'),
                      behavior: SnackBarBehavior.floating,
                    ),
                  ),
                ),
          child: Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: scheme.surfaceContainer,
              borderRadius: BorderRadius.circular(16),
            ),
            child: Row(
              children: [
                hasAvatar
                    ? avatarImage(
                        profile!.avatarUrl,
                        size: 32,
                        iconSize: 18,
                        iconColor: scheme.onSurfaceVariant,
                        backgroundColor: scheme.surfaceContainerHighest,
                      )
                    : CircleAvatar(
                        radius: 16,
                        backgroundColor: scheme.surfaceContainerHighest,
                        child: _avatarIcon(phase, scheme),
                      ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context)
                            .textTheme
                            .labelLarge
                            ?.copyWith(fontWeight: FontWeight.w600),
                      ),
                      if (subtitle != null)
                        Text(
                          subtitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: Theme.of(context)
                              .textTheme
                              .labelSmall
                              ?.copyWith(color: scheme.onSurfaceVariant),
                        ),
                    ],
                  ),
                ),
                // 只有「真的可以去登录」时才摆箭头；离线态点了只提示，不引导登录。
                if (phase == AuthPhase.signedOut && canAuth)
                  Icon(Icons.chevron_right_rounded,
                      size: 18, color: scheme.onSurfaceVariant),
              ],
            ),
          ),
        );
      },
    );
  }

  /// 头像位的兜底图标。
  ///
  /// 这几个码位由 `_setup\make_icon_font.ps1` 显式追加进字体子集（脚本里有 `$extra`
  /// 清单）。新增图标时**必须**同时更新那个清单并重跑脚本，否则画出来是空字形
  /// （红线 52；2026-12-14 第一次就是这么踩的）。
  Widget _avatarIcon(AuthPhase phase, ColorScheme scheme) {
    final icon = switch (phase) {
      AuthPhase.offline => Icons.cloud_off_rounded,
      AuthPhase.booting => Icons.hourglass_top_rounded,
      _ => Icons.person,
    };
    return Icon(icon, size: 18, color: scheme.onSurfaceVariant);
  }

  void _onTap(BuildContext context, AuthController auth, AuthPhase phase) {
    switch (authActionFor(phase)) {
      case AuthAction.openAccount:
        openAccountForAuth(context, auth);
      case AuthAction.openLogin:
        openLoginForAuth(context, auth);
      case AuthAction.showOfflineHint:
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(kOfflineHint),
            behavior: SnackBarBehavior.floating,
          ),
        );
      case AuthAction.none:
        break;
    }
  }
}

/// 顶栏账号入口（移动/无侧栏）：头像或登录按钮，点击进入账号页/登录页。
class _TopAccount extends StatelessWidget {
  const _TopAccount();

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Consumer<AuthController>(
      builder: (context, auth, _) {
        final profile = auth.profile;
        final phase = auth.phase;
        final canAuth = auth.api.supports('auth');
        final hasAvatar = profile?.avatarUrl.isNotEmpty ?? false;
        final onlineName = auth.api.displayName;
        final signInLabel = onlineName.isEmpty ? '登录账号' : '登录$onlineName账号';
        return Tooltip(
          message: !canAuth
              ? '当前在线源不支持账号登录'
              : (phase == AuthPhase.offline
                  ? '离线 | 账号未确认'
                  : (profile?.nickname ?? signInLabel)),
          child: InkWell(
            key: const ValueKey('home-top-account'),
            customBorder: const CircleBorder(),
            onTap: TouchFeedback.onTap(() {
              if (!canAuth) {
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(
                    content: Text('当前在线源暂不支持账号登录'),
                    behavior: SnackBarBehavior.floating,
                  ),
                );
                return;
              }
              switch (authActionFor(phase)) {
                case AuthAction.openAccount:
                  openAccountForAuth(context, auth);
                case AuthAction.openLogin:
                  openLoginForAuth(context, auth);
                case AuthAction.showOfflineHint:
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(
                      content: Text(kOfflineHint),
                      behavior: SnackBarBehavior.floating,
                    ),
                  );
                case AuthAction.none:
                  break;
              }
            }),
            child: SizedBox.square(
              dimension: 36,
              child: hasAvatar
                  ? avatarImage(
                      profile!.avatarUrl,
                      size: 36,
                      iconSize: 20,
                      iconColor: scheme.onSurfaceVariant,
                      backgroundColor: scheme.surfaceContainerHighest,
                    )
                  : CircleAvatar(
                      radius: 18,
                      backgroundColor: scheme.surfaceContainerHighest,
                      child: Icon(
                        phase == AuthPhase.offline
                            ? Icons.cloud_off_rounded
                            : Icons.person,
                        size: 20,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
            ),
          ),
        );
      },
    );
  }
}

/// 顶栏“定时关闭”入口；开启后显示剩余时间。
class SleepTimerButton extends StatelessWidget {
  const SleepTimerButton({super.key});

  @override
  Widget build(BuildContext context) {
    return Consumer<SleepTimerController>(
      builder: (context, timer, _) {
        final active = timer.active;
        final label = timer.countdownActive
            ? formatDuration(timer.remaining)
            : timer.autoSleepEnabled
                ? '智能'
                : '定时';
        final scheme = Theme.of(context).colorScheme;
        // 与顶栏头像保持同一视觉高度（36dp），图标与文字按比例收紧，避免胶囊比头像高一截。
        return SizedBox(
          height: 36,
          child: TextButton.icon(
            onPressed: () => SleepTimerSheet.show(context),
            icon: const Icon(Icons.timer_outlined, size: 18),
            label: Text(label),
            style: TextButton.styleFrom(
              backgroundColor: active
                  ? scheme.primaryContainer
                  : scheme.surfaceContainerHigh,
              foregroundColor:
                  active ? scheme.onPrimaryContainer : scheme.onSurface,
              minimumSize: const Size(0, 36),
              padding: const EdgeInsets.symmetric(horizontal: 12),
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              shape: const StadiumBorder(),
              textStyle:
                  const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
            ),
          ),
        );
      },
    );
  }
}

/// 账号菜单：退出登录。
class UserMenu extends StatelessWidget {
  const UserMenu({super.key});

  @override
  Widget build(BuildContext context) {
    return Consumer<AuthController>(
      builder: (context, auth, _) {
        final scheme = Theme.of(context).colorScheme;
        final profile = auth.profile;
        final onlineName = auth.api.displayName;
        final signInLabel = onlineName.isEmpty ? '登录账号' : '登录$onlineName账号';
        return PopupMenuButton<String>(
          tooltip: profile?.nickname ?? '登录',
          popUpAnimationStyle: AnimationStyle.noAnimation,
          onSelected: (v) {
            if (v == 'login') {
              openLoginForAuth(context, auth);
            }
            if (v == 'logout') {
              showDialog<void>(
                context: context,
                builder: (ctx) => AlertDialog(
                  title: const Text('退出登录'),
                  content: Text('确定退出「${profile?.nickname ?? ''}」吗？'),
                  actions: [
                    TextButton(
                        onPressed:
                            TouchFeedback.onTap(() => Navigator.pop(ctx)),
                        child: const Text('取消')),
                    FilledButton(
                      onPressed: TouchFeedback.onTap(() {
                        Navigator.pop(ctx);
                        auth.logout();
                      }),
                      child: const Text('退出'),
                    ),
                  ],
                ),
              );
            }
          },
          itemBuilder: (_) => profile == null
              ? [
                  PopupMenuItem(value: 'login', child: Text(signInLabel)),
                ]
              : const [
                  PopupMenuItem(value: 'logout', child: Text('退出登录')),
                ],
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8),
            child: avatarImage(
              profile?.avatarUrl ?? '',
              size: 32,
              iconSize: 18,
              iconColor: scheme.onSurfaceVariant,
              backgroundColor: scheme.surfaceContainerHighest,
            ),
          ),
        );
      },
    );
  }
}

/// 插件启动中的占位页：只显示明确的加载进度指示，不显示说明性小字。
class _PluginLoadingPage extends StatelessWidget {
  const _PluginLoadingPage({required this.entry});
  final PluginEntry entry;

  @override
  Widget build(BuildContext context) {
    return Center(
      key: ValueKey('plugin-loading-${entry.id}'),
      child: Semantics(
        label: '${entry.manifest.name} 加载中',
        child: const SizedBox(
          width: 32,
          height: 32,
          child: CircularProgressIndicator(strokeWidth: 3),
        ),
      ),
    );
  }
}

/// 插件启动失败的可重试状态：保留入口，功能按钮文字为「重试」，不写说明小字。
class _PluginFailedPage extends StatelessWidget {
  const _PluginFailedPage({required this.entry, required this.onRetry});
  final PluginEntry entry;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    return Center(
      key: ValueKey('plugin-error-${entry.id}'),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.error_outline_rounded, size: 44, color: scheme.error),
          const SizedBox(height: 12),
          Text('加载失败', style: textTheme.titleMedium),
          const SizedBox(height: 16),
          FilledButton(
            key: ValueKey('plugin-retry-${entry.id}'),
            onPressed: onRetry,
            child: const Text('重试'),
          ),
        ],
      ),
    );
  }
}

String formatDuration(Duration d) {
  final m = d.inMinutes.remainder(60).toString().padLeft(2, '0');
  final s = d.inSeconds.remainder(60).toString().padLeft(2, '0');
  return d.inHours > 0 ? '${d.inHours}:$m:$s' : '$m:$s';
}
