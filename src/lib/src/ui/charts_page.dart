import 'source_image.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models/models.dart';
import '../framework/source/music_source.dart';
import 'playlist_detail_page.dart';
import 'adaptive.dart';
import 'online_entity_menus.dart';
import 'mini_player.dart';
import 'page_chrome.dart';
import 'pull_refresh.dart';
import 'touch_feedback.dart';

/// 排行榜页：官方榜 / 特色榜 / 场景榜，点进任意榜单就是歌单详情（可直接播放）。
class ChartsPage extends StatefulWidget {
  const ChartsPage({super.key});

  @override
  State<ChartsPage> createState() => _ChartsPageState();
}

class _ChartsPageState extends State<ChartsPage> {
  List<Playlist> _charts = [];
  List<String> _freq = [];
  bool _loading = true;
  String? _error;
  final _refreshGate = RefreshGate();

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _onRefresh() => _refreshGate.run(() async {
        final source = context.read<MusicSource>();
        try {
          final charts = await source.charts();
          final list = [
            for (final c in charts)
              if (c.playlist.id != 0) c.playlist
          ];
          final freq = [
            for (final c in charts)
              if (c.playlist.id != 0) c.updateFrequency
          ];
          if (!mounted) return;
          if (list.length == 1) {
            // 只有一个榜单时刷新后同样直接进详情，沿用原行为。
            return;
          }
          setState(() {
            _charts = list;
            _freq = freq;
            _error = null;
          });
        } catch (e) {
          if (!mounted) return;
          if (_charts.isNotEmpty) {
            showRefreshFailure(context, '刷新失败：$e');
          } else {
            setState(() => _error = '排行榜加载失败：$e');
          }
        }
      });

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    final source = context.read<MusicSource>();
    try {
      final charts = await source.charts();
      final list = [
        for (final c in charts)
          if (c.playlist.id != 0) c.playlist
      ];
      final freq = [
        for (final c in charts)
          if (c.playlist.id != 0) c.updateFrequency
      ];
      if (!mounted) return;
      // 只有一个榜单（例如只有「音乐榜」的插件）：不摆中间那层单卡片列表，
      // 直接替换进榜单详情，标题就是榜单名；多榜单保持列表页。
      if (list.length == 1) {
        Navigator.of(context).pushReplacement(
          MaterialPageRoute(
            builder: (_) => Provider<MusicSource>.value(
              value: source,
              child: PlaylistDetailPage(playlist: list.single),
            ),
          ),
        );
        return;
      }
      _charts = list;
      _freq = freq;
    } catch (e) {
      _error = '排行榜加载失败：$e';
    }
    if (mounted) setState(() => _loading = false);
  }

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final source = context.read<MusicSource>();
    return Scaffold(
      bottomNavigationBar: const PushedMiniPlayerBar(),
      appBar: AppBar(title: const Text('排行榜')),
      body: _loading
          ? RefreshableStateView(
              refreshKey: const ValueKey('charts-refresh'),
              onRefresh: _onRefresh,
              child: const Center(child: CircularProgressIndicator()),
            )
          : _error != null
              ? RefreshableStateView(
                  refreshKey: const ValueKey('charts-refresh'),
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
                  key: const ValueKey('charts-refresh'),
                  onRefresh: _onRefresh,
                  child: GridView.builder(
                    physics: const AlwaysScrollableScrollPhysics(),
                    padding: EdgeInsets.fromLTRB(
                        16, 12, 16, pageBottomInset(context, 24)),
                    gridDelegate:
                        const SliverGridDelegateWithMaxCrossAxisExtent(
                      maxCrossAxisExtent: 180,
                      mainAxisSpacing: 16,
                      crossAxisSpacing: 16,
                      childAspectRatio: 0.72,
                    ),
                    itemCount: _charts.length,
                    itemBuilder: (context, i) {
                      final p = _charts[i];
                      final f = i < _freq.length ? _freq[i] : '';
                      return AdaptiveContextMenuRegion(
                        menuBuilder: (_) =>
                            onlinePlaylistContextMenuItems(context, p,
                                source: source),
                        child: InkWell(
                        borderRadius: BorderRadius.circular(18),
                        onTap: TouchFeedback.onTap(() => Navigator.push(
                              context,
                              MaterialPageRoute(
                                  builder: (_) => Provider<MusicSource>.value(
                                        value: source,
                                        child: PlaylistDetailPage(playlist: p),
                                      )),
                            )),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Expanded(
                              child: ClipRRect(
                                borderRadius: BorderRadius.circular(18),
                                child: Stack(
                                  fit: StackFit.expand,
                                  children: [
                                    sourceImage(p.coverUrl,
                                        maxDecodeWidth: 600,
                                        fit: BoxFit.cover,
                                        errorBuilder: (_, __, ___) =>
                                            appIconFallback()),
                                    if (f.isNotEmpty)
                                      Align(
                                        alignment: Alignment.bottomLeft,
                                        child: Container(
                                          margin: const EdgeInsets.all(8),
                                          padding: const EdgeInsets.symmetric(
                                              horizontal: 8, vertical: 3),
                                          decoration: BoxDecoration(
                                            color: Colors.black54,
                                            borderRadius:
                                                BorderRadius.circular(10),
                                          ),
                                          child: Text(f,
                                              style: const TextStyle(
                                                  fontSize: 10,
                                                  color: Colors.white)),
                                        ),
                                      ),
                                  ],
                                ),
                              ),
                            ),
                            const SizedBox(height: 6),
                            Text(p.name,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: text.bodyMedium
                                    ?.copyWith(fontWeight: FontWeight.w600)),
                          ],
                        ),
                      ),
                      );
                    },
                  ),
                ),
    );
  }
}
