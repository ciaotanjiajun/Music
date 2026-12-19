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
  const _PluginTab(this.label, this.builder, {this.nestedHorizontal = false});
  final String label;
  final WidgetBuilder builder;

  /// 子页内部自带横向 TabBarView（歌单 / 播客）。此时关闭外层 PageView
  /// 的横向拖动，否则内层滑到边界时外层也被拖动，会把左边一页带出来再弹回。
  final bool nestedHorizontal;
}

class _PluginPageState extends State<PluginPage> {
  late final List<_PluginTab> _tabs = _buildTabs(widget.source);
  final PageController _page = PageController();
  int _index = 0;
  int? _animatingTo;

  @override
  void dispose() {
    _page.dispose();
    super.dispose();
  }

  List<_PluginTab> _buildTabs(MusicSource source) {
    final out = <_PluginTab>[];
    if (source.supports('recommend')) {
      out.add(_PluginTab('发现', (_) => const DiscoveryPage()));
    }
    if (source.supports('auth') && source.supports('playlist')) {
      out.add(_PluginTab('歌单', (_) => const PlaylistsPage(),
          nestedHorizontal: true));
    }
    if (source.supports('podcast')) {
      out.add(_PluginTab('播客', (_) => const PodcastsPage(),
          nestedHorizontal: true));
    }
    if (source.supports('search')) {
      out.add(_PluginTab('搜索', (_) => const SearchPage()));
    }
    return out;
  }

  void _select(int i) {
    if (i == _index) return;
    setState(() => _index = i);
    if (_page.hasClients) {
      _animatingTo = i;
      _page
          .animateToPage(
        i,
        duration: const Duration(milliseconds: 280),
        curve: Curves.easeOutCubic,
      )
          .whenComplete(() {
        if (_animatingTo == i) _animatingTo = null;
      });
    }
  }

  void _onPageChanged(int i) {
    // 点页签跨多页动画会途经中间页，不能让中间页回写 _index 造成高亮抖动。
    if (_animatingTo != null) return;
    if (i == _index) return;
    setState(() => _index = i);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final labels = [for (final t in _tabs) t.label];
    // 只要当前插件包含带横向二级页签的页面（歌单 / 播客），外层一级页签
    // 全程禁用横向拖动：切到嵌套页后外层和内部 PageView 会抢手势，边界
    // 处把相邻一级页（如歌单）整页带出来再弹回。一级页签仍可点击切换，
    // 嵌套页内的二级横滑不受影响。
    final hasNestedHorizontal = _tabs.any((t) => t.nestedHorizontal);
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
              : PageView.builder(
                  controller: _page,
                  itemCount: _tabs.length,
                  physics: hasNestedHorizontal
                      ? const NeverScrollableScrollPhysics()
                      : const PageScrollPhysics(),
                  onPageChanged: _onPageChanged,
                  itemBuilder: (context, i) => KeepAlivePage(
                    child: KeyedSubtree(
                      key: ValueKey('${widget.source.id}-sub-$i'),
                      child: Builder(builder: _tabs[i].builder),
                    ),
                  ),
                ),
        ),
      ],
    );
    return Provider<MusicSource>.value(value: widget.source, child: body);
  }
}
