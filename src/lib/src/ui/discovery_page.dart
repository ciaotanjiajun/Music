import 'source_image.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../framework/source/music_source.dart';
import '../models/models.dart';
import '../state/auth_controller.dart';
import '../state/player_controller.dart';
import 'auth_route.dart';
import 'charts_page.dart';
import 'adaptive.dart';
import 'page_chrome.dart';
import 'online_entity_menus.dart';
import 'playlist_detail_page.dart';
import 'pull_refresh.dart';
import 'song_sheets.dart';
import 'touch_feedback.dart';

/// “发现”页：每日推荐 + 推荐歌单。
class DiscoveryPage extends StatefulWidget {
  const DiscoveryPage({super.key});

  @override
  State<DiscoveryPage> createState() => _DiscoveryPageState();
}

class _DiscoveryPageState extends State<DiscoveryPage> {
  List<Song> _daily = [];
  List<Playlist> _recommend = [];
  bool _loading = true;
  String? _error;
  // 登录态在页面挂载后才恢复（插件/账号异步初始化）时，自动补拉一次每日推荐，
  // 避免「每日推荐」卡一直空着、播放按钮消失。
  bool _dailyLoadedForLogin = false;
  bool _reloadScheduled = false;
  final _refreshGate = RefreshGate();
  RefreshSlot? _refreshSlot;
  Future<void> Function()? _boundRefresh;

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
    final slot = _refreshSlot;
    final bound = _boundRefresh;
    if (slot != null && bound != null) slot.unbind(bound);
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    final api = context.read<MusicSource>();
    final canDaily = api.supports('recommend.daily');
    final supportsAuth = api.supports('auth');
    final dailyNeedsLogin =
        canDaily && supportsAuth && !api.supports('recommend.public');
    final loggedIn = supportsAuth && context.read<AuthController>().isLoggedIn;
    const requestTimeout = Duration(seconds: 15);
    // 每日推荐与推荐 / 热门歌单并行请求，首屏不再串行等两组网络。
    // 只有插件声明 recommend.daily 才请求并渲染每日推荐，避免不具备该能力的源
    // 发无效请求或显示每日推荐错误。
    Future<List<Song>> loadDaily() async {
      if (!canDaily) return const [];
      if (dailyNeedsLogin && !loggedIn) return const [];
      try {
        return await api.dailySongs().timeout(requestTimeout);
      } catch (e) {
        _error = '每日推荐加载失败：$e';
        return const [];
      }
    }

    Future<List<Playlist>> loadRecommend() async {
      try {
        return loggedIn
            ? await api.recommendPlaylists().timeout(requestTimeout)
            : await api.hotPlaylists().timeout(requestTimeout);
      } catch (_) {
        // 推荐歌单失败不阻塞整体页面。
        return const [];
      }
    }

    final dailyFuture = loadDaily();
    final recommendFuture = loadRecommend();
    _daily = await dailyFuture;
    _recommend = await recommendFuture;
    _dailyLoadedForLogin = !canDaily || !dailyNeedsLogin || loggedIn;
    if (mounted) setState(() => _loading = false);
  }

  Future<void> _onRefresh() => _refreshGate.run(() async {
        final api = context.read<MusicSource>();
        final canDaily = api.supports('recommend.daily');
        final supportsAuth = api.supports('auth');
        final dailyNeedsLogin =
            canDaily && supportsAuth && !api.supports('recommend.public');
        final loggedIn =
            supportsAuth && context.read<AuthController>().isLoggedIn;
        const requestTimeout = Duration(seconds: 15);
        String? dailyError;
        String? recommendError;
        Future<List<Song>?> loadDaily() async {
          if (!canDaily) return const [];
          if (dailyNeedsLogin && !loggedIn) return const [];
          try {
            return await api.dailySongs().timeout(requestTimeout);
          } catch (e) {
            dailyError = '$e';
            return null;
          }
        }

        Future<List<Playlist>?> loadRecommend() async {
          try {
            return loggedIn
                ? await api.recommendPlaylists().timeout(requestTimeout)
                : await api.hotPlaylists().timeout(requestTimeout);
          } catch (e) {
            recommendError = '$e';
            return null;
          }
        }

        final results = await Future.wait<Object?>([
          loadDaily(),
          loadRecommend(),
        ]);
        if (!mounted) return;
        final daily = results[0] as List<Song>?;
        final recommend = results[1] as List<Playlist>?;
        setState(() {
          if (daily != null) {
            _daily = daily;
            _dailyLoadedForLogin = !canDaily || !dailyNeedsLogin || loggedIn;
            _error = null;
          } else if (canDaily) {
            _error = '每日推荐加载失败：$dailyError';
          }
          if (recommend != null) _recommend = recommend;
        });
        if (dailyError != null || recommendError != null) {
          final detail = recommendError ?? dailyError ?? '请稍后重试';
          showRefreshFailure(context, '刷新失败：$detail');
        }
      });

  /// 私人FM / FM推荐：连拉几批攒成队列播完一批自动续，每批约 3 首。
  Future<void> _playFm({String label = '私人FM'}) async {
    final api = context.read<MusicSource>();
    final messenger = ScaffoldMessenger.of(context);
    try {
      final songs = <Song>[];
      final seen = <int>{};
      for (var i = 0; i < 3; i++) {
        for (final s in await api.personalFm()) {
          if (s.id != 0 && seen.add(s.id)) songs.add(s);
        }
      }
      if (songs.isEmpty) throw Exception('$label暂时没有歌');
      if (mounted) context.read<PlayerController>().playQueue(songs, 0);
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text('$label加载失败：$e')));
    }
  }

  Widget _quickTile({
    required IconData icon,
    required String label,
    required VoidCallback onTap,
  }) {
    final scheme = Theme.of(context).colorScheme;
    return Material(
      color: scheme.surfaceContainerLow,
      borderRadius: BorderRadius.circular(20),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: TouchFeedback.onTap(onTap),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
          child: Row(
            children: [
              Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(
                  color: scheme.secondaryContainer,
                  shape: BoxShape.circle,
                ),
                alignment: Alignment.center,
                child: Icon(icon, size: 22, color: scheme.onSecondaryContainer),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                      fontSize: 15, fontWeight: FontWeight.w700),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final scheme = Theme.of(context).colorScheme;
    final auth = context.watch<AuthController>();
    final source = context.read<MusicSource>();
    final supportsAuth = source.supports('auth');
    final canDaily = source.supports('recommend.daily');
    final dailyNeedsLogin =
        canDaily && supportsAuth && !source.supports('recommend.public');
    final showFm = source.supports('fm');
    final showFmPublic = source.supports('fm.public');
    final showCharts = source.supports('chart');
    final loggedIn = supportsAuth && auth.isLoggedIn;
    final phase = auth.phase;
    if (!canDaily) {
      _dailyLoadedForLogin = true;
    } else if (dailyNeedsLogin && !loggedIn) {
      // 退出登录后允许下次登录重新加载每日推荐。
      _dailyLoadedForLogin = false;
    } else if (dailyNeedsLogin &&
        loggedIn &&
        !_dailyLoadedForLogin &&
        !_loading &&
        !_reloadScheduled) {
      _reloadScheduled = true;
      WidgetsBinding.instance.addPostFrameCallback((_) async {
        _reloadScheduled = false;
        if (!mounted || _loading) return;
        await _load();
      });
    }
    if (_loading) {
      return RefreshableStateView(
        refreshKey: const ValueKey('discovery-refresh'),
        onRefresh: _onRefresh,
        child: const CircularProgressIndicator(),
      );
    }
    final density = AppDensity.of(context);
    return RefreshIndicator(
      key: const ValueKey('discovery-refresh'),
      onRefresh: _onRefresh,
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: EdgeInsets.fromLTRB(density.pageGutter, 8, density.pageGutter,
            homeScrollBottom(context, 24)),
        children: [
          // 每日推荐主视觉卡：仅插件声明 recommend.daily 时渲染
          if (canDaily)
            Card(
              elevation: 0,
              margin: EdgeInsets.zero,
              color: scheme.primaryContainer,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(density.cardRadius),
              ),
              child: Padding(
                padding: EdgeInsets.all(density.isDesktop ? 16 : 20),
                child: Row(
                  children: [
                    Container(
                      width: 52,
                      height: 52,
                      decoration: BoxDecoration(
                        color: scheme.primary,
                        shape: BoxShape.circle,
                      ),
                      child: Icon(Icons.wb_sunny_outlined,
                          size: 26, color: scheme.onPrimary),
                    ),
                    const SizedBox(width: 16),
                    Expanded(
                      child: Text('每日推荐',
                          style: text.titleLarge?.copyWith(
                              fontWeight: FontWeight.w800,
                              color: scheme.onPrimaryContainer)),
                    ),
                    if (_daily.isNotEmpty)
                      FilledButton.icon(
                        onPressed: () => context
                            .read<PlayerController>()
                            .playQueue(_daily, 0),
                        icon: const Icon(Icons.play_arrow_rounded),
                        label: const Text('播放'),
                      )
                    else if (dailyNeedsLogin && !loggedIn)
                      FilledButton(
                        onPressed: () {
                          if (authWantsRetry(phase)) {
                            auth.retry();
                          } else {
                            openLoginForAuth(context, auth);
                          }
                        },
                        child: Text(authWantsRetry(phase) ? '重试' : '去登录'),
                      ),
                  ],
                ),
              ),
            ),
          if (showFm || showFmPublic || showCharts) ...[
            if (canDaily) const SizedBox(height: 12),
            // 快捷入口按插件声明能力展示，不支持的入口不占位；窄屏自动换行。
            LayoutBuilder(
              builder: (context, box) {
                final tiles = <Widget>[
                  if (showFm)
                    _quickTile(
                      icon: Icons.radio_rounded,
                      label: '私人FM',
                      onTap: () => _playFm(label: '私人FM'),
                    ),
                  if (showFmPublic)
                    _quickTile(
                      icon: Icons.podcasts_rounded,
                      label: 'FM推荐',
                      onTap: () => _playFm(label: 'FM推荐'),
                    ),
                  if (showCharts)
                    _quickTile(
                      icon: Icons.leaderboard_rounded,
                      label: '排行榜',
                      onTap: () => Navigator.push(
                        context,
                        MaterialPageRoute(
                            builder: (_) => Provider<MusicSource>.value(
                                  value: source,
                                  child: const ChartsPage(),
                                )),
                      ),
                    ),
                ];
                final width =
                    tiles.length <= 1 ? box.maxWidth : (box.maxWidth - 12) / 2;
                return Wrap(
                  spacing: 12,
                  runSpacing: 12,
                  children: [
                    for (final tile in tiles)
                      SizedBox(width: width, child: tile),
                  ],
                );
              },
            ),
          ],
          if (canDaily && _error != null)
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Text(_error!,
                  style: TextStyle(fontSize: 13, color: scheme.error)),
            ),
          if (canDaily && _daily.isNotEmpty) ...[
            const SizedBox(height: 18),
            for (var i = 0; i < _daily.length; i++)
              _dailyRow(context, _daily[i], i),
          ],
          if (_recommend.isNotEmpty) ...[
            const SizedBox(height: 20),
            PageSectionTitle(loggedIn ? '推荐歌单' : '热门歌单'),
            const SizedBox(height: 12),
            LayoutBuilder(
              builder: (context, box) {
                const gap = 16.0;
                // 手机保持原两列自适应；桌面统一 2–4 列，不再无限增列。
                final desktopColumns = adaptiveGridColumns(
                  box.maxWidth,
                  isDesktop: true,
                  minTileWidth: 220,
                );
                final columns = AppDensity.of(context).isDesktop
                    ? desktopColumns
                    : (box.maxWidth / 172).floor().clamp(2, 6);
                final cardWidth =
                    (box.maxWidth - gap * (columns - 1)) / columns;
                return Wrap(
                  spacing: gap,
                  runSpacing: 16,
                  children: [
                    for (final p in _recommend)
                      AdaptiveContextMenuRegion(
                        menuBuilder: (_) =>
                            onlinePlaylistContextMenuItems(context, p,
                                source: source),
                        child: AppPressable(
                        key: ValueKey('playlist-card-${p.id}'),
                        borderRadius: BorderRadius.circular(18),
                        splashColor: scheme.primary.withValues(alpha: 0.10),
                        onTap: () => Navigator.push(
                          context,
                          MaterialPageRoute(
                              builder: (_) => Provider<MusicSource>.value(
                                    value: source,
                                    child: PlaylistDetailPage(playlist: p),
                                  )),
                        ),
                        child: SizedBox(
                          width: cardWidth,
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              ClipRRect(
                                borderRadius: BorderRadius.circular(18),
                                child: sourceImage(p.coverUrl,
                                    width: cardWidth,
                                    height: cardWidth,
                                    fit: BoxFit.cover,
                                    errorBuilder: (_, __, ___) =>
                                        appIconFallback(
                                            width: cardWidth,
                                            height: cardWidth)),
                              ),
                              const SizedBox(height: 8),
                              Text(p.name,
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                      fontSize: 13.5,
                                      fontWeight: FontWeight.w500)),
                            ],
                          ),
                        ),
                      ),
                      ),
                  ],
                );
              },
            ),
          ],
        ],
      ),
    );
  }

  Widget _dailyRow(BuildContext context, Song song, int index) {
    final scheme = Theme.of(context).colorScheme;
    final source = context.read<MusicSource>();
    final canPlaylist = source.supports('auth') && source.canWritePlaylists;
    final row = Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: TouchFeedback.onTap(
            () => context.read<PlayerController>().playQueue(_daily, index)),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
          child: Row(
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(12),
                child: sourceImage(song.coverUrl,
                    width: 48, height: 48, fit: BoxFit.cover),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(song.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                            fontSize: 14.5, fontWeight: FontWeight.w500)),
                    if (song.artistText.isNotEmpty) ...[
                      const SizedBox(height: 2),
                      Text(song.artistText,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                              fontSize: 13, color: scheme.onSurfaceVariant)),
                    ],
                  ],
                ),
              ),
              if (canPlaylist)
                IconButton(
                  tooltip: '添加到歌单',
                  icon: const Icon(Icons.playlist_add_rounded, size: 21),
                  onPressed: TouchFeedback.onTap(
                      () => showAddToPlaylist(context, song)),
                ),
            ],
          ),
        ),
      ),
    );
    return onlineSongContextMenuRegion(
      context: context,
      song: song,
      child: row,
    );
  }
}
