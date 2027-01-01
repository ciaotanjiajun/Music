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

/// 专辑信息页：专辑简介 + 曲目列表。
class AlbumPage extends StatefulWidget {
  final int albumId;
  final String albumName;
  const AlbumPage({super.key, required this.albumId, required this.albumName});

  @override
  State<AlbumPage> createState() => _AlbumPageState();
}

class _AlbumPageState extends State<AlbumPage> {
  SourceAlbum? _album;
  List<Song> _songs = [];
  bool _loading = true;
  String? _error;
  final _refreshGate = RefreshGate();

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
    try {
      final detail =
          await context.read<MusicSource>().albumDetail(widget.albumId);
      _album = detail.album;
      _songs = detail.tracks;
    } catch (e) {
      _error = '专辑信息加载失败：$e';
    }
    if (mounted) setState(() => _loading = false);
  }

  Future<void> _onRefresh() => _refreshGate.run(() async {
        final api = context.read<MusicSource>();
        try {
          final detail = await api.albumDetail(widget.albumId);
          if (!mounted) return;
          setState(() {
            _album = detail.album;
            _songs = detail.tracks;
            _error = null;
          });
        } catch (e) {
          if (mounted) showRefreshFailure(context, '刷新失败：$e');
        }
      });

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final canLike = context.read<MusicSource>().canLikeSongs;
    final name =
        (_album?.name.isNotEmpty ?? false) ? _album!.name : widget.albumName;
    final cover = _album?.coverUrl ?? '';
    final artistName = _album?.artistName ?? '';
    final publishTime = _album?.publishTimeMs ?? 0;
    String date = '';
    if (publishTime > 0) {
      final d = DateTime.fromMillisecondsSinceEpoch(publishTime);
      date =
          '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
    }
    return Scaffold(
      bottomNavigationBar: const PushedMiniPlayerBar(),
      appBar: AppBar(
          title: Text(name, maxLines: 1, overflow: TextOverflow.ellipsis)),
      body: _loading
          ? RefreshableStateView(
              refreshKey: const ValueKey('album-refresh'),
              onRefresh: _onRefresh,
              child: const CircularProgressIndicator(),
            )
          : _error != null
              ? RefreshableStateView(
                  refreshKey: const ValueKey('album-refresh'),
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
                  key: const ValueKey('album-refresh'),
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
                                      child: const Icon(Icons.album, size: 40),
                                    )),
                          ),
                          const SizedBox(width: 16),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(name,
                                    style: text.titleMedium, maxLines: 2),
                                const SizedBox(height: 6),
                                Text(
                                  [
                                    if (artistName.isNotEmpty) artistName,
                                    if (date.isNotEmpty) '发行 $date'
                                  ].join(' | '),
                                  style: text.bodySmall,
                                ),
                                const SizedBox(height: 12),
                                FilledButton.icon(
                                    onPressed: _songs.isEmpty
                                        ? null
                                        : () => context
                                            .read<PlayerController>()
                                            .playQueue(_songs, 0),
                                    icon: const Icon(Icons.play_arrow_rounded),
                                    label: const Text('播放专辑')),
                              ],
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 16),
                      ..._songs.asMap().entries.map((entry) {
                        final i = entry.key;
                        final song = entry.value;
                        final tile = ListTile(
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
                              .playQueue(_songs, i)),
                        );
                        return onlineSongContextMenuRegion(
                          context: context,
                          song: song,
                          child: tile,
                        );
                      }),
                    ],
                  ),
                ),
    );
  }
}
