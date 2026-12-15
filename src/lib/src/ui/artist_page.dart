import 'net_image.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models/models.dart';
import '../framework/source/music_source.dart';
import '../state/player_controller.dart';
import 'like_button.dart';
import 'song_sheets.dart';

/// 歌手信息页：歌手简介 + 热门歌曲 / 全部歌曲（分页加载）。
class ArtistPage extends StatefulWidget {
  final int artistId;
  final String artistName;
  const ArtistPage({super.key, required this.artistId, required this.artistName});

  @override
  State<ArtistPage> createState() => _ArtistPageState();
}

class _ArtistPageState extends State<ArtistPage> {
  Map<String, dynamic>? _artist;
  List<Song> _hotSongs = [];
  final List<Song> _allSongs = [];
  int _allTotal = 0;
  bool _allMore = true;
  bool _loadingMore = false;
  bool _showAll = false; // false=热门 50 首 / true=全部歌曲
  bool _loading = true;
  String? _error;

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
      final results = await Future.wait([
        api.raw('artistDetail', {'id': widget.artistId}),
        api.raw('artistSongs',
            {'id': widget.artistId, 'offset': 0, 'limit': 100}),
      ]);
      final detail = results[0] is Map
          ? Map<String, dynamic>.from(results[0] as Map)
          : <String, dynamic>{};
      final all = results[1] is Map
          ? Map<String, dynamic>.from(results[1] as Map)
          : <String, dynamic>{};
      _artist = (detail['artist'] as Map?)?.cast<String, dynamic>();
      _hotSongs = ((detail['hotSongs'] as List?) ?? const [])
          .whereType<Map>()
          .map((e) => Song.fromJson(Map<String, dynamic>.from(e)))
          .toList();
      _allSongs
        ..clear()
        ..addAll(((all['songs'] as List?) ?? const [])
            .whereType<Map>()
            .map((e) => Song.fromJson(Map<String, dynamic>.from(e))));
      _allTotal = (all['total'] as num?)?.toInt() ?? _allSongs.length;
      _allMore = all['more'] == true;
    } catch (e) {
      _error = '歌手信息加载失败：$e';
    }
    if (mounted) setState(() => _loading = false);
  }

  /// 全部歌曲：再拉一页（100 首）。
  Future<void> _loadMore() async {
    if (_loadingMore || !_allMore) return;
    setState(() => _loadingMore = true);
    try {
      final api = context.read<MusicSource>();
      final res = await api.raw('artistSongs', {
        'id': widget.artistId,
        'offset': _allSongs.length,
        'limit': 100,
      });
      final json = res is Map
          ? Map<String, dynamic>.from(res)
          : <String, dynamic>{};
      final page = ((json['songs'] as List?) ?? const [])
          .whereType<Map>()
          .map((e) => Song.fromJson(Map<String, dynamic>.from(e)))
          .toList();
      final existing = _allSongs.map((s) => s.id).toSet();
      _allSongs.addAll(page.where((s) => !existing.contains(s.id)));
      _allTotal = (json['total'] as num?)?.toInt() ?? _allTotal;
      _allMore = json['more'] == true;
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
    final name = (_artist?['name'] ?? widget.artistName).toString();
    final cover = (_artist?['img1v1Url'] ?? _artist?['picUrl'] ?? '').toString();
    final brief = (_artist?['briefDesc'] ?? '').toString();
    final songs = _songs;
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
                                    child: const Icon(Icons.person, size: 40),
                                  )),
                        ),
                        const SizedBox(width: 16),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(name, style: text.titleMedium, maxLines: 2),
                              const SizedBox(height: 12),
                              FilledButton.icon(
                                onPressed: songs.isEmpty
                                    ? null
                                    : () =>
                                        context.read<PlayerController>().playQueue(songs, 0),
                                icon: const Icon(Icons.play_arrow_rounded),
                                label: Text(_showAll ? '播放全部歌曲' : '播放热门歌曲')),
                              if (brief.trim().isNotEmpty) ...[
                                const SizedBox(height: 12),
                                Text(brief.trim(),
                                    style: text.bodySmall, maxLines: 6, overflow: TextOverflow.ellipsis),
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
                                ? '全部歌曲（$_allTotal 首）'
                                : '热门歌曲（${_hotSongs.length} 首）',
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
                        onTap: () => context.read<PlayerController>().playQueue(songs, i),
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
                                    child:
                                        CircularProgressIndicator(strokeWidth: 2))
                                : const Icon(Icons.expand_more_rounded),
                            label: Text(_loadingMore
                                ? '加载中…'
                                : '加载更多（已加载 ${_allSongs.length} / $_allTotal 首）'),
                          ),
                        ),
                      ),
                  ],
                ),
    );
  }
}
