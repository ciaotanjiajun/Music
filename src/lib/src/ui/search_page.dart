import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../framework/source/music_source.dart';
import '../models/models.dart';
import '../state/player_controller.dart';
import 'adaptive.dart';
import 'artist_page.dart';
import 'comments_sheet.dart';
import 'page_chrome.dart';
import 'pull_refresh.dart';
import 'song_sheets.dart';
import 'song_tags.dart';
import 'source_image.dart';
import 'touch_feedback.dart';

/// “搜索”页：网易云综合搜索（歌曲 / 歌手 / 用户）+ 各分类分页加载更多。
///
/// 顶部结构与本地曲库页保持一致：页面级 [PageSearchField] 下方接分类胶囊，
/// 空态 / 无结果统一用 [PageEmptyState]。
class SearchPage extends StatefulWidget {
  const SearchPage({super.key});

  @override
  State<SearchPage> createState() => _SearchPageState();
}

enum _SearchCategory { all, songs, artists, users }

class _SearchPageState extends State<SearchPage> {
  static const _pageSize = 30;

  final _controller = TextEditingController();
  final _scroll = ScrollController();

  _SearchCategory _category = _SearchCategory.all;
  String _keyword = '';
  bool _loading = false;
  bool _searched = false;
  int _token = 0;
  final _refreshGate = RefreshGate();
  RefreshSlot? _refreshSlot;
  Future<void> Function()? _boundRefresh;

  final List<Song> _songs = [];
  int _songTotal = 0;
  bool _songHasMore = false;
  bool _songLoadingMore = false;
  bool _songFailed = false;

  final List<SourceArtist> _artists = [];
  int _artistTotal = 0;
  bool _artistHasMore = false;
  bool _artistLoadingMore = false;
  bool _artistFailed = false;

  final List<SourceUserInfo> _users = [];
  int _userTotal = 0;
  bool _userHasMore = false;
  bool _userLoadingMore = false;
  bool _userFailed = false;

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_onScroll);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final slot = RefreshScope.maybeSlotOf(context);
    if (identical(slot, _refreshSlot)) return;
    final old = _refreshSlot;
    final bound = _boundRefresh;
    if (old != null && bound != null) old.unbind(bound);
    _refreshSlot = slot;
    _boundRefresh = _onRefresh;
    slot?.bind(_onRefresh);
  }

  @override
  void dispose() {
    _token++;
    final slot = _refreshSlot;
    final bound = _boundRefresh;
    if (slot != null && bound != null) slot.unbind(bound);
    _scroll.removeListener(_onScroll);
    _scroll.dispose();
    _controller.dispose();
    super.dispose();
  }

  bool get _hasAnyResult =>
      _songs.isNotEmpty || _artists.isNotEmpty || _users.isNotEmpty;

  bool get _allFailed => _songFailed && _artistFailed && _userFailed;

  void _onScroll() {
    if (!_searched || _loading || !_scroll.hasClients) return;
    final pos = _scroll.position;
    if (pos.pixels < pos.maxScrollExtent - 260) return;
    switch (_category) {
      case _SearchCategory.all:
      case _SearchCategory.songs:
        _loadMoreSongs();
        break;
      case _SearchCategory.artists:
        _loadMoreArtists();
        break;
      case _SearchCategory.users:
        _loadMoreUsers();
        break;
    }
  }

  void _resetResults() {
    _songs.clear();
    _songTotal = 0;
    _songHasMore = false;
    _songLoadingMore = false;
    _songFailed = false;
    _artists.clear();
    _artistTotal = 0;
    _artistHasMore = false;
    _artistLoadingMore = false;
    _artistFailed = false;
    _users.clear();
    _userTotal = 0;
    _userHasMore = false;
    _userLoadingMore = false;
    _userFailed = false;
  }

  Future<void> _search(String keyword) async {
    final kw = keyword.trim();
    if (kw.isEmpty) return;
    final token = ++_token;
    FocusManager.instance.primaryFocus?.unfocus();
    final api = context.read<MusicSource>();
    setState(() {
      _keyword = kw;
      _category = _SearchCategory.all;
      _loading = true;
      _searched = true;
      _resetResults();
    });
    if (_scroll.hasClients) _scroll.jumpTo(0);

    Future<void> loadTracks() async {
      try {
        final p = await api.searchTracks(kw, limit: _pageSize, offset: 0);
        if (!mounted || token != _token) return;
        _songs.addAll(p.items);
        _songTotal = p.total > 0 ? p.total : p.items.length;
        _songHasMore = p.hasMore && p.items.isNotEmpty;
      } catch (_) {
        if (!mounted || token != _token) return;
        _songFailed = true;
      }
    }

    Future<void> loadArtists() async {
      try {
        final p = await api.searchArtists(kw, limit: _pageSize, offset: 0);
        if (!mounted || token != _token) return;
        _artists.addAll(p.items);
        _artistTotal = p.total > 0 ? p.total : p.items.length;
        _artistHasMore = p.hasMore && p.items.isNotEmpty;
      } catch (_) {
        if (!mounted || token != _token) return;
        _artistFailed = true;
      }
    }

    Future<void> loadUsers() async {
      try {
        final p = await api.searchUsers(kw, limit: _pageSize, offset: 0);
        if (!mounted || token != _token) return;
        _users.addAll(p.items);
        _userTotal = p.total > 0 ? p.total : p.items.length;
        _userHasMore = p.hasMore && p.items.isNotEmpty;
      } catch (_) {
        if (!mounted || token != _token) return;
        _userFailed = true;
      }
    }

    await Future.wait([loadTracks(), loadArtists(), loadUsers()]);
    if (!mounted || token != _token) return;
    setState(() => _loading = false);
  }

  Future<void> _loadMoreSongs() async {
    if (_songLoadingMore || !_songHasMore) return;
    final token = _token;
    final api = context.read<MusicSource>();
    setState(() => _songLoadingMore = true);
    try {
      final p = await api.searchTracks(_keyword,
          limit: _pageSize, offset: _songs.length);
      if (!mounted || token != _token) return;
      final seen = _songs.map((e) => e.id).toSet();
      final added = p.items.where((e) => seen.add(e.id)).toList();
      setState(() {
        _songs.addAll(added);
        _songTotal = p.total > 0 ? p.total : _songs.length;
        _songHasMore = p.hasMore && p.items.isNotEmpty && added.isNotEmpty;
      });
    } catch (_) {
      if (mounted && token == _token) {
        setState(() => _songLoadingMore = false);
      }
      return;
    }
    if (mounted && token == _token) {
      setState(() => _songLoadingMore = false);
    }
  }

  Future<void> _loadMoreArtists() async {
    if (_artistLoadingMore || !_artistHasMore) return;
    final token = _token;
    final api = context.read<MusicSource>();
    setState(() => _artistLoadingMore = true);
    try {
      final p = await api.searchArtists(_keyword,
          limit: _pageSize, offset: _artists.length);
      if (!mounted || token != _token) return;
      final seen = _artists.map((e) => e.id).toSet();
      final added = p.items.where((e) => seen.add(e.id)).toList();
      setState(() {
        _artists.addAll(added);
        _artistTotal = p.total > 0 ? p.total : _artists.length;
        _artistHasMore = p.hasMore && p.items.isNotEmpty && added.isNotEmpty;
      });
    } catch (_) {
      if (mounted && token == _token) {
        setState(() => _artistLoadingMore = false);
      }
      return;
    }
    if (mounted && token == _token) {
      setState(() => _artistLoadingMore = false);
    }
  }

  Future<void> _loadMoreUsers() async {
    if (_userLoadingMore || !_userHasMore) return;
    final token = _token;
    final api = context.read<MusicSource>();
    setState(() => _userLoadingMore = true);
    try {
      final p = await api.searchUsers(_keyword,
          limit: _pageSize, offset: _users.length);
      if (!mounted || token != _token) return;
      final seen = _users.map((e) => e.userId).toSet();
      final added = p.items.where((e) => seen.add(e.userId)).toList();
      setState(() {
        _users.addAll(added);
        _userTotal = p.total > 0 ? p.total : _users.length;
        _userHasMore = p.hasMore && p.items.isNotEmpty && added.isNotEmpty;
      });
    } catch (_) {
      if (mounted && token == _token) {
        setState(() => _userLoadingMore = false);
      }
      return;
    }
    if (mounted && token == _token) {
      setState(() => _userLoadingMore = false);
    }
  }

  Future<void> _onRefresh() => _refreshGate.run(() async {
        final kw = _keyword.trim().isNotEmpty
            ? _keyword.trim()
            : _controller.text.trim();
        if (kw.isEmpty) return;
        final token = ++_token;
        final api = context.read<MusicSource>();
        Future<(List<Song>?, int, bool)> fetchSongs() async {
          try {
            final p = await api.searchTracks(kw, limit: _pageSize, offset: 0);
            return (
              p.items,
              p.total > 0 ? p.total : p.items.length,
              p.hasMore && p.items.isNotEmpty,
            );
          } catch (_) {
            return (null, 0, false);
          }
        }

        Future<(List<SourceArtist>?, int, bool)> fetchArtists() async {
          try {
            final p = await api.searchArtists(kw, limit: _pageSize, offset: 0);
            return (
              p.items,
              p.total > 0 ? p.total : p.items.length,
              p.hasMore && p.items.isNotEmpty,
            );
          } catch (_) {
            return (null, 0, false);
          }
        }

        Future<(List<SourceUserInfo>?, int, bool)> fetchUsers() async {
          try {
            final p = await api.searchUsers(kw, limit: _pageSize, offset: 0);
            return (
              p.items,
              p.total > 0 ? p.total : p.items.length,
              p.hasMore && p.items.isNotEmpty,
            );
          } catch (_) {
            return (null, 0, false);
          }
        }

        final results = await Future.wait<Object?>([
          fetchSongs(),
          fetchArtists(),
          fetchUsers(),
        ]);
        if (!mounted || token != _token) return;
        final songRes = results[0] as (List<Song>?, int, bool);
        final artistRes = results[1] as (List<SourceArtist>?, int, bool);
        final userRes = results[2] as (List<SourceUserInfo>?, int, bool);
        final failed = <String>[];
        if (songRes.$1 == null) failed.add('歌曲');
        if (artistRes.$1 == null) failed.add('歌手');
        if (userRes.$1 == null) failed.add('用户');
        if (failed.length == 3) {
          if (mounted) showRefreshFailure(context, '刷新失败：请检查网络后重试');
          return;
        }
        setState(() {
          if (songRes.$1 != null) {
            _songs
              ..clear()
              ..addAll(songRes.$1!);
            _songTotal = songRes.$2;
            _songHasMore = songRes.$3;
            _songFailed = false;
          } else if (_songs.isEmpty) {
            _songFailed = true;
          }
          if (artistRes.$1 != null) {
            _artists
              ..clear()
              ..addAll(artistRes.$1!);
            _artistTotal = artistRes.$2;
            _artistHasMore = artistRes.$3;
            _artistFailed = false;
          } else if (_artists.isEmpty) {
            _artistFailed = true;
          }
          if (userRes.$1 != null) {
            _users
              ..clear()
              ..addAll(userRes.$1!);
            _userTotal = userRes.$2;
            _userHasMore = userRes.$3;
            _userFailed = false;
          } else if (_users.isEmpty) {
            _userFailed = true;
          }
        });
        if (failed.isNotEmpty && mounted) {
          showRefreshFailure(context, '刷新失败：${failed.join('、')}未更新');
        }
      });

  void _clear() {
    _token++;
    _controller.clear();
    setState(() {
      _loading = false;
      _searched = false;
      _keyword = '';
      _category = _SearchCategory.all;
      _resetResults();
    });
  }

  void _switchCategory(_SearchCategory c) {
    if (_category == c) return;
    setState(() => _category = c);
    if (_scroll.hasClients) _scroll.jumpTo(0);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Column(
      children: [
        PageSearchField(
          controller: _controller,
          hintText: '搜索歌曲、歌手',
          onChanged: (_) => setState(() {}),
          onSubmitted: _search,
          suffixIcon: _controller.text.isEmpty
              ? null
              : PageSearchAction(
                  icon: Icons.close_rounded,
                  tooltip: '清除',
                  onPressed: _clear,
                ),
        ),
        if (_searched && !_loading && _hasAnyResult) _categoryBar(scheme),
        Expanded(
          child: RefreshIndicator(
            key: const ValueKey('search-refresh'),
            onRefresh: _onRefresh,
            child: _body(context, scheme),
          ),
        ),
      ],
    );
  }

  Widget _fillScroll(Widget child) => CustomScrollView(
        physics: const AlwaysScrollableScrollPhysics(),
        slivers: [
          SliverFillRemaining(hasScrollBody: false, child: child),
        ],
      );

  Widget _categoryBar(ColorScheme scheme) {
    final items = <(_SearchCategory, String)>[
      (_SearchCategory.all, '综合'),
      (_SearchCategory.songs, _songTotal > 0 ? '歌曲 $_songTotal' : '歌曲'),
      (_SearchCategory.artists, _artistTotal > 0 ? '歌手 $_artistTotal' : '歌手'),
      (_SearchCategory.users, _userTotal > 0 ? '用户 $_userTotal' : '用户'),
    ];
    return SizedBox(
      height: 44,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.fromLTRB(12, 2, 12, 6),
        itemCount: items.length,
        separatorBuilder: (_, __) => const SizedBox(width: 8),
        itemBuilder: (context, i) {
          final (value, label) = items[i];
          final selected = _category == value;
          return ChoiceChip(
            label: Text(label),
            selected: selected,
            showCheckmark: false,
            visualDensity: VisualDensity.compact,
            materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
            labelPadding: const EdgeInsets.symmetric(horizontal: 4),
            labelStyle: TextStyle(
              fontSize: 13,
              fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
              color: selected
                  ? scheme.onSecondaryContainer
                  : scheme.onSurfaceVariant,
            ),
            selectedColor: scheme.secondaryContainer,
            backgroundColor:
                scheme.surfaceContainerHighest.withValues(alpha: 0.6),
            side: BorderSide.none,
            onSelected: (_) => _switchCategory(value),
          );
        },
      ),
    );
  }

  Widget _body(BuildContext context, ColorScheme scheme) {
    if (_loading) {
      return _fillScroll(const Center(child: CircularProgressIndicator()));
    }
    if (!_searched) {
      return _fillScroll(const PageEmptyState(
        icon: Icons.search_rounded,
        title: '搜索歌曲',
        subtitle: '输入歌名、歌手，按回车开始搜索',
      ));
    }
    if (_allFailed) {
      return _fillScroll(PageEmptyState(
        icon: Icons.cloud_off_rounded,
        title: '搜索失败',
        subtitle: '请检查网络后重试',
        actions: [
          FilledButton.icon(
            onPressed: () => _search(_keyword),
            icon: const Icon(Icons.refresh_rounded, size: 18),
            label: const Text('重试'),
          ),
        ],
      ));
    }
    if (!_hasAnyResult) {
      if (_songFailed) {
        return _fillScroll(PageEmptyState(
          icon: Icons.cloud_off_rounded,
          title: '搜索失败',
          subtitle: '歌曲结果加载失败，请重试',
          actions: [
            FilledButton.icon(
              onPressed: () => _search(_keyword),
              icon: const Icon(Icons.refresh_rounded, size: 18),
              label: const Text('重试'),
            ),
          ],
        ));
      }
      return _fillScroll(const PageEmptyState(
        icon: Icons.search_off_rounded,
        title: '没有找到相关歌曲',
        subtitle: '换个关键词再试试',
      ));
    }
    switch (_category) {
      case _SearchCategory.all:
        return _buildAll(context, scheme);
      case _SearchCategory.songs:
        return _buildSongs(context, scheme);
      case _SearchCategory.artists:
        return _buildArtists(context, scheme);
      case _SearchCategory.users:
        return _buildUsers(context, scheme);
    }
  }

  Widget _buildAll(BuildContext context, ColorScheme scheme) {
    final children = <Widget>[];
    if (_artists.isNotEmpty) {
      children.add(_sectionHeader(
        context,
        '歌手',
        _artistTotal,
        onAll: _artistTotal > _artists.length
            ? () => _switchCategory(_SearchCategory.artists)
            : null,
      ));
      final previewArtists = _artists.take(3).toList();
      if (AppDensity.of(context).isDesktop) {
        children.add(_resultGrid(
          context,
          key: const ValueKey('search-all-artists-desktop-grid'),
          itemCount: previewArtists.length,
          itemBuilder: (context, i) => _artistTile(context, previewArtists[i]),
        ));
      } else {
        children.addAll(previewArtists.map((a) => _artistTile(context, a)));
      }
      if (_artists.length > 3) {
        children.add(_moreRow(
          '查看全部 $_artistTotal 位歌手',
          () => _switchCategory(_SearchCategory.artists),
        ));
      }
    }
    if (_users.isNotEmpty) {
      children.add(_sectionHeader(
        context,
        '用户',
        _userTotal,
        onAll: _userTotal > _users.length
            ? () => _switchCategory(_SearchCategory.users)
            : null,
      ));
      final previewUsers = _users.take(3).toList();
      if (AppDensity.of(context).isDesktop) {
        children.add(_resultGrid(
          context,
          key: const ValueKey('search-all-users-desktop-grid'),
          itemCount: previewUsers.length,
          itemBuilder: (context, i) => _userTile(context, previewUsers[i]),
        ));
      } else {
        children.addAll(previewUsers.map((u) => _userTile(context, u)));
      }
      if (_users.length > 3) {
        children.add(_moreRow(
          '查看全部 $_userTotal 位用户',
          () => _switchCategory(_SearchCategory.users),
        ));
      }
    }
    if (_songs.isNotEmpty) {
      children.add(_sectionHeader(context, '歌曲', _songTotal));
      for (var i = 0; i < _songs.length; i++) {
        children.add(_songTile(context, _songs[i], i));
      }
      children.add(_footer(
        loadingMore: _songLoadingMore,
        hasMore: _songHasMore,
        onLoadMore: _loadMoreSongs,
      ));
    } else if (_artists.isNotEmpty || _users.isNotEmpty) {
      children.add(_sectionHeader(context, '歌曲', 0));
      children.add(Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
        child: Row(
          children: [
            Expanded(
              child: Text(
                _songFailed ? '歌曲搜索失败，请重试' : '没有找到相关歌曲',
                style: TextStyle(fontSize: 13, color: scheme.onSurfaceVariant),
              ),
            ),
            if (_songFailed)
              TextButton(
                onPressed: () => _search(_keyword),
                child: const Text('重试'),
              ),
          ],
        ),
      ));
    }
    return ListView(
      controller: _scroll,
      physics: const AlwaysScrollableScrollPhysics(),
      padding: EdgeInsets.fromLTRB(AppDensity.of(context).isDesktop ? AppDensity.of(context).pageGutter : 8, 2, AppDensity.of(context).isDesktop ? AppDensity.of(context).pageGutter : 8, homeScrollBottom(context, 24)),
      children: children,
    );
  }

  Widget _buildSongs(BuildContext context, ColorScheme scheme) {
    if (_songs.isEmpty) {
      return _fillScroll(PageEmptyState(
        icon: _songFailed ? Icons.cloud_off_rounded : Icons.search_off_rounded,
        title: _songFailed ? '歌曲搜索失败' : '没有找到相关歌曲',
        subtitle: _songFailed ? '请检查网络后重试' : '换个关键词再试试',
        actions: _songFailed
            ? [
                FilledButton.icon(
                  onPressed: () => _search(_keyword),
                  icon: const Icon(Icons.refresh_rounded, size: 18),
                  label: const Text('重试'),
                ),
              ]
            : const [],
      ));
    }
    return ListView.builder(
      controller: _scroll,
      physics: const AlwaysScrollableScrollPhysics(),
      padding: EdgeInsets.fromLTRB(AppDensity.of(context).isDesktop ? AppDensity.of(context).pageGutter : 8, 2, AppDensity.of(context).isDesktop ? AppDensity.of(context).pageGutter : 8, homeScrollBottom(context, 24)),
      itemCount: _songs.length + 1,
      itemBuilder: (context, i) {
        if (i == _songs.length) {
          return _footer(
            loadingMore: _songLoadingMore,
            hasMore: _songHasMore,
            onLoadMore: _loadMoreSongs,
          );
        }
        return _songTile(context, _songs[i], i);
      },
    );
  }

  Widget _buildArtists(BuildContext context, ColorScheme scheme) {
    if (_artists.isEmpty) {
      return _fillScroll(PageEmptyState(
        icon:
            _artistFailed ? Icons.cloud_off_rounded : Icons.search_off_rounded,
        title: _artistFailed ? '歌手搜索失败' : '没有找到相关歌手',
        subtitle: _artistFailed ? '请检查网络后重试' : '换个关键词再试试',
        actions: _artistFailed
            ? [
                FilledButton.icon(
                  onPressed: () => _search(_keyword),
                  icon: const Icon(Icons.refresh_rounded, size: 18),
                  label: const Text('重试'),
                ),
              ]
            : const [],
      ));
    }
    return LayoutBuilder(builder: (context, constraints) {
      final density = AppDensity.of(context);
      if (!density.isDesktop) {
        return ListView.builder(
          controller: _scroll,
          physics: const AlwaysScrollableScrollPhysics(),
          padding:
              EdgeInsets.fromLTRB(8, 2, 8, homeScrollBottom(context, 24)),
          itemCount: _artists.length + 1,
          itemBuilder: (context, i) {
            if (i == _artists.length) {
              return _footer(
                loadingMore: _artistLoadingMore,
                hasMore: _artistHasMore,
                onLoadMore: _loadMoreArtists,
              );
            }
            return _artistTile(context, _artists[i]);
          },
        );
      }
      final columns = adaptiveGridColumns(constraints.maxWidth,
          isDesktop: true, minTileWidth: 210);
      return CustomScrollView(
        controller: _scroll,
        physics: const AlwaysScrollableScrollPhysics(),
        slivers: [
          SliverPadding(
            padding: EdgeInsets.fromLTRB(density.pageGutter, 12,
                density.pageGutter, 8),
            sliver: SliverGrid(
              key: const ValueKey('search-artists-desktop-grid'),
              gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: columns,
                crossAxisSpacing: density.gridGap,
                mainAxisSpacing: density.gridGap,
                mainAxisExtent: 78,
              ),
              delegate: SliverChildBuilderDelegate(
                (context, i) => _artistTile(context, _artists[i]),
                childCount: _artists.length,
              ),
            ),
          ),
          SliverToBoxAdapter(
            child: _footer(
              loadingMore: _artistLoadingMore,
              hasMore: _artistHasMore,
              onLoadMore: _loadMoreArtists,
            ),
          ),
          SliverToBoxAdapter(
            child: SizedBox(height: homeScrollBottom(context, 24)),
          ),
        ],
      );
    });
  }

  Widget _buildUsers(BuildContext context, ColorScheme scheme) {
    if (_users.isEmpty) {
      return _fillScroll(PageEmptyState(
        icon: _userFailed ? Icons.cloud_off_rounded : Icons.search_off_rounded,
        title: _userFailed ? '用户搜索失败' : '没有找到相关用户',
        subtitle: _userFailed ? '请检查网络后重试' : '换个关键词再试试',
        actions: _userFailed
            ? [
                FilledButton.icon(
                  onPressed: () => _search(_keyword),
                  icon: const Icon(Icons.refresh_rounded, size: 18),
                  label: const Text('重试'),
                ),
              ]
            : const [],
      ));
    }
    return LayoutBuilder(builder: (context, constraints) {
      final density = AppDensity.of(context);
      if (!density.isDesktop) {
        return ListView.builder(
          controller: _scroll,
          physics: const AlwaysScrollableScrollPhysics(),
          padding:
              EdgeInsets.fromLTRB(8, 2, 8, homeScrollBottom(context, 24)),
          itemCount: _users.length + 1,
          itemBuilder: (context, i) {
            if (i == _users.length) {
              return _footer(
                loadingMore: _userLoadingMore,
                hasMore: _userHasMore,
                onLoadMore: _loadMoreUsers,
              );
            }
            return _userTile(context, _users[i]);
          },
        );
      }
      final columns = adaptiveGridColumns(constraints.maxWidth,
          isDesktop: true, minTileWidth: 210);
      return CustomScrollView(
        controller: _scroll,
        physics: const AlwaysScrollableScrollPhysics(),
        slivers: [
          SliverPadding(
            padding: EdgeInsets.fromLTRB(density.pageGutter, 12,
                density.pageGutter, 8),
            sliver: SliverGrid(
              key: const ValueKey('search-users-desktop-grid'),
              gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: columns,
                crossAxisSpacing: density.gridGap,
                mainAxisSpacing: density.gridGap,
                mainAxisExtent: 78,
              ),
              delegate: SliverChildBuilderDelegate(
                (context, i) => _userTile(context, _users[i]),
                childCount: _users.length,
              ),
            ),
          ),
          SliverToBoxAdapter(
            child: _footer(
              loadingMore: _userLoadingMore,
              hasMore: _userHasMore,
              onLoadMore: _loadMoreUsers,
            ),
          ),
          SliverToBoxAdapter(
            child: SizedBox(height: homeScrollBottom(context, 24)),
          ),
        ],
      );
    });
  }

  /// 桌面端歌手/用户结果：按可用宽度切成 2–4 列网格；手机端保持原有单列列表。
  Widget _resultGrid(
    BuildContext context, {
    required Key key,
    required int itemCount,
    required IndexedWidgetBuilder itemBuilder,
  }) {
    final density = AppDensity.of(context);
    final columns = adaptiveGridColumns(MediaQuery.sizeOf(context).width,
        isDesktop: true, minTileWidth: 210);
    return GridView.builder(
      key: key,
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      padding: EdgeInsets.zero,
      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: columns,
        crossAxisSpacing: density.gridGap,
        mainAxisSpacing: density.gridGap,
        mainAxisExtent: 78,
      ),
      itemCount: itemCount,
      itemBuilder: itemBuilder,
    );
  }
  Widget _sectionHeader(BuildContext context, String title, int total,
      {VoidCallback? onAll}) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(10, 12, 6, 4),
      child: Row(
        children: [
          Text(
            title,
            style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w800),
          ),
          if (total > 0) ...[
            const SizedBox(width: 6),
            Text(
              '$total',
              style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
            ),
          ],
          const Spacer(),
          if (onAll != null)
            TextButton(
              onPressed: onAll,
              style: TextButton.styleFrom(
                visualDensity: VisualDensity.compact,
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                padding: const EdgeInsets.symmetric(horizontal: 8),
                textStyle: const TextStyle(fontSize: 12.5),
              ),
              child: const Text('查看全部'),
            ),
        ],
      ),
    );
  }

  Widget _moreRow(String text, VoidCallback onTap) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8),
      child: Align(
        alignment: Alignment.centerLeft,
        child: TextButton.icon(
          onPressed: onTap,
          icon: const Icon(Icons.chevron_right_rounded, size: 18),
          label: Text(text),
          style: TextButton.styleFrom(
            visualDensity: VisualDensity.compact,
            textStyle: const TextStyle(fontSize: 12.5),
          ),
        ),
      ),
    );
  }

  Widget _footer({
    required bool loadingMore,
    required bool hasMore,
    required VoidCallback onLoadMore,
  }) {
    if (loadingMore) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 16),
        child: Center(
          child: SizedBox(
            width: 20,
            height: 20,
            child: CircularProgressIndicator(strokeWidth: 2.2),
          ),
        ),
      );
    }
    if (!hasMore) {
      return const SizedBox(height: 8);
    }
    return Center(
      child: TextButton.icon(
        onPressed: onLoadMore,
        icon: const Icon(Icons.expand_more_rounded, size: 18),
        label: const Text('加载更多'),
      ),
    );
  }

  Widget _songTile(BuildContext context, Song song, int i) {
    final scheme = Theme.of(context).colorScheme;
    final source = context.read<MusicSource>();
    final canPlaylist = source.supports('auth') && source.canWritePlaylists;
    final artist = song.artistText;
    return ListTile(
      dense: true,
      contentPadding: const EdgeInsets.symmetric(horizontal: 12),
      leading: ClipRRect(
        borderRadius: BorderRadius.circular(10),
        child: sourceImage(
          song.coverUrl,
          width: 44,
          height: 44,
          fit: BoxFit.cover,
        ),
      ),
      title: SongTitle(
        song: song,
        style: const TextStyle(fontWeight: FontWeight.w500),
      ),
      subtitle: artist.isEmpty
          ? null
          : Text(
              artist,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 13, color: scheme.onSurfaceVariant),
            ),
      trailing: canPlaylist
          ? Tooltip(
              message: '添加到歌单',
              child: InkResponse(
                onTap:
                    TouchFeedback.onTap(() => showAddToPlaylist(context, song)),
                radius: 20,
                child: Padding(
                  padding: const EdgeInsets.all(8),
                  child: Icon(Icons.playlist_add_rounded,
                      size: 20, color: scheme.onSurfaceVariant),
                ),
              ),
            )
          : null,
      onTap: TouchFeedback.onTap(
          () => context.read<PlayerController>().playQueue(_songs, i)),
    );
  }

  Widget _artistTile(BuildContext context, SourceArtist artist) {
    final scheme = Theme.of(context).colorScheme;
    final source = context.read<MusicSource>();
    final meta = <String>[
      if (artist.albumCount > 0) '${artist.albumCount} 张专辑',
      if (artist.mvCount > 0) '${artist.mvCount} 个 MV',
    ].join(' | ');
    return ListTile(
      dense: true,
      contentPadding: const EdgeInsets.symmetric(horizontal: 12),
      leading: ClipOval(
        child: sourceImage(
          artist.avatarUrl,
          width: 44,
          height: 44,
          fit: BoxFit.cover,
          errorBuilder: (_, __, ___) => Container(
            width: 44,
            height: 44,
            color: scheme.surfaceContainerHighest,
            alignment: Alignment.center,
            child: Icon(Icons.person_rounded,
                size: 24, color: scheme.onSurfaceVariant),
          ),
        ),
      ),
      title: Text(
        artist.name,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: const TextStyle(fontWeight: FontWeight.w600),
      ),
      subtitle: Text(
        meta.isEmpty ? '歌手' : meta,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(fontSize: 12.5, color: scheme.onSurfaceVariant),
      ),
      trailing: Icon(Icons.chevron_right_rounded,
          size: 20, color: scheme.onSurfaceVariant),
      onTap: TouchFeedback.onTap(() => Navigator.of(context).push(
            MaterialPageRoute<void>(
              builder: (_) => Provider<MusicSource>.value(
                value: source,
                child: ArtistPage(artistId: artist.id, artistName: artist.name),
              ),
            ),
          )),
    );
  }

  Widget _userTile(BuildContext context, SourceUserInfo user) {
    final scheme = Theme.of(context).colorScheme;
    final sub = user.signature.trim().isNotEmpty
        ? user.signature.trim()
        : '用户 ID ${user.userId}';
    return ListTile(
      dense: true,
      contentPadding: const EdgeInsets.symmetric(horizontal: 12),
      leading: ClipOval(
        child: sourceImage(
          user.avatarUrl,
          width: 44,
          height: 44,
          fit: BoxFit.cover,
          errorBuilder: (_, __, ___) => Container(
            width: 44,
            height: 44,
            color: scheme.surfaceContainerHighest,
            alignment: Alignment.center,
            child: Icon(Icons.person_rounded,
                size: 24, color: scheme.onSurfaceVariant),
          ),
        ),
      ),
      title: Text(
        user.nickname.isEmpty ? '用户 ${user.userId}' : user.nickname,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: const TextStyle(fontWeight: FontWeight.w600),
      ),
      subtitle: Text(
        sub,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(fontSize: 12.5, color: scheme.onSurfaceVariant),
      ),
      trailing: Icon(Icons.chevron_right_rounded,
          size: 20, color: scheme.onSurfaceVariant),
      onTap: () => showUserInfo(
        context,
        userId: user.userId,
        nickname: user.nickname,
        avatarUrl: user.avatarUrl,
      ),
    );
  }
}
