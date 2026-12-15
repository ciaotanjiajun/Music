import 'net_image.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models/models.dart';
import '../framework/source/music_source.dart';
import '../state/player_controller.dart';
import 'like_button.dart';
import 'song_sheets.dart';

/// 专辑信息页：专辑简介 + 曲目列表。
class AlbumPage extends StatefulWidget {
  final int albumId;
  final String albumName;
  const AlbumPage({super.key, required this.albumId, required this.albumName});

  @override
  State<AlbumPage> createState() => _AlbumPageState();
}

class _AlbumPageState extends State<AlbumPage> {
  Map<String, dynamic>? _album;
  List<Song> _songs = [];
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
    try {
      final res = await context
          .read<MusicSource>()
          .raw('albumDetail', {'id': widget.albumId});
      final json = res is Map
          ? Map<String, dynamic>.from(res)
          : <String, dynamic>{};
      _album = (json['album'] as Map?)?.cast<String, dynamic>();
      final songs = json['songs'] as List? ?? const [];
      // 专辑接口的曲目常不带 al.picUrl（封面在 album.picUrl 上），
      // 注入专辑封面，避免进了播放队列后「专辑图没了」。
      final albumPic = (_album?['picUrl'] ?? '').toString();
      _songs = songs
          .whereType<Map>()
          .map((e) {
            final m = Map<String, dynamic>.from(e);
            if (albumPic.isNotEmpty) {
              final al = m['al'];
              if (al is Map && (al['picUrl'] ?? '').toString().isEmpty) {
                al['picUrl'] = albumPic;
              } else if (al == null) {
                m['al'] = {'picUrl': albumPic};
              }
            }
            return Song.fromJson(m);
          })
          .toList();
    } catch (e) {
      _error = '专辑信息加载失败：$e';
    }
    if (mounted) setState(() => _loading = false);
  }

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final name = (_album?['name'] ?? widget.albumName).toString();
    final cover = (_album?['picUrl'] ?? '').toString();
    final artist = _album?['artist'];
    final artistName = artist is Map ? (artist['name'] ?? '').toString() : '';
    final publishTime = (_album?['publishTime'] as num?)?.toInt() ?? 0;
    String date = '';
    if (publishTime > 0) {
      final d = DateTime.fromMillisecondsSinceEpoch(publishTime);
      date = '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
    }
    return Scaffold(
      appBar: AppBar(title: Text(name, maxLines: 1, overflow: TextOverflow.ellipsis)),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _error != null
              ? Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(_error!),
                      const SizedBox(height: 12),
                      FilledButton(onPressed: _load, child: const Text('重试')),
                    ],
                  ),
                )
              : ListView(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
                  children: [
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        ClipRRect(
                          borderRadius: BorderRadius.circular(20),
                          child: ncmImage(cover,
                              width: 110, height: 110, fit: BoxFit.cover,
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
                              Text(name, style: text.titleMedium, maxLines: 2),
                              const SizedBox(height: 6),
                              Text(
                                [if (artistName.isNotEmpty) artistName, if (date.isNotEmpty) '发行 $date']
                                    .join(' · '),
                                style: text.bodySmall,
                              ),
                              const SizedBox(height: 12),
                              FilledButton.icon(
                                onPressed: _songs.isEmpty
                                    ? null
                                    : () =>
                                        context.read<PlayerController>().playQueue(_songs, 0),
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
                      return ListTile(
                        contentPadding: EdgeInsets.zero,
                        leading: SizedBox(
                          width: 32,
                          child: Center(child: Text('${i + 1}', style: text.bodyMedium)),
                        ),
                        title: Text(song.name, maxLines: 1, overflow: TextOverflow.ellipsis),
                        subtitle: Text(song.artistText, maxLines: 1, overflow: TextOverflow.ellipsis),
                        trailing: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            LikeButton(songId: song.id, size: 22),
                            IconButton(
                              icon: const Icon(Icons.more_vert_rounded, size: 20),
                              tooltip: '更多操作',
                              onPressed: () => showSongActions(context, song),
                            ),
                          ],
                        ),
                        onTap: () => context.read<PlayerController>().playQueue(_songs, i),
                      );
                    }),
                  ],
                ),
    );
  }
}
