import 'source_image.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../framework/source/music_source.dart';
import '../models/models.dart';
import '../state/auth_controller.dart';
import '../state/player_controller.dart';
import 'charts_page.dart';
import 'login_page.dart';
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
    final loggedIn = context.read<AuthController>().isLoggedIn;
    const requestTimeout = Duration(seconds: 15);
    if (loggedIn) {
      try {
        _daily = await api.dailySongs().timeout(requestTimeout);
      } catch (e) {
        _error = '每日推荐加载失败：$e';
      }
    } else {
      // 游客模式：无每日推荐，用热门歌单兜底。
      _daily = [];
    }
    try {
      _recommend = loggedIn
          ? await api.recommendPlaylists().timeout(requestTimeout)
          : await api.hotPlaylists().timeout(requestTimeout);
    } catch (_) {
      // 推荐歌单失败不阻塞整体页面。
    }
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
    required String hint,
    required VoidCallback onTap,
  }) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    return InkWell(
      borderRadius: BorderRadius.circular(20),
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
        decoration: BoxDecoration(
          color: scheme.surfaceContainerLow,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: scheme.outlineVariant),
        ),
        child: Row(
          children: [
            Icon(icon, size: 26, color: scheme.primary),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(label,
                      style: text.titleSmall
                          ?.copyWith(fontWeight: FontWeight.w700)),
                  Text(hint,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                          fontSize: 11, color: scheme.onSurfaceVariant)),
                ],
              ),
            ),
            Icon(Icons.chevron_right_rounded,
                size: 20, color: scheme.onSurfaceVariant),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final scheme = Theme.of(context).colorScheme;
    final auth = context.watch<AuthController>();
    final loggedIn = auth.isLoggedIn;
    final phase = auth.phase;
    // 够宽才显示专辑列 + 添加按钮列，窄窗不挤爆行。
    final wide = MediaQuery.sizeOf(context).width >= 560;
    if (_loading) {
      return const Center(child: CircularProgressIndicator());
    }
    return RefreshIndicator(
      onRefresh: _load,
      child: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
        children: [
          // 每日推荐主视觉卡（MD3 tonal 卡：primaryContainer，替代旧的渐变大卡）
          Card(
            elevation: 0,
            margin: EdgeInsets.zero,
            color: Theme.of(context).colorScheme.primaryContainer,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(20),
            ),
            child: Padding(
              padding: const EdgeInsets.all(20),
              child: Row(
                children: [
                  Container(
                    width: 56,
                    height: 56,
                    decoration: BoxDecoration(
                      color: Theme.of(context).colorScheme.primary,
                      borderRadius: BorderRadius.circular(18),
                    ),
                    child: Icon(Icons.wb_sunny_outlined,
                        size: 28,
                        color: Theme.of(context).colorScheme.onPrimary),
                  ),
                  const SizedBox(width: 16),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('每日推荐',
                            style: text.headlineSmall?.copyWith(
                                fontWeight: FontWeight.w800,
                                color: Theme.of(context)
                                    .colorScheme
                                    .onPrimaryContainer)),
                        const SizedBox(height: 4),
                        Text(
                          loggedIn
                              ? '根据你的口味生成 · ${_daily.length} 首'
                              : authNeedLoginText(
                                  phase,
                                  signIn: '登录后同步你的专属每日推荐',
                                  offline: '账号暂时确认不了，先听本地也顺手',
                                ),
                          style: TextStyle(
                              color: Theme.of(context)
                                  .colorScheme
                                  .onPrimaryContainer
                                  .withValues(alpha: 0.8)),
                        ),
                      ],
                    ),
                  ),
                  if (_daily.isNotEmpty)
                    FilledButton.icon(
                      onPressed: () =>
                          context.read<PlayerController>().playQueue(_daily, 0),
                      icon: const Icon(Icons.play_arrow_rounded),
                      label: const Text('播放全部'),
                    )
                  else if (!loggedIn)
                    FilledButton.icon(
                      onPressed: () => authWantsRetry(phase)
                          ? context.read<AuthController>().retry()
                          : Navigator.push(
                              context,
                              MaterialPageRoute(
                                  builder: (_) => const LoginPage()),
                            ),
                      icon: Icon(authWantsRetry(phase)
                          ? Icons.refresh_rounded
                          : Icons.login_rounded),
                      label: Text(authWantsRetry(phase) ? '重试' : '去登录'),
                    ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 8),
          // 快捷入口：私人FM / 排行榜。
          Row(
            children: [
              Expanded(
                child: _quickTile(
                  icon: Icons.radio_rounded,
                  label: '私人FM',
                  hint: '不知道听什么就随机推',
                  onTap: _playFm,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: _quickTile(
                  icon: Icons.leaderboard_rounded,
                  label: '排行榜',
                  hint: '官方榜 · 特色榜 · 场景榜',
                  onTap: () => Navigator.push(
                    context,
                    MaterialPageRoute(builder: (_) => const ChartsPage()),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          if (_error != null)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Text(_error!, style: TextStyle(color: scheme.error)),
            ),
          if (_daily.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 32),
              child: Center(
                child: Text(loggedIn
                    ? '今日暂无每日推荐，刷新试试'
                    : authNeedLoginText(
                        phase,
                        signIn: '未登录也能听：下面这些热门歌单随便逛',
                        offline: '账号确认不了，热门歌单可能刷不出来；本地曲库照常',
                      )),
              ),
            )
          else ...[
            Padding(
              padding: const EdgeInsets.fromLTRB(4, 12, 4, 4),
              child: Row(
                children: [
                  Expanded(
                    child: Text('歌曲',
                        style: TextStyle(
                            fontSize: 12, color: scheme.onSurfaceVariant)),
                  ),
                  if (wide)
                    SizedBox(
                      width: 220,
                      child: Text('专辑',
                          style: TextStyle(
                              fontSize: 12, color: scheme.onSurfaceVariant)),
                    ),
                  SizedBox(
                    width: 64,
                    child: Text('时长',
                        textAlign: TextAlign.right,
                        style: TextStyle(
                            fontSize: 12, color: scheme.onSurfaceVariant)),
                  ),
                  const SizedBox(width: 40),
                ],
              ),
            ),
            ..._daily.asMap().entries.map((entry) {
              final i = entry.key;
              final song = entry.value;
              final d = song.duration;
              final durText =
                  '${d.inMinutes}:${d.inSeconds.remainder(60).toString().padLeft(2, '0')}';
              return InkWell(
                borderRadius: BorderRadius.circular(14),
                onTap: () =>
                    context.read<PlayerController>().playQueue(_daily, i),
                child: Padding(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
                  child: Row(
                    children: [
                      ClipRRect(
                        borderRadius: BorderRadius.circular(12),
                        child: sourceImage(song.coverUrl,
                            width: 48,
                            height: 48,
                            fit: BoxFit.cover,
                            errorBuilder: (_, __, ___) =>
                                const Icon(Icons.music_note_rounded, size: 32)),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(song.name,
                                maxLines: 1, overflow: TextOverflow.ellipsis),
                            Text(song.artistText,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                    fontSize: 12,
                                    color: scheme.onSurfaceVariant)),
                          ],
                        ),
                      ),
                      if (wide)
                        SizedBox(
                          width: 220,
                          child: Text(song.album,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                  fontSize: 12,
                                  color: scheme.onSurfaceVariant)),
                        ),
                      SizedBox(
                        width: 64,
                        child: Text(durText,
                            textAlign: TextAlign.right,
                            style: TextStyle(
                                fontSize: 12, color: scheme.onSurfaceVariant)),
                      ),
                      SizedBox(
                        width: 40,
                        height: 40,
                        child: IconButton(
                          padding: EdgeInsets.zero,
                          iconSize: 18,
                          tooltip: '添加到歌单',
                          icon: const Icon(Icons.playlist_add_rounded),
                          onPressed: () => showAddToPlaylist(context, song),
                        ),
                      ),
                    ],
                  ),
                ),
              );
            }),
          ],
          const SizedBox(height: 16),
          if (_recommend.isNotEmpty) ...[
            PageSectionTitle(loggedIn ? '推荐歌单' : '热门歌单'),
            const SizedBox(height: 12),
            Wrap(
              spacing: 16,
              runSpacing: 16,
              children: [
                for (final p in _recommend)
                  GestureDetector(
                    onTap: () => Navigator.push(
                      context,
                      MaterialPageRoute(
                          builder: (_) => PlaylistDetailPage(playlist: p)),
                    ),
                    child: SizedBox(
                      width: 156,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          ClipRRect(
                            borderRadius: BorderRadius.circular(18),
                            child: sourceImage(p.coverUrl,
                                width: 156,
                                height: 156,
                                fit: BoxFit.cover,
                                errorBuilder: (_, __, ___) => Container(
                                      width: 156,
                                      height: 156,
                                      color: scheme.surfaceContainerHighest,
                                      child: const Icon(Icons.album, size: 40),
                                    )),
                          ),
                          const SizedBox(height: 6),
                          Text(p.name,
                              maxLines: 2, overflow: TextOverflow.ellipsis),
                        ],
                      ),
                    ),
                  ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}
