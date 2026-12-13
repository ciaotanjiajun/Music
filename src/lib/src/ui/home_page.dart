import 'dart:async';

import 'net_image.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../app_version.dart';
import '../services/profile_store.dart';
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
  // 布局理念：本地曲库 + 流媒体；流媒体当前接入网易云音乐（未来可扩展更多在线源）。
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
    '本地', '发现', '歌单', '播客', '搜索', '设置',
  ];

  void _select(int i) => setState(() => _tab = i);

  Timer? _updateTimer;

  @override
  void initState() {
    super.initState();
    // 启动后延迟静默检查一次；失败不打扰用户。
    _updateTimer = Timer(const Duration(seconds: 10), _silentUpdateCheck);
  }

  @override
  void dispose() {
    _updateTimer?.cancel();
    super.dispose();
  }

  Future<void> _silentUpdateCheck() async {
    try {
      final info = await UpdateService.instance.fetchLatest();
      if (!mounted || info == null) return;
      if (!UpdateService.isNewer(info.version, AppVersion.full)) return;
      // 同一版本只提示一次，避免每次启动都弹。
      final seen = ProfileStore.instance.getString('ncm_update_seen') ?? '';
      if (seen == info.version) return;
      ProfileStore.instance.setString('ncm_update_seen', info.version);
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(
        content: Text('发现新版本 ${info.version}（当前 ${AppVersion.full}）'),
        duration: const Duration(seconds: 8),
        action: SnackBarAction(
          label: '查看',
          onPressed: () => setState(() => _tab = 5),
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
        body: _content(),
        bottomNavigationBar: _bottomNav(context),
      );
    }
    return Scaffold(
      body: Row(
        children: [
          if (medium) _rail(context) else _sidebar(context),
          Expanded(child: _content()),
        ],
      ),
    );
  }

  /// 内容区：顶栏 + 页面 + 迷你播放条；页面受 maxWidth 约束居中留白。
  Widget _content() {
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(8, 8, 12, 0),
          child: Row(
            children: [
              const Spacer(),
              // 移动/无侧栏（<840）时顶部补账号入口；宽屏侧边栏已有用户卡片。
              if (MediaQuery.sizeOf(context).width < 840) ...[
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
                children: const [
                  LocalLibraryPage(),
                  DiscoveryPage(),
                  PlaylistsPage(),
                  PodcastsPage(),
                  SearchPage(),
                  SettingsPage(),
                ],
              ),
            ),
          ),
        ),
        const MiniPlayer(),
      ],
    );
  }

  // —— Compact：底部 NavigationBar ——
  Widget _bottomNav(BuildContext context) {
    return NavigationBar(
      selectedIndex: _tab,
      onDestinationSelected: _select,
      destinations: [
        for (var i = 0; i < _items.length; i++)
          NavigationDestination(
            icon: Icon(_items[i].$1),
            selectedIcon: Icon(_items[i].$2),
            label: _shortLabels[i],
          ),
      ],
    );
  }

  // —— Medium：NavigationRail ——
  Widget _rail(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return NavigationRail(
      selectedIndex: _tab,
      onDestinationSelected: _select,
      extended: false,
      leading: Padding(
        padding: const EdgeInsets.symmetric(vertical: 16),
        child: Icon(Icons.graphic_eq_rounded, size: 30, color: scheme.primary),
      ),
      destinations: [
        for (final it in _items)
          NavigationRailDestination(
            icon: Icon(it.$1),
            selectedIcon: Icon(it.$2),
            label: Text(it.$3),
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
          // —— 流媒体 · 网易云音乐（当前唯一在线源）——
          const _SectionLabel('流媒体 · 网易云音乐'),
          for (var i = 1; i <= 5; i++)
            _navItem(i, _items[i].$1, _items[i].$2, _items[i].$3),
          const Spacer(),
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

/// 侧边栏分组标题（如「流媒体 · 网易云音乐」）。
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
        return InkWell(
          borderRadius: BorderRadius.circular(16),
          onTap: () {
            if (profile == null) {
              Navigator.push(
                context,
                MaterialPageRoute(builder: (_) => const LoginPage()),
              );
              return;
            }
            // 打开账号信息页（含退出登录入口）。
            Navigator.push(
              context,
              MaterialPageRoute(builder: (_) => const AccountPage()),
            );
          },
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
                  backgroundImage: (profile?.avatarUrl.isNotEmpty ?? false)
                      ? ncmImageProvider(profile!.avatarUrl)
                      : null,
                  child: profile?.avatarUrl.isNotEmpty ?? false
                      ? null
                      : Icon(Icons.person, size: 18, color: scheme.onSurfaceVariant),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    profile?.nickname ?? '未登录',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context)
                        .textTheme
                        .labelLarge
                        ?.copyWith(fontWeight: FontWeight.w600),
                  ),
                ),
                if (profile == null)
                  Icon(Icons.chevron_right_rounded,
                      size: 18, color: scheme.onSurfaceVariant),
              ],
            ),
          ),
        );
      },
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
        final hasAvatar = profile?.avatarUrl.isNotEmpty ?? false;
        return Tooltip(
          message: profile?.nickname ?? '登录网易云账号',
          child: InkWell(
            customBorder: const CircleBorder(),
            onTap: () {
              Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (_) =>
                      profile == null ? const LoginPage() : const AccountPage(),
                ),
              );
            },
            child: CircleAvatar(
              radius: 15,
              backgroundColor: scheme.surfaceContainerHighest,
              backgroundImage:
                  hasAvatar ? ncmImageProvider(profile!.avatarUrl) : null,
              child: hasAvatar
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

/// 顶栏“定时关闭”入口；开启后显示剩余时间。
class SleepTimerButton extends StatelessWidget {
  const SleepTimerButton({super.key});

  @override
  Widget build(BuildContext context) {
    return Consumer<SleepTimerController>(
      builder: (context, timer, _) {
        final active = timer.mode == SleepMode.countdown;
        return TextButton.icon(
          onPressed: () => SleepTimerSheet.show(context),
          icon: const Icon(Icons.timer_outlined),
          label: Text(active ? formatDuration(timer.remaining) : '定时'),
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
              ? const [
                  PopupMenuItem(value: 'login', child: Text('登录网易云账号')),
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
                  ? ncmImageProvider(profile!.avatarUrl)
                  : null,
              child: profile?.avatarUrl.isNotEmpty ?? false
                  ? null
                  : Icon(Icons.person, size: 18, color: scheme.onSurfaceVariant),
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

