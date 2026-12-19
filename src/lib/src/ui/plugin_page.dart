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
  late List<_PluginTab> _tabs;
  final Set<int> _built = <int>{};
  int _index = 0;

  @override
  void initState() {
    super.initState();
    _tabs = _buildTabs(widget.source);
    if (_tabs.isNotEmpty) _built.add(0);
  }

  @override
  void didUpdateWidget(covariant PluginPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.source, widget.source)) {
      _tabs = _buildTabs(widget.source);
      _index = 0;
      _built
        ..clear()
        ..addAll([if (_tabs.isNotEmpty) 0]);
    }
  }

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

  /// 一级页签用同步索引切换，不走 PageView 的异步滚动动画。
  ///
  /// 歌单 / 播客页内部本身有横向二级页签，外层 PageView 早已禁用拖动；
  /// 保留 animateToPage 只会在快速连点、动画被取消或页面尺寸变化时让
  /// PageController 的落点与 `_index` 短暂失步（点播客却停在歌单页）。
  /// IndexedStack 让高亮与显示内容永远来自同一个 `_index`，并保留每页状态。
  void _select(int i) {
    if (i < 0 || i >= _tabs.length || i == _index) return;
    setState(() {
      _index = i;
      _built.add(i);
    });
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final labels = [for (final t in _tabs) t.label];
    final body = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        PageHeader(title: widget.source.displayName),
        if (_tabs.isNotEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(kPageGutter, 2, kPageGutter, 10),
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
              : Stack(
                  fit: StackFit.expand,
                  children: [
                    for (var i = 0; i < _tabs.length; i++)
                      Offstage(
                        offstage: i != _index,
                        child: TickerMode(
                          enabled: i == _index,
                          child: ExcludeSemantics(
                            excluding: i != _index,
                            child: _built.contains(i)
                                ? KeepAlivePage(
                                    child: KeyedSubtree(
                                      key: ValueKey(
                                          '${widget.source.id}-sub-$i'),
                                      child: Builder(builder: _tabs[i].builder),
                                    ),
                                  )
                                : const SizedBox.shrink(),
                          ),
                        ),
                      ),
                  ],
                ),
        ),
      ],
    );
    return Provider<MusicSource>.value(value: widget.source, child: body);
  }
}
