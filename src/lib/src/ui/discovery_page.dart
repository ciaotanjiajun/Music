import 'source_image.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../framework/source/music_source.dart';
import '../models/models.dart';
import '../state/auth_controller.dart';
import '../state/player_controller.dart';
import 'auth_route.dart';
import 'charts_page.dart';
import 'page_chrome.dart';
import 'playlist_detail_page.dart';
import 'song_sheets.dart';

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
    final supportsAuth = api.supports('auth');
    final dailyNeedsLogin = supportsAuth && !api.supports('recommend.public');
    final loggedIn = supportsAuth && context.read<AuthController>().isLoggedIn;
    const requestTimeout = Duration(seconds: 15);
    // 每日推荐与推荐 / 热门歌单并行请求，首屏不再串行等两组网络。
    // 声明 recommend.public 的源（如哔哩哔哩）无需登录也能拉公开推荐；
    // 其它带账号能力的源保持登录后加载每日推荐。
    Future<List<Song>> loadDaily() async {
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
    _dailyLoadedForLogin = !dailyNeedsLogin || loggedIn;
    if (mounted) setState(() => _loading = false);
  }

  /// 私人FM：连拉几批攒成队列播完一批自动续（每批约 3 首）。
  Future<void> _playFm() async {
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
      if (songs.isEmpty) throw Exception('私人FM暂时没有歌');
      if (mounted) context.read<PlayerController>().playQueue(songs, 0);
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text('私人FM加载失败：$e')));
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
        onTap: onTap,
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
    final dailyNeedsLogin =
        supportsAuth && !source.supports('recommend.public');
    final showFm = source.supports('fm');
    final showCharts = source.supports('chart');
    final loggedIn = supportsAuth && auth.isLoggedIn;
    final phase = auth.phase;
    if (dailyNeedsLogin && !loggedIn) {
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
      return const Center(child: CircularProgressIndicator());
    }
    return RefreshIndicator(
      onRefresh: _load,
      child: ListView(
        padding: EdgeInsets.fromLTRB(16, 8, 16, homeScrollBottom(context, 24)),
        children: [
          // 每日推荐主视觉卡（MD3 tonal 卡）
          Card(
            elevation: 0,
            margin: EdgeInsets.zero,
            color: scheme.primaryContainer,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(24),
            ),
            child: Padding(
              padding: const EdgeInsets.all(20),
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
                      onPressed: () =>
                          context.read<PlayerController>().playQueue(_daily, 0),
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
          if (showFm || showCharts) ...[
            const SizedBox(height: 12),
            // 快捷入口：按当前插件能力展示，没有私人FM / 排行榜能力的源不摆假入口。
            Row(
              children: [
                if (showFm)
                  Expanded(
                    child: _quickTile(
                      icon: Icons.radio_rounded,
                      label: '私人FM',
                      onTap: _playFm,
                    ),
                  ),
                if (showFm && showCharts) const SizedBox(width: 12),
                if (showCharts)
                  Expanded(
                    child: _quickTile(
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
                  ),
              ],
            ),
          ],
          if (_error != null)
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Text(_error!,
                  style: TextStyle(fontSize: 13, color: scheme.error)),
            ),
          if (_daily.isNotEmpty) ...[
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
                // 两列起、宽屏自动增列；卡宽按可用宽度均分，左右留白严格对称。
                final columns = (box.maxWidth / 172).floor().clamp(2, 6);
                final cardWidth =
                    (box.maxWidth - gap * (columns - 1)) / columns;
                return Wrap(
                  spacing: gap,
                  runSpacing: 16,
                  children: [
                    for (final p in _recommend)
                      GestureDetector(
                        key: ValueKey('playlist-card-${p.id}'),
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
    final canPlaylist = source.supports('auth') && source.supports('playlist');
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: () => context.read<PlayerController>().playQueue(_daily, index),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
          child: Row(
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(12),
                child: sourceImage(song.coverUrl,
                    width: 48,
                    height: 48,
                    fit: BoxFit.cover,
                    errorBuilder: (_, __, ___) =>
                        const Icon(Icons.music_note_rounded, size: 30)),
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
                  onPressed: () => showAddToPlaylist(context, song),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
