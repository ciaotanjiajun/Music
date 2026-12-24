import 'source_image.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models/models.dart';
import '../framework/source/music_source.dart';
import '../state/player_controller.dart';
import 'like_button.dart';
import 'mini_player.dart';
import 'song_sheets.dart';
import 'page_chrome.dart';
import 'pull_refresh.dart';
import 'touch_feedback.dart';

/// 歌手信息页：歌手简介 + 热门歌曲 / 全部歌曲（分页加载）。
class ArtistPage extends StatefulWidget {
  final int artistId;
  final String artistName;
  const ArtistPage(
      {super.key, required this.artistId, required this.artistName});

  @override
  State<ArtistPage> createState() => _ArtistPageState();
}

class _ArtistPageState extends State<ArtistPage> {
  SourceArtist? _artist;
  List<Song> _hotSongs = [];
  final List<Song> _allSongs = [];
  int _allTotal = 0;
  bool _allMore = true;
  bool _loadingMore = false;
  bool _showAll = false; // false=热门 50 首 / true=全部歌曲
  bool _loading = true;
  String? _error;
  final _refreshGate = RefreshGate();

  @override
  void initState() {
    super.initState();
    _load();
  }

  List<Song> get _songs => _showAll ? _allSongs : _hotSongs;

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    final api = context.read<MusicSource>();
    try {
      final detail = await api.artistDetail(widget.artistId);
      final all = await api.artistSongs(widget.artistId, offset: 0, limit: 100);
      _artist = detail.artist;
      _hotSongs = detail.hotSongs;
      _allSongs
        ..clear()
        ..addAll(all.items);
      _allTotal = all.total > 0 ? all.total : _allSongs.length;
      _allMore = all.hasMore;
    } catch (e) {
      _error = '歌手信息加载失败：$e';
    }
    if (mounted) setState(() => _loading = false);
  }

  Future<void> _onRefresh() => _refreshGate.run(() async {
        final api = context.read<MusicSource>();
        try {
          final detail = await api.artistDetail(widget.artistId);
          final all =
              await api.artistSongs(widget.artistId, offset: 0, limit: 100);
          if (!mounted) return;
          setState(() {
            _artist = detail.artist;
            _hotSongs = detail.hotSongs;
            _allSongs
              ..clear()
              ..addAll(all.items);
            _allTotal = all.total > 0 ? all.total : _allSongs.length;
            _allMore = all.hasMore;
            _error = null;
          });
        } catch (e) {
          if (mounted) showRefreshFailure(context, '刷新失败：$e');
        }
      });

  /// 全部歌曲：再拉一页（100 首）。
  Future<void> _loadMore() async {
    if (_loadingMore || !_allMore) return;
    setState(() => _loadingMore = true);
    try {
      final api = context.read<MusicSource>();
      final page = await api.artistSongs(widget.artistId,
          offset: _allSongs.length, limit: 100);
      final existing = _allSongs.map((s) => s.id).toSet();
      _allSongs.addAll(page.items.where((s) => !existing.contains(s.id)));
      if (page.total > 0) _allTotal = page.total;
      _allMore = page.hasMore;
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('加载更多失败：$e')));
      }
    }
    if (mounted) setState(() => _loadingMore = false);
  }

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final source = context.read<MusicSource>();
    final canLike = source.supports('auth') && source.canWritePlaylists;
    final name =
        (_artist?.name.isNotEmpty ?? false) ? _artist!.name : widget.artistName;
    final cover = _artist?.avatarUrl ?? '';
    final brief = _artist?.briefDesc ?? '';
    final songs = _songs;
    return Scaffold(
      bottomNavigationBar: const PushedMiniPlayerBar(),
      appBar: AppBar(
          title: Text(name, maxLines: 1, overflow: TextOverflow.ellipsis)),
      body: _loading
          ? RefreshableStateView(
              refreshKey: const ValueKey('artist-refresh'),
              onRefresh: _onRefresh,
              child: const CircularProgressIndicator(),
            )
          : _error != null
              ? RefreshableStateView(
                  refreshKey: const ValueKey('artist-refresh'),
                  onRefresh: _onRefresh,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(_error!),
                      const SizedBox(height: 12),
                      FilledButton(onPressed: _load, child: const Text('重试')),
                    ],
                  ),
                )
              : RefreshIndicator(
                  key: const ValueKey('artist-refresh'),
                  onRefresh: _onRefresh,
                  child: ListView(
                    physics: const AlwaysScrollableScrollPhysics(),
                    padding: EdgeInsets.fromLTRB(
                        16, 8, 16, pageBottomInset(context, 24)),
                    children: [
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          ClipRRect(
                            borderRadius: BorderRadius.circular(20),
                            child: sourceImage(cover,
                                width: 110,
                                height: 110,
                                fit: BoxFit.cover,
                                errorBuilder: (_, __, ___) => Container(
                                      width: 110,
                                      height: 110,
                                      color: Theme.of(context)
                                          .colorScheme
                                          .surfaceContainerHighest,
                                      child: const Icon(Icons.person, size: 40),
                                    )),
                          ),
                          const SizedBox(width: 16),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(name,
                                    style: text.titleMedium, maxLines: 2),
                                const SizedBox(height: 12),
                                FilledButton.icon(
                                    onPressed: songs.isEmpty
                                        ? null
                                        : () => context
                                            .read<PlayerController>()
                                            .playQueue(songs, 0),
                                    icon: const Icon(Icons.play_arrow_rounded),
                                    label:
                                        Text(_showAll ? '播放全部歌曲' : '播放热门歌曲')),
                                if (brief.trim().isNotEmpty) ...[
                                  const SizedBox(height: 12),
                                  Text(brief.trim(),
                                      style: text.bodySmall,
                                      maxLines: 6,
                                      overflow: TextOverflow.ellipsis),
                                ],
                              ],
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 16),
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              _showAll
                                  ? '全部歌曲 | $_allTotal 首'
                                  : '热门歌曲 | ${_hotSongs.length} 首',
                              style: text.titleSmall,
                            ),
                          ),
                          SegmentedButton<bool>(
                            style: const ButtonStyle(
                              visualDensity: VisualDensity.compact,
                              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                            ),
                            segments: const [
                              ButtonSegment(value: false, label: Text('热门')),
                              ButtonSegment(value: true, label: Text('全部')),
                            ],
                            selected: {_showAll},
                            onSelectionChanged: (s) =>
                                setState(() => _showAll = s.first),
                          ),
                        ],
                      ),
                      const SizedBox(height: 4),
                      if (songs.isEmpty)
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 24),
                          child: Center(
                              child: Text('暂无歌曲', style: text.bodyMedium)),
                        ),
                      ...songs.asMap().entries.map((entry) {
                        final i = entry.key;
                        final song = entry.value;
                        return ListTile(
                          contentPadding: EdgeInsets.zero,
                          leading: SizedBox(
                            width: 32,
                            child: Center(
                                child:
                                    Text('${i + 1}', style: text.bodyMedium)),
                          ),
                          title: Text(song.name,
                              maxLines: 1, overflow: TextOverflow.ellipsis),
                          subtitle: Text(song.artistText,
                              maxLines: 1, overflow: TextOverflow.ellipsis),
                          trailing: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              if (canLike)
                                LikeButton(
                                    songId: song.id,
                                    sourceId: song.sourceId,
                                    size: 22),
                              IconButton(
                                icon: const Icon(Icons.more_vert_rounded,
                                    size: 20),
                                tooltip: '更多操作',
                                onPressed: TouchFeedback.onTap(
                                    () => showSongActions(context, song)),
                              ),
                            ],
                          ),
                          onTap: TouchFeedback.onTap(() => context
                              .read<PlayerController>()
                              .playQueue(songs, i)),
                        );
                      }),
                      if (_showAll && _allMore)
                        Padding(
                          padding: const EdgeInsets.only(top: 8),
                          child: Center(
                            child: OutlinedButton.icon(
                              onPressed: _loadingMore ? null : _loadMore,
                              icon: _loadingMore
                                  ? const SizedBox(
                                      width: 16,
                                      height: 16,
                                      child: CircularProgressIndicator(
                                          strokeWidth: 2))
                                  : const Icon(Icons.expand_more_rounded),
                              label: Text(_loadingMore
                                  ? '加载中…'
                                  : '加载更多 | 已加载 ${_allSongs.length} / $_allTotal 首'),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
    );
  }
}
