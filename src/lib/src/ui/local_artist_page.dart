/// 本地艺术家页：与在线侧 [ArtistPage] 同一形态（左头像 + 信息 + 播放，先专辑后歌曲）。
///
/// 只读本地曲库，不发网络请求。
library;

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../library/library_service.dart';
import '../library/local_track.dart';
import '../state/player_controller.dart';
import 'local_album_page.dart';
import 'local_track_menu.dart';
import 'local_widgets.dart';
import 'mini_player.dart';
import 'page_chrome.dart';
import 'pull_refresh.dart';

class LocalArtistPage extends StatefulWidget {
  const LocalArtistPage({super.key, required this.artist});

  final ArtistBucket artist;

  @override
  State<LocalArtistPage> createState() => _LocalArtistPageState();
}

class _LocalArtistPageState extends State<LocalArtistPage> {
  final _refreshGate = RefreshGate();

  ArtistBucket get _artist {
    final lib = LibraryService.instance;
    if (lib.loaded) {
      for (final a in lib.artists) {
        if (a.name == widget.artist.name) return a;
      }
    }
    return widget.artist;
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

  void _playAll(BuildContext context) {
    final artist = _artist;
    if (artist.tracks.isEmpty) return;
    context.read<PlayerController>().playQueue(
      [for (final t in artist.tracks) t.toSong()],
      0,
    );
  }

  void _shuffle(BuildContext context) {
    final artist = _artist;
    if (artist.tracks.isEmpty) return;
    final list = List<LocalTrack>.from(artist.tracks)..shuffle();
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
    final artist = _artist;
    final albums = artist.albums;
    // 歌手页的「歌曲」按专辑顺序排（专辑名 → 碟号 → 音轨号），跟专辑页的读法一致；
    // 直接拿聚合里的原始列表会按磁盘枚举顺序跳来跳去。
    final songs = [...artist.tracks]..sort((a, b) {
        final byAlbum =
            a.albumKey.toLowerCase().compareTo(b.albumKey.toLowerCase());
        if (byAlbum != 0) return byAlbum;
        if (a.discNo != b.discNo) return a.discNo.compareTo(b.discNo);
        if (a.trackNo != b.trackNo) return a.trackNo.compareTo(b.trackNo);
        return a.title.toLowerCase().compareTo(b.title.toLowerCase());
      });

    return Scaffold(
      bottomNavigationBar: const PushedMiniPlayerBar(),
      appBar: AppBar(
        title: Text(artist.name, maxLines: 1, overflow: TextOverflow.ellipsis),
      ),
      body: RefreshIndicator(
        key: const ValueKey('local-artist-refresh'),
        onRefresh: _onRefresh,
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: EdgeInsets.fromLTRB(16, 8, 16, pageBottomInset(context, 24)),
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                LocalCover(path: artist.coverPath, size: 130, circular: true),
                const SizedBox(width: 20),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(artist.name,
                          style: text.titleLarge,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis),
                      const SizedBox(height: 6),
                      Text(
                          '${artist.albumCount} 张专辑 | ${artist.tracks.length} 首',
                          style: text.bodySmall
                              ?.copyWith(color: scheme.onSurfaceVariant)),
                      const SizedBox(height: 14),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          FilledButton.icon(
                            onPressed: () => _playAll(context),
                            icon: const Icon(Icons.play_arrow_rounded),
                            label: const Text('播放全部'),
                          ),
                          OutlinedButton.icon(
                            onPressed: () => _shuffle(context),
                            icon: const Icon(Icons.shuffle_rounded, size: 18),
                            label: const Text('随机播放'),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 20),
            if (albums.isNotEmpty) ...[
              Text('专辑', style: text.titleSmall),
              const SizedBox(height: 4),
              for (final a in albums)
                ListTile(
                  contentPadding: const EdgeInsets.symmetric(horizontal: 4),
                  leading: LocalCover(path: a.coverPath, size: 52, radius: 10),
                  title: Text(a.name,
                      maxLines: 1, overflow: TextOverflow.ellipsis),
                  subtitle: Text(
                    [
                      if (a.year > 0) '${a.year}',
                      '${a.tracks.length} 首',
                    ].join(' | '),
                    style:
                        TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
                  ),
                  trailing: const Icon(Icons.chevron_right_rounded),
                  onTap: () => Navigator.of(context).push(
                    MaterialPageRoute(builder: (_) => LocalAlbumPage(album: a)),
                  ),
                ),
              const SizedBox(height: 16),
            ],
            Row(
              children: [
                Text('歌曲 | ${songs.length} 首', style: text.titleSmall),
              ],
            ),
            const SizedBox(height: 4),
            for (var i = 0; i < songs.length; i++)
              LocalTrackTile(
                track: songs[i],
                playing: currentPath != null &&
                    currentPath.toLowerCase() == songs[i].path.toLowerCase(),
                indexLabel: '${i + 1}',
                onTap: () {
                  context.read<PlayerController>().playQueue(
                    [for (final t in songs) t.toSong()],
                    i,
                  );
                },
                onMenu: () => showLocalTrackMenu(context, [songs[i]]),
                contextMenuBuilder: (_) =>
                    buildLocalTrackContextMenuItems(context, [songs[i]]),
              ),
          ],
        ),
      ),
    );
  }
}
