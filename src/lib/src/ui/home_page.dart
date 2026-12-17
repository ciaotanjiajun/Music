import 'dart:async';

import 'source_image.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../app_version.dart';
import '../services/profile_store.dart';
import '../services/source_hub.dart';
import '../services/update_service.dart';
import '../state/auth_controller.dart';
import '../state/sleep_timer_controller.dart';
import 'account_page.dart';
import 'discovery_page.dart';
import 'local_library_page.dart';
import 'login_page.dart';
import 'mini_player.dart';
import 'playlists_page.dart';
import 'podcasts_page.dart';
import 'search_page.dart';
import 'settings_page.dart';
import 'sleep_timer_sheet.dart';

/// 主页：MD3 自适应布局（Window Size Classes）。
///
/// - Compact（<600dp）：单栏 + 底部 NavigationBar。
/// - Medium（600–840dp）：左侧 NavigationRail + 内容区。
/// - Expanded（>840dp）：左侧常驻侧边栏（本地曲库 / 流媒体分组）+ 内容区。
/// 内容区统一 maxWidth 约束并居中留白，禁止随窗口无限拉宽。
class HomePage extends StatefulWidget {
  const HomePage({super.key});

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  int _tab = 0;

  // 导航项顺序须与下方 IndexedStack 页面顺序一致。
  // 布局理念：主体是本地曲库；在线分组由插件提供（当前装了哪个源就显示哪个源）。
  static const _items = <(IconData, IconData, String)>[
    (Icons.folder_copy_outlined, Icons.folder_copy_rounded, '本地曲库'),
    (Icons.explore_outlined, Icons.explore_rounded, '发现'),
    (Icons.queue_music_outlined, Icons.queue_music_rounded, '我的歌单'),
    (Icons.podcasts_outlined, Icons.podcasts_rounded, '播客 · 听书'),
    (Icons.search_outlined, Icons.search_rounded, '搜索'),
    (Icons.settings_outlined, Icons.settings_rounded, '设置'),
  ];

  // 底部栏（Compact）短标签，避免窄屏溢出。
  static const _shortLabels = [
    '本地',
    '发现',
    '歌单',
    '播客',
    '搜索',
    '设置',
  ];

  void _select(int i) => setState(() {
        _tab = i;
        _visited.add(i);
      });

  /// 已访问过的页签。`IndexedStack` 会构建全部子页，导致启动瞬间四个在线页
  /// 一起发请求（无插件时必然全部失败）。改成懒构建：没进去过的槽先放空盒。
  final Set<int> _visited = <int>{0};

  Widget _pageAt(int i) {
    if (!_visited.contains(i)) return const SizedBox.shrink();
    return switch (i) {
      0 => const LocalLibraryPage(),
      1 => const DiscoveryPage(),
      2 => const PlaylistsPage(),
      3 => const PodcastsPage(),
      4 => const SearchPage(),
      _ => const SettingsPage(),
    };
  }

  Timer? _updateTimer;

  @override
  void initState() {
    super.initState();
    // 启动后延迟静默检查一次；失败不打扰用户。
    _updateTimer = Timer(const Duration(seconds: 10), _silentUpdateCheck);
    // 在线分组是否成立由插件决定：插件被卸载时立刻收回导航项并回落本地曲库。
    SourceHub.instance.onlineVersion.addListener(_onOnlineChanged);
  }

  @override
  void dispose() {
    SourceHub.instance.onlineVersion.removeListener(_onOnlineChanged);
    _updateTimer?.cancel();
    super.dispose();
  }

  void _onOnlineChanged() {
    if (!mounted) return;
    final online = SourceHub.instance.hasOnlineSource;
    setState(() {
      if (!online && _tab >= 1 && _tab <= 4) _tab = 0;
    });
  }

  /// 当前可见页签：在线源不存在时，1–4（发现/歌单/播客/搜索）整体不出现。
  List<int> get _visibleTabs {
    final online = SourceHub.instance.hasOnlineSource;
    return <int>[
      0,
      if (online) ...[1, 2, 3, 4],
      5
    ];
  }

  Future<void> _silentUpdateCheck() async {
    try {
      final info = await UpdateService.instance.fetchLatest();
      if (!mounted || info == null) return;
      if (!UpdateService.isNewer(info.version, AppVersion.full)) return;
      // 同一版本只提示一次，避免每次启动都弹。
      final seen = ProfileStore.instance.getString('app_update_seen') ?? '';
      if (seen == info.version) return;
      ProfileStore.instance.setString('app_update_seen', info.version);
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(
        content: Text('发现新版本 ${info.version}（当前 ${AppVersion.full}）'),
        duration: const Duration(seconds: 8),
        action: SnackBarAction(
          label: '查看',
          onPressed: () => setState(() {
            _tab = 5;
            _visited.add(5);
          }),
        ),
      ));
    } catch (_) {
      // 网络不可用 / 限流时静默放弃。
    }
  }

  @override
  Widget build(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width;
    final compact = width < 600;
    final medium = width >= 600 && width < 840;

    if (compact) {
      return Scaffold(
        // Android 15+ 强制 edge-to-edge：系统栏透明、内容画到屏幕边缘。
        // 顶部安全区交给 SafeArea，状态栏区域由 Scaffold 的 surface 底色充当
        // scrim，页面标题与操作按钮一律落在状态栏下方；底部用悬浮胶囊
        // NavigationBar（对齐简音 / Apple Music / YouTube Music 的移动端布局）。
        body: SafeArea(
          bottom: false,
          child: _content(),
        ),
        bottomNavigationBar: _bottomNav(context),
      );
    }
    return Scaffold(
      body: SafeArea(
        child: Row(
          children: [
            if (medium) _rail(context) else _sidebar(context),
            Expanded(child: _content()),
          ],
        ),
      ),
    );
  }

  /// 内容区：顶栏 + 页面 + 迷你播放条；页面受 maxWidth 约束居中留白。
  Widget _content() {
    return Column(
      children: [
        // MD3 large top app bar 的 action 行：位于状态栏下方 48dp 热区，
        // 右侧对齐；不再和状态栏的电池 / 信号图标抢同一块位置。
        Padding(
          padding: const EdgeInsets.fromLTRB(8, 4, 8, 0),
          child: Row(
            children: [
              const Spacer(),
              // 移动/无侧栏（<840）时顶部补账号入口；宽屏侧边栏已有用户卡片。
              // 账号属于在线插件能力：没有在线源插件时不渲染。
              if (SourceHub.instance.hasOnlineSource &&
                  MediaQuery.sizeOf(context).width < 840) ...[
                const _TopAccount(),
                const SizedBox(width: 2),
              ],
              const SleepTimerButton(),
            ],
          ),
        ),
        Expanded(
          child: Align(
            alignment: Alignment.topCenter,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 1080),
              child: IndexedStack(
                index: _tab,
                children: [for (var i = 0; i < _items.length; i++) _pageAt(i)],
              ),
            ),
          ),
        ),
        const MiniPlayer(),
      ],
    );
  }

  // —— Compact：悬浮胶囊底部导航（仅渲染可见页签）——
  Widget _bottomNav(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final tabs = _visibleTabs;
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
          selectedIndex: tabs.contains(_tab) ? tabs.indexOf(_tab) : 0,
          onDestinationSelected: (i) => _select(tabs[i]),
          destinations: [
            for (final i in tabs)
              NavigationDestination(
                icon: Icon(_items[i].$1),
                selectedIcon: Icon(_items[i].$2),
                label: _shortLabels[i],
              ),
          ],
        ),
      ),
    );
  }

  // —— Medium：NavigationRail（仅渲染可见页签）——
  Widget _rail(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final tabs = _visibleTabs;
    return NavigationRail(
      selectedIndex: tabs.contains(_tab) ? tabs.indexOf(_tab) : 0,
      onDestinationSelected: (i) => _select(tabs[i]),
      extended: false,
      leading: Padding(
        padding: const EdgeInsets.symmetric(vertical: 16),
        child: Icon(Icons.graphic_eq_rounded, size: 30, color: scheme.primary),
      ),
      destinations: [
        for (final i in tabs)
          NavigationRailDestination(
            icon: Icon(_items[i].$1),
            selectedIcon: Icon(_items[i].$2),
            label: Text(_items[i].$3),
          ),
      ],
    );
  }

  // —— Expanded：常驻侧边栏（本地曲库 / 流媒体分组）——
  Widget _sidebar(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      width: 216,
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        border: Border(right: BorderSide(color: scheme.outlineVariant)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 22, 20, 18),
            child: Row(
              children: [
                Icon(Icons.graphic_eq_rounded, size: 28, color: scheme.primary),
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
          _navItem(0, _items[0].$1, _items[0].$2, _items[0].$3),
          // —— 在线：由插件提供，插件不存在时整组不渲染（设置 → 插件）——
          if (SourceHub.instance.hasOnlineSource) ...[
            const _SectionLabel('流媒体'),
            for (var i = 1; i <= 4; i++)
              _navItem(i, _items[i].$1, _items[i].$2, _items[i].$3),
          ],
          const Spacer(),
          // —— 设置：常驻，不随在线源消失 ——
          _navItem(5, _items[5].$1, _items[5].$2, _items[5].$3),
          const SizedBox(height: 6),
          if (SourceHub.instance.hasOnlineSource)
            const Padding(
              padding: EdgeInsets.fromLTRB(16, 0, 16, 16),
              child: _SideUser(),
            ),
        ],
      ),
    );
  }

  Widget _navItem(int i, IconData icon, IconData active, String label) {
    final selected = _tab == i;
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 3),
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: () => _select(i),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 180),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          decoration: BoxDecoration(
            color: selected ? scheme.primaryContainer : Colors.transparent,
            borderRadius: BorderRadius.circular(16),
          ),
          child: Row(
            children: [
              Icon(selected ? active : icon,
                  size: 22,
                  color: selected
                      ? scheme.onPrimaryContainer
                      : scheme.onSurfaceVariant),
              const SizedBox(width: 12),
              Expanded(
                child: Text(label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                        fontWeight:
                            selected ? FontWeight.w700 : FontWeight.w500,
                        color: selected
                            ? scheme.onPrimaryContainer
                            : scheme.onSurfaceVariant)),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 侧边栏分组标题（如「流媒体」）。
class _SectionLabel extends StatelessWidget {
  const _SectionLabel(this.label);
  final String label;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(26, 16, 16, 6),
      child: Text(
        label,
        style: Theme.of(context).textTheme.labelSmall?.copyWith(
              fontWeight: FontWeight.w700,
              letterSpacing: 0.5,
              color: scheme.onSurfaceVariant,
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
        final title = authChipTitle(phase, nickname: profile?.nickname);
        final subtitle = authChipSubtitle(phase);
        final hasAvatar = profile?.avatarUrl.isNotEmpty ?? false;
        return InkWell(
          borderRadius: BorderRadius.circular(16),
          onTap: () => _onTap(context, phase),
          child: Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: scheme.surfaceContainer,
              borderRadius: BorderRadius.circular(16),
            ),
            child: Row(
              children: [
                CircleAvatar(
                  radius: 16,
                  backgroundColor: scheme.surfaceContainerHighest,
                  backgroundImage: hasAvatar
                      ? sourceImageProvider(profile!.avatarUrl)
                      : null,
                  child: hasAvatar ? null : _avatarIcon(phase, scheme),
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
                if (phase == AuthPhase.signedOut)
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

  void _onTap(BuildContext context, AuthPhase phase) {
    switch (authActionFor(phase)) {
      case AuthAction.openAccount:
        Navigator.push(
          context,
          MaterialPageRoute(builder: (_) => const AccountPage()),
        );
      case AuthAction.openLogin:
        Navigator.push(
          context,
          MaterialPageRoute(builder: (_) => const LoginPage()),
        );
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
        final hasAvatar = profile?.avatarUrl.isNotEmpty ?? false;
        final onlineName = auth.api.displayName;
        final signInLabel = onlineName.isEmpty ? '登录账号' : '登录$onlineName账号';
        return Tooltip(
          message: phase == AuthPhase.offline
              ? '离线（账号未确认）'
              : (profile?.nickname ?? signInLabel),
          child: InkWell(
            customBorder: const CircleBorder(),
            onTap: () {
              switch (authActionFor(phase)) {
                case AuthAction.openAccount:
                  Navigator.push(
                    context,
                    MaterialPageRoute(builder: (_) => const AccountPage()),
                  );
                case AuthAction.openLogin:
                  Navigator.push(
                    context,
                    MaterialPageRoute(builder: (_) => const LoginPage()),
                  );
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
            child: CircleAvatar(
              radius: 15,
              backgroundColor: scheme.surfaceContainerHighest,
              backgroundImage:
                  hasAvatar ? sourceImageProvider(profile!.avatarUrl) : null,
              child: hasAvatar
                  ? null
                  : Icon(
                      phase == AuthPhase.offline
                          ? Icons.cloud_off_rounded
                          : Icons.person,
                      size: 18,
                      color: scheme.onSurfaceVariant,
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
        final active = timer.mode == SleepMode.countdown;
        final label = active ? formatDuration(timer.remaining) : '定时';
        final scheme = Theme.of(context).colorScheme;
        final compact = MediaQuery.sizeOf(context).width < 600;
        return TextButton.icon(
          onPressed: () => SleepTimerSheet.show(context),
          icon: Icon(Icons.timer_outlined, size: compact ? 20 : 24),
          label: Text(label),
          style: compact
              ? TextButton.styleFrom(
                  backgroundColor:
                      active ? scheme.primaryContainer : scheme.surfaceContainerHigh,
                  foregroundColor:
                      active ? scheme.onPrimaryContainer : scheme.onSurface,
                  minimumSize: const Size(0, 44),
                  padding: const EdgeInsets.symmetric(horizontal: 14),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  shape: const StadiumBorder(),
                  textStyle: const TextStyle(
                      fontSize: 13, fontWeight: FontWeight.w600),
                )
              : null,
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
              Navigator.push(
                context,
                MaterialPageRoute(builder: (_) => const LoginPage()),
              );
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
