import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../framework/source/music_source.dart';
import 'discovery_page.dart';
import 'playlists_page.dart';
import 'podcasts_page.dart';
import 'search_page.dart';

/// 单个在线插件自己的页面容器。
///
/// 主导航只给每个已启用插件一个入口；插件内部再按自己声明的能力组织
/// 发现 / 歌单 / 播客 / 搜索等子页。页面内的 `MusicSource` 通过 Provider
/// 覆盖成该插件自己的实例，避免多插件并存时串源。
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

class _PluginPageState extends State<PluginPage>
    with SingleTickerProviderStateMixin {
  late final List<_PluginTab> _tabs = _buildTabs(widget.source);
  late final TabController _tab =
      TabController(length: _tabs.isEmpty ? 1 : _tabs.length, vsync: this);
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

  @override
  void initState() {
    super.initState();
    _tab.addListener(_onTabChanged);
  }

  @override
  void dispose() {
    _tab.removeListener(_onTabChanged);
    _tab.dispose();
    super.dispose();
  }

  void _onTabChanged() {
    if (_tab.indexIsChanging) return;
    if (_visited.add(_tab.index)) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final body = _tabs.isEmpty
        ? Center(
            child: Text(
              '「${widget.source.displayName}」没有可显示的页面',
              style: TextStyle(color: scheme.onSurfaceVariant),
            ),
          )
        : Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(8, 4, 8, 0),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: TabBar(
                    controller: _tab,
                    isScrollable: true,
                    tabAlignment: TabAlignment.start,
                    dividerColor: Colors.transparent,
                    labelPadding: const EdgeInsets.symmetric(horizontal: 14),
                    tabs: [for (final t in _tabs) Tab(text: t.label)],
                    onTap: (i) {
                      if (_visited.add(i)) setState(() {});
                    },
                  ),
                ),
              ),
              Expanded(
                child: IndexedStack(
                  index: _tab.index,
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