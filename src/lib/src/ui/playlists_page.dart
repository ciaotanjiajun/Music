import 'dart:async';

import 'source_image.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models/models.dart';
import '../framework/source/music_source.dart';
import '../state/auth_controller.dart';
import '../state/liked_controller.dart';
import '../state/player_controller.dart';
import 'adaptive.dart';
import 'album_page.dart';
import 'artist_page.dart';
import 'auth_route.dart';
import 'like_button.dart';
import 'page_chrome.dart';
import 'playlist_detail_page.dart';
import 'online_entity_menus.dart';
import 'pull_refresh.dart';
import 'song_sheets.dart';
import 'theme.dart' show AppCurve, AppMotion;
import 'touch_feedback.dart';

enum _PlaylistSectionType {
  liked,
  playlists,
  subscribedArtists,
  subscribedAlbums,
}

/// 账号歌单页的一个分区。
///
/// 新插件通过 `playlist.sections` + `playlist.liked/created/collected` 能力
/// 声明自己支持哪些分区；宿主只负责把分区渲染成统一页签与列表。
class _PlaylistSection {
  const _PlaylistSection({
    required this.key,
    required this.label,
    required this.type,
    this.kinds = const {},
    this.allowsCreate = false,
  });

  final String key;
  final String label;
  final _PlaylistSectionType type;
  final Set<PlaylistKind> kinds;
  final bool allowsCreate;
}

const _likedSection = _PlaylistSection(
  key: 'liked',
  label: '我喜欢的',
  type: _PlaylistSectionType.liked,
);

const _createdSection = _PlaylistSection(
  key: 'created',
  label: '创建的歌单',
  type: _PlaylistSectionType.playlists,
  kinds: {PlaylistKind.created, PlaylistKind.systemDefault},
  allowsCreate: true,
);

const _collectedSection = _PlaylistSection(
  key: 'collected',
  label: '收藏的歌单',
  type: _PlaylistSectionType.playlists,
  kinds: {PlaylistKind.collected},
);

const _subscribedArtistsSection = _PlaylistSection(
  key: 'subscribedArtists',
  label: '收藏的歌手',
  type: _PlaylistSectionType.subscribedArtists,
);

const _subscribedAlbumsSection = _PlaylistSection(
  key: 'subscribedAlbums',
  label: '收藏的专辑',
  type: _PlaylistSectionType.subscribedAlbums,
);

/// 旧插件没有声明 `playlist.sections` 时保留兼容的基础分区；
/// 收藏的歌手与收藏的专辑按各自能力独立追加，不再合并成一个页签。
const _legacyBasePlaylistSections = [
  _likedSection,
  _createdSection,
  _collectedSection,
];

List<_PlaylistSection> _playlistSectionsFor(MusicSource source) {
  if (!source.supports('playlist.sections')) {
    return [
      ..._legacyBasePlaylistSections,
      if (source.supports('user.subscribedArtists')) _subscribedArtistsSection,
      if (source.supports('user.subscribedAlbums')) _subscribedAlbumsSection,
    ];
  }
  return [
    if (source.supports('playlist.liked')) _likedSection,
    if (source.supports('playlist.created')) _createdSection,
    if (source.supports('playlist.collected')) _collectedSection,
    if (source.supports('user.subscribedArtists')) _subscribedArtistsSection,
    if (source.supports('user.subscribedAlbums')) _subscribedAlbumsSection,
  ];
}

/// 从用户歌单中找出平台喜欢歌单。
///
/// 新插件按 `kind=liked` 精确识别；仅旧插件缺省 `kind` 时保留“优先本人
/// 歌单（subscribed=false），再回退同名项”的兼容策略。
Playlist? _findLikedPlaylist(List<Playlist> playlists) {
  Playlist? first;
  for (final p in playlists) {
    if (!p.isLikedPlaylist) continue;
    first ??= p;
    if (p.kind != null || !p.subscribed) return p;
  }
  return first;
}

List<Playlist> _filterSectionPlaylists(
        List<Playlist> playlists, Set<PlaylistKind> kinds) =>
    playlists.where((p) => kinds.contains(p.effectiveKind)).toList();

bool _sameSections(List<_PlaylistSection> a, List<_PlaylistSection> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i].key != b[i].key || a[i].label != b[i].label) return false;
  }
  return true;
}

/// “我的歌单”页：我喜欢的 / 创建的歌单 / 收藏的歌单 / 收藏的歌手 / 收藏的专辑。
/// 各分区由插件能力动态声明；收藏的歌手与收藏的专辑互为独立页签。
class PlaylistsPage extends StatefulWidget {
  const PlaylistsPage({super.key, this.nestedTabs});

  final NestedTabHandle? nestedTabs;

  @override
  State<PlaylistsPage> createState() => _PlaylistsPageState();
}

class _PlaylistsPageState extends State<PlaylistsPage>
    with SingleTickerProviderStateMixin, RefreshScopeBinding<PlaylistsPage> {
  MusicSource? _sectionSource;
  List<_PlaylistSection> _sections = const [];
  TabController? _tab;
  List<RefreshSlot> _subSlots = const [];

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // 监听 MusicSource 变更，切换音源时重建动态分区与 TabController。
    final source = Provider.of<MusicSource>(context);
    if (!identical(source, _sectionSource)) {
      _configureSections(source);
    }
  }

  void _configureSections(MusicSource source) {
    final next = _playlistSectionsFor(source);
    if (identical(_sectionSource, source) && _sameSections(_sections, next)) {
      return;
    }
    _sectionSource = source;
    _sections = next;
    final oldTab = _tab;
    if (oldTab != null) {
      widget.nestedTabs?.detach(oldTab);
      oldTab.dispose();
    }
    _tab = _sections.isEmpty
        ? null
        : TabController(
            length: _sections.length,
            vsync: this,
            animationDuration: AppMotion.tab,
          );
    _subSlots = List.generate(_sections.length, (_) => RefreshSlot());
  }

  void _selectTab(int i) {
    final tab = _tab;
    if (tab == null || i < 0 || i >= tab.length || i == tab.index) return;
    tab.animateTo(
      i,
      duration: AppMotion.tab,
      curve: AppCurve.decelerate,
    );
  }

  @override
  Future<void> onPullRefresh() {
    final tab = _tab;
    if (tab == null || _subSlots.isEmpty) return Future<void>.value();
    return _subSlots[tab.index.clamp(0, _subSlots.length - 1)].trigger();
  }

  @override
  void dispose() {
    final tab = _tab;
    if (tab != null) {
      widget.nestedTabs?.detach(tab);
      tab.dispose();
    }
    super.dispose();
  }

  Widget _sectionChild(_PlaylistSection section, int index) {
    final slot = _subSlots[index];
    switch (section.type) {
      case _PlaylistSectionType.liked:
        return RefreshScope(slot: slot, child: const _LikedTab());
      case _PlaylistSectionType.playlists:
        return RefreshScope(
          slot: slot,
          child: _PlaylistTab(
            kinds: section.kinds,
            allowsCreate: section.allowsCreate,
          ),
        );
      case _PlaylistSectionType.subscribedArtists:
        return RefreshScope(slot: slot, child: const _SubscribedArtistsTab());
      case _PlaylistSectionType.subscribedAlbums:
        return RefreshScope(slot: slot, child: const _SubscribedAlbumsTab());
    }
  }

  @override
  Widget build(BuildContext context) {
    final auth = context.watch<AuthController>();
    final loggedIn = auth.isLoggedIn;
    final source = context.read<MusicSource>();
    final readOnly = source.supports('playlist') && source.isPlaylistReadOnly;
    final tab = _tab;
    // 未登录时没有二级 TabBarView，二级页签槽位必须释放，否则外层横滑会被
    // 误判成「二级页签还有下一给」而卡住。
    if (loggedIn && tab != null) {
      widget.nestedTabs?.attach(tab);
    } else if (tab != null) {
      widget.nestedTabs?.detach(tab);
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (_sections.isNotEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(kPageGutter, 16, kPageGutter, 8),
            child: AnimatedBuilder(
              animation: tab!,
              builder: (context, _) => PageSubTabs(
                labels: [for (final section in _sections) section.label],
                selected: tab.index,
                onSelected: _selectTab,
              ),
            ),
          ),
        if (readOnly)
          Padding(
            padding: const EdgeInsets.fromLTRB(kPageGutter, 0, kPageGutter, 8),
            child: Container(
              key: const ValueKey('playlist-readonly-notice'),
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              decoration: BoxDecoration(
                color: Theme.of(context).colorScheme.surfaceContainerHighest,
                borderRadius: BorderRadius.circular(12),
              ),
              child: const Row(
                children: [
                  Icon(Icons.visibility_outlined, size: 18),
                  SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      '当前音源仅支持浏览歌单',
                      style:
                          TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
                    ),
                  ),
                ],
              ),
            ),
          ),
        Expanded(
          child: !loggedIn
              ? _LoginGuide(phase: auth.phase)
              : tab == null
                  ? const _NoAccountPlaylistSections()
                  : TabBarView(
                      controller: tab,
                      children: [
                        for (var i = 0; i < _sections.length; i++)
                          _sectionChild(_sections[i], i),
                      ],
                    ),
        ),
      ],
    );
  }
}

class _NoAccountPlaylistSections extends StatelessWidget {
  const _NoAccountPlaylistSections();

  @override
  Widget build(BuildContext context) => const Center(
        child: Text(
          '当前音源暂不支持读取账号歌单',
          style: TextStyle(fontSize: 14),
        ),
      );
}

class _LoginGuide extends StatelessWidget {
  const _LoginGuide({required this.phase});

  final AuthPhase phase;

  @override
  Widget build(BuildContext context) {
    final retry = authWantsRetry(phase);
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          // 图标只能用既有码位（红线 52：新图标不在树摇子集里会画成空字形）。
          Icon(Icons.lock_person_rounded,
              size: 56, color: Theme.of(context).colorScheme.onSurfaceVariant),
          const SizedBox(height: 12),
          Text(retry ? '离线中，账号歌单暂时拉不到' : '登录后同步歌单、收藏与关注',
              style: const TextStyle(fontSize: 14)),
          const SizedBox(height: 16),
          FilledButton(
            onPressed: () => retry
                ? context.read<AuthController>().retry()
                : openLoginForAuth(context, context.read<AuthController>()),
            child: Text(retry ? '重试' : '去登录'),
          ),
        ],
      ),
    );
  }
}

// ------------------------------------------------ 创建的歌单 / 收藏的歌单

class _PlaylistTab extends StatefulWidget {
  const _PlaylistTab({
    required this.kinds,
    required this.allowsCreate,
  });

  /// 此页签展示哪些歌单语义类型（例如创建页包含 created + systemDefault）。
  final Set<PlaylistKind> kinds;

  /// 是否展示「新建歌单」入口。
  final bool allowsCreate;

  @override
  State<_PlaylistTab> createState() => _PlaylistTabState();
}

class _PlaylistTabState extends State<_PlaylistTab>
    with RefreshScopeBinding<_PlaylistTab> {
  List<Playlist> _playlists = [];
  bool _loading = true;
  String? _error;
  final _refreshGate = RefreshGate();

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  Future<void> onPullRefresh() => _onRefresh();

  Future<void> _onRefresh() => _refreshGate.run(() async {
        final uid = context.read<AuthController>().profile?.userId ?? 0;
        final api = context.read<MusicSource>();
        try {
          final list = await api.userPlaylists(uid);
          final filtered = _filterSectionPlaylists(list, widget.kinds);
          if (!mounted) return;
          setState(() {
            _playlists = filtered;
            _error = null;
          });
        } catch (e) {
          if (mounted) showRefreshFailure(context, '刷新失败：$e');
        }
      });

  Future<void> _load() async {
    final uid = context.read<AuthController>().profile?.userId ?? 0;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final list = await context.read<MusicSource>().userPlaylists(uid);
      _playlists = _filterSectionPlaylists(list, widget.kinds);
    } catch (e) {
      _error = '歌单加载失败：$e';
    }
    if (mounted) setState(() => _loading = false);
  }

  @override
  Widget build(BuildContext context) {
    final canWrite = context.read<MusicSource>().canWritePlaylists;
    final showCreate = widget.allowsCreate && canWrite;
    if (_loading) {
      return RefreshableStateView(
        refreshKey: const ValueKey('playlists-tab-refresh'),
        onRefresh: _onRefresh,
        child: const CircularProgressIndicator(),
      );
    }
    if (_error != null) {
      return RefreshableStateView(
        refreshKey: const ValueKey('playlists-tab-refresh'),
        onRefresh: _onRefresh,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(_error!),
            const SizedBox(height: 12),
            FilledButton(onPressed: _load, child: const Text('重试')),
          ],
        ),
      );
    }
    final density = AppDensity.of(context);
    if (density.isDesktop) {
      return _buildDesktopGrid(context, density, showCreate, canWrite);
    }
    return Column(
      children: [
        Expanded(
          child: RefreshIndicator(
            key: const ValueKey('playlists-tab-refresh'),
            onRefresh: _onRefresh,
            child: ListView.separated(
              physics: const AlwaysScrollableScrollPhysics(),
              padding:
                  EdgeInsets.fromLTRB(16, 8, 16, homeScrollBottom(context, 24)),
              itemCount: _playlists.length + (showCreate ? 1 : 0),
              separatorBuilder: (_, __) => const SizedBox(height: 4),
              itemBuilder: (context, i) {
                if (showCreate && i == 0) {
                  return _createPlaylistRow(context);
                }
                final p = _playlists[i - (showCreate ? 1 : 0)];
                final canManage =
                    p.canEditPlaylistInfo || p.canUnsubscribePlaylist;
                final row = ListTile(
                  contentPadding: const EdgeInsets.symmetric(horizontal: 4),
                  leading: ClipRRect(
                    borderRadius: BorderRadius.circular(14),
                    child: sourceImage(p.coverUrl,
                        width: 56,
                        height: 56,
                        fit: BoxFit.cover,
                        errorBuilder: (_, __, ___) =>
                            appIconFallback(width: 56, height: 56)),
                  ),
                  title: Text(p.name,
                      maxLines: 1, overflow: TextOverflow.ellipsis),
                  subtitle: Text('${p.trackCount} 首 | ${p.creatorName}'),
                  trailing: canWrite && canManage
                      ? PopupMenuButton<String>(
                          tooltip: '歌单操作',
                          popUpAnimationStyle:
                              AnimationStyle.noAnimation,
                          onSelected: (v) {
                            if (v == 'rename') _renamePlaylist(p);
                            if (v == 'delete') _deletePlaylist(p);
                            if (v == 'unsubscribe') _unsubscribePlaylist(p);
                          },
                          itemBuilder: (_) => p.canUnsubscribePlaylist
                              ? const [
                                  PopupMenuItem(
                                      value: 'unsubscribe',
                                      child: Text('取消收藏')),
                                ]
                              : const [
                                  PopupMenuItem(
                                      value: 'rename', child: Text('重命名')),
                                  PopupMenuItem(
                                      value: 'delete', child: Text('删除歌单')),
                                ],
                        )
                      : null,
                  onTap: TouchFeedback.onTap(() {
                    final source = context.read<MusicSource>();
                    Navigator.push(
                      context,
                      MaterialPageRoute(
                        builder: (_) => Provider<MusicSource>.value(
                          value: source,
                          child: PlaylistDetailPage(playlist: p),
                        ),
                      ),
                    );
                  }),
                );
                return AdaptiveContextMenuRegion(
                  menuBuilder: (_) =>
                      _playlistMenuItems(context, p, canWrite && canManage),
                  child: row,
                );
              },
            ),
          ),
        ),
      ],
    );
  }

  /// 桌面端歌单卡片网格：列数随可用宽度在 2–4 列间自适应，保留同一套
  /// 新建 / 重命名 / 删除 / 取消收藏逻辑与右键菜单。
  Widget _buildDesktopGrid(BuildContext context, AppDensity density,
      bool showCreate, bool canWrite) {
    final scheme = Theme.of(context).colorScheme;
    return RefreshIndicator(
      key: const ValueKey('playlists-tab-refresh'),
      onRefresh: _onRefresh,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final columns = adaptiveGridColumns(
            constraints.maxWidth,
            isDesktop: true,
            minTileWidth: 220,
          );
          final count = _playlists.length + (showCreate ? 1 : 0);
          return GridView.builder(
            key: const ValueKey('playlists-desktop-grid'),
            physics: const AlwaysScrollableScrollPhysics(),
            padding: EdgeInsets.fromLTRB(density.pageGutter, 8,
                density.pageGutter, homeScrollBottom(context, 24)),
            gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: columns,
              crossAxisSpacing: density.gridGap,
              mainAxisSpacing: density.gridGap,
              childAspectRatio: 0.82,
            ),
            itemCount: count,
            itemBuilder: (context, i) {
              if (showCreate && i == 0) {
                return _createPlaylistCard(context, density);
              }
              final p = _playlists[i - (showCreate ? 1 : 0)];
              final canManage =
                  p.canEditPlaylistInfo || p.canUnsubscribePlaylist;
              final page = Material(
                color: scheme.surfaceContainerLow,
                borderRadius: BorderRadius.circular(density.cardRadius),
                clipBehavior: Clip.antiAlias,
                child: InkWell(
                  hoverColor:
                      scheme.surfaceContainerHighest.withValues(alpha: 0.5),
                  focusColor: scheme.primary.withValues(alpha: 0.14),
                  onTap: TouchFeedback.onTap(() {
                    final source = context.read<MusicSource>();
                    Navigator.push(
                      context,
                      MaterialPageRoute(
                        builder: (_) => Provider<MusicSource>.value(
                          value: source,
                          child: PlaylistDetailPage(playlist: p),
                        ),
                      ),
                    );
                  }),
                  child: Padding(
                    padding: const EdgeInsets.all(10),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(
                          child: ClipRRect(
                            borderRadius: BorderRadius.circular(12),
                            child: sourceImage(p.coverUrl,
                                width: double.infinity,
                                height: double.infinity,
                                maxDecodeWidth: 600,
                                fit: BoxFit.cover,
                                errorBuilder: (_, __, ___) => ColoredBox(
                                      color: scheme.surfaceContainerHighest,
                                      child: Icon(Icons.queue_music_rounded,
                                          size: 34,
                                          color: scheme.onSurfaceVariant),
                                    )),
                          ),
                        ),
                        const SizedBox(height: 8),
                        Text(p.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                                fontSize: 13.5, fontWeight: FontWeight.w700)),
                        const SizedBox(height: 2),
                        Text('${p.trackCount} 首 | ${p.creatorName}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                                fontSize: 11.5,
                                color: scheme.onSurfaceVariant)),
                      ],
                    ),
                  ),
                ),
              );
              return AdaptiveContextMenuRegion(
                menuBuilder: (_) =>
                    _playlistMenuItems(context, p, canWrite && canManage),
                child: AdaptiveHoverRegion(
                  builder: (context, hovered) => page,
                ),
              );
            },
          );
        },
      ),
    );
  }

  Widget _createPlaylistCard(BuildContext context, AppDensity density) {
    final scheme = Theme.of(context).colorScheme;
    return Material(
      color: scheme.surfaceContainerLow,
      borderRadius: BorderRadius.circular(density.cardRadius),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        hoverColor: scheme.surfaceContainerHighest.withValues(alpha: 0.5),
        focusColor: scheme.primary.withValues(alpha: 0.14),
        onTap: TouchFeedback.onTap(_createPlaylist),
        child: Padding(
          padding: const EdgeInsets.all(10),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Container(
                width: 56,
                height: 56,
                decoration: BoxDecoration(
                  color: scheme.surfaceContainerHighest,
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Icon(Icons.add_rounded, color: scheme.primary),
              ),
              const SizedBox(height: 10),
              const Text('新建歌单',
                  style:
                      TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700)),
            ],
          ),
        ),
      ),
    );
  }

  /// 「创建的歌单」首行：与歌单行共用左右边线、56dp 封面列和整行点击区域。
  Widget _createPlaylistRow(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return ListTile(
      key: const ValueKey('create-playlist-row'),
      contentPadding: const EdgeInsets.symmetric(horizontal: 4),
      leading: Container(
        width: 56,
        height: 56,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: scheme.surfaceContainerHighest,
          borderRadius: BorderRadius.circular(14),
        ),
        child: Icon(Icons.add_rounded, color: scheme.primary),
      ),
      title: const Text('新建歌单'),
      onTap: TouchFeedback.onTap(_createPlaylist),
    );
  }

  Future<void> _createPlaylist() async {
    if (!context.read<MusicSource>().canWritePlaylists) return;
    final ctrl = TextEditingController();
    final name = await showDialog<String>(
      context: context,
      builder: (d) => AlertDialog(
        title: const Text('新建歌单'),
        content: TextField(
            controller: ctrl,
            autofocus: true,
            decoration: const InputDecoration(hintText: '歌单名称')),
        actions: [
          TextButton(
              onPressed: TouchFeedback.onTap(() => Navigator.of(d).pop()),
              child: const Text('取消')),
          FilledButton(
              onPressed: TouchFeedback.onTap(
                  () => Navigator.of(d).pop(ctrl.text.trim())),
              child: const Text('创建')),
        ],
      ),
    );
    if (name == null || name.isEmpty || !mounted) return;
    try {
      await context.read<MusicSource>().playlistCreate(name);
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('已新建「$name」')));
        _load();
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('新建失败：$e')));
      }
    }
  }

  Future<void> _renamePlaylist(Playlist p) async {
    if (!p.canEditPlaylistInfo ||
        !context.read<MusicSource>().canWritePlaylists) {
      return;
    }
    final ctrl = TextEditingController(text: p.name);
    final name = await showDialog<String>(
      context: context,
      builder: (d) => AlertDialog(
        title: const Text('重命名歌单'),
        content: TextField(controller: ctrl, autofocus: true),
        actions: [
          TextButton(
              onPressed: TouchFeedback.onTap(() => Navigator.of(d).pop()),
              child: const Text('取消')),
          FilledButton(
              onPressed: TouchFeedback.onTap(
                  () => Navigator.of(d).pop(ctrl.text.trim())),
              child: const Text('保存')),
        ],
      ),
    );
    if (name == null || name.isEmpty || !mounted) return;
    try {
      await context.read<MusicSource>().playlistUpdate(p.id, name: name);
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('已重命名')));
        _load();
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('重命名失败：$e')));
      }
    }
  }

  Future<void> _deletePlaylist(Playlist p) async {
    if (!p.canEditPlaylistInfo ||
        !context.read<MusicSource>().canWritePlaylists) {
      return;
    }
    final ok = await showDialog<bool>(
      context: context,
      builder: (d) => AlertDialog(
        title: const Text('删除歌单'),
        content: Text('确定删除歌单「${p.name}」？\n此操作不可恢复。'),
        actions: [
          TextButton(
              onPressed: TouchFeedback.onTap(() => Navigator.of(d).pop(false)),
              child: const Text('取消')),
          FilledButton(
              style: FilledButton.styleFrom(
                  backgroundColor: Theme.of(context).colorScheme.error),
              onPressed: TouchFeedback.onTap(() => Navigator.of(d).pop(true),
                  haptic: TouchHaptic.heavy),
              child: const Text('删除')),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    try {
      await context.read<MusicSource>().playlistDelete(p.id);
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('已删除')));
        _load();
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('删除失败：$e')));
      }
    }
  }

  List<ContextMenuItem> _playlistMenuItems(
      BuildContext context, Playlist p, bool canManage) {
    final src = context.read<MusicSource>();
    final base = onlinePlaylistContextMenuItems(context, p, source: src);
    final items = <ContextMenuItem>[];
    for (final item in base) {
      if (item.label == '收藏歌单' || item.label == '取消收藏') {
        if (canManage && p.canUnsubscribePlaylist) items.add(item);
        continue;
      }
      items.add(item);
    }
    if (canManage && p.canEditPlaylistInfo) {
      items.add(ContextMenuItem(
        label: '重命名',
        icon: Icons.drive_file_rename_outline_rounded,
        onSelected: () => _renamePlaylist(p),
      ));
      items.add(ContextMenuItem(
        label: '删除歌单',
        icon: Icons.delete_outline_rounded,
        destructive: true,
        onSelected: () => _deletePlaylist(p),
      ));
    }
    return items;
  }

  Future<void> _unsubscribePlaylist(Playlist p) async {    if (!p.canUnsubscribePlaylist ||
        !context.read<MusicSource>().canWritePlaylists) {
      return;
    }
    try {
      await context.read<MusicSource>().playlistSubscribe(p.id, t: 0);
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('已取消收藏')));
        _load();
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('取消收藏失败：$e')));
      }
    }
  }
}

// ---------------------------------------------------------------- 喜欢的歌曲

class _LikedTab extends StatefulWidget {
  const _LikedTab();

  @override
  State<_LikedTab> createState() => _LikedTabState();
}

class _LikedTabState extends State<_LikedTab>
    with RefreshScopeBinding<_LikedTab> {
  List<Song> _songs = [];
  bool _loading = true;
  String? _error;
  final _refreshGate = RefreshGate();
  AuthController? _authBound;

  /// 最小化测试环境可能不提供 LikedController，此时按未加载处理、直接展示已拉取歌曲。
  LikedController? _maybeLiked({bool listen = false}) {
    try {
      return Provider.of<LikedController>(context, listen: listen);
    } catch (_) {
      return null;
    }
  }

  @override
  void initState() {
    super.initState();
    _load();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _syncLikedFromAuth();
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final auth = context.read<AuthController>();
    if (!identical(_authBound, auth)) {
      _authBound?.removeListener(_onAuthChanged);
      _authBound = auth;
      auth.addListener(_onAuthChanged);
    }
  }

  @override
  void dispose() {
    _authBound?.removeListener(_onAuthChanged);
    _authBound = null;
    super.dispose();
  }

  void _onAuthChanged() {
    _syncLikedFromAuth();
  }

  /// 登录、切账号加载当前来源集合；退出登录清掉对应来源缓存。
  void _syncLikedFromAuth({bool force = false}) {
    final auth = context.read<AuthController>();
    final api = context.read<MusicSource>();
    final liked = _maybeLiked();
    if (liked == null) return;
    final uid = auth.profile?.userId ?? 0;
    if (auth.isLoggedIn && uid > 0) {
      unawaited(liked.syncAccount(api.id, uid, force: force));
    } else if (auth.initialized) {
      liked.clearSource(api.id);
    }
  }

  /// 用已拉到的喜欢歌曲列表回填当前来源的喜欢集合。
  ///
  /// 仅在集合未加载成功（或成功但为空，与已拉到歌曲矛盾）且无在途请求时回填；
  /// 集合已成功加载时保持它作为红心状态来源，后续取消喜欢可即时从列表消失。
  void _seedFromFetchedSongs(List<Song> songs, MusicSource api, int uid) {
    final liked = _maybeLiked();
    if (liked == null || uid <= 0) return;
    final sid = api.id;
    if (liked.loadingFor(sourceId: sid, uid: uid)) return;
    // 独立喜欢集合接口已明确失败时不能用回填掩盖错误，保留错误供页面提示重试。
    if (liked.errorFor(sourceId: sid, uid: uid) != null) return;
    final loaded = liked.loadedFor(sourceId: sid, uid: uid);
    final ids = liked.idsFor(sourceId: sid, uid: uid);
    if (songs.isNotEmpty) {
      if (!loaded || ids.isEmpty) {
        liked.seed(uid, songs.map((s) => s.id), sourceId: sid);
      }
    } else if (!loaded) {
      liked.seed(uid, const <int>[], sourceId: sid);
    }
  }

  @override
  Future<void> onPullRefresh() => _onRefresh();

  Future<List<Song>> _fetchLikedSongs() async {
    final auth = context.read<AuthController>();
    final uid = auth.profile?.userId ?? 0;
    final api = context.read<MusicSource>();
    final playlists = await api.userPlaylists(uid);
    // 统一使用喜欢歌单判定，优先 subscribed=false 的本人歌单；
    // 找不到时必须报错重试，绝不回退取第一个普通歌单，也不显示空态。
    final liked = _findLikedPlaylist(playlists);
    if (liked == null) {
      throw StateError('未找到我喜欢的歌单');
    }
    final detail = await api.playlistDetail(liked.id);
    List<Song> songs = detail.tracks;
    // 歌单没带曲目时，按喜欢的曲目 id + 详情补全。
    if (songs.isEmpty) {
      final ids = await api.likedSongIds(uid);
      if (ids.isNotEmpty) songs = await api.songsDetail(ids);
    }
    return songs;
  }

  Future<void> _onRefresh() => _refreshGate.run(() async {
        final auth = context.read<AuthController>();
        final uid = auth.profile?.userId ?? 0;
        final api = context.read<MusicSource>();
        final liked = _maybeLiked();
        final likedFuture = (liked != null && uid > 0)
            ? liked.load(uid, sourceId: api.id, force: true)
            : Future<void>.value();
        try {
          final songs = await _fetchLikedSongs();
          await likedFuture;
          if (!mounted) return;
          _seedFromFetchedSongs(songs, api, uid);
          if (!mounted) return;
          setState(() {
            _songs = songs;
            _error = null;
          });
        } catch (e) {
          await likedFuture;
          if (mounted) showRefreshFailure(context, '刷新失败：$e');
        }
      });

  Future<void> _load() async {
    final auth = context.read<AuthController>();
    final uid = auth.profile?.userId ?? 0;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final api = context.read<MusicSource>();
      final songs = await _fetchLikedSongs();
      if (mounted) _seedFromFetchedSongs(songs, api, uid);
      _songs = songs;
    } catch (e) {
      _error = e is StateError ? '$e' : '加载失败：$e';
    }
    if (mounted) setState(() => _loading = false);
  }

  /// 手动重试：同时重拉已拉取歌曲与当前来源喜欢集合。
  Future<void> _retryAll() async {
    final auth = context.read<AuthController>();
    final api = context.read<MusicSource>();
    final liked = _maybeLiked();
    final uid = auth.profile?.userId ?? 0;
    final futures = <Future<void>>[_load()];
    if (liked != null && uid > 0) {
      futures.add(liked.load(uid, sourceId: api.id, force: true));
    }
    await Future.wait(futures);
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return RefreshableStateView(
        refreshKey: const ValueKey('playlists-liked-refresh'),
        onRefresh: _onRefresh,
        child: const CircularProgressIndicator(),
      );
    }
    if (_error != null) {
      return RefreshableStateView(
        refreshKey: const ValueKey('playlists-liked-refresh'),
        onRefresh: _onRefresh,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(_error!),
            const SizedBox(height: 12),
            FilledButton(onPressed: _retryAll, child: const Text('重试')),
          ],
        ),
      );
    }
    final likedCtl = _maybeLiked(listen: true);
    final api = context.read<MusicSource>();
    final auth = context.read<AuthController>();
    final sourceId = api.id;
    final uid = auth.profile?.userId ?? 0;
    final canLike = api.canLikeSongs;
    final collectionLoaded =
        likedCtl?.loadedFor(sourceId: sourceId, uid: uid) ?? false;
    final collectionError = likedCtl?.errorFor(sourceId: sourceId, uid: uid);
    // 仅当前来源集合已加载成功才按集合过滤；未加载或加载失败时直接展示已拉到的
    // 歌曲，绝不能把成功拉到的列表过滤成空。取消喜欢后集合即时更新，列表随即隐藏。
    final songs = collectionLoaded
        ? _songs
            .where((s) => likedCtl!.isLiked(s.id, sourceId: sourceId, uid: uid))
            .toList()
        : List<Song>.of(_songs);
    if (songs.isEmpty) {
      if (collectionError != null) {
        return RefreshableStateView(
          refreshKey: const ValueKey('playlists-liked-refresh'),
          onRefresh: _onRefresh,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text('喜欢歌曲加载失败'),
              const SizedBox(height: 6),
              Text(
                collectionError,
                textAlign: TextAlign.center,
                style: TextStyle(
                    fontSize: 12,
                    color: Theme.of(context).colorScheme.onSurfaceVariant),
              ),
              const SizedBox(height: 12),
              FilledButton(onPressed: _retryAll, child: const Text('重试')),
            ],
          ),
        );
      }
      return RefreshableStateView(
        refreshKey: const ValueKey('playlists-liked-refresh'),
        onRefresh: _onRefresh,
        child: const Text('还没有喜欢的歌曲'),
      );
    }
    final density = AppDensity.of(context);
    final scheme = Theme.of(context).colorScheme;
    return RefreshIndicator(
      key: const ValueKey('playlists-liked-refresh'),
      onRefresh: _onRefresh,
      notificationPredicate: (notification) =>
          notification.metrics.axis == Axis.vertical,
      child: Column(
        children: [
          if (collectionError != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      '喜欢状态同步失败，当前展示已拉取的歌曲',
                      style: TextStyle(
                          fontSize: 12,
                          color: Theme.of(context).colorScheme.error),
                    ),
                  ),
                  TextButton(onPressed: _retryAll, child: const Text('重试')),
                ],
              ),
            ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
            child: Row(
              children: [
                Text('共 ${songs.length} 首',
                    style: TextStyle(
                        color: Theme.of(context).colorScheme.onSurfaceVariant)),
                const Spacer(),
                FilledButton.icon(
                  onPressed: () =>
                      context.read<PlayerController>().playQueue(songs, 0),
                  icon: const Icon(Icons.play_arrow_rounded),
                  label: const Text('播放全部'),
                ),
              ],
            ),
          ),
          Expanded(
            child: ListView.builder(
              physics: const AlwaysScrollableScrollPhysics(),
              padding: EdgeInsets.fromLTRB(density.pageGutter, 4,
                  density.pageGutter, homeScrollBottom(context, 24)),
              itemCount: songs.length,
              itemBuilder: (context, i) {
                final s = songs[i];
                final tile = ListTile(
                  key: ValueKey('liked-song-${s.id}'),
                  dense: true,
                  visualDensity: density.isDesktop
                      ? const VisualDensity(horizontal: -2, vertical: -2)
                      : null,
                  minVerticalPadding: density.isDesktop ? 2 : 4,
                  contentPadding: EdgeInsets.symmetric(
                      horizontal: density.isDesktop ? 8 : 4),
                  horizontalTitleGap: density.isDesktop ? 10 : 16,
                  hoverColor:
                      scheme.surfaceContainerHighest.withValues(alpha: 0.42),
                  focusColor: scheme.primary.withValues(alpha: 0.14),
                  mouseCursor: SystemMouseCursors.click,
                  leading: ClipRRect(
                    borderRadius: BorderRadius.circular(8),
                    child: sourceImage(s.coverUrl,
                        width: density.isDesktop ? 40 : 48,
                        height: density.isDesktop ? 40 : 48,
                        fit: BoxFit.cover),
                  ),
                  title: Text(s.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style:
                          TextStyle(fontSize: density.isDesktop ? 13.5 : null)),
                  subtitle: Text(s.artistText,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style:
                          TextStyle(fontSize: density.isDesktop ? 11.5 : null)),
                  trailing: canLike
                      ? LikeButton(
                          songId: s.id,
                          sourceId: s.sourceId,
                          size: density.isDesktop ? 20 : 22)
                      : null,
                  onTap: TouchFeedback.onTap(() =>
                      context.read<PlayerController>().playQueue(songs, i)),
                );
                return AdaptiveContextMenuRegion(
                  menuBuilder: (_) => [
                    ContextMenuItem(
                      label: '播放',
                      icon: Icons.play_arrow_rounded,
                      onSelected: () => context
                          .read<PlayerController>()
                          .playQueue(songs, i),
                    ),
                    ...buildOnlineSongContextMenuItems(context, s),
                  ],
                  child: tile,
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------- 收藏（歌手 独立页）

class _SubscribedArtistsTab extends StatefulWidget {
  const _SubscribedArtistsTab();

  @override
  State<_SubscribedArtistsTab> createState() => _SubscribedArtistsTabState();
}

class _SubscribedArtistsTabState extends State<_SubscribedArtistsTab>
    with RefreshScopeBinding<_SubscribedArtistsTab> {
  List<SourceArtist> _artists = [];
  bool _loading = true;
  String? _error;
  final _refreshGate = RefreshGate();

  Future<List<SourceArtist>> _fetch(MusicSource api) =>
      api.subscribedArtists(limit: 50);

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  Future<void> onPullRefresh() => _onRefresh();

  Future<void> _onRefresh() => _refreshGate.run(() async {
        final api = context.read<MusicSource>();
        try {
          final artists = await _fetch(api);
          if (!mounted) return;
          setState(() {
            _artists = artists;
            _error = null;
          });
        } catch (e) {
          if (mounted) showRefreshFailure(context, '刷新失败：$e');
        }
      });

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final artists = await _fetch(context.read<MusicSource>());
      if (!mounted) return;
      _artists = artists;
    } catch (e) {
      if (mounted) _error = '加载失败：$e';
    }
    if (mounted) setState(() => _loading = false);
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return RefreshableStateView(
        refreshKey: const ValueKey('playlists-subs-artists-refresh'),
        onRefresh: _onRefresh,
        child: const CircularProgressIndicator(),
      );
    }
    if (_error != null) {
      return RefreshableStateView(
        refreshKey: const ValueKey('playlists-subs-artists-refresh'),
        onRefresh: _onRefresh,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(_error!),
            const SizedBox(height: 12),
            FilledButton(onPressed: _load, child: const Text('重试')),
          ],
        ),
      );
    }
    final density = AppDensity.of(context);
    void openArtist(SourceArtist a) {
      final source = context.read<MusicSource>();
      Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => Provider<MusicSource>.value(
            value: source,
            child: ArtistPage(artistId: a.id, artistName: a.name),
          ),
        ),
      );
    }

    List<ContextMenuItem> artistMenu(SourceArtist a) =>
        onlineArtistContextMenuItems(
          context,
          a,
          source: context.read<MusicSource>(),
          onOpen: () => openArtist(a),
        );
    Widget artistTile(SourceArtist a) => _subscriptionCard(
          a.avatarUrl,
          a.name,
          _artistCountsSubtitle(a),
          Icons.person_rounded,
          key: ValueKey('sub-artist-${a.id}'),
          onTap: () => openArtist(a),
          menuBuilder: (_) => artistMenu(a),
        );
    Widget artistGridTile(SourceArtist a) => _subscriptionGridCard(
          a.avatarUrl,
          a.name,
          _artistCountsSubtitle(a),
          Icons.person_rounded,
          key: ValueKey('sub-artist-${a.id}'),
          onTap: () => openArtist(a),
          menuBuilder: (_) => artistMenu(a),
        );
    return RefreshIndicator(
      key: const ValueKey('playlists-subs-artists-refresh'),
      onRefresh: _onRefresh,
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: EdgeInsets.fromLTRB(density.pageGutter, 12, density.pageGutter,
            homeScrollBottom(context, 24)),
        children: [
          Text('收藏的歌手 | ${_artists.length}',
              style: TextStyle(
                  fontSize: density.isDesktop ? 14 : 15,
                  fontWeight: FontWeight.w800)),
          const SizedBox(height: 8),
          if (_artists.isEmpty) const Text('暂无收藏的歌手'),
          if (density.isDesktop)
            LayoutBuilder(
              builder: (context, constraints) {
                final columns = adaptiveGridColumns(
                  constraints.maxWidth,
                  isDesktop: true,
                  minTileWidth: 210,
                );
                return GridView.builder(
                  key: const ValueKey('artists-desktop-grid'),
                  shrinkWrap: true,
                  physics: const NeverScrollableScrollPhysics(),
                  itemCount: _artists.length,
                  gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: columns,
                    crossAxisSpacing: density.gridGap,
                    mainAxisSpacing: density.gridGap,
                    childAspectRatio: 0.82,
                  ),
                  itemBuilder: (context, i) => artistGridTile(_artists[i]),
                );
              },
            )
          else
            for (final a in _artists) artistTile(a),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------- 收藏（专辑 独立页）

class _SubscribedAlbumsTab extends StatefulWidget {
  const _SubscribedAlbumsTab();

  @override
  State<_SubscribedAlbumsTab> createState() => _SubscribedAlbumsTabState();
}

class _SubscribedAlbumsTabState extends State<_SubscribedAlbumsTab>
    with RefreshScopeBinding<_SubscribedAlbumsTab> {
  List<SourceAlbum> _albums = [];
  bool _loading = true;
  String? _error;
  final _refreshGate = RefreshGate();

  Future<List<SourceAlbum>> _fetch(MusicSource api) =>
      api.subscribedAlbums(limit: 50);

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  Future<void> onPullRefresh() => _onRefresh();

  Future<void> _onRefresh() => _refreshGate.run(() async {
        final api = context.read<MusicSource>();
        try {
          final albums = await _fetch(api);
          if (!mounted) return;
          setState(() {
            _albums = albums;
            _error = null;
          });
        } catch (e) {
          if (mounted) showRefreshFailure(context, '刷新失败：$e');
        }
      });

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final albums = await _fetch(context.read<MusicSource>());
      if (!mounted) return;
      _albums = albums;
    } catch (e) {
      if (mounted) _error = '加载失败：$e';
    }
    if (mounted) setState(() => _loading = false);
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return RefreshableStateView(
        refreshKey: const ValueKey('playlists-subs-albums-refresh'),
        onRefresh: _onRefresh,
        child: const CircularProgressIndicator(),
      );
    }
    if (_error != null) {
      return RefreshableStateView(
        refreshKey: const ValueKey('playlists-subs-albums-refresh'),
        onRefresh: _onRefresh,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(_error!),
            const SizedBox(height: 12),
            FilledButton(onPressed: _load, child: const Text('重试')),
          ],
        ),
      );
    }
    final density = AppDensity.of(context);
    void openAlbum(SourceAlbum a) {
      final source = context.read<MusicSource>();
      Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => Provider<MusicSource>.value(
            value: source,
            child: AlbumPage(albumId: a.id, albumName: a.name),
          ),
        ),
      );
    }

    List<ContextMenuItem> albumMenu(SourceAlbum a) =>
        onlineAlbumContextMenuItems(
          context,
          a,
          source: context.read<MusicSource>(),
          onOpen: () => openAlbum(a),
        );
    Widget albumTile(SourceAlbum a) => _subscriptionCard(
          a.coverUrl,
          a.name,
          a.artistName,
          Icons.album_rounded,
          key: ValueKey('sub-album-${a.id}'),
          onTap: () => openAlbum(a),
          menuBuilder: (_) => albumMenu(a),
        );
    Widget albumGridTile(SourceAlbum a) => _subscriptionGridCard(
          a.coverUrl,
          a.name,
          a.artistName,
          Icons.album_rounded,
          key: ValueKey('sub-album-${a.id}'),
          onTap: () => openAlbum(a),
          menuBuilder: (_) => albumMenu(a),
        );
    return RefreshIndicator(
      key: const ValueKey('playlists-subs-albums-refresh'),
      onRefresh: _onRefresh,
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: EdgeInsets.fromLTRB(density.pageGutter, 12, density.pageGutter,
            homeScrollBottom(context, 24)),
        children: [
          Text('收藏的专辑 | ${_albums.length}',
              style: TextStyle(
                  fontSize: density.isDesktop ? 14 : 15,
                  fontWeight: FontWeight.w800)),
          const SizedBox(height: 8),
          if (_albums.isEmpty) const Text('暂无收藏的专辑'),
          if (density.isDesktop)
            LayoutBuilder(
              builder: (context, constraints) {
                final columns = adaptiveGridColumns(
                  constraints.maxWidth,
                  isDesktop: true,
                  minTileWidth: 210,
                );
                return GridView.builder(
                  key: const ValueKey('albums-desktop-grid'),
                  shrinkWrap: true,
                  physics: const NeverScrollableScrollPhysics(),
                  itemCount: _albums.length,
                  gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: columns,
                    crossAxisSpacing: density.gridGap,
                    mainAxisSpacing: density.gridGap,
                    childAspectRatio: 0.82,
                  ),
                  itemBuilder: (context, i) => albumGridTile(_albums[i]),
                );
              },
            )
          else
            for (final a in _albums) albumTile(a),
        ],
      ),
    );
  }
}

/// 收藏歌手的副标题只在有真实正计数时展示，避免缺失/未知计数变成「专辑 0 | MV 0」。
String? _artistCountsSubtitle(SourceArtist artist) {
  final parts = <String>[];
  if (artist.albumCount > 0) parts.add('专辑 ${artist.albumCount}');
  if (artist.mvCount > 0) parts.add('MV ${artist.mvCount}');
  return parts.isEmpty ? null : parts.join(' | ');
}

/// 收藏歌手/专辑的桌面网格卡片：方形封面 + 标题 + 副标题，悬停高亮与手型光标。
Widget _subscriptionGridCard(
    String pic, String title, String? sub, IconData icon,
    {Key? key,
    required VoidCallback onTap,
    List<ContextMenuItem> Function(BuildContext)? menuBuilder}) {
  return Builder(builder: (context) {
    final scheme = Theme.of(context).colorScheme;
    final density = AppDensity.of(context);
    final card = Material(
      key: key,
      color: scheme.surfaceContainerLow,
      borderRadius: BorderRadius.circular(density.cardRadius),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        hoverColor: scheme.surfaceContainerHighest.withValues(alpha: 0.5),
        focusColor: scheme.primary.withValues(alpha: 0.14),
        onTap: TouchFeedback.onTap(onTap),
        child: Padding(
          padding: const EdgeInsets.all(10),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(12),
                  child: sourceImage(pic,
                      width: double.infinity,
                      height: double.infinity,
                      maxDecodeWidth: 600,
                      fit: BoxFit.cover,
                      errorBuilder: (_, __, ___) => ColoredBox(
                            color: scheme.surfaceContainerHighest,
                            child: Center(child: Icon(icon, size: 34)),
                          )),
                ),
              ),
              const SizedBox(height: 8),
              Text(title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                      fontSize: 13.5, fontWeight: FontWeight.w700)),
              if (sub != null) ...[
                const SizedBox(height: 2),
                Text(sub,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                        fontSize: 11.5, color: scheme.onSurfaceVariant)),
              ],
            ],
          ),
        ),
      ),
    );
    final withHover = AdaptiveHoverRegion(builder: (_, __) => card);
    if (menuBuilder == null) return withHover;
    return AdaptiveContextMenuRegion(
      menuBuilder: menuBuilder,
      child: withHover,
    );
  });
}

Widget _subscriptionCard(String pic, String title, String? sub, IconData icon,
    {Key? key,
    required VoidCallback onTap,
    List<ContextMenuItem> Function(BuildContext)? menuBuilder}) {
  // 卡片之间留出 8dp 间距，避免圆角卡片上下贴在一起像连成一整块。
  final tile = Padding(
    padding: const EdgeInsets.only(bottom: 8),
    child: Card(
      margin: EdgeInsets.zero,
      clipBehavior: Clip.antiAlias,
      child: ListTile(
        key: key,
        leading: ClipRRect(
          borderRadius: BorderRadius.circular(12),
          child: sourceImage(pic,
              width: 52,
              height: 52,
              fit: BoxFit.cover,
              errorBuilder: (_, __, ___) => Icon(icon, size: 30)),
        ),
        title: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis),
        subtitle: sub == null
            ? null
            : Text(sub, maxLines: 1, overflow: TextOverflow.ellipsis),
        trailing: const Icon(Icons.chevron_right_rounded),
        onTap: TouchFeedback.onTap(onTap),
      ),
    ),
  );
  if (menuBuilder == null) return tile;
  return Builder(
    builder: (context) => AdaptiveContextMenuRegion(
      menuBuilder: menuBuilder,
      child: tile,
    ),
  );
}
