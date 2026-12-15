import 'net_image.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models/models.dart';
import '../framework/source/music_source.dart';
import '../state/player_controller.dart';
import 'playlist_detail_page.dart';

/// 播客 / 听书页：
/// 「播客」= 网易云推荐播客节目（可直接播放）；「听书」= 搜索有声书/电台收听。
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
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
          child: TabBar(
            controller: _tab,
            isScrollable: true,
            tabAlignment: TabAlignment.start,
            tabs: const [Tab(text: '播客'), Tab(text: '听书')],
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
  List<dynamic> _items = [];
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
      final res =
          await context.read<MusicSource>().raw('djProgramRecommend', {'limit': 20});
      final list = res is List ? res : const [];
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
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
        itemCount: _items.length,
        separatorBuilder: (_, __) => const SizedBox(height: 6),
        itemBuilder: (context, i) {
          final item = Map<String, dynamic>.from(_items[i] as Map);
          final program = Map<String, dynamic>.from(item['program'] as Map? ?? {});
          final radio = Map<String, dynamic>.from(program['radio'] as Map? ?? {});
          final cover = (program['coverUrl'] ?? item['picUrl'] ?? '').toString();
          final radioName = (radio['name'] ?? '').toString();
          final durationMs = (program['duration'] as num?)?.toInt() ?? 0;
          final song = Song(
            id: ((program['mainSong'] is Map
                        ? (program['mainSong'] as Map)['id']
                        : program['id']) as num?)
                    ?.toInt() ??
                0,
            name: (program['name'] ?? item['name'] ?? '').toString(),
            artists: [if (radioName.isNotEmpty) radioName else '播客'],
            album: radioName,
            coverUrl: cover,
            durationMs: durationMs,
          );
          return Card(
            child: ListTile(
              contentPadding:
                  const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
              leading: ClipRRect(
                borderRadius: BorderRadius.circular(12),
                child: ncmImage(cover,
                    width: 64, height: 64, fit: BoxFit.cover,
                    errorBuilder: (_, __, ___) =>
                        const Icon(Icons.podcasts_rounded, size: 36)),
              ),
              title: Text(song.name,
                  maxLines: 1, overflow: TextOverflow.ellipsis),
              subtitle: Text(
                '${radioName.isEmpty ? '播客' : radioName}'
                '${durationMs > 0 ? ' · ${_min(durationMs)} 分钟' : ''}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              trailing: IconButton(
                tooltip: '该播客的更多节目',
                icon: const Icon(Icons.queue_music_rounded),
                onPressed: () => _openRadio(radio['id'] as num? ?? 0,
                    (radio['name'] ?? song.name).toString()),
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

  Future<void> _openRadio(num radioId, String title) async {
    if (radioId == 0) return;
    final api = context.read<MusicSource>();
    List<dynamic> programs = [];
    try {
      final res = await api.raw('djPrograms', {
        'radioId': radioId.toInt(),
        'limit': 50,
        'offset': 0,
        'asc': true,
      });
      programs = res is List ? res : [];
    } catch (_) {}
    if (!mounted) return;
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
                child: programs.isEmpty
                    ? const Center(child: Text('暂无节目'))
                    : ListView.builder(
                        itemCount: programs.length,
                        itemBuilder: (ctx2, i) {
                          final p =
                              Map<String, dynamic>.from(programs[i] as Map);
                          final mainSong =
                              Map<String, dynamic>.from(p['mainSong'] as Map? ?? {});
                          final cover =
                              (p['coverUrl'] ?? mainSong['picUrl'] ?? '')
                                  .toString();
                          final song = Song(
                            id: (mainSong['id'] as num?)?.toInt() ?? 0,
                            name: (p['name'] ?? '').toString(),
                            artists: [title],
                            album: title,
                            coverUrl: cover,
                            durationMs: (p['duration'] as num?)?.toInt() ?? 0,
                          );
                          return ListTile(
                            dense: true,
                            leading: const Icon(Icons.play_circle_outline_rounded),
                            title: Text(song.name,
                                maxLines: 1, overflow: TextOverflow.ellipsis),
                            subtitle: Text(
                                '${((p['duration'] as num?)?.toInt() ?? 0) / 60000}'
                                    .replaceAll(RegExp(r'\.0$'), ''),
                                maxLines: 1),
                            onTap: () {
                              Navigator.pop(ctx);
                              context
                                  .read<PlayerController>()
                                  .playQueue([song], 0);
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
}

// ---------------------------------------------------------------- 听书

class _AudiobookTab extends StatefulWidget {
  const _AudiobookTab();

  @override
  State<_AudiobookTab> createState() => _AudiobookTabState();
}

class _AudiobookTabState extends State<_AudiobookTab> {
  final _controller = TextEditingController(text: '有声书');
  List<dynamic> _playlists = [];
  List<dynamic> _radios = [];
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
      final plRes = await api.raw('search', {
        'keyword': kw,
        'type': 1000,
        'limit': 30,
      });
      final pl = plRes is Map ? Map<String, dynamic>.from(plRes) : <String, dynamic>{};
      if (!mounted) return;
      _playlists = ((pl['result'] as Map?)?['playlists'] as List?) ?? const [];
      _radios = ((pl['result'] as Map?)?['djRadios'] as List?) ?? const [];
      // djRadios 不在歌单搜索结果里时，单独搜一次电台。
      if (_radios.isEmpty) {
        try {
          final djRes = await api.raw('search', {
            'keyword': kw,
            'type': 1009,
            'limit': 15,
          });
          final dj = djRes is Map
              ? Map<String, dynamic>.from(djRes)
              : <String, dynamic>{};
          if (mounted) {
            _radios = ((dj['result'] as Map?)?['djRadios'] as List?) ??
                ((dj['result'] as Map?)?['djprograms'] as List?) ??
                const [];
          }
        } catch (_) {}
      }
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
                        padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
                        children: [
                          if (_playlists.isNotEmpty) ...[
                            const _SectionTitle('有声书 / 歌单'),
                            for (final raw in _playlists)
                              _playlistTile(
                                  Playlist.fromJson(
                                      Map<String, dynamic>.from(raw as Map))),
                          ],
                          if (_radios.isNotEmpty) ...[
                            const SizedBox(height: 12),
                            const _SectionTitle('电台 / 播客'),
                            for (final raw in _radios)
                              _radioTile(Map<String, dynamic>.from(raw as Map)),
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
          child: ncmImage(p.coverUrl,
              width: 56, height: 56, fit: BoxFit.cover,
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

  Widget _radioTile(Map<String, dynamic> r) {
    final id = (r['id'] as num?)?.toInt() ?? 0;
    final name = (r['name'] ?? '').toString();
    final pic = (r['picUrl'] ?? r['coverUrl'] ?? '').toString();
    final desc = (r['desc'] ?? r['rcmdText'] ?? '').toString();
    return Card(
      child: ListTile(
        leading: ClipRRect(
          borderRadius: BorderRadius.circular(12),
          child: ncmImage(pic,
              width: 56, height: 56, fit: BoxFit.cover,
              errorBuilder: (_, __, ___) =>
                  const Icon(Icons.podcasts_rounded, size: 32)),
        ),
        title: Text(name, maxLines: 1, overflow: TextOverflow.ellipsis),
        subtitle: Text(desc,
            maxLines: 1, overflow: TextOverflow.ellipsis),
        trailing: const Icon(Icons.chevron_right_rounded),
        onTap: () => _openRadio(id, name),
      ),
    );
  }

  Future<void> _openRadio(int radioId, String title) async {
    if (radioId == 0) return;
    final api = context.read<MusicSource>();
    List<dynamic> programs = [];
    try {
      final res = await api.raw('djPrograms', {
        'radioId': radioId,
        'limit': 50,
        'offset': 0,
        'asc': true,
      });
      programs = res is List ? res : [];
    } catch (_) {}
    if (!mounted) return;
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
                child: programs.isEmpty
                    ? const Center(child: Text('暂无节目'))
                    : ListView.builder(
                        itemCount: programs.length,
                        itemBuilder: (ctx2, i) {
                          final p =
                              Map<String, dynamic>.from(programs[i] as Map);
                          final mainSong = Map<String, dynamic>.from(
                              p['mainSong'] as Map? ?? {});
                          final song = Song(
                            id: (mainSong['id'] as num?)?.toInt() ?? 0,
                            name: (p['name'] ?? '').toString(),
                            artists: [title],
                            album: title,
                            coverUrl:
                                (p['coverUrl'] ?? mainSong['picUrl'] ?? '')
                                    .toString(),
                            durationMs:
                                (p['duration'] as num?)?.toInt() ?? 0,
                          );
                          return ListTile(
                            dense: true,
                            leading:
                                const Icon(Icons.play_circle_outline_rounded),
                            title: Text(song.name,
                                maxLines: 1, overflow: TextOverflow.ellipsis),
                            onTap: () {
                              Navigator.pop(ctx);
                              context
                                  .read<PlayerController>()
                                  .playQueue([song], 0);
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

