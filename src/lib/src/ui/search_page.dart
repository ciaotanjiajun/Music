import 'source_image.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models/models.dart';
import '../framework/source/music_source.dart';
import '../state/player_controller.dart';
import 'page_chrome.dart';
import 'song_sheets.dart';

/// “搜索”页：搜索歌曲并直接播放。
///
/// 顶部结构与本地曲库页保持一致：页面级 [PageTabs] 下方接 [PageSearchField]，
/// 空态 / 无结果统一用 [PageEmptyState]。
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
  String? _error;
  int _token = 0;

  @override
  void dispose() {
    _token++;
    _controller.dispose();
    super.dispose();
  }

  Future<void> _search(String keyword) async {
    final kw = keyword.trim();
    if (kw.isEmpty) return;
    final token = ++_token;
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() {
      _loading = true;
      _searched = true;
      _error = null;
      _results = [];
    });
    try {
      final items = (await context.read<MusicSource>().searchTracks(kw)).items;
      if (!mounted || token != _token) return;
      _results = items;
    } catch (e) {
      if (!mounted || token != _token) return;
      _error = '$e';
    }
    if (mounted && token == _token) {
      setState(() => _loading = false);
    }
  }

  void _clear() {
    _token++;
    _controller.clear();
    setState(() {
      _results = [];
      _loading = false;
      _searched = false;
      _error = null;
    });
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Column(
      children: [
        PageSearchField(
          controller: _controller,
          hintText: '搜索歌曲、歌手',
          onChanged: (_) => setState(() {}),
          onSubmitted: _search,
          suffixIcon: _controller.text.isEmpty
              ? null
              : PageSearchAction(
                  icon: Icons.close_rounded,
                  tooltip: '清除',
                  onPressed: _clear,
                ),
        ),
        Expanded(child: _body(context, scheme)),
      ],
    );
  }

  Widget _body(BuildContext context, ColorScheme scheme) {
    if (_loading) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_error != null) {
      return const PageEmptyState(
        icon: Icons.cloud_off_rounded,
        title: '搜索失败',
        subtitle: '请检查网络后重试',
      );
    }
    if (!_searched) {
      return const PageEmptyState(
        icon: Icons.search_rounded,
        title: '搜索歌曲',
        subtitle: '输入歌名、歌手，按回车开始搜索',
      );
    }
    if (_results.isEmpty) {
      return const PageEmptyState(
        icon: Icons.search_off_rounded,
        title: '没有找到相关歌曲',
        subtitle: '换个关键词再试试',
      );
    }
    return ListView.builder(
      padding: EdgeInsets.fromLTRB(8, 0, 8, homeScrollBottom(context, 24)),
      itemCount: _results.length,
      itemBuilder: (context, i) {
        final song = _results[i];
        final artist = song.artistText;
        return ListTile(
          dense: true,
          contentPadding: const EdgeInsets.symmetric(horizontal: 12),
          leading: ClipRRect(
            borderRadius: BorderRadius.circular(10),
            child: sourceImage(
              song.coverUrl,
              width: 44,
              height: 44,
              fit: BoxFit.cover,
              errorBuilder: (_, __, ___) => Container(
                width: 44,
                height: 44,
                color: scheme.surfaceContainerHighest,
                alignment: Alignment.center,
                child: Icon(Icons.music_note_rounded,
                    size: 22, color: scheme.onSurfaceVariant),
              ),
            ),
          ),
          title: Text(
            song.name,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontWeight: FontWeight.w500),
          ),
          subtitle: artist.isEmpty
              ? null
              : Text(
                  artist,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                      fontSize: 13, color: scheme.onSurfaceVariant),
                ),
          trailing: Tooltip(
            message: '添加到歌单',
            child: InkResponse(
              onTap: () => showAddToPlaylist(context, song),
              radius: 20,
              child: Padding(
                padding: const EdgeInsets.all(8),
                child: Icon(Icons.playlist_add_rounded,
                    size: 20, color: scheme.onSurfaceVariant),
              ),
            ),
          ),
          onTap: () =>
              context.read<PlayerController>().playQueue(_results, i),
        );
      },
    );
  }
}