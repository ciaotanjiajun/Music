import 'net_image.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models/models.dart';
import '../netease/ncm_api.dart';
import '../state/player_controller.dart';
import 'song_sheets.dart';

/// “搜索”页：搜索歌曲并直接播放。
class SearchPage extends StatefulWidget {
  const SearchPage({super.key});

  @override
  State<SearchPage> createState() => _SearchPageState();
}

class _SearchPageState extends State<SearchPage> {
  final _controller = TextEditingController();
  List<Song> _results = [];
  bool _loading = false;
  bool _searched = false;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _search(String keyword) async {
    final kw = keyword.trim();
    if (kw.isEmpty) return;
    setState(() {
      _loading = true;
      _searched = true;
    });
    try {
      final json = await context.read<NcmApi>().search(kw);
      final songsNode = (json['result'] as Map?)?['songs'];
      _results = (songsNode as List? ?? const [])
          .whereType<Map>()
          .map((e) => Song.fromJson(Map<String, dynamic>.from(e)))
          .toList();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('搜索失败：$e')));
      }
    }
    if (mounted) setState(() => _loading = false);
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
          child: TextField(
            controller: _controller,
            textInputAction: TextInputAction.search,
            onSubmitted: _search,
            decoration: InputDecoration(
              hintText: '搜索歌曲 / 歌手',
              prefixIcon: const Icon(Icons.search_rounded),
              suffixIcon: IconButton(
                icon: const Icon(Icons.play_circle_fill_rounded),
                tooltip: '搜索并播放',
                onPressed: () => _search(_controller.text),
              ),
            ),
          ),
        ),
        if (_loading)
          const Padding(
            padding: EdgeInsets.all(32),
            child: CircularProgressIndicator(),
          )
        else if (_searched && _results.isEmpty)
          const Padding(
            padding: EdgeInsets.all(32),
            child: Text('没有找到相关歌曲'),
          )
        else
          Expanded(
            child: ListView.builder(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
              itemCount: _results.length,
              itemBuilder: (context, i) {
                final song = _results[i];
                return ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: ClipRRect(
                    borderRadius: BorderRadius.circular(12),
                    child: ncmImage(song.coverUrl,
                        width: 48, height: 48, fit: BoxFit.cover,
                        errorBuilder: (_, __, ___) =>
                            const Icon(Icons.music_note_rounded, size: 32)),
                  ),
                  title:
                      Text(song.name, maxLines: 1, overflow: TextOverflow.ellipsis),
                  subtitle: Text(song.artistText,
                      maxLines: 1, overflow: TextOverflow.ellipsis),
                  trailing: IconButton(
                    padding: EdgeInsets.zero,
                    iconSize: 20,
                    tooltip: '添加到歌单',
                    icon: const Icon(Icons.playlist_add_rounded),
                    onPressed: () => showAddToPlaylist(context, song),
                  ),
                  onTap: () =>
                      context.read<PlayerController>().playQueue(_results, i),
                );
              },
            ),
          ),
      ],
    );
  }
}

