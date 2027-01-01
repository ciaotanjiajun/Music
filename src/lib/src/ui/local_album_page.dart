/// 本地专辑页：与在线侧 [AlbumPage] 同一形态（左封面 + 信息 + 播放，右曲目表）。
///
/// 数据**全部来自本地曲库**（[AlbumBucket]），不发任何网络请求：断网、插件缺席、
/// 一行 cookie 都没有，这页照样能开、能播。
library;

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../library/library_service.dart';
import '../library/local_track.dart';
import '../state/player_controller.dart';
import 'local_track_menu.dart';
import 'local_widgets.dart';
import 'mini_player.dart';
import 'page_chrome.dart';
import 'pull_refresh.dart';

class LocalAlbumPage extends StatefulWidget {
  const LocalAlbumPage({super.key, required this.album});

  final AlbumBucket album;

  @override
  State<LocalAlbumPage> createState() => _LocalAlbumPageState();
}

class _LocalAlbumPageState extends State<LocalAlbumPage> {
  final _refreshGate = RefreshGate();

  AlbumBucket get _album {
    final lib = LibraryService.instance;
    if (lib.loaded) {
      for (final a in lib.albums) {
        if (a.name == widget.album.name && a.artist == widget.album.artist) {
          return a;
        }
      }
    }
    return widget.album;
  }

  Future<void> _onRefresh() => _refreshGate.run(() async {
        final lib = LibraryService.instance;
        try {
          await lib.scan(silent: true);
          if (!mounted) return;
          final err = lib.error;
          if (err != null) {
            showRefreshFailure(context, err);
            return;
          }
          setState(() {});
        } catch (e) {
          if (mounted) showRefreshFailure(context, '刷新失败：$e');
        }
      });

  void _play(BuildContext context, int index) {
    final album = _album;
    if (album.tracks.isEmpty) return;
    context.read<PlayerController>().playQueue(
      [for (final t in album.tracks) t.toSong()],
      index,
    );
  }

  void _shuffle(BuildContext context) {
    final album = _album;
    if (album.tracks.isEmpty) return;
    final list = List<LocalTrack>.from(album.tracks)..shuffle();
    context.read<PlayerController>().playQueue(
      [for (final t in list) t.toSong()],
      0,
    );
  }

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final scheme = Theme.of(context).colorScheme;
    final currentPath =
        context.select<PlayerController, String?>((p) => p.current?.filePath);
    final album = _album;
    final total = localTotalDuration(album.tracks);
    final meta = [
      if (album.artist.isNotEmpty) album.artist,
      if (album.year > 0) '${album.year} 年',
      '${album.tracks.length} 首',
      if (total.isNotEmpty) total,
    ].join(' | ');

    return Scaffold(
      bottomNavigationBar: const PushedMiniPlayerBar(),
      appBar: AppBar(
        title: Text(album.name, maxLines: 1, overflow: TextOverflow.ellipsis),
      ),
      body: RefreshIndicator(
        key: const ValueKey('local-album-refresh'),
        onRefresh: _onRefresh,
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: EdgeInsets.fromLTRB(16, 8, 16, pageBottomInset(context, 24)),
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                LocalCover(path: album.coverPath, size: 150, radius: 20),
                const SizedBox(width: 20),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(album.name,
                          style: text.titleLarge,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis),
                      const SizedBox(height: 6),
                      Text(meta,
                          style: text.bodySmall
                              ?.copyWith(color: scheme.onSurfaceVariant)),
                      const SizedBox(height: 14),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          FilledButton.icon(
                            onPressed: () => _play(context, 0),
                            icon: const Icon(Icons.play_arrow_rounded),
                            label: const Text('播放专辑'),
                          ),
                          OutlinedButton.icon(
                            onPressed: () => _shuffle(context),
                            icon: const Icon(Icons.shuffle_rounded, size: 18),
                            label: const Text('随机播放'),
                          ),
                          if (album.tracks.isNotEmpty)
                            OutlinedButton.icon(
                              onPressed: () => showLocalTracksToPlaylistSheet(
                                  context, album.tracks),
                              icon: const Icon(Icons.playlist_add_rounded,
                                  size: 18),
                              label: const Text('整张加入歌单'),
                            ),
                        ],
                      ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 16),
            Divider(height: 1, color: scheme.outlineVariant),
            const SizedBox(height: 8),
            for (var i = 0; i < album.tracks.length; i++)
              LocalTrackTile(
                track: album.tracks[i],
                playing: currentPath != null &&
                    currentPath.toLowerCase() ==
                        album.tracks[i].path.toLowerCase(),
                // 专辑内有音轨号就用音轨号（碟内序号才是用户认的那个 1、2、3）。
                indexLabel: album.tracks[i].trackNo > 0
                    ? '${album.tracks[i].trackNo}'
                    : '${i + 1}',
                showAlbum: false,
                onTap: () => _play(context, i),
                onMenu: () => showLocalTrackMenu(context, [album.tracks[i]]),
                contextMenuBuilder: (_) => buildLocalTrackContextMenuItems(
                    context, [album.tracks[i]]),
              ),
          ],
        ),
      ),
    );
  }
}
