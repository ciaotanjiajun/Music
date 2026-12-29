import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../framework/source/music_source.dart';
import '../state/auth_controller.dart';
import '../state/liked_controller.dart';
import 'discovery_page.dart';
import 'page_chrome.dart';
import 'playlists_page.dart';
import 'podcasts_page.dart';
import 'pull_refresh.dart';
import 'search_page.dart';
import 'theme.dart' show AppCurve, AppMotion;

/// 单个在线插件自己的页面容器。
///
/// 主导航只给每个已启用插件一个入口；插件内部再按自己声明的能力组织
/// 发现 / 歌单 / 播客 / 搜索等子页。页面内的 `MusicSource` 通过 Provider
/// 覆盖成该插件自己的实例，避免多插件并存时串源。
///
/// 页面骨骼与本地曲库、设置页一致：`PageHeader`（插件名 + 能力说明）
/// → `PageTabs`（能力分段，右侧可挂音源切换胶囊）→ 内容。切页签时标题、字号、边距都不跳。
class PluginPage extends StatefulWidget {
  const PluginPage({
    super.key,
    required this.source,
    this.auth,
    this.headerTrailing,
    this.onSwipePrevious,
    this.onSwipeNext,
  });

  final MusicSource source;

  /// 当前插件专属的账号控制器；由 HomePage 创建并持有，页面内与账号入口共享。
  final AuthController? auth;

  /// 插件页页签栏右侧的页面级操作（紧凑布局下为音源切换胶囊）。
  /// 与页面标题分开，顶栏只保留账号与定时入口，避免右上角堆叠。
  final Widget? headerTrailing;

  /// 一级页签已滑到最左/最右且继续同向滑动时，交给外层切上一个/下一个大页签。
  final VoidCallback? onSwipePrevious;
  final VoidCallback? onSwipeNext;

  @override
  State<PluginPage> createState() => _PluginPageState();
}

class _PluginTab {
  const _PluginTab(this.label, this.builder, {this.nested});

  final String label;
  final WidgetBuilder builder;
  final NestedTabHandle? nested;
}

class _LazyTabSlot extends StatelessWidget {
  const _LazyTabSlot({
    required this.revision,
    required this.built,
    required this.index,
    required this.sourceId,
    required this.builder,
    required this.refreshSlot,
  });

  final ValueNotifier<int> revision;
  final bool Function(int index) built;
  final int index;
  final String sourceId;
  final WidgetBuilder builder;
  final RefreshSlot refreshSlot;

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<int>(
        valueListenable: revision,
        builder: (context, _, __) {
          if (!built(index)) return const SizedBox.shrink();
          return KeepAlivePage(
            child: KeyedSubtree(
              key: ValueKey('$sourceId-sub-$index'),
              child: RefreshScope(
                slot: refreshSlot,
                child: Builder(builder: builder),
              ),
            ),
          );
        },
      );
}

class _PluginPageState extends State<PluginPage>
    with SingleTickerProviderStateMixin {
  late List<_PluginTab> _tabs;
  TabController? _tab;
  final Set<int> _built = <int>{};
  final ValueNotifier<int> _builtRevision = ValueNotifier<int>(0);
  List<RefreshSlot> _refreshSlots = const [];
  final _playlistsNested = NestedTabHandle();
  final _podcastsNested = NestedTabHandle();
  int? _swipePointer;
  Offset? _swipeStart;
  bool _swipeNestedActive = false;
  int _swipeSubIndex = 0;
  int _swipeSubCount = 1;
  AuthController? _likedAuthBound;

  int get _index => _tab?.index ?? 0;

  /// 插件页可能在没有 LikedController 的最小化测试环境里单独使用。
  LikedController? _maybeLiked() {
    try {
      return Provider.of<LikedController>(context, listen: false);
    } catch (_) {
      return null;
    }
  }

  /// 插件登录、退出、切换账号或切换音源时，把当前插件的账号状态同步给
  /// LikedController：登录即加载该来源喜欢集合，退出/切号清掉旧缓存。
  void _syncLikedForAuth() {
    final auth = widget.auth;
    final liked = _maybeLiked();
    if (auth == null || liked == null) return;
    final sourceId = widget.source.id;
    if (auth.isLoggedIn) {
      final uid = auth.profile?.userId ?? 0;
      if (uid > 0) unawaited(liked.syncAccount(sourceId, uid));
    } else if (auth.initialized) {
      liked.clearSource(sourceId);
    }
  }

  void _bindLikedAuth() {
    final auth = widget.auth;
    if (!identical(_likedAuthBound, auth)) {
      _likedAuthBound?.removeListener(_syncLikedForAuth);
      _likedAuthBound = auth;
      auth?.addListener(_syncLikedForAuth);
    }
    // didChangeDependencies / didUpdateWidget 处在构建阶段，直接通知
    // LikedController 会触发 Provider setState during build，因此延后到帧后。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _syncLikedForAuth();
    });
  }

  Future<void> _onRefreshCurrent() {
    final i = _index;
    if (i < 0 || i >= _refreshSlots.length) return Future<void>.value();
    return _refreshSlots[i].trigger();
  }

  void _initTabs() {
    _tabs = _buildTabs(widget.source);
    _refreshSlots = List.generate(_tabs.length, (_) => RefreshSlot());
    _built
      ..clear()
      ..addAll([if (_tabs.isNotEmpty) 0]);
    _builtRevision.value++;
    _tab?.dispose();
    _tab = TabController(
      length: _tabs.isEmpty ? 1 : _tabs.length,
      vsync: this,
      animationDuration: AppMotion.tab,
    );
  }

  @override
  void initState() {
    super.initState();
    _initTabs();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _bindLikedAuth();
  }

  @override
  void dispose() {
    _likedAuthBound?.removeListener(_syncLikedForAuth);
    _likedAuthBound = null;
    _tab?.dispose();
    _builtRevision.dispose();
    super.dispose();
  }

  @override
  void didUpdateWidget(covariant PluginPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.source, widget.source)) {
      _initTabs();
      _swipePointer = null;
      _swipeStart = null;
      _swipeNestedActive = false;
    }
    if (!identical(oldWidget.auth, widget.auth) ||
        !identical(oldWidget.source, widget.source)) {
      _bindLikedAuth();
    }
  }

  List<_PluginTab> _buildTabs(MusicSource source) {
    final out = <_PluginTab>[];
    if (source.supports('recommend')) {
      out.add(_PluginTab('发现', (_) => const DiscoveryPage()));
    }
    if (source.supports('auth') && source.hasAccountPlaylistSections) {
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

  /// 一级页签复用二级页签同一套 TabBarView 横滑切换。外层 TabBarView 禁用
  /// 直接拖动，由底层 Listener 统一协调与二级页签的边界手势：二级还能滑时
  /// 归二级，滑到头才切一级或交给首页。点击页签先同步标记目标槽位已构建，
  /// 再用 animateTo 从当前位置平滑过渡到目标；TabController.index 在调用时
  /// 立即更新，因此选中态和目标页 loading 当帧就位，快速连点只会从当前
  /// 动画位置继续转向最后一次点击。
  void _select(int i) {
    final tab = _tab;
    if (tab == null || i < 0 || i >= _tabs.length) return;
    final added = _built.add(i);
    if (added) _builtRevision.value++;
    // 点击 TabBar 时官方组件已先调用 TabController.animateTo，此时 index 已是 i；
    // 仍要补记懒加载槽位并刷新，避免目标页保持空白。
    if (tab.index != i) {
      tab.animateTo(
        i,
        duration: AppMotion.tab,
        curve: AppCurve.decelerate,
      );
    }
    // 进入歌单页时确保当前来源的喜欢集合已发起加载（已就绪/在途会自动去重）。
    _syncLikedForAuth();
    if (added && mounted) setState(() {});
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
      _swipeNestedActive = true;
      _swipeSubIndex = nested.index.clamp(0, nested.length - 1).toInt();
      _swipeSubCount = nested.length;
    } else {
      _swipeNestedActive = false;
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
    // 当前一级页签带二级横滑（歌单 / 播客）时，二级在滑动方向还有下一给，
    // 本次手势归二级页签，外层一级页签不动；只有已经滑到二级首/尾还继续
    // 同向滑，才把这次滑动交给相邻的一级页签，保证每个一级页签都能横滑切换。
    if (_swipeNestedActive) {
      final hasInnerNext =
          dx < 0 ? _swipeSubIndex < _swipeSubCount - 1 : _swipeSubIndex > 0;
      if (hasInnerNext) return;
    }
    if (dx < 0) {
      if (_index < _tabs.length - 1) {
        _select(_index + 1);
      } else {
        widget.onSwipeNext?.call();
      }
    } else {
      if (_index > 0) {
        _select(_index - 1);
      } else {
        widget.onSwipePrevious?.call();
      }
    }
  }

  void _onPointerCancel(PointerCancelEvent e) {
    if (e.pointer != _swipePointer) return;
    _swipePointer = null;
    _swipeStart = null;
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final labels = [for (final t in _tabs) t.label];
    final tab = _tab!;
    final body = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        PageHeader(title: widget.source.displayName),
        if (_tabs.isNotEmpty || widget.headerTrailing != null)
          Padding(
            padding: EdgeInsets.fromLTRB(
              kPageGutter,
              2,
              widget.headerTrailing != null ? 8 : kPageGutter,
              10,
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Expanded(
                  child: _tabs.isEmpty
                      ? const SizedBox.shrink()
                      : PageTabs(
                          labels: labels,
                          selected: tab.index,
                          onSelected: _select,
                          controller: tab,
                        ),
                ),
                if (widget.headerTrailing != null) ...[
                  const SizedBox(width: 8),
                  widget.headerTrailing!,
                ],
              ],
            ),
          ),
        Expanded(
          child: _tabs.isEmpty
              ? RefreshableStateView(
                  refreshKey: const ValueKey('plugin-refresh'),
                  onRefresh: _onRefreshCurrent,
                  child: Text(
                    '「${widget.source.displayName}」没有可显示的页面',
                    style: TextStyle(color: scheme.onSurfaceVariant),
                  ),
                )
              : Listener(
                  behavior: HitTestBehavior.translucent,
                  onPointerDown: _onPointerDown,
                  onPointerUp: _onPointerUp,
                  onPointerCancel: _onPointerCancel,
                  child: ClipRect(
                    child: TabBarView(
                      controller: tab,
                      physics: const NeverScrollableScrollPhysics(),
                      children: [
                        for (var i = 0; i < _tabs.length; i++)
                          _LazyTabSlot(
                            revision: _builtRevision,
                            built: _built.contains,
                            index: i,
                            sourceId: widget.source.id,
                            builder: _tabs[i].builder,
                            refreshSlot: _refreshSlots[i],
                          ),
                      ],
                    ),
                  ),
                ),
        ),
      ],
    );
    return MultiProvider(
      providers: [
        Provider<MusicSource>.value(value: widget.source),
        if (widget.auth != null)
          ChangeNotifierProvider<AuthController>.value(value: widget.auth!),
      ],
      child: body,
    );
  }
}
