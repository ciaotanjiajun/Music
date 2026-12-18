import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../framework/source/music_source.dart';
import 'discovery_page.dart';
import 'page_chrome.dart';
import 'playlists_page.dart';
import 'podcasts_page.dart';
import 'search_page.dart';

/// 单个在线插件自己的页面容器。
///
/// 主导航只给每个已启用插件一个入口；插件内部再按自己声明的能力组织
/// 发现 / 歌单 / 播客 / 搜索等子页。页面内的 `MusicSource` 通过 Provider
/// 覆盖成该插件自己的实例，避免多插件并存时串源。
///
/// 页面骨骼与本地曲库、设置页一致：`PageHeader`（插件名 + 能力说明）
/// → `PageTabs`（能力分段）→ 内容。切页签时标题、字号、边距都不跳。
class PluginPage extends StatefulWidget {
  const PluginPage({super.key, required this.source});

  final MusicSource source;

  @override
  State<PluginPage> createState() => _PluginPageState();
}

class _PluginTab {
  const _PluginTab(this.label, this.builder);
  final String label;
  final WidgetBuilder builder;
}

class _PluginPageState extends State<PluginPage> {
  late final List<_PluginTab> _tabs = _buildTabs(widget.source);
  int _index = 0;

  /// 已访问过的分段。IndexedStack 会构建全部子页，全建一遍等于开页就把
  /// 发现 / 歌单 / 播客 / 搜索的请求全部发出去；没进去过的先放空盒。
  final Set<int> _visited = <int>{0};

  List<_PluginTab> _buildTabs(MusicSource source) {
    final out = <_PluginTab>[];
    if (source.supports('recommend')) {
      out.add(_PluginTab('发现', (_) => const DiscoveryPage()));
    }
    if (source.supports('auth') && source.supports('playlist')) {
      out.add(_PluginTab('歌单', (_) => const PlaylistsPage()));
    }
    if (source.supports('podcast')) {
      out.add(_PluginTab('播客', (_) => const PodcastsPage()));
    }
    if (source.supports('search')) {
      out.add(_PluginTab('搜索', (_) => const SearchPage()));
    }
    return out;
  }

  void _select(int i) {
    if (i == _index) return;
    setState(() {
      _index = i;
      _visited.add(i);
    });
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final labels = [for (final t in _tabs) t.label];
    final subtitle = _tabs.isEmpty
        ? '在线流媒体'
        : '在线流媒体 · ${labels.join(' / ')}';
    final body = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        PageHeader(title: widget.source.displayName, subtitle: subtitle),
        if (_tabs.isNotEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(kPageGutter, 0, kPageGutter, 8),
            child: PageTabs(
              labels: labels,
              selected: _index,
              onSelected: _select,
            ),
          ),
        Expanded(
          child: _tabs.isEmpty
              ? Center(
                  child: Text(
                    '「${widget.source.displayName}」没有可显示的页面',
                    style: TextStyle(color: scheme.onSurfaceVariant),
                  ),
                )
              : IndexedStack(
                  index: _index,
                  children: [
                    for (var i = 0; i < _tabs.length; i++)
                      if (_visited.contains(i))
                        KeyedSubtree(
                          key: ValueKey('${widget.source.id}-sub-$i'),
                          child: Builder(builder: _tabs[i].builder),
                        )
                      else
                        const SizedBox.shrink(),
                  ],
                ),
        ),
      ],
    );
    return Provider<MusicSource>.value(value: widget.source, child: body);
  }
}