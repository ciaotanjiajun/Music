import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import 'source_image.dart';
import '../framework/source/music_source.dart';
import '../models/models.dart';
import '../state/auth_controller.dart';
import '../state/player_controller.dart';
import 'auth_route.dart';
import 'adaptive.dart';
import 'online_entity_menus.dart';
import 'song_sheets.dart';
import 'page_chrome.dart';
import 'playlist_detail_page.dart';
import 'pull_refresh.dart';
import 'theme.dart' show AppCurve, AppMotion;
import 'touch_feedback.dart';

/// 播客 / 听书页：
/// 「播客」= 在线源推荐节目（可直接播放）；「听书」= 搜索有声书 / 电台节目；
/// 「我的播客」= 当前登录账号订阅的播客（官方播客页的订阅入口）；
/// 「我的听书」= 当前登录账号最近听过的声音 / 有声书。
///
/// 2026-12-19：各二级页都保活（AutomaticKeepAliveClientMixin），来回横滑
/// 不再反复清空重建、每次重新请求；听书页的搜索框放进滚动内容顶部，随列表
/// 一起滚走，不再悬浮压着列表第一张卡片、露出半截行。
class PodcastsPage extends StatefulWidget {
  const PodcastsPage({super.key, this.nestedTabs});

  final NestedTabHandle? nestedTabs;

  @override
  State<PodcastsPage> createState() => _PodcastsPageState();
}

class _PodcastsPageState extends State<PodcastsPage>
    with SingleTickerProviderStateMixin, RefreshScopeBinding<PodcastsPage> {
  late final TabController _tab = TabController(
    length: 4,
    vsync: this,
    animationDuration: AppMotion.tab,
  );
  final List<RefreshSlot> _subSlots = List.generate(4, (_) => RefreshSlot());

  void _selectTab(int i) {
    if (i < 0 || i >= _tab.length || i == _tab.index) return;
    _tab.animateTo(
      i,
      duration: AppMotion.tab,
      curve: AppCurve.decelerate,
    );
  }

  @override
  Future<void> onPullRefresh() =>
      _subSlots[_tab.index.clamp(0, _subSlots.length - 1)].trigger();

  @override
  void initState() {
    super.initState();
    widget.nestedTabs?.attach(_tab);
  }

  @override
  void dispose() {
    widget.nestedTabs?.detach(_tab);
    _tab.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // 二级分段与歌单页同一套 chips：比插件页顶部的一级分段小一号。
        Padding(
          padding: EdgeInsets.fromLTRB(
              AppDensity.of(context).isDesktop
                  ? AppDensity.of(context).pageGutter
                  : kPageGutter,
              16,
              AppDensity.of(context).isDesktop
                  ? AppDensity.of(context).pageGutter
                  : kPageGutter,
              8),
          child: AnimatedBuilder(
            animation: _tab,
            builder: (context, _) => PageSubTabs(
              labels: const ['播客', '听书', '我的播客', '我的听书'],
              selected: _tab.index,
              onSelected: _selectTab,
            ),
          ),
        ),
        Expanded(
          child: TabBarView(
            controller: _tab,
            children: [
              RefreshScope(slot: _subSlots[0], child: const _DjTab()),
              RefreshScope(slot: _subSlots[1], child: const _AudiobookTab()),
              RefreshScope(slot: _subSlots[2], child: const _MyPodcastsTab()),
              RefreshScope(
                  slot: _subSlots[3],
                  child: _MyBooksTab(onBrowse: () => _selectTab(1))),
            ],
          ),
        ),
      ],
    );
  }
}

// ---------------------------------------------------------------- 播客

class _DjTab extends StatefulWidget {
  const _DjTab();

  @override
  State<_DjTab> createState() => _DjTabState();
}

class _DjTabState extends State<_DjTab>
    with AutomaticKeepAliveClientMixin, RefreshScopeBinding<_DjTab> {
  List<SourcePodcastEpisode> _items = [];
  bool _loading = true;
  String? _error;
  final _refreshGate = RefreshGate();

  @override
  bool get wantKeepAlive => true;

  @override
  Future<void> onPullRefresh() => _onRefresh();

  Future<void> _onRefresh() => _refreshGate.run(() async {
        final api = context.read<MusicSource>();
        try {
          final list = await api.recommendPodcasts(limit: 20);
          if (!mounted) return;
          setState(() {
            _items = list;
            _error = null;
          });
        } catch (e) {
          if (mounted) showRefreshFailure(context, '刷新失败：$e');
        }
      });

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    if (_items.isEmpty) {
      setState(() {
        _loading = true;
        _error = null;
      });
    } else {
      setState(() => _error = null);
    }
    try {
      final list =
          await context.read<MusicSource>().recommendPodcasts(limit: 20);
      if (mounted) setState(() => _items = list);
    } catch (e) {
      if (mounted && _items.isEmpty) setState(() => _error = '播客加载失败：$e');
    }
    if (mounted) setState(() => _loading = false);
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    if (_loading && _items.isEmpty) {
      return RefreshableStateView(
        refreshKey: const ValueKey('podcasts-tab-refresh'),
        onRefresh: _onRefresh,
        child: _PodcastSkeleton(
          padding:
              EdgeInsets.fromLTRB(16, 12, 16, homeScrollBottom(context, 24)),
        ),
      );
    }
    if (_error != null && _items.isEmpty) {
      return RefreshableStateView(
        refreshKey: const ValueKey('podcasts-tab-refresh'),
        onRefresh: _onRefresh,
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(_error!, textAlign: TextAlign.center),
              const SizedBox(height: 12),
              FilledButton(onPressed: _load, child: const Text('重试')),
            ],
          ),
        ),
      );
    }
    if (_items.isEmpty) {
      return RefreshIndicator(
        key: const ValueKey('podcasts-tab-refresh'),
        onRefresh: _onRefresh,
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.symmetric(vertical: 64, horizontal: 24),
          children: const [
            Center(
              child: Text(
                '暂无推荐播客',
                style: TextStyle(fontWeight: FontWeight.w600),
              ),
            ),
          ],
        ),
      );
    }
    return RefreshIndicator(
      key: const ValueKey('podcasts-tab-refresh'),
      onRefresh: _onRefresh,
      child: _adaptivePodcastList(
        context: context,
        desktopGridKey: const ValueKey('podcasts-desktop-grid'),
        itemCount: _items.length,
        itemBuilder: (context, i) {
          final ep = _items[i];
          final song = ep.song;
          final showName = ep.showName;
          final card = Card(
            child: ListTile(
              contentPadding:
                  const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
              leading: ClipRRect(
                borderRadius: BorderRadius.circular(12),
                child: sourceImage(song.coverUrl,
                    width: 64,
                    height: 64,
                    fit: BoxFit.cover,
                    errorBuilder: (_, __, ___) =>
                        const Icon(Icons.podcasts_rounded, size: 36)),
              ),
              title:
                  Text(song.name, maxLines: 1, overflow: TextOverflow.ellipsis),
              subtitle: Text(
                '${showName.isEmpty ? '播客' : showName}'
                '${song.durationMs > 0 ? ' | ${_min(song.durationMs)} 分钟' : ''}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              trailing: IconButton(
                tooltip: '该播客的更多节目',
                icon: const Icon(Icons.queue_music_rounded),
                onPressed: () => _openRadio(
                    ep.showId, showName.isEmpty ? song.name : showName),
              ),
              onTap: () =>
                  context.read<PlayerController>().playQueue([song], 0),
            ),
          );
          return onlineSongContextMenuRegion(
            context: context,
            song: song,
            child: card,
          );
        },
      ),
    );
  }

  String _min(int ms) => (ms / 60000).toStringAsFixed(1);

  Future<void> _openRadio(int showId, String title) =>
      loadAndShowEpisodes(context, showId: showId, title: title, asc: true);
}

/// 拉取节目单后弹出底部面板；失败时打开明确的错误 + 重试面板，绝不把网络
/// 异常伪装成「暂无节目」的空态。
Future<void> loadAndShowEpisodes(
  BuildContext context, {
  required int showId,
  required String title,
  bool asc = true,
}) async {
  if (showId == 0) return;
  final api = context.read<MusicSource>();
  try {
    final episodes = await api.podcastEpisodes(showId,
        limit: 50, offset: 0, asc: asc, showName: title);
    if (!context.mounted) return;
    showEpisodesSheet(context, title, episodes);
  } catch (e) {
    if (!context.mounted) return;
    showEpisodesSheet(context, title, const [],
        error: '节目加载失败：$e',
        onRetry: () => loadAndShowEpisodes(context,
            showId: showId, title: title, asc: asc));
  }
}

/// 节目单底部弹层（播客页 / 听书页共用）。
void showEpisodesSheet(
  BuildContext context,
  String title,
  List<SourcePodcastEpisode> episodes, {
  String? error,
  VoidCallback? onRetry,
}) {
  showAdaptiveSheet<void>(
    context: context,
    desktopScrollable: false,
    builder: (ctx) => SafeArea(
      child: SizedBox(
        height: 480,
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.all(16),
              child: Text(title,
                  style: const TextStyle(
                      fontSize: 16, fontWeight: FontWeight.w700)),
            ),
            Expanded(
              child: error != null
                  ? Center(
                      child: Padding(
                        padding: const EdgeInsets.all(24),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(Icons.cloud_off_rounded,
                                size: 42,
                                color: Theme.of(ctx).colorScheme.error),
                            const SizedBox(height: 12),
                            Text(error, textAlign: TextAlign.center),
                            if (onRetry != null) ...[
                              const SizedBox(height: 14),
                              FilledButton(
                                onPressed: () {
                                  Navigator.pop(ctx);
                                  onRetry();
                                },
                                child: const Text('重试'),
                              ),
                            ],
                          ],
                        ),
                      ),
                    )
                  : episodes.isEmpty
                      ? const Center(child: Text('暂无节目'))
                      : ListView.builder(
                          itemCount: episodes.length,
                          itemBuilder: (ctx2, i) {
                            final song = episodes[i].song;
                            final tile = ListTile(
                              dense: true,
                              leading:
                                  const Icon(Icons.play_circle_outline_rounded),
                              title: Text(song.name,
                                  maxLines: 1, overflow: TextOverflow.ellipsis),
                              subtitle: Text(
                                  '${song.durationMs / 60000}'
                                      .replaceAll(RegExp(r'\.0$'), ''),
                                  maxLines: 1),
                              onTap: () {
                                Navigator.pop(ctx);
                                ctx
                                    .read<PlayerController>()
                                    .playQueue([song], 0);
                              },
                            );
                            return onlineSongContextMenuRegion(
                              context: ctx2,
                              song: song,
                              child: tile,
                            );
                          },
                        ),
            ),
          ],
        ),
      ),
    ),
  );
}

// ---------------------------------------------------------------- 听书

class _AudiobookTab extends StatefulWidget {
  const _AudiobookTab();

  @override
  State<_AudiobookTab> createState() => _AudiobookTabState();
}

class _AudiobookTabState extends State<_AudiobookTab>
    with AutomaticKeepAliveClientMixin, RefreshScopeBinding<_AudiobookTab> {
  final _controller = TextEditingController(text: '有声书');
  List<Playlist> _playlists = [];
  List<SourcePodcastShow> _radios = [];
  bool _loading = true;
  bool _hasSearched = false;
  String? _error;
  final _refreshGate = RefreshGate();

  @override
  bool get wantKeepAlive => true;

  @override
  Future<void> onPullRefresh() => _onRefresh();

  Future<void> _onRefresh() => _refreshGate.run(() async {
        final kw = _controller.text.trim();
        if (kw.isEmpty) return;
        final api = context.read<MusicSource>();
        try {
          final results = await Future.wait<Object>([
            api.searchPlaylists(kw, limit: 30),
            api.searchPodcastShows(kw, limit: 15),
          ]);
          if (!mounted) return;
          setState(() {
            _playlists = (results[0] as SourcePage<Playlist>).items;
            _radios = (results[1] as SourcePage<SourcePodcastShow>).items;
            _error = null;
            _hasSearched = true;
          });
        } catch (e) {
          if (mounted) showRefreshFailure(context, '刷新失败：$e');
        }
      });

  @override
  void initState() {
    super.initState();
    _search();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _search() async {
    final kw = _controller.text.trim();
    if (kw.isEmpty) {
      setState(() {
        _playlists = [];
        _radios = [];
        _error = null;
        _loading = false;
        _hasSearched = true;
      });
      return;
    }
    setState(() {
      _loading = true;
      _error = null;
    });
    final api = context.read<MusicSource>();
    try {
      // 两路并发，少等一个串行 RTT。
      final results = await Future.wait<Object>([
        api.searchPlaylists(kw, limit: 30),
        api.searchPodcastShows(kw, limit: 15),
      ]);
      if (!mounted) return;
      _playlists = (results[0] as SourcePage<Playlist>).items;
      _radios = (results[1] as SourcePage<SourcePodcastShow>).items;
    } catch (e) {
      if (mounted) _error = '搜索失败：$e';
    }
    if (!mounted) return;
    setState(() {
      _loading = false;
      _hasSearched = true;
    });
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final initialLoading = _loading && !_hasSearched;
    final bottomPad = homeScrollBottom(context, 24);
    final hasResult = _playlists.isNotEmpty || _radios.isNotEmpty;
    return RefreshIndicator(
      key: const ValueKey('podcasts-audiobook-refresh'),
      onRefresh: _onRefresh,
      child: CustomScrollView(
        physics: const AlwaysScrollableScrollPhysics(),
        slivers: [
          // 搜索框作为滚动内容的一部分：往下刷结果时随列表滚走，
          // 不再固定悬浮在列表上方压出半截卡片。
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
              child: TextField(
                controller: _controller,
                textInputAction: TextInputAction.search,
                onSubmitted: (_) => _search(),
                decoration: InputDecoration(
                  hintText: '搜有声书、评书、广播剧…',
                  prefixIcon: const Icon(Icons.search_rounded),
                  suffixIcon: IconButton(
                      icon: const Icon(Icons.arrow_forward_rounded),
                      onPressed: _search),
                ),
              ),
            ),
          ),
          if (_loading && _hasSearched)
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 2, 16, 2),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(999),
                  child: const LinearProgressIndicator(minHeight: 2),
                ),
              ),
            ),
          if (initialLoading)
            SliverToBoxAdapter(
              child: _PodcastSkeleton(
                padding: EdgeInsets.fromLTRB(16, 8, 16, bottomPad),
                count: 4,
              ),
            )
          else if (_error != null && !hasResult)
            SliverFillRemaining(
              hasScrollBody: false,
              child: Center(
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(_error!, textAlign: TextAlign.center),
                      const SizedBox(height: 12),
                      FilledButton(onPressed: _search, child: const Text('重试')),
                    ],
                  ),
                ),
              ),
            )
          else if (!hasResult)
            SliverFillRemaining(
              hasScrollBody: false,
              child: const Center(
                child: Padding(
                  padding: EdgeInsets.all(32),
                  child: Text('没有找到相关内容，换个关键词试试'),
                ),
              ),
            )
          else if (AppDensity.of(context).isDesktop)
            SliverPadding(
              padding: EdgeInsets.fromLTRB(
                  AppDensity.of(context).pageGutter, 8,
                  AppDensity.of(context).pageGutter, bottomPad),
              sliver: SliverList(
                delegate: SliverChildListDelegate([
                  if (_playlists.isNotEmpty) ...[
                    const _SectionTitle('有声书 / 歌单'),
                    _resultGrid(
                      context,
                      key: const ValueKey('audiobooks-playlists-desktop-grid'),
                      itemCount: _playlists.length,
                      itemBuilder: (context, i) => _playlistTile(_playlists[i]),
                    ),
                  ],
                  if (_radios.isNotEmpty) ...[
                    if (_playlists.isNotEmpty) const SizedBox(height: 12),
                    const _SectionTitle('电台 / 播客'),
                    _resultGrid(
                      context,
                      key: const ValueKey('audiobooks-radios-desktop-grid'),
                      itemCount: _radios.length,
                      itemBuilder: (context, i) => _radioTile(_radios[i]),
                    ),
                  ],
                ]),
              ),
            )
          else
            SliverPadding(
              padding: EdgeInsets.fromLTRB(16, 8, 16, bottomPad),
              sliver: SliverList(
                delegate: SliverChildListDelegate([
                  if (_playlists.isNotEmpty) ...[
                    const _SectionTitle('有声书 / 歌单'),
                    for (final p in _playlists) _playlistTile(p),
                  ],
                  if (_radios.isNotEmpty) ...[
                    if (_playlists.isNotEmpty) const SizedBox(height: 12),
                    const _SectionTitle('电台 / 播客'),
                    for (final r in _radios) _radioTile(r),
                  ],
                ]),
              ),
            ),
        ],
      ),
    );
  }

  Widget _resultGrid(
    BuildContext context, {
    required Key key,
    required int itemCount,
    required IndexedWidgetBuilder itemBuilder,
  }) {
    final density = AppDensity.of(context);
    final columns = adaptiveGridColumns(MediaQuery.sizeOf(context).width,
        isDesktop: true, minTileWidth: 230);
    return GridView.builder(
      key: key,
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      padding: EdgeInsets.zero,
      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: columns,
        crossAxisSpacing: density.gridGap,
        mainAxisSpacing: density.gridGap,
        mainAxisExtent: 94,
      ),
      itemCount: itemCount,
      itemBuilder: itemBuilder,
    );
  }
  Widget _playlistTile(Playlist p) {
    final tile = Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Card(
        child: ListTile(
          leading: ClipRRect(
            borderRadius: BorderRadius.circular(12),
            child: sourceImage(p.coverUrl,
                width: 56,
                height: 56,
                fit: BoxFit.cover,
                errorBuilder: (_, __, ___) =>
                    const Icon(Icons.menu_book_rounded, size: 32)),
          ),
          title: Text(p.name, maxLines: 1, overflow: TextOverflow.ellipsis),
          subtitle: Text('${p.trackCount} 首 | ${p.creatorName}',
              maxLines: 1, overflow: TextOverflow.ellipsis),
          trailing: const Icon(Icons.chevron_right_rounded),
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
        ),
      ),
    );
    return AdaptiveContextMenuRegion(
      menuBuilder: (_) => onlinePlaylistContextMenuItems(
        context,
        p,
        source: context.read<MusicSource>(),
      ),
      child: tile,
    );
  }

  Widget _radioTile(SourcePodcastShow r) {
    final tile = Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Card(
        child: ListTile(
          leading: ClipRRect(
            borderRadius: BorderRadius.circular(12),
            child: sourceImage(r.coverUrl,
                width: 56,
                height: 56,
                fit: BoxFit.cover,
                errorBuilder: (_, __, ___) =>
                    const Icon(Icons.podcasts_rounded, size: 32)),
          ),
          title: Text(r.name, maxLines: 1, overflow: TextOverflow.ellipsis),
          subtitle:
              Text(r.description, maxLines: 1, overflow: TextOverflow.ellipsis),
          trailing: const Icon(Icons.chevron_right_rounded),
          onTap: () => _openRadio(r.id, r.name),
        ),
      ),
    );
    return AdaptiveContextMenuRegion(
      menuBuilder: (_) => onlinePodcastContextMenuItems(
        context,
        r,
        source: context.read<MusicSource>(),
        onOpen: () => _openRadio(r.id, r.name),
      ),
      child: tile,
    );
  }

  Future<void> _openRadio(int showId, String title) =>
      loadAndShowEpisodes(context, showId: showId, title: title, asc: true);
}

/// 播客/听书卡片列表：手机沿用单列列表；桌面按可用宽度切成 2–4 列网格。
Widget _adaptivePodcastList({
  required BuildContext context,
  required Key desktopGridKey,
  required int itemCount,
  required IndexedWidgetBuilder itemBuilder,
}) {
  return LayoutBuilder(
    builder: (context, constraints) {
      final density = AppDensity.of(context);
      if (!density.isDesktop) {
        return ListView.separated(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: EdgeInsets.fromLTRB(
              16, 12, 16, homeScrollBottom(context, 24)),
          itemCount: itemCount,
          separatorBuilder: (_, __) => const SizedBox(height: 6),
          itemBuilder: itemBuilder,
        );
      }
      final columns = adaptiveGridColumns(constraints.maxWidth,
          isDesktop: true, minTileWidth: 230);
      return GridView.builder(
        key: desktopGridKey,
        physics: const AlwaysScrollableScrollPhysics(),
        padding: EdgeInsets.fromLTRB(density.pageGutter, 12, density.pageGutter,
            homeScrollBottom(context, 24)),
        gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
          crossAxisCount: columns,
          crossAxisSpacing: density.gridGap,
          mainAxisSpacing: density.gridGap,
          mainAxisExtent: 94,
        ),
        itemCount: itemCount,
        itemBuilder: itemBuilder,
      );
    },
  );
}
class _SectionTitle extends StatelessWidget {
  const _SectionTitle(this.text);
  final String text;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Text(text,
          style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w800)),
    );
  }
}

/// 播客 / 听书首屏骨架：替代居中的大空白转圈，切页签时布局不闪跳。
class _PodcastSkeleton extends StatelessWidget {
  const _PodcastSkeleton({required this.padding, this.count = 4});

  final EdgeInsets padding;
  final int count;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final bar = scheme.onSurface.withValues(alpha: 0.07);
    return Padding(
      padding: padding,
      child: Column(
        children: [
          for (var i = 0; i < count; i++)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Container(
                height: 76,
                padding: const EdgeInsets.symmetric(horizontal: 12),
                decoration: BoxDecoration(
                  color: scheme.surfaceContainerLow,
                  borderRadius: BorderRadius.circular(16),
                ),
                child: Row(
                  children: [
                    Container(
                      width: 52,
                      height: 52,
                      decoration: BoxDecoration(
                        color: bar,
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),
                    const SizedBox(width: 14),
                    Expanded(
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          FractionallySizedBox(
                            widthFactor: 0.78 - (i % 2) * 0.12,
                            child: Container(
                              height: 13,
                              decoration: BoxDecoration(
                                color: bar,
                                borderRadius: BorderRadius.circular(6),
                              ),
                            ),
                          ),
                          const SizedBox(height: 9),
                          FractionallySizedBox(
                            widthFactor: 0.46,
                            child: Container(
                              height: 10,
                              decoration: BoxDecoration(
                                color: bar.withValues(alpha: 0.65),
                                borderRadius: BorderRadius.circular(6),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------- 我的听书

class _MyBooksTab extends StatefulWidget {
  const _MyBooksTab({required this.onBrowse});

  final VoidCallback onBrowse;

  @override
  State<_MyBooksTab> createState() => _MyBooksTabState();
}

class _MyBooksTabState extends State<_MyBooksTab>
    with AutomaticKeepAliveClientMixin, RefreshScopeBinding<_MyBooksTab> {
  List<SourcePodcastEpisode> _items = [];
  bool _loading = true;
  bool _wasLoggedIn = false;
  String? _error;
  final _refreshGate = RefreshGate();

  @override
  bool get wantKeepAlive => true;

  @override
  Future<void> onPullRefresh() => _onRefresh();

  Future<void> _onRefresh() => _refreshGate.run(() async {
        if (!context.read<AuthController>().isLoggedIn) return;
        final api = context.read<MusicSource>();
        try {
          final list = await api.recentPodcastVoices(limit: 50);
          if (!mounted) return;
          setState(() {
            _items = list;
            _error = null;
          });
        } catch (e) {
          if (mounted) showRefreshFailure(context, '刷新失败：$e');
        }
      });

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final loggedIn = Provider.of<AuthController>(context).isLoggedIn;
    if (loggedIn == _wasLoggedIn) return;
    _wasLoggedIn = loggedIn;
    if (loggedIn) {
      _loading = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _load();
      });
    } else {
      _items = [];
      _error = null;
      _loading = false;
    }
  }

  Future<void> _load() async {
    if (!mounted) return;
    setState(() {
      _loading = _items.isEmpty;
      _error = null;
    });
    try {
      final list =
          await context.read<MusicSource>().recentPodcastVoices(limit: 50);
      if (mounted) setState(() => _items = list);
    } catch (e) {
      if (mounted && _items.isEmpty) {
        setState(() => _error = '我的听书加载失败：$e');
      }
    }
    if (mounted) setState(() => _loading = false);
  }

  Future<void> _openShow(int showId, String title) =>
      loadAndShowEpisodes(context, showId: showId, title: title, asc: false);

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final scheme = Theme.of(context).colorScheme;
    final loggedIn = context.watch<AuthController>().isLoggedIn;
    if (!loggedIn) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.menu_book_rounded,
                  size: 56, color: scheme.onSurfaceVariant),
              const SizedBox(height: 12),
              const Text('登录后查看我的听书', style: TextStyle(fontSize: 14)),
              const SizedBox(height: 16),
              FilledButton(
                onPressed: () =>
                    openLoginForAuth(context, context.read<AuthController>()),
                child: const Text('去登录'),
              ),
            ],
          ),
        ),
      );
    }
    if (_loading && _items.isEmpty) {
      return RefreshableStateView(
        refreshKey: const ValueKey('podcasts-tab-refresh'),
        onRefresh: _onRefresh,
        child: _PodcastSkeleton(
          padding:
              EdgeInsets.fromLTRB(16, 12, 16, homeScrollBottom(context, 24)),
        ),
      );
    }
    if (_error != null && _items.isEmpty) {
      return RefreshableStateView(
        refreshKey: const ValueKey('podcasts-tab-refresh'),
        onRefresh: _onRefresh,
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(_error!, textAlign: TextAlign.center),
              const SizedBox(height: 12),
              FilledButton(onPressed: _load, child: const Text('重试')),
            ],
          ),
        ),
      );
    }
    if (_items.isEmpty) {
      return RefreshIndicator(
        key: const ValueKey('podcasts-tab-refresh'),
        onRefresh: _onRefresh,
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.symmetric(vertical: 64, horizontal: 24),
          children: [
            const Center(
              child: Text('还没有听书记录',
                  style: TextStyle(fontWeight: FontWeight.w600)),
            ),
            const SizedBox(height: 16),
            Center(
              child: OutlinedButton(
                onPressed: widget.onBrowse,
                child: const Text('去听书'),
              ),
            ),
          ],
        ),
      );
    }
    return RefreshIndicator(
      key: const ValueKey('podcasts-tab-refresh'),
      onRefresh: _onRefresh,
      child: _adaptivePodcastList(
        context: context,
        desktopGridKey: const ValueKey('audiobooks-desktop-grid'),
        itemCount: _items.length,
        itemBuilder: (context, i) {
          final ep = _items[i];
          final song = ep.song;
          final showName = ep.showName.isEmpty ? '听书' : ep.showName;
          final card = Card(
            child: ListTile(
              contentPadding:
                  const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
              leading: ClipRRect(
                borderRadius: BorderRadius.circular(12),
                child: sourceImage(song.coverUrl,
                    width: 64,
                    height: 64,
                    fit: BoxFit.cover,
                    errorBuilder: (_, __, ___) =>
                        const Icon(Icons.menu_book_rounded, size: 36)),
              ),
              title:
                  Text(song.name, maxLines: 1, overflow: TextOverflow.ellipsis),
              subtitle: Text(
                '$showName'
                '${song.durationMs > 0 ? ' | ${(song.durationMs / 60000).toStringAsFixed(1)} 分钟' : ''}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              trailing: ep.showId == 0
                  ? null
                  : IconButton(
                      tooltip: '该听书 / 节目的更多声音',
                      icon: const Icon(Icons.queue_music_rounded),
                      onPressed: () => _openShow(ep.showId, showName),
                    ),
              onTap: () =>
                  context.read<PlayerController>().playQueue([song], 0),
            ),
          );
          return onlineSongContextMenuRegion(
            context: context,
            song: song,
            child: card,
          );
        },
      ),
    );
  }
}

// ---------------------------------------------------------------- 我的播客

class _MyPodcastsTab extends StatefulWidget {
  const _MyPodcastsTab();

  @override
  State<_MyPodcastsTab> createState() => _MyPodcastsTabState();
}

class _MyPodcastsTabState extends State<_MyPodcastsTab>
    with AutomaticKeepAliveClientMixin, RefreshScopeBinding<_MyPodcastsTab> {
  List<SourcePodcastShow> _items = [];
  bool _loading = true;
  bool _wasLoggedIn = false;
  String? _error;
  final _refreshGate = RefreshGate();

  @override
  bool get wantKeepAlive => true;

  @override
  Future<void> onPullRefresh() => _onRefresh();

  Future<void> _onRefresh() => _refreshGate.run(() async {
        if (!context.read<AuthController>().isLoggedIn) return;
        final api = context.read<MusicSource>();
        try {
          final list = await api.subscribedPodcasts(limit: 50);
          if (!mounted) return;
          setState(() {
            _items = list;
            _error = null;
          });
        } catch (e) {
          if (mounted) showRefreshFailure(context, '刷新失败：$e');
        }
      });

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final loggedIn = Provider.of<AuthController>(context).isLoggedIn;
    if (loggedIn == _wasLoggedIn) return;
    _wasLoggedIn = loggedIn;
    if (loggedIn) {
      _loading = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _load();
      });
    } else {
      _items = [];
      _error = null;
      _loading = false;
    }
  }

  Future<void> _load() async {
    if (!mounted) return;
    setState(() {
      _loading = _items.isEmpty;
      _error = null;
    });
    try {
      final list =
          await context.read<MusicSource>().subscribedPodcasts(limit: 50);
      if (mounted) setState(() => _items = list);
    } catch (e) {
      if (mounted && _items.isEmpty) {
        setState(() => _error = '我的播客加载失败：$e');
      }
    }
    if (mounted) setState(() => _loading = false);
  }

  Future<void> _openShow(SourcePodcastShow show) => loadAndShowEpisodes(context,
      showId: show.id, title: show.name, asc: false);

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final scheme = Theme.of(context).colorScheme;
    final loggedIn = context.watch<AuthController>().isLoggedIn;
    if (!loggedIn) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.lock_person_rounded,
                  size: 56, color: scheme.onSurfaceVariant),
              const SizedBox(height: 12),
              const Text('登录后查看订阅的播客', style: TextStyle(fontSize: 14)),
              const SizedBox(height: 16),
              FilledButton(
                onPressed: () =>
                    openLoginForAuth(context, context.read<AuthController>()),
                child: const Text('去登录'),
              ),
            ],
          ),
        ),
      );
    }
    if (_loading && _items.isEmpty) {
      return RefreshableStateView(
        refreshKey: const ValueKey('podcasts-tab-refresh'),
        onRefresh: _onRefresh,
        child: _PodcastSkeleton(
          padding:
              EdgeInsets.fromLTRB(16, 12, 16, homeScrollBottom(context, 24)),
        ),
      );
    }
    if (_error != null && _items.isEmpty) {
      return RefreshableStateView(
        refreshKey: const ValueKey('podcasts-tab-refresh'),
        onRefresh: _onRefresh,
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(_error!, textAlign: TextAlign.center),
              const SizedBox(height: 12),
              FilledButton(onPressed: _load, child: const Text('重试')),
            ],
          ),
        ),
      );
    }
    if (_items.isEmpty) {
      return RefreshIndicator(
        key: const ValueKey('podcasts-tab-refresh'),
        onRefresh: _onRefresh,
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.symmetric(vertical: 64, horizontal: 24),
          children: const [
            Center(
              child: Text('还没有订阅播客',
                  style: TextStyle(fontWeight: FontWeight.w600)),
            ),
          ],
        ),
      );
    }
    return RefreshIndicator(
      key: const ValueKey('podcasts-tab-refresh'),
      onRefresh: _onRefresh,
      child: _adaptivePodcastList(
        context: context,
        desktopGridKey: const ValueKey('podcasts-shows-desktop-grid'),
        itemCount: _items.length,
        itemBuilder: (context, i) {
          final show = _items[i];
          final card = Card(
            child: ListTile(
              contentPadding:
                  const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
              leading: ClipRRect(
                borderRadius: BorderRadius.circular(12),
                child: sourceImage(show.coverUrl,
                    width: 64,
                    height: 64,
                    fit: BoxFit.cover,
                    errorBuilder: (_, __, ___) =>
                        const Icon(Icons.podcasts_rounded, size: 36)),
              ),
              title:
                  Text(show.name, maxLines: 1, overflow: TextOverflow.ellipsis),
              subtitle: Text(
                show.description.isEmpty ? '订阅的播客' : show.description,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              trailing: const Icon(Icons.chevron_right_rounded),
              onTap: () => _openShow(show),
            ),
          );
          return AdaptiveContextMenuRegion(
            menuBuilder: (_) => onlinePodcastContextMenuItems(
              context,
              show,
              source: context.read<MusicSource>(),
              onOpen: () => _openShow(show),
            ),
            child: card,
          );
        },
      ),
    );
  }
}
