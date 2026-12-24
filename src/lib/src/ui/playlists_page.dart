import 'source_image.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models/models.dart';
import '../framework/source/music_source.dart';
import '../state/auth_controller.dart';
import '../state/liked_controller.dart';
import '../state/player_controller.dart';
import 'auth_route.dart';
import 'like_button.dart';
import 'page_chrome.dart';
import 'playlist_detail_page.dart';
import 'pull_refresh.dart';
import 'touch_feedback.dart';

/// 「我喜欢的音乐」特殊歌单判定。
/// 官方口径：这是系统自建的特殊歌单，归入「我喜欢」，不放进「创建的歌单」。
bool _isLikedPlaylist(String name) =>
    name.contains('喜欢的音乐') || name.endsWith('我喜欢');

/// “我的歌单”页（对齐官方）：我喜欢的 / 创建的歌单 / 收藏的歌单 / 我的收藏。
/// 关注列表已移至账号信息页（个人主页体系），不再放在歌单区。
class PlaylistsPage extends StatefulWidget {
  const PlaylistsPage({super.key, this.nestedTabs});

  final NestedTabHandle? nestedTabs;

  @override
  State<PlaylistsPage> createState() => _PlaylistsPageState();
}

class _PlaylistsPageState extends State<PlaylistsPage>
    with SingleTickerProviderStateMixin, RefreshScopeBinding<PlaylistsPage> {
  late final TabController _tab = TabController(
      length: 4,
      vsync: this,
      animationDuration: Duration.zero,
    );
  final List<RefreshSlot> _subSlots = List.generate(4, (_) => RefreshSlot());

  @override
  Future<void> onPullRefresh() =>
      _subSlots[_tab.index.clamp(0, _subSlots.length - 1)].trigger();

  @override
  void dispose() {
    widget.nestedTabs?.detach(_tab);
    _tab.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final auth = context.watch<AuthController>();
    final loggedIn = auth.isLoggedIn;
    final source = context.read<MusicSource>();
    final readOnly = source.supports('playlist') && source.isPlaylistReadOnly;
    // 未登录时没有二级 TabBarView，二级页签槽位必须释放，否则外层横滑会被
    // 误判成「二级页签还有下一给」而卡住。
    if (loggedIn) {
      widget.nestedTabs?.attach(_tab);
    } else {
      widget.nestedTabs?.detach(_tab);
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // 页面内二级分段：与插件页顶部的 PageTabs 同一族但小一号，
        // 不抢一级分段的视觉重量。
        Padding(
          padding: const EdgeInsets.fromLTRB(kPageGutter, 16, kPageGutter, 8),
          child: AnimatedBuilder(
            animation: _tab,
            builder: (context, _) => PageSubTabs(
              labels: const [
                '我喜欢的',
                '创建的歌单',
                '收藏的歌单',
                '收藏的歌手/专辑',
              ],
              selected: _tab.index,
              onSelected: (i) => _tab.index = i,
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
          child: loggedIn
              ? TabBarView(
                  controller: _tab,
                  children: [
                    RefreshScope(slot: _subSlots[0], child: const _LikedTab()),
                    RefreshScope(
                        slot: _subSlots[1],
                        child: const _PlaylistTab(collected: false)),
                    RefreshScope(
                        slot: _subSlots[2],
                        child: const _PlaylistTab(collected: true)),
                    RefreshScope(slot: _subSlots[3], child: const _SubsTab()),
                  ],
                )
              : _LoginGuide(phase: auth.phase),
        ),
      ],
    );
  }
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
  const _PlaylistTab({required this.collected});

  /// false = 创建的歌单（我建的）；true = 收藏的歌单（订阅别人的）。
  final bool collected;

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
          final filtered = list
              .where((p) => p.subscribed == widget.collected)
              .where((p) => widget.collected || !_isLikedPlaylist(p.name))
              .toList();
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
      _playlists = list
          .where((p) => p.subscribed == widget.collected)
          // 「我喜欢的音乐」是系统特殊歌单，只出现在「我喜欢」，不进「创建的歌单」。
          .where((p) => widget.collected || !_isLikedPlaylist(p.name))
          .toList();
    } catch (e) {
      _error = '歌单加载失败：$e';
    }
    if (mounted) setState(() => _loading = false);
  }

  @override
  Widget build(BuildContext context) {
    final canWrite = context.read<MusicSource>().canWritePlaylists;
    final showCreate = !widget.collected && canWrite;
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
                return ListTile(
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
                  trailing: canWrite
                      ? PopupMenuButton<String>(
                          tooltip: '歌单操作',
                          onSelected: (v) {
                            if (v == 'rename') _renamePlaylist(p);
                            if (v == 'delete') _deletePlaylist(p);
                            if (v == 'unsubscribe') _unsubscribePlaylist(p);
                          },
                          itemBuilder: (_) => widget.collected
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
                  onTap: TouchFeedback.onTap(() => Navigator.push(
                        context,
                        MaterialPageRoute(
                            builder: (_) => PlaylistDetailPage(playlist: p)),
                      )),
                );
              },
            ),
          ),
        ),
      ],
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
      subtitle: const Text('创建空白歌单'),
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
    if (!context.read<MusicSource>().canWritePlaylists) return;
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
    if (!context.read<MusicSource>().canWritePlaylists) return;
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

  Future<void> _unsubscribePlaylist(Playlist p) async {
    if (!context.read<MusicSource>().canWritePlaylists) return;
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

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  Future<void> onPullRefresh() => _onRefresh();

  Future<List<Song>> _fetchLikedSongs() async {
    final auth = context.read<AuthController>();
    final uid = auth.profile?.userId ?? 0;
    final api = context.read<MusicSource>();
    final playlists = await api.userPlaylists(uid);
    Playlist? liked;
    for (final p in playlists) {
      if (_isLikedPlaylist(p.name)) {
        liked = p;
        break;
      }
    }
    liked ??= playlists.isEmpty ? null : playlists.first;
    List<Song> songs = [];
    if (liked != null) {
      final detail = await api.playlistDetail(liked.id);
      songs = detail.tracks;
    }
    if (songs.isEmpty) {
      final ids = await api.likedSongIds(uid);
      if (ids.isNotEmpty) songs = await api.songsDetail(ids);
    }
    return songs;
  }

  Future<void> _onRefresh() => _refreshGate.run(() async {
        try {
          final songs = await _fetchLikedSongs();
          if (!mounted) return;
          setState(() {
            _songs = songs;
            _error = null;
          });
        } catch (e) {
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
      final playlists = await api.userPlaylists(uid);
      // 找「我喜欢的音乐」特殊歌单：名字多为「xxx喜欢的音乐」，否则取首个歌单。
      Playlist? liked;
      for (final p in playlists) {
        if (_isLikedPlaylist(p.name)) {
          liked = p;
          break;
        }
      }
      liked ??= playlists.isEmpty ? null : playlists.first;
      List<Song> songs = [];
      if (liked != null) {
        final detail = await api.playlistDetail(liked.id);
        songs = detail.tracks;
      }
      // 歌单没带曲目时，按喜欢的曲目 id + 详情补全。
      if (songs.isEmpty) {
        final ids = await api.likedSongIds(uid);
        if (ids.isNotEmpty) {
          songs = await api.songsDetail(ids);
        }
      }
      _songs = songs;
    } catch (e) {
      _error = '加载失败：$e';
    }
    if (mounted) setState(() => _loading = false);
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
            FilledButton(onPressed: _load, child: const Text('重试')),
          ],
        ),
      );
    }
    // 实时按喜欢状态过滤：取消喜欢后立即从列表消失，无需切换标签。
    final likedCtl = context.watch<LikedController>();
    final canWrite = context.read<MusicSource>().canWritePlaylists;
    final songs = _songs.where((s) => likedCtl.isLiked(s.id)).toList();
    if (songs.isEmpty) {
      return RefreshableStateView(
        refreshKey: const ValueKey('playlists-liked-refresh'),
        onRefresh: _onRefresh,
        child: const Text('还没有喜欢的歌曲'),
      );
    }
    return RefreshIndicator(
      key: const ValueKey('playlists-liked-refresh'),
      onRefresh: _onRefresh,
      notificationPredicate: (notification) =>
          notification.metrics.axis == Axis.vertical,
      child: Column(
        children: [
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
              padding:
                  EdgeInsets.fromLTRB(16, 4, 16, homeScrollBottom(context, 24)),
              itemCount: songs.length,
              itemBuilder: (context, i) {
                final s = songs[i];
                return ListTile(
                  dense: true,
                  leading: ClipRRect(
                    borderRadius: BorderRadius.circular(8),
                    child: sourceImage(s.coverUrl,
                        width: 48, height: 48, fit: BoxFit.cover),
                  ),
                  title: Text(s.name,
                      maxLines: 1, overflow: TextOverflow.ellipsis),
                  subtitle: Text(s.artistText,
                      maxLines: 1, overflow: TextOverflow.ellipsis),
                  trailing: canWrite
                      ? LikeButton(songId: s.id, sourceId: s.sourceId, size: 22)
                      : null,
                  onTap: TouchFeedback.onTap(() =>
                      context.read<PlayerController>().playQueue(songs, i)),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------- 收藏（歌手 / 专辑）

class _SubsTab extends StatefulWidget {
  const _SubsTab();

  @override
  State<_SubsTab> createState() => _SubsTabState();
}

class _SubsTabState extends State<_SubsTab> with RefreshScopeBinding<_SubsTab> {
  List<SourceArtist> _artists = [];
  List<SourceAlbum> _albums = [];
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
        final api = context.read<MusicSource>();
        try {
          final results = await Future.wait<Object>([
            api.subscribedArtists(limit: 50),
            api.subscribedAlbums(limit: 50),
          ]);
          if (!mounted) return;
          setState(() {
            _artists = results[0] as List<SourceArtist>;
            _albums = results[1] as List<SourceAlbum>;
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
      final api = context.read<MusicSource>();
      final results = await Future.wait<Object>([
        api.subscribedArtists(limit: 50),
        api.subscribedAlbums(limit: 50),
      ]);
      if (mounted) {
        _artists = results[0] as List<SourceArtist>;
        _albums = results[1] as List<SourceAlbum>;
      }
    } catch (e) {
      if (mounted) _error = '加载失败：$e';
    }
    if (mounted) setState(() => _loading = false);
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return RefreshableStateView(
        refreshKey: const ValueKey('playlists-subs-refresh'),
        onRefresh: _onRefresh,
        child: const CircularProgressIndicator(),
      );
    }
    if (_error != null) {
      return RefreshableStateView(
        refreshKey: const ValueKey('playlists-subs-refresh'),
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
    return RefreshIndicator(
      key: const ValueKey('playlists-subs-refresh'),
      onRefresh: _onRefresh,
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: EdgeInsets.fromLTRB(16, 12, 16, homeScrollBottom(context, 24)),
        children: [
          Text('收藏的歌手 | ${_artists.length}',
              style:
                  const TextStyle(fontSize: 15, fontWeight: FontWeight.w800)),
          const SizedBox(height: 8),
          if (_artists.isEmpty) const Text('暂无收藏的歌手'),
          for (final a in _artists)
            _card(
              a.avatarUrl,
              a.name,
              '专辑 ${a.albumCount} | MV ${a.mvCount}',
              Icons.person_rounded,
            ),
          const SizedBox(height: 16),
          Text('收藏的专辑 | ${_albums.length}',
              style:
                  const TextStyle(fontSize: 15, fontWeight: FontWeight.w800)),
          const SizedBox(height: 8),
          if (_albums.isEmpty) const Text('暂无收藏的专辑'),
          for (final a in _albums)
            _card(a.coverUrl, a.name, a.artistName, Icons.album_rounded),
        ],
      ),
    );
  }

  Widget _card(String pic, String title, String sub, IconData icon) {
    // 卡片之间留出 8dp 间距，避免圆角卡片上下贴在一起像连成一整块。
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Card(
        margin: EdgeInsets.zero,
        clipBehavior: Clip.antiAlias,
        child: ListTile(
          leading: ClipRRect(
            borderRadius: BorderRadius.circular(12),
            child: sourceImage(pic,
                width: 52,
                height: 52,
                fit: BoxFit.cover,
                errorBuilder: (_, __, ___) => Icon(icon, size: 30)),
          ),
          title: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis),
          subtitle: Text(sub, maxLines: 1, overflow: TextOverflow.ellipsis),
        ),
      ),
    );
  }
}
