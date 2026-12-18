import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import 'source_image.dart';
import '../framework/source/music_source.dart';
import '../models/models.dart';
import '../state/player_controller.dart';
import 'page_chrome.dart';
import 'playlist_detail_page.dart';

/// 播客 / 听书页：
/// 「播客」= 在线源推荐节目（可直接播放）；「听书」= 搜索有声书 / 电台节目。
class PodcastsPage extends StatefulWidget {
  const PodcastsPage({super.key});

  @override
  State<PodcastsPage> createState() => _PodcastsPageState();
}

class _PodcastsPageState extends State<PodcastsPage>
    with SingleTickerProviderStateMixin {
  late final TabController _tab = TabController(length: 2, vsync: this);

  @override
  void dispose() {
    _tab.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // 二级分段与歌单页同一套 chips：比插件页顶部的一级分段小一号。
        Padding(
          padding: const EdgeInsets.fromLTRB(kPageGutter, 16, kPageGutter, 8),
          child: AnimatedBuilder(
            animation: _tab,
            builder: (context, _) => PageSubTabs(
              labels: const ['播客', '听书'],
              selected: _tab.index,
              onSelected: (i) => _tab.animateTo(i),
            ),
          ),
        ),
        Expanded(
          child: TabBarView(
            controller: _tab,
            children: const [_DjTab(), _AudiobookTab()],
          ),
        ),
      ],
    );
  }
}

// ---------------------------------------------------------------- 播客

class _DjTab extends StatefulWidget {
  const _DjTab();

  @override
  State<_DjTab> createState() => _DjTabState();
}

class _DjTabState extends State<_DjTab> {
  List<SourcePodcastEpisode> _items = [];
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
      final list =
          await context.read<MusicSource>().recommendPodcasts(limit: 20);
      if (mounted) setState(() => _items = list);
    } catch (e) {
      if (mounted) _error = '播客加载失败：$e';
    }
    if (mounted) setState(() => _loading = false);
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) return const Center(child: CircularProgressIndicator());
    if (_error != null) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(_error!),
            const SizedBox(height: 12),
            FilledButton(onPressed: _load, child: const Text('重试')),
          ],
        ),
      );
    }
    return RefreshIndicator(
      onRefresh: _load,
      child: ListView.separated(
        padding: EdgeInsets.fromLTRB(16, 12, 16, homeScrollBottom(context, 24)),
        itemCount: _items.length,
        separatorBuilder: (_, __) => const SizedBox(height: 6),
        itemBuilder: (context, i) {
          final ep = _items[i];
          final song = ep.song;
          final showName = ep.showName;
          return Card(
            child: ListTile(
              contentPadding:
                  const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
              leading: ClipRRect(
                borderRadius: BorderRadius.circular(12),
                child: sourceImage(song.coverUrl,
                    width: 64,
                    height: 64,
                    fit: BoxFit.cover,
                    errorBuilder: (_, __, ___) =>
                        const Icon(Icons.podcasts_rounded, size: 36)),
              ),
              title:
                  Text(song.name, maxLines: 1, overflow: TextOverflow.ellipsis),
              subtitle: Text(
                '${showName.isEmpty ? '播客' : showName}'
                '${song.durationMs > 0 ? ' · ${_min(song.durationMs)} 分钟' : ''}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              trailing: IconButton(
                tooltip: '该播客的更多节目',
                icon: const Icon(Icons.queue_music_rounded),
                onPressed: () => _openRadio(
                    ep.showId, showName.isEmpty ? song.name : showName),
              ),
              onTap: () =>
                  context.read<PlayerController>().playQueue([song], 0),
            ),
          );
        },
      ),
    );
  }

  String _min(int ms) => (ms / 60000).toStringAsFixed(1);

  Future<void> _openRadio(int showId, String title) async {
    if (showId == 0) return;
    final api = context.read<MusicSource>();
    List<SourcePodcastEpisode> episodes = [];
    try {
      episodes = await api.podcastEpisodes(showId,
          limit: 50, offset: 0, asc: true, showName: title);
    } catch (_) {}
    if (!mounted) return;
    showEpisodesSheet(context, title, episodes);
  }
}

/// 节目单底部弹层（播客页 / 听书页共用）。
void showEpisodesSheet(
    BuildContext context, String title, List<SourcePodcastEpisode> episodes) {
  showModalBottomSheet<void>(
    context: context,
    builder: (ctx) => SafeArea(
      child: SizedBox(
        height: 480,
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.all(16),
              child: Text(title,
                  style: const TextStyle(
                      fontSize: 16, fontWeight: FontWeight.w700)),
            ),
            Expanded(
              child: episodes.isEmpty
                  ? const Center(child: Text('暂无节目'))
                  : ListView.builder(
                      itemCount: episodes.length,
                      itemBuilder: (ctx2, i) {
                        final song = episodes[i].song;
                        return ListTile(
                          dense: true,
                          leading:
                              const Icon(Icons.play_circle_outline_rounded),
                          title: Text(song.name,
                              maxLines: 1, overflow: TextOverflow.ellipsis),
                          subtitle: Text(
                              '${song.durationMs / 60000}'
                                  .replaceAll(RegExp(r'\.0$'), ''),
                              maxLines: 1),
                          onTap: () {
                            Navigator.pop(ctx);
                            ctx.read<PlayerController>().playQueue([song], 0);
                          },
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
    ),
  );
}

// ---------------------------------------------------------------- 听书

class _AudiobookTab extends StatefulWidget {
  const _AudiobookTab();

  @override
  State<_AudiobookTab> createState() => _AudiobookTabState();
}

class _AudiobookTabState extends State<_AudiobookTab> {
  final _controller = TextEditingController(text: '有声书');
  List<Playlist> _playlists = [];
  List<SourcePodcastShow> _radios = [];
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _search();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _search() async {
    final kw = _controller.text.trim();
    if (kw.isEmpty) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    final api = context.read<MusicSource>();
    try {
      final pl = await api.searchPlaylists(kw, limit: 30);
      final dj = await api.searchPodcastShows(kw, limit: 15);
      if (!mounted) return;
      _playlists = pl.items;
      _radios = dj.items;
    } catch (e) {
      if (mounted) _error = '搜索失败：$e';
    }
    if (mounted) setState(() => _loading = false);
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
          child: TextField(
            controller: _controller,
            textInputAction: TextInputAction.search,
            onSubmitted: (_) => _search(),
            decoration: InputDecoration(
              hintText: '搜有声书、评书、广播剧…',
              prefixIcon: const Icon(Icons.search_rounded),
              suffixIcon: IconButton(
                  icon: const Icon(Icons.arrow_forward_rounded),
                  onPressed: _search),
            ),
          ),
        ),
        Expanded(
          child: _loading
              ? const Center(child: CircularProgressIndicator())
              : _error != null
                  ? Center(child: Text(_error!))
                  : RefreshIndicator(
                      onRefresh: _search,
                      child: ListView(
                        padding: EdgeInsets.fromLTRB(
                            16, 8, 16, homeScrollBottom(context, 24)),
                        children: [
                          if (_playlists.isNotEmpty) ...[
                            const _SectionTitle('有声书 / 歌单'),
                            for (final p in _playlists) _playlistTile(p),
                          ],
                          if (_radios.isNotEmpty) ...[
                            const SizedBox(height: 12),
                            const _SectionTitle('电台 / 播客'),
                            for (final r in _radios) _radioTile(r),
                          ],
                          if (_playlists.isEmpty && _radios.isEmpty)
                            const Center(
                              child: Padding(
                                padding: EdgeInsets.all(32),
                                child: Text('没有找到相关内容，换个关键词试试'),
                              ),
                            ),
                        ],
                      ),
                    ),
        ),
      ],
    );
  }

  Widget _playlistTile(Playlist p) {
    return Card(
      child: ListTile(
        leading: ClipRRect(
          borderRadius: BorderRadius.circular(12),
          child: sourceImage(p.coverUrl,
              width: 56,
              height: 56,
              fit: BoxFit.cover,
              errorBuilder: (_, __, ___) =>
                  const Icon(Icons.menu_book_rounded, size: 32)),
        ),
        title: Text(p.name, maxLines: 1, overflow: TextOverflow.ellipsis),
        subtitle: Text('${p.trackCount} 首 · ${p.creatorName}'),
        trailing: const Icon(Icons.chevron_right_rounded),
        onTap: () => Navigator.push(
          context,
          MaterialPageRoute(builder: (_) => PlaylistDetailPage(playlist: p)),
        ),
      ),
    );
  }

  Widget _radioTile(SourcePodcastShow r) {
    return Card(
      child: ListTile(
        leading: ClipRRect(
          borderRadius: BorderRadius.circular(12),
          child: sourceImage(r.coverUrl,
              width: 56,
              height: 56,
              fit: BoxFit.cover,
              errorBuilder: (_, __, ___) =>
                  const Icon(Icons.podcasts_rounded, size: 32)),
        ),
        title: Text(r.name, maxLines: 1, overflow: TextOverflow.ellipsis),
        subtitle:
            Text(r.description, maxLines: 1, overflow: TextOverflow.ellipsis),
        trailing: const Icon(Icons.chevron_right_rounded),
        onTap: () => _openRadio(r.id, r.name),
      ),
    );
  }

  Future<void> _openRadio(int showId, String title) async {
    if (showId == 0) return;
    final api = context.read<MusicSource>();
    List<SourcePodcastEpisode> episodes = [];
    try {
      episodes = await api.podcastEpisodes(showId,
          limit: 50, offset: 0, asc: true, showName: title);
    } catch (_) {}
    if (!mounted) return;
    showEpisodesSheet(context, title, episodes);
  }
}

class _SectionTitle extends StatelessWidget {
  const _SectionTitle(this.text);
  final String text;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Text(text,
          style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w800)),
    );
  }
}
