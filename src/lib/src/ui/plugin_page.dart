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
  const _PluginTab(this.label, this.builder, {this.nested});

  final String label;
  final WidgetBuilder builder;
  final NestedTabHandle? nested;
}

class _PluginPageState extends State<PluginPage>
    with SingleTickerProviderStateMixin {
  late List<_PluginTab> _tabs;
  final Set<int> _built = <int>{};
  final _playlistsNested = NestedTabHandle();
  final _podcastsNested = NestedTabHandle();
  int _index = 0;
  int? _leavingIndex;
  int _transitionDir = 1;
  late final AnimationController _tabTransition = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 240),
    value: 1,
  );
  int? _swipePointer;
  Offset? _swipeStart;
  int _swipeSubIndex = 0;
  int _swipeSubCount = 1;

  @override
  void initState() {
    super.initState();
    _tabs = _buildTabs(widget.source);
    if (_tabs.isNotEmpty) _built.add(0);
    _tabTransition.addStatusListener((status) {
      if (status == AnimationStatus.completed &&
          mounted &&
          _leavingIndex != null) {
        setState(() => _leavingIndex = null);
      }
    });
  }

  @override
  void dispose() {
    _tabTransition.dispose();
    super.dispose();
  }

  @override
  void didUpdateWidget(covariant PluginPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.source, widget.source)) {
      _tabs = _buildTabs(widget.source);
      _index = 0;
      _leavingIndex = null;
      _tabTransition.stop();
      _tabTransition.value = 1;
      _swipePointer = null;
      _swipeStart = null;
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
      out.add(_PluginTab(
        '歌单',
        (_) => PlaylistsPage(nestedTabs: _playlistsNested),
        nested: _playlistsNested,
      ));
    }
    if (source.supports('podcast')) {
      out.add(_PluginTab(
        '播客',
        (_) => PodcastsPage(nestedTabs: _podcastsNested),
        nested: _podcastsNested,
      ));
    }
    if (source.supports('search')) {
      out.add(_PluginTab('搜索', (_) => const SearchPage()));
    }
    return out;
  }

  /// 一级页签：高亮和内容始终来自同一个 `_index`（同步生效，不依赖
  /// PageView 的异步落点），切换时由 `_tabTransition` 驱动方向滑入 +
  /// 淡入淡出；旧页在 240ms 内淡出后立即 Offstage，快速连点只保留最后
  /// 一次目标页，不串页、不丢每页保活状态。
  void _select(int i) {
    if (i < 0 || i >= _tabs.length || i == _index) return;
    final dir = i > _index ? 1 : -1;
    setState(() {
      _leavingIndex = _index;
      _transitionDir = dir;
      _index = i;
      _built.add(i);
    });
    _tabTransition.forward(from: 0);
  }

  // 左右滑切一级页签。
  // - 用最底层的 Listener 收原始指针事件，不跟内部 TabBarView / 列表抢手势竞技场；
  // - 指针按下时快照当前页的二级页签位置：方向在二级页签内部还有下一给时，
  //   这次滑动归二级页签；已经到二级头/尾的继续同向滑动，才切一级页签。
  void _onPointerDown(PointerDownEvent e) {
    if (_swipePointer != null) return;
    _swipePointer = e.pointer;
    _swipeStart = e.position;
    final nested = _tabs.isEmpty ? null : _tabs[_index].nested;
    if (nested != null && nested.active) {
      _swipeSubIndex = nested.index;
      _swipeSubCount = nested.length;
    } else {
      _swipeSubIndex = 0;
      _swipeSubCount = 1;
    }
  }

  void _onPointerUp(PointerUpEvent e) {
    if (e.pointer != _swipePointer) return;
    _swipePointer = null;
    final start = _swipeStart;
    _swipeStart = null;
    if (start == null || _tabs.isEmpty) return;
    final dx = e.position.dx - start.dx;
    final dy = e.position.dy - start.dy;
    if (dx.abs() < 64 || dx.abs() < dy.abs() * 1.5) return;
    if (dx < 0) {
      // 向左滑：先看二级能不能继续往右一页，否则切下一个一级页签。
      if (_swipeSubIndex < _swipeSubCount - 1) return;
      if (_index < _tabs.length - 1) _select(_index + 1);
    } else {
      // 向右滑：先看二级能不能继续往左一页，否则切上一个一级页签。
      if (_swipeSubIndex > 0) return;
      if (_index > 0) _select(_index - 1);
    }
  }

  void _onPointerCancel(PointerCancelEvent e) {
    if (e.pointer != _swipePointer) return;
    _swipePointer = null;
    _swipeStart = null;
  }

  Widget _buildTabSlot(int i) {
    final active = i == _index;
    final leaving = i == _leavingIndex && !active;
    final visible = active || leaving;
    return Offstage(
      offstage: !visible,
      child: TickerMode(
        enabled: active,
        child: ExcludeSemantics(
          excluding: !active,
          child: IgnorePointer(
            ignoring: !active,
            child: AnimatedBuilder(
              animation: _tabTransition,
              child: _built.contains(i)
                  ? KeepAlivePage(
                      child: KeyedSubtree(
                        key: ValueKey('${widget.source.id}-sub-$i'),
                        child: Builder(builder: _tabs[i].builder),
                      ),
                    )
                  : const SizedBox.shrink(),
              builder: (context, child) {
                final raw = _tabTransition.value.clamp(0.0, 1.0).toDouble();
                final t = Curves.easeOutCubic.transform(raw);
                // 结构始终保持 Opacity → FractionalTranslation → child，
                // 不能在不同状态间改用「直接返回 child」，否则子树会被卸载，
                // 播客/歌单页的二级页签与滚动位置都会丢。
                double opacity;
                double dx;
                if (active) {
                  opacity = t;
                  dx = (1 - t) * 0.08 * _transitionDir;
                } else if (leaving) {
                  opacity = (1 - t).clamp(0.0, 1.0).toDouble();
                  dx = -t * 0.045 * _transitionDir;
                } else {
                  opacity = 1;
                  dx = 0;
                }
                return Opacity(
                  opacity: opacity,
                  child: FractionalTranslation(
                    translation: Offset(dx, 0),
                    child: child,
                  ),
                );
              },
            ),
          ),
        ),
      ),
    );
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
          child: Listener(
            behavior: HitTestBehavior.translucent,
            onPointerDown: _onPointerDown,
            onPointerUp: _onPointerUp,
            onPointerCancel: _onPointerCancel,
            child: _tabs.isEmpty
                ? Center(
                    child: Text(
                      '「${widget.source.displayName}」没有可显示的页面',
                      style: TextStyle(color: scheme.onSurfaceVariant),
                    ),
                  )
                : ClipRect(
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        for (var i = 0; i < _tabs.length; i++) _buildTabSlot(i),
                      ],
                    ),
                  ),
          ),
        ),
      ],
    );
    return Provider<MusicSource>.value(value: widget.source, child: body);
  }
}
