import 'dart:async';

import 'source_image.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../app_version.dart';
import '../framework/plugin/plugin_host.dart';
import '../framework/plugin/plugin_nav_order.dart';
import '../framework/source/music_source.dart';
import 'brand_mark.dart';
import '../services/profile_store.dart';
import '../services/app_settings.dart';
import '../services/update_service.dart';
import '../state/auth_controller.dart';
import '../state/player_controller.dart';
import '../state/sleep_timer_controller.dart';
import 'auth_route.dart';
import 'local_library_page.dart';
import 'mini_player.dart';
import 'page_chrome.dart';
import 'plugin_page.dart';
import 'settings_page.dart';
import 'sleep_timer_sheet.dart';

/// 主页：MD3 自适应布局（Window Size Classes）。
///
/// - Compact（<600dp）：单栏 + 底部 NavigationBar。
/// - Medium（600–840dp）：左侧 NavigationRail + 内容区。
/// - Expanded（>840dp）：左侧常驻侧边栏（本地曲库 / 流媒体分组）+ 内容区。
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
class HomeSourceMenuButton extends StatelessWidget {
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
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    String? currentLabel;
    for (final e in items) {
      if (e.$1 == currentKey) {
        currentLabel = e.$2;
        break;
      }
    }
    final label = currentLabel ?? '选择音源';
    return PopupMenuButton<String>(
      tooltip: '切换音源',
      initialValue: currentKey,
      onSelected: onSelected,
      position: PopupMenuPosition.under,
      itemBuilder: (_) => [
        for (final item in items)
          PopupMenuItem<String>(
            value: item.$1,
            child: Row(
              children: [
                Icon(
                  item.$1 == currentKey
                      ? Icons.radio_button_checked_rounded
                      : Icons.radio_button_off_rounded,
                  size: 18,
                  color: item.$1 == currentKey ? scheme.primary : null,
                ),
                const SizedBox(width: 8),
                Flexible(
                  child: Text(item.$2,
                      maxLines: 1, overflow: TextOverflow.ellipsis),
                ),
              ],
            ),
          ),
      ],
      child: Container(
        height: 36,
        padding: const EdgeInsets.only(left: 10, right: 4),
        decoration: BoxDecoration(
          color: scheme.surfaceContainerHigh,
          borderRadius: BorderRadius.circular(999),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.radio_rounded, size: 16, color: scheme.primary),
            const SizedBox(width: 6),
            Flexible(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                    fontSize: 13, fontWeight: FontWeight.w600),
              ),
            ),
            Icon(Icons.arrow_drop_down_rounded,
                size: 20, color: scheme.onSurfaceVariant),
          ],
        ),
      ),
    );
  }
}

class _HomePageState extends State<HomePage> {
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

  /// 每个支持账号能力的插件拥有自己的 AuthController，互不串源。
  AuthController? _authForEntry(PluginEntry e) {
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
    final current = <String, MusicSource>{
      for (final e in plugins)
        if (e.source != null) e.id: e.source!,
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

  /// 与插件内二级页签一致的横滑过渡：点导航 / 横滑切大页签时，
  /// PageView 用同一套 300ms、ease 曲线做水平推入，页面保活不重载。
  void _select(String key) {
    if (key == _tabKey) return;
    final items = _buildNavItems(PluginHost.instance.ready);
    final target = items.indexWhere((n) => n.key == key);
    if (target < 0) return;
    setState(() {
      _tabKey = key;
      if (key.startsWith(_pluginPrefix)) _lastPluginKey = key;
    });
    if (_page.hasClients) {
      _page.animateToPage(
        target,
        duration: const Duration(milliseconds: 300),
        curve: Curves.ease,
      );
    } else {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _page.hasClients) _page.jumpToPage(target);
      });
    }
  }

  void _syncPageToTab() {
    if (!mounted || !_page.hasClients) return;
    final items = _buildNavItems(PluginHost.instance.ready);
    final target = items.indexWhere((n) => n.key == _tabKey);
    if (target < 0) return;
    if ((_page.page?.round() ?? 0) != target) _page.jumpToPage(target);
  }

  void _selectRelative(int delta) {
    final items = _buildNavItems(PluginHost.instance.ready);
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
        for (final e in sortPluginNavOrder(
          plugins,
          idOf: (e) => e.id,
          nameOf: (e) => e.manifest.name,
        ))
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
    final plugins = PluginHost.instance.ready;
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
    final picked = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (sheetCtx) {
        final scheme = Theme.of(sheetCtx).colorScheme;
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
                for (final item in items)
                  ListTile(
                    leading: Icon(
                      item.key == current
                          ? Icons.radio_button_checked_rounded
                          : Icons.radio_button_off_rounded,
                      color: item.key == current ? scheme.primary : null,
                    ),
                    title: Text(item.label,
                        maxLines: 1, overflow: TextOverflow.ellipsis),
                    onTap: () => Navigator.of(sheetCtx).pop(item.key),
                  ),
              ],
            ),
          ),
        );
      },
    );
    if (picked != null && mounted) _select(picked);
  }

  Widget _pageFor(_NavItemData item, List<PluginEntry> plugins) {
    if (item.key == _localKey) {
      return LocalLibraryPage(swipeHandle: _localTabs);
    }
    if (item.key == _settingsKey) {
      return SettingsPage(pendingUpdate: _pendingUpdate);
    }
    final id = item.key.substring(_pluginPrefix.length);
    for (final e in plugins) {
      final source = e.source;
      if (e.id != id || source == null) continue;
      return PluginPage(
        key: ValueKey(
            'page:${e.id}:${e.manifest.version}:${identityHashCode(source)}'),
        source: source,
        auth: _authForEntry(e),
        onSwipePrevious: () => _selectRelative(-1),
        onSwipeNext: () => _selectRelative(1),
      );
    }
    return const SizedBox.shrink();
  }

  Timer? _updateTimer;

  /// 启动更新弹窗点「去更新」带进设置页的新版本，设置页据此直接显示可更新。
  UpdateInfo? _pendingUpdate;

  @override
  void initState() {
    super.initState();
    // 启动后延迟静默检查一次；失败不打扰用户。
    _updateTimer = Timer(const Duration(seconds: 10), () {
      unawaited(_silentUpdateCheck());
      unawaited(_silentPluginSync());
    });
    // 插件启停/安装/卸载时立即重算主导航；每个插件一个入口。
    _pluginSub = PluginHost.instance.changes.listen((_) {
      if (!mounted) return;
      final ready = PluginHost.instance.ready;
      _syncAuthControllers(ready);
      final valid = <String>{
        _localKey,
        _settingsKey,
        for (final e in ready) _pluginKey(e),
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

  /// 启动时静默同步官方插件：测试版渠道能收到官方插件的 Pre-release，
  /// 稳定版只收正式发布；关闭了「自动更新」的插件在宿主侧跳过；
  /// 失败完全静默，不打断当前使用。
  Future<void> _silentPluginSync() async {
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
                  style: TextStyle(fontSize: 13, color: scheme.onSurfaceVariant)),
              const SizedBox(height: 10),
              Text('可到「设置 → 关于与更新」下载并安装新版本。',
                  style: TextStyle(fontSize: 13, color: scheme.onSurfaceVariant)),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogCtx).pop(),
              child: const Text('暂不更新'),
            ),
            FilledButton(
              onPressed: () {
                Navigator.of(dialogCtx).pop();
                if (!mounted) return;
                setState(() => _pendingUpdate = info);
                _select(_settingsKey);
              },
              child: const Text('去更新'),
            ),
          ],
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width;
    final compact = width < 600;
    final medium = width >= 600 && width < 840;
    final plugins = PluginHost.instance.ready;
    _syncAuthControllers(plugins);
    final navItems = _buildNavItems(plugins);

    if (compact) {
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
                    _content(navItems, plugins, showMiniPlayer: false),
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
    return Scaffold(
      body: SafeArea(
        child: Row(
          children: [
            if (medium)
              _rail(context, navItems)
            else
              _sidebar(context, navItems, plugins),
            Expanded(child: _content(navItems, plugins)),
          ],
        ),
      ),
    );
  }

  /// 内容区：顶栏 + 页面（+ 非紧凑布局里的迷你播放条）；页面受 maxWidth 约束居中留白。
  Widget _content(List<_NavItemData> navItems, List<PluginEntry> plugins,
      {bool showMiniPlayer = true}) {
    final currentAuth = _currentPluginAuth(plugins);
    final showTopAccount =
        currentAuth != null && currentAuth.api.supports('auth');
    final compact = MediaQuery.sizeOf(context).width < 600;
    final sourceItems = _sourceMenuItems(plugins);
    return Column(
      children: [
        // 统一的顶栏：无侧栏时左侧给品牌标、右侧账号与定时入口。
        // 紧凑布局有多个插件时，品牌标右侧放当前音源下拉，切源不必回到设置。
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 8, 0),
          child: Row(
            children: [
              if (compact && sourceItems.isNotEmpty) ...[
                const _TopBrand(showText: false),
                const SizedBox(width: 8),
                Expanded(
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: HomeSourceMenuButton(
                      items: sourceItems,
                      currentKey: _currentPluginKey(plugins),
                      onSelected: _select,
                    ),
                  ),
                ),
              ] else ...[
                if (MediaQuery.sizeOf(context).width < 840) const _TopBrand(),
                const Spacer(),
              ],
              // 移动/无侧栏（<840）时顶部补账号入口；宽屏侧边栏已有用户卡片。
              // 账号属于当前在线插件的 auth 能力；哔哩哔哩这类未登录插件不显示
              // 网易云的头像与账号入口。
              if (showTopAccount && MediaQuery.sizeOf(context).width < 840) ...[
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
        Expanded(
          child: Listener(
            behavior: HitTestBehavior.translucent,
            onPointerDown: _onTopPointerDown,
            onPointerUp: _onTopPointerUp,
            onPointerCancel: _onTopPointerCancel,
            child: Align(
              alignment: Alignment.topCenter,
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 1080),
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
                          child: _pageFor(item, plugins),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
        if (showMiniPlayer) const MiniPlayer(),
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

  // —— Medium：NavigationRail（本地 + 每个插件一个入口 + 设置）——
  Widget _rail(BuildContext context, List<_NavItemData> navItems) {
    final selected = navItems.indexWhere((n) => n.key == _tabKey);
    return NavigationRail(
      selectedIndex: selected < 0 ? 0 : selected,
      onDestinationSelected: (i) => _select(navItems[i].key),
      extended: false,
      leading: Padding(
        padding: const EdgeInsets.symmetric(vertical: 16),
        child: const BrandMark(size: 30),
      ),
      destinations: [
        for (final item in navItems)
          NavigationRailDestination(
            icon: Icon(item.icon),
            selectedIcon: Icon(item.activeIcon),
            label: Text(item.label),
          ),
      ],
    );
  }

  // —— Expanded：常驻侧边栏（本地曲库 / 流媒体分组）——
  Widget _sidebar(BuildContext context, List<_NavItemData> navItems,
      List<PluginEntry> plugins) {
    final scheme = Theme.of(context).colorScheme;
    final local = navItems.first;
    final settings = navItems.last;
    final pluginItems = [
      for (final item in navItems)
        if (item.key.startsWith(_pluginPrefix)) item,
    ];
    final sideAuth = _currentPluginAuth(plugins);
    final showSideAccount = sideAuth != null && sideAuth.api.supports('auth');
    return Container(
      width: 216,
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 22, 20, 18),
            child: Row(
              children: [
                const BrandMark(size: 28),
                const SizedBox(width: 10),
                Text('音乐',
                    style: Theme.of(context)
                        .textTheme
                        .titleMedium
                        ?.copyWith(fontWeight: FontWeight.w800)),
              ],
            ),
          ),
          // —— 本地 ——
          _navItem(local),
          // —— 在线：每个就绪插件独占一个入口，插件缺席时整组不渲染 ——
          for (final item in pluginItems) _navItem(item),
          const Spacer(),
          // —— 账号卡：只属于支持账号能力的当前插件，位于设置上方 ——
          if (showSideAccount) ...[
            const SizedBox(height: 8),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: SizedBox(
                height: 54,
                child: ChangeNotifierProvider<AuthController>.value(
                  value: sideAuth,
                  child: const _SideUser(),
                ),
              ),
            ),
          ],
          // —— 设置：常驻最底部，账号卡出现与否都不改变它的位置 ——
          _navItem(settings),
          const SizedBox(height: 16),
        ],
      ),
    );
  }

  Widget _navItem(_NavItemData item) {
    final selected = _tabKey == item.key;
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 3),
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: () => _select(item.key),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 180),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          decoration: BoxDecoration(
            color: selected ? scheme.secondaryContainer : Colors.transparent,
            borderRadius: BorderRadius.circular(16),
          ),
          child: Row(
            children: [
              Icon(selected ? item.activeIcon : item.icon,
                  size: 22,
                  color: selected
                      ? scheme.onSecondaryContainer
                      : scheme.onSurfaceVariant),
              const SizedBox(width: 12),
              Expanded(
                child: Text(item.label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                        fontWeight:
                            selected ? FontWeight.w700 : FontWeight.w500,
                        color: selected
                            ? scheme.onSecondaryContainer
                            : scheme.onSurfaceVariant)),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 侧边栏底部用户卡片：点击登录/查看。
class _SideUser extends StatelessWidget {
  const _SideUser();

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
              ? () {
                  final auth = context.read<AuthController>();
                  _onTap(context, auth, phase);
                }
              : () => ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(
                      content: Text('当前在线源暂不支持账号登录'),
                      behavior: SnackBarBehavior.floating,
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

/// 顶栏品牌标（无侧栏时才有）：把横栏左端锚住，页面大标题在同一左基线上。
class _TopBrand extends StatelessWidget {
  const _TopBrand({this.showText = true});

  final bool showText;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return SizedBox(
      height: 44,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          const BrandMark(size: 24),
          if (showText) ...[
            const SizedBox(width: 8),
            Text(
              '音乐',
              style: TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w800,
                letterSpacing: -0.2,
                color: scheme.onSurface,
              ),
            ),
          ],
        ],
      ),
    );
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
            customBorder: const CircleBorder(),
            onTap: () {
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
            },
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
        final active =
            timer.mode == SleepMode.countdown || timer.autoSleepEnabled;
        final label = timer.mode == SleepMode.countdown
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
                        onPressed: () => Navigator.pop(ctx),
                        child: const Text('取消')),
                    FilledButton(
                      onPressed: () {
                        Navigator.pop(ctx);
                        auth.logout();
                      },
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
            child: CircleAvatar(
              radius: 16,
              backgroundColor: scheme.surfaceContainerHighest,
              backgroundImage: (profile?.avatarUrl.isNotEmpty ?? false)
                  ? sourceImageProvider(profile!.avatarUrl)
                  : null,
              child: profile?.avatarUrl.isNotEmpty ?? false
                  ? null
                  : Icon(Icons.person,
                      size: 18, color: scheme.onSurfaceVariant),
            ),
          ),
        );
      },
    );
  }
}

String formatDuration(Duration d) {
  final m = d.inMinutes.remainder(60).toString().padLeft(2, '0');
  final s = d.inSeconds.remainder(60).toString().padLeft(2, '0');
  return d.inHours > 0 ? '${d.inHours}:$m:$s' : '$m:$s';
}
