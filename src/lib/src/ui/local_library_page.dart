import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../framework/platform/file_picker.dart';
import '../framework/platform/platform_shell.dart';
import '../library/library_service.dart';
import '../library/listen_review.dart';
import '../library/local_playlist.dart';
import '../library/local_playlist_service.dart';
import '../library/local_selection.dart';
import '../library/local_track.dart';
import '../library/play_stats.dart';
import '../library/play_stats_service.dart';
import '../library/queue_append.dart';
import '../library/resume_point.dart';
import '../library/resume_service.dart';
import '../library/relink_flow.dart';
import '../models/models.dart';
import '../services/app_settings.dart';
import '../state/player_controller.dart';
import 'local_album_page.dart';
import 'local_artist_page.dart';
import 'local_batch_match_sheet.dart';
import 'local_playlist_page.dart';
import 'local_search_history_bar.dart';
import 'local_selection_bar.dart';
import 'local_track_menu.dart';
import 'local_widgets.dart';
import 'adaptive.dart';
import 'page_chrome.dart';
import 'path_prompt.dart';
import 'playlist_actions.dart';
import 'playlist_cover_sheet.dart';
import 'playlist_tile.dart';
import 'playlist_undo_snackbar.dart';
import 'pull_refresh.dart';
import 'search_syntax_sheet.dart';
import 'tick.dart';
import 'touch_feedback.dart';

/// 本地曲库（播放器主体）。
///
/// 与旧实现的区别：旧版每次进页面全盘重扫、只按文件名拆「歌手 - 歌名」、
/// 没有标签/封面/专辑/艺术家维度。现在数据来自 [LibraryService]：
/// 增量索引 + 真标签 + 内嵌封面 + 四维浏览，断网与无插件时完全可用。
class LocalLibraryPage extends StatefulWidget {
  const LocalLibraryPage({super.key, this.swipeHandle});

  /// 与首页共享的内部页签位置快照（首页据此判断横滑是否已到边界）。
  final SwipeEdgeHandle? swipeHandle;

  @override
  State<LocalLibraryPage> createState() => _LocalLibraryPageState();
}

class _LocalLibraryPageState extends State<LocalLibraryPage>
    with SingleTickerProviderStateMixin {
  final LibraryService _lib = LibraryService.instance;
  final LocalPlaylistService _lists = LocalPlaylistService.instance;
  final TextEditingController _search = TextEditingController();
  final PageController _page = PageController();
  late final TabController _tabs;

  int _tab = 0;
  String _query = '';
  final _refreshGate = RefreshGate();

  Future<void> _onRefresh() => _refreshGate.run(() async {
        try {
          await _lib.scan(silent: true);
          if (!mounted) return;
          final err = _lib.error;
          if (err != null) {
            showRefreshFailure(context, err);
            return;
          }
          await _lists.reload();
          if (!mounted) return;
          setState(() {});
        } catch (e) {
          if (mounted) showRefreshFailure(context, '刷新失败：$e');
        }
      });

  Widget _refreshable(Widget child) => RefreshIndicator(
        key: const ValueKey('local-library-refresh'),
        onRefresh: _onRefresh,
        child: child,
      );

  /// 歌曲页签的排序：0 默认 / 1 标题 / 2 艺术家 / 3 最近添加 / 4 最近播放。
  int _sort = 0;

  /// 「最近」页签的范围：false 全部 / true 只近 7 天。
  ///
  /// 默认「全部」：这个页签是「我听过什么」的总账，先给全貌；7 天是收窄用的。
  bool _recentWeekOnly = false;

  /// 下钻视图：只剩「文件夹」在页内展开。
  ///
  /// 专辑与艺术家改成**独立页面**（`LocalAlbumPage` / `LocalArtistPage`），
  /// 与在线侧 `AlbumPage` / `ArtistPage` 同形态——本地和在线来回切时不会一页
  /// 是「页内返回箭头」、一页是「新页面带 AppBar」。
  FolderBucket? _folder;

  /// 续86：本地曲库批量多选状态（只在歌曲页签 / 搜索结果 / 文件夹视图生效，
  /// 切换页签、搜索词或进/出文件夹时退出并清空，避免隐藏路径串到别的视图）。
  LocalSelection _selection = LocalSelection.idle;

  @override
  void initState() {
    super.initState();
    _tabs = TabController(length: 6, vsync: this);
    _boot();
  }

  /// 首帧即刻显示页面，不等任何 IO：索引/歌单/统计读完自己通知刷新。
  ///
  /// 旧实现要等曲库全量扫描 + 歌单 + 统计 + 续播全部完成才撤全屏转圈，
  /// 启动会卡好几秒；现在全都后台加载，扫描进度只占顶部一条细进度条。
  void _boot() {
    // 曲库索引读完后再链式做三件依赖它的事：歌单快照（续51：需要曲库的
    // 大小/时长）、播放统计（`ensureLoaded` 先 bind 统计目录，顺序不能反）、
    // 续播记录。都必须挂在同一个 `libReady` 上，否则会在索引读完前抢跑。
    final libReady = _lib.ensureLoaded();
    unawaited(libReady.then((_) {
      unawaited(_lists.backfillSnapshots());
      unawaited(PlayStatsService.instance.ensureLoaded());
      unawaited(ResumeService.instance.ensureLoaded());
    }));
    unawaited(_lists.ensureLoaded());
  }

  @override
  void dispose() {
    _tabs.dispose();
    _search.dispose();
    _page.dispose();
    super.dispose();
  }

  void _play(List<LocalTrack> list, int index) {
    if (list.isEmpty) return;
    final songs = <Song>[for (final t in list) t.toSong()];
    context
        .read<PlayerController>()
        .playQueue(songs, index.clamp(0, songs.length - 1));
  }

  void _shuffle(List<LocalTrack> list) {
    if (list.isEmpty) return;
    final copy = List<LocalTrack>.from(list)..shuffle();
    _play(copy, 0);
  }

  void _closeDrill() => setState(() {
        _folder = null;
        _selection = LocalSelection.idle;
      });

  // ------------------------------------------------------------ 批量多选（续86）

  /// 当前多选作用域：文件夹视图 → 搜索命中 → 歌曲页签（都按屏幕显示顺序排）。
  List<LocalTrack> _selectionPool() {
    if (_folder != null) return _sorted(_folder!.tracks);
    if (_query.trim().isNotEmpty) return _sorted(_lib.search(_query));
    if (_tab == 0) return _sorted(_lib.tracks);
    return const <LocalTrack>[];
  }

  bool get _canSelect =>
      _folder != null || _query.trim().isNotEmpty || _tab == 0;

  void _enterSelection() {
    if (!_canSelect) return;
    setState(() {
      if (_selection.active) return;
      _selection = _selection.enter();
    });
  }

  void _exitSelection() {
    if (!_selection.active) return;
    setState(() => _selection = LocalSelection.idle);
  }

  void _toggleSelected(LocalTrack t) {
    setState(() => _selection = _selection.toggle(t));
  }

  void _toggleSelectAll() {
    final pool = _selectionPool();
    setState(() => _selection = _selection.toggleAll(pool));
  }

  Future<void> _selectionPlayNext() async {
    final tracks = _selection.resolve(_selectionPool());
    if (tracks.isEmpty) return;
    final player = context.read<PlayerController>();
    final ok = await player.playNext([for (final t in tracks) t.toSong()]);
    if (!mounted) return;
    final messenger = ScaffoldMessenger.maybeOf(context);
    if (messenger != null) {
      messenger
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(
          content: Text(ok
              ? (tracks.length == 1
                  ? '已设为下一首'
                  : '已按顺序设为下一首 | ${tracks.length} 首')
              : '所选歌曲只有当前正在播放的这一首'),
          behavior: SnackBarBehavior.floating,
          duration: const Duration(seconds: 2),
        ));
    }
    if (ok) setState(() => _selection = LocalSelection.idle);
  }

  Future<void> _selectionAddToQueue() async {
    final tracks = _selection.resolve(_selectionPool());
    if (tracks.isEmpty) return;
    final player = context.read<PlayerController>();
    final wasEmpty = player.queue.isEmpty;
    final songs = [for (final t in tracks) t.toSong()];
    final added = await player.addToQueue(songs);
    if (!mounted) return;
    final messenger = ScaffoldMessenger.maybeOf(context);
    if (messenger != null) {
      messenger
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(
          content: Text(queueAppendNotice(
            added: added,
            skipped: songs.length - added,
            started: wasEmpty && added > 0,
          )),
          behavior: SnackBarBehavior.floating,
          duration: const Duration(seconds: 2),
        ));
    }
    if (added > 0) setState(() => _selection = LocalSelection.idle);
  }

  Future<void> _selectionAddToPlaylist() async {
    final tracks = _selection.resolve(_selectionPool());
    if (tracks.isEmpty) return;
    final done = await showLocalTracksToPlaylistSheet(context, tracks);
    if (done && mounted) setState(() => _selection = LocalSelection.idle);
  }

  Future<void> _selectionMatchLyricsCover() async {
    final tracks = _selection.resolve(_selectionPool());
    if (tracks.isEmpty) return;
    await showLocalBatchMatchSheet(context, tracks);
    if (!mounted) return;
    setState(() => _selection = LocalSelection.idle);
  }

  Future<void> _openBatchMatchPicker() async {
    final pool = _selectionPool();
    if (pool.isEmpty) return;
    final picked = await showLocalBatchMatchPicker(context, pool);
    if (!mounted || picked == null || picked.isEmpty) return;
    await showLocalBatchMatchSheet(context, picked);
  }

  Future<void> _selectionDelete() async {
    final tracks = _selection.resolve(_selectionPool());
    if (tracks.isEmpty) return;
    final ok = await confirmDeleteLocalTracks(context, tracks);
    if (!ok || !mounted) return;
    final outcome = await deleteLocalTracksWithCleanup(tracks);
    if (!mounted) return;
    setState(() => _selection = LocalSelection.idle);
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(
        content: Text(deleteLocalTracksNotice(outcome)),
        behavior: SnackBarBehavior.floating,
        duration: const Duration(seconds: 2),
      ));
  }

  Widget _selectionBar() {
    final pool = _selectionPool();
    return LocalSelectionBar(
      selectedCount: _selection.countIn(pool),
      allSelected: _selection.allSelected(pool),
      onToggleAll: _toggleSelectAll,
      onPlayNext: _selectionPlayNext,
      onAddToQueue: _selectionAddToQueue,
      onAddToPlaylist: _selectionAddToPlaylist,
      onDelete: _selectionDelete,
      onMatchLyricsCover: _selectionMatchLyricsCover,
      onExit: _exitSelection,
      bottomInset: HomeFloatingMiniInset.of(context),
    );
  }

  /// 断点续播卡片（S1.10 / S1.14 多条候选）。
  ///
  /// 三种情况不显示：没有记录、文件已经不在（拔盘/删了）、不值得续（听不到 2 秒
  /// 或已经快听完）。判据在 `resume_point.dart` 的纯函数里（`resumableCandidates`），
  /// 自检守着——界面不再各自判一遍，免得漏掉一条判据。
  ///
  /// 视觉上刻意**全文字**：这类行内组合（图标 + 文字按钮）在 release 有丢图前科
  /// （红线 27/32），所以不放图标、只用 `TextButton` 与可点的纯文字。
  Widget? _resumeCard(BuildContext context, ColorScheme scheme) {
    final list = resumableCandidates(ResumeService.instance.points);
    if (list.isEmpty) return null;
    final p = list.first;
    final more = list.length - 1;
    return PeriodicRebuild(
      builder: (context) {
        final ago = resumeSavedLabel(p.savedAtMs);
        final meta = [
          '停在 ${p.clock}',
          if (ago.isNotEmpty) ago,
          if (more > 0) '还有 $more 条',
        ].join(' | ');
        return Container(
          margin: const EdgeInsets.fromLTRB(16, 2, 16, 10),
          padding: const EdgeInsets.fromLTRB(16, 12, 8, 12),
          decoration: BoxDecoration(
            color: scheme.surfaceContainerLow,
            borderRadius: BorderRadius.circular(20),
          ),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(p.label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                            fontSize: 14.5, fontWeight: FontWeight.w600)),
                    const SizedBox(height: 3),
                    Text(
                      meta,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                          fontSize: 12.5, color: scheme.onSurfaceVariant),
                    ),
                  ],
                ),
              ),
              if (more > 0)
                TextButton(
                  onPressed: () => _showResumePicker(context, list),
                  child: const Text('换一条'),
                ),
              TextButton(
                onPressed: () => _resumeFrom(context, p),
                child: const Text('继续播放'),
              ),
              IconButton(
                tooltip: '忽略',
                onPressed: () => ResumeService.instance.clear(),
                icon: const Icon(Icons.close_rounded, size: 20),
              ),
            ],
          ),
        );
      },
    );
  }

  /// 「换一个」：把其它候选列出来，点哪条就续哪条。
  Future<void> _showResumePicker(
      BuildContext context, List<ResumePoint> list) async {
    final scheme = Theme.of(context).colorScheme;
    final picked = await showAdaptiveSheet<ResumePoint>(
      context: context,
      desktopScrollable: false,
      useSafeArea: true,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: PeriodicRebuild(
          builder: (context) => ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 420),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
                  child: Text('未听完的 ${list.length} 条',
                      style: const TextStyle(
                          fontSize: 15, fontWeight: FontWeight.w600)),
                ),
                Flexible(
                  child: ListView.builder(
                    shrinkWrap: true,
                    itemCount: list.length,
                    itemBuilder: (_, i) {
                      final p = list[i];
                      final ago = resumeSavedLabel(p.savedAtMs);
                      return InkWell(
                        onTap:
                            TouchFeedback.onTap(() => Navigator.of(ctx).pop(p)),
                        child: Padding(
                          padding: const EdgeInsets.fromLTRB(20, 8, 20, 8),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(p.label,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                      fontSize: 14,
                                      fontWeight: FontWeight.w500)),
                              const SizedBox(height: 2),
                              Text(
                                '停在 ${p.clock}${p.queueText}'
                                '${ago.isEmpty ? '' : ' | $ago'}',
                                style: TextStyle(
                                    fontSize: 11,
                                    color: scheme.onSurfaceVariant),
                              ),
                            ],
                          ),
                        ),
                      );
                    },
                  ),
                ),
                const SizedBox(height: 8),
              ],
            ),
          ),
        ),
      ),
    );
    if (picked != null && context.mounted) {
      await _resumeFrom(context, picked);
    }
  }

  /// 续播：把上次的队列尽量原样接回来，然后把播放头挪到记录的位置。
  ///
  /// 队列口径（续23）：
  /// - 记录里有队列、且每个文件都还在 → 整队还原，停在原下标（上一首/下一首照旧可用）；
  /// - 队列里有文件没了、或本来就没存队列 → 只放当前这一首；
  /// - 当前这首也没了 → 清记录并说明，不留点不动的卡片。
  ///
  /// 曲库里没有也能播：双击打开过的单个文件不在扫描根里，用记录元数据 + 文件名拼即可。
  Future<void> _resumeFrom(BuildContext context, ResumePoint p) async {
    final player = context.read<PlayerController>();
    final messenger = ScaffoldMessenger.of(context);
    final q = resumableQueue(p);
    final List<LocalTrack> list;
    final int startAt;
    if (q != null && q.paths.length > 1) {
      list = [
        for (final path in q.paths)
          _trackForPath(path,
              title: path.toLowerCase() == p.path.toLowerCase() ? p.title : '',
              artist:
                  path.toLowerCase() == p.path.toLowerCase() ? p.artist : ''),
      ];
      startAt = q.index;
    } else {
      if (!File(p.path).existsSync()) {
        await ResumeService.instance.consume(p);
        messenger
            .showSnackBar(const SnackBar(content: Text('这个文件已经不在了，这条续播记录已清掉')));
        return;
      }
      list = [_trackForPath(p.path, title: p.title, artist: p.artist)];
      startAt = 0;
    }
    _play(list, startAt);
    // 给播放器一点起播时间再 seek；media_kit 在未就绪时 seek 会被丢掉。
    await Future<void>.delayed(const Duration(milliseconds: 400));
    await player.seek(Duration(milliseconds: p.posMs));
    // 只消费这一条：别的候选是用户另外听一半的东西，不能被顺手清掉。
    await ResumeService.instance.consume(p);
  }

  /// 路径 → 曲库条目；不在曲库里就用「歌手 - 歌名」文件名规则拼一条最小记录。
  LocalTrack _trackForPath(String path,
      {String title = '', String artist = ''}) {
    final want = path.toLowerCase();
    for (final t in _lib.tracks) {
      if (t.path.toLowerCase() == want) return t;
    }
    var name = title.trim();
    var who = artist.trim();
    if (name.isEmpty) {
      final base = path.split(RegExp(r'[\\/]')).last;
      final dot = base.lastIndexOf('.');
      final stem = dot > 0 ? base.substring(0, dot) : base;
      final dash = stem.indexOf(' - ');
      if (dash > 0) {
        who = who.isEmpty ? stem.substring(0, dash).trim() : who;
        name = stem.substring(dash + 3).trim();
      } else {
        name = stem;
      }
    }
    return LocalTrack(
      path: path,
      title: name,
      artists: who.isEmpty ? const [] : [who],
    );
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      // ResumeService 也要听：点「忽略」/续播完一条之后，卡片必须当场消失或换人，
      // 不能等下一次曲库变化才刷新（否则用户会以为按钮没生效）。
      // 续85：历史条也听 AppSettings，清空 / 新增历史后要当场刷新。
      animation: Listenable.merge(
          [_lib, _lists, ResumeService.instance, AppSettings.instance]),
      builder: (context, _) {
        final scheme = Theme.of(context).colorScheme;
        final currentPath = context
            .select<PlayerController, String?>((p) => p.current?.filePath);
        final searching = _query.trim().isNotEmpty;
        // 扫描中仍保留空态，避免闪成「没有匹配的曲目」；进度用悬浮条叠加显示。
        final emptyLibrary = _lib.count == 0 && !searching;
        final canSwipeTabs =
            _folder == null && !searching && !_selection.active;
        widget.swipeHandle?.update(
          index: _tab,
          length: 6,
          active: canSwipeTabs,
        );
        Widget? overlay;
        if (_folder != null || searching) {
          overlay = _refreshable(_content(context, scheme, currentPath));
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _header(context, scheme),
            if (_lib.error != null) _errorBar(scheme, _lib.error!),
            // 与在线插件页保持一致：页头 → 页签 → 搜索框 → 内容。
            if (_folder == null) _tabsRow(),
            PageSearchField(
              controller: _search,
              hintText: '搜索歌曲、歌手、专辑',
              onSubmitted: _rememberSearch,
              onChanged: (v) => setState(() {
                _query = v;
                if (_selection.active) _selection = LocalSelection.idle;
              }),
              suffixIcon: _query.isEmpty
                  ? PageSearchAction(
                      icon: Icons.tune_rounded,
                      tooltip: '搜索语法',
                      onPressed: _openSearchSyntax,
                    )
                  : PageSearchAction(
                      icon: Icons.close_rounded,
                      tooltip: '清除',
                      onPressed: () {
                        _search.clear();
                        setState(() {
                          _query = '';
                          _selection = LocalSelection.idle;
                        });
                      },
                    ),
            ),
            _searchHintRow(
              scheme,
              showSort:
                  _folder == null && _tab == 0 && !searching && _lib.count > 0,
            ),
            _searchHistoryBar(),
            ListenableBuilder(
              listenable: ResumeService.instance,
              builder: (context, _) =>
                  _resumeCard(context, scheme) ?? const SizedBox.shrink(),
            ),
            Expanded(
              child: Stack(
                children: [
                  Positioned.fill(
                    child: PageView.builder(
                      controller: _page,
                      physics: canSwipeTabs
                          ? const PageScrollPhysics()
                          : const NeverScrollableScrollPhysics(),
                      itemCount: 6,
                      onPageChanged: _onTabPageChanged,
                      itemBuilder: (context, i) => KeepAlivePage(
                        child: KeyedSubtree(
                          key: ValueKey('local-tab-$i'),
                          child: emptyLibrary
                              ? _refreshable(_empty())
                              : _refreshable(
                                  _tabContent(context, scheme, currentPath, i)),
                        ),
                      ),
                    ),
                  ),
                  if (overlay != null)
                    Positioned.fill(
                      child: ColoredBox(
                        color: Theme.of(context).scaffoldBackgroundColor,
                        child: overlay,
                      ),
                    ),
                  // 扫描进度悬浮在内容区顶部：不参与 Column 布局，出现/消失都
                  // 不会把页签、搜索框和曲目列表上下顶一下。
                  if (_lib.showScanProgress)
                    Positioned(
                      left: 16,
                      right: 16,
                      top: 6,
                      child: IgnorePointer(child: _scanBar(scheme)),
                    ),
                ],
              ),
            ),
            if (_selection.active && _canSelect) _selectionBar(),
            // 多选条本身就贴着内容区底部：它内部会按 HomeFloatingMiniInset
            // 垫高，确保按钮不被悬浮迷你条/导航胶囊遮挡。
          ],
        );
      },
    );
  }

  // ------------------------------------------------------------ 头部

  /// 搜索框下的轻量工具行：左侧放当前页签的排序下拉，右侧保留「多选」；
  /// 「搜索语法」收进搜索框右侧按钮。
  Widget _searchHintRow(ColorScheme scheme, {bool showSort = false}) {
    final showSelect =
        !_selection.active && _canSelect && _selectionPool().isNotEmpty;
    final showBatch = !_selection.active &&
        _selectionPool().isNotEmpty &&
        (showSort || _folder != null || _query.trim().isNotEmpty);
    if (!showSort && !showSelect) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.fromLTRB(6, 0, 6, 2),
      child: Row(
        children: [
          if (showSort) _sortButton(),
          const Spacer(),
          if (showBatch)
            TextButton(
              key: const ValueKey('local-batch-match-open'),
              onPressed: _openBatchMatchPicker,
              style: TextButton.styleFrom(
                padding: const EdgeInsets.symmetric(horizontal: 8),
                minimumSize: const Size(0, 34),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                visualDensity: VisualDensity.compact,
              ),
              child: const Text('批量匹配', style: TextStyle(fontSize: 13)),
            ),
          if (showSelect)
            TextButton(
              key: const ValueKey('local-selection-enter'),
              onPressed: _enterSelection,
              style: TextButton.styleFrom(
                padding: const EdgeInsets.symmetric(horizontal: 10),
                minimumSize: const Size(0, 34),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                visualDensity: VisualDensity.compact,
              ),
              child: const Text('多选', style: TextStyle(fontSize: 13)),
            ),
        ],
      ),
    );
  }

  /// 把搜索词写回搜索框与查询状态（选历史 / 选语法示例共用）。
  void _applySearchText(String text) {
    _search.value = TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: text.length),
    );
    setState(() {
      _query = text;
      _selection = LocalSelection.idle;
    });
  }

  /// 记录一次本地搜索（回车 / 选语法示例 / 点历史词条时调用；空串会被纯规则忽略）。
  void _rememberSearch(String raw) {
    AppSettings.instance.addLocalSearchHistory(raw);
  }

  /// 搜索框为空且有历史时显示「最近搜索」条；有输入时收起，把空间让给结果。
  Widget _searchHistoryBar() {
    if (_query.trim().isNotEmpty) return const SizedBox.shrink();
    final history = AppSettings.instance.localSearchHistory;
    if (history.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: LocalSearchHistoryBar(
        items: history,
        onPick: (query) {
          _applySearchText(query);
          _rememberSearch(query);
        },
        onClear: () {
          AppSettings.instance.clearLocalSearchHistory();
        },
      ),
    );
  }

  Future<void> _openSearchSyntax() async {
    final picked = await showSearchSyntaxSheet(context);
    if (!mounted || picked == null || picked.isEmpty) return;
    _applySearchText(picked);
    _rememberSearch(picked);
  }

  Widget _header(BuildContext context, ColorScheme scheme) {
    final drilled = _folder != null;
    final title = _folder?.name ?? '本地曲库';
    final current = _folder?.tracks;

    final actions = <Widget>[];
    if (current != null) {
      actions.add(PagePrimaryAction(
        label: '播放',
        onPressed: () => _play(current, 0),
      ));
      actions.add(PageTonalAction(
        tooltip: '随机播放',
        onPressed: () => _shuffle(current),
        icon: Icons.shuffle_rounded,
      ));
    } else {
      // 页头操作常驻（空库时播放/随机置灰）：布局高度不随曲库数量变化，
      // 首次扫描完成时页面不会被突然长出来的一排按钮顶下去。
      final hasTracks = _lib.count > 0;
      actions.add(PagePrimaryAction(
        label: '全部播放',
        onPressed: hasTracks ? () => _play(_lib.tracks, 0) : null,
      ));
      actions.add(PageTonalAction(
        tooltip: '随机播放',
        onPressed: hasTracks ? () => _shuffle(_lib.tracks) : null,
        icon: Icons.shuffle_rounded,
      ));
      actions.add(PageTonalAction(
        tooltip: '扫描目录',
        onPressed: _lib.scanning ? null : _rootsDialog,
        icon: Icons.create_new_folder_outlined,
      ));
      actions.add(PageTonalAction(
        tooltip: '重新扫描',
        onPressed: _lib.scanning ? null : _lib.scan,
        icon: Icons.refresh_rounded,
      ));
    }
    // 歌单页签的入口合成**一个菜单按钮**：新建 / 导入。
    // 始终占同一个 44dp 位，不随曲库有无歌切换，切页签时页头高度稳定。
    if (!drilled && _tab == 4) {
      actions.add(SizedBox(
        width: 44,
        height: 44,
        child: Material(
          color: scheme.surfaceContainerHigh,
          shape: const CircleBorder(),
          clipBehavior: Clip.antiAlias,
          child: PopupMenuButton<String>(
            tooltip: '歌单操作',
            popUpAnimationStyle: AnimationStyle.noAnimation,
            padding: EdgeInsets.zero,
            iconSize: 22,
            icon: const Icon(Icons.playlist_add_rounded),
            onSelected: (v) {
              if (v == 'new') _newPlaylist(context);
              if (v == 'import') _importM3u(context);
            },
            itemBuilder: (_) => const [
              PopupMenuItem(value: 'new', child: Text('新建歌单')),
              PopupMenuItem(value: 'import', child: Text('导入 M3U…')),
            ],
          ),
        ),
      ));
    }

    return PageHeader(
      title: title,
      leading: drilled
          ? PageTonalAction(
              icon: Icons.arrow_back_rounded,
              tooltip: '返回',
              onPressed: _closeDrill,
            )
          : null,
      actions: actions,
    );
  }

  Widget _scanBar(ColorScheme scheme) {
    final total = _lib.scanTotal;
    final ratio =
        total <= 0 ? null : (_lib.scannedCount / total).clamp(0.0, 1.0);
    final label =
        total <= 0 ? '正在扫描本地音乐…' : '正在解析标签与封面 ${_lib.scannedCount}/$total';
    return Material(
      color: scheme.surfaceContainerHigh,
      elevation: 3,
      shadowColor: scheme.shadow.withValues(alpha: 0.32),
      borderRadius: BorderRadius.circular(16),
      clipBehavior: Clip.antiAlias,
      child: Container(
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(16),
          border:
              Border.all(color: scheme.outlineVariant.withValues(alpha: 0.55)),
        ),
        padding: const EdgeInsets.fromLTRB(14, 9, 14, 10),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
                color: scheme.onSurface,
              ),
            ),
            const SizedBox(height: 7),
            ClipRRect(
              borderRadius: BorderRadius.circular(99),
              child: LinearProgressIndicator(
                value: ratio,
                minHeight: 4,
                backgroundColor: scheme.surfaceContainerHighest,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _errorBar(ColorScheme scheme, String msg) {
    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 16),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: scheme.errorContainer,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        children: [
          Icon(Icons.error_outline_rounded,
              size: 18, color: scheme.onErrorContainer),
          const SizedBox(width: 8),
          Expanded(
            child: Text(msg,
                style: TextStyle(fontSize: 13, color: scheme.onErrorContainer)),
          ),
        ],
      ),
    );
  }

  // ------------------------------------------------------------ 内容

  /// 页签行：位置与在线插件页一致（页头下方、搜索框上方）。
  /// 排序不再挤在页签同一行里，挪到搜索框下方的工具行左侧。
  Widget _tabsRow() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(kPageGutter, 2, kPageGutter, 10),
      child: PageTabs(
        labels: const ['歌曲', '专辑', '艺术家', '文件夹', '歌单', '最近'],
        selected: _tab,
        onSelected: _selectTab,
        compact: true,
        controller: _tabs,
      ),
    );
  }

  /// 切换页签时同时清空搜索词，避免出现「换了页签仍显示搜索结果」的错位。
  /// 点击由官方 TabBar/TabController 驱动指示块，内容区直接 jumpToPage；
  /// 左右滑时由 PageView 跟手拖动，落页后通过 TabController 同步选中项。
  void _selectTab(int i, {bool fromSwipe = false}) {
    final changed = i != _tab;
    setState(() {
      _tab = i;
      _selection = LocalSelection.idle;
      if (_query.isNotEmpty) {
        _search.clear();
        _query = '';
      }
    });
    FocusManager.instance.primaryFocus?.unfocus();
    if (_tabs.index != i) _tabs.animateTo(i);
    if (fromSwipe || !changed) return;
    if (_page.hasClients) _page.jumpToPage(i);
  }

  void _onTabPageChanged(int i) {
    if (i == _tab) return;
    _selectTab(i, fromSwipe: true);
  }

  Widget _content(
      BuildContext context, ColorScheme scheme, String? currentPath) {
    if (_folder != null) {
      return _trackList(context, _folder!.tracks, currentPath);
    }
    if (_query.trim().isNotEmpty) {
      return _trackList(context, _lib.search(_query), currentPath);
    }
    return _tabContent(context, scheme, currentPath, _tab);
  }

  Widget _tabContent(
      BuildContext context, ColorScheme scheme, String? currentPath, int tab) {
    return switch (tab) {
      0 => _trackList(context, _lib.tracks, currentPath),
      1 => _albumGrid(context, scheme),
      2 => _artistList(context, scheme),
      3 => _folderList(context, scheme),
      4 => _playlistList(context, scheme),
      _ => _recentList(context, currentPath),
    };
  }

  Widget _trackList(
      BuildContext context, List<LocalTrack> tracks, String? currentPath) {
    // 统计表变了（听完一首回来）要重排「最近播放」，所以整张表挂在统计服务上。
    return ListenableBuilder(
      listenable: PlayStatsService.instance,
      builder: (context, _) =>
          _buildTrackList(context, _sorted(tracks), currentPath),
    );
  }

  /// 按当前排序口径排一遍。**总是返回新列表**，不动 `_lib.tracks` 的缓存。
  List<LocalTrack> _sorted(List<LocalTrack> tracks) {
    final list = List<LocalTrack>.of(tracks);
    final stats = PlayStatsService.instance.stats;
    int lastMs(LocalTrack t) => stats[statKey(t.path)]?.lastMs ?? 0;
    int plays(LocalTrack t) => stats[statKey(t.path)]?.count ?? 0;
    String title(LocalTrack t) => t.title.toLowerCase();
    switch (_sort) {
      case 1:
        list.sort((a, b) => title(a).compareTo(title(b)));
      case 2:
        list.sort((a, b) {
          final byArtist =
              a.sortArtist.toLowerCase().compareTo(b.sortArtist.toLowerCase());
          if (byArtist != 0) return byArtist;
          final byAlbum =
              a.album.toLowerCase().compareTo(b.album.toLowerCase());
          if (byAlbum != 0) return byAlbum;
          if (a.discNo != b.discNo) return a.discNo.compareTo(b.discNo);
          if (a.trackNo != b.trackNo) return a.trackNo.compareTo(b.trackNo);
          return title(a).compareTo(title(b));
        });
      case 3:
        list.sort((a, b) {
          final byTime = b.modifiedMs.compareTo(a.modifiedMs);
          return byTime != 0 ? byTime : title(a).compareTo(title(b));
        });
      case 4:
        list.sort((a, b) {
          final byTime = lastMs(b).compareTo(lastMs(a));
          if (byTime != 0) return byTime;
          final byCount = plays(b).compareTo(plays(a));
          return byCount != 0 ? byCount : title(a).compareTo(title(b));
        });
      default:
        break; // 0 = 曲库自带顺序（专辑 → 碟 → 轨），不动
    }
    return list;
  }

  Widget _sortButton() {
    const labels = ['默认顺序', '标题', '艺术家', '最近添加', '最近播放'];
    const icons = [
      Icons.sort_rounded,
      Icons.sort_by_alpha_rounded,
      Icons.person_outline_rounded,
      Icons.fiber_new_outlined,
      Icons.history_rounded,
    ];
    return PopupMenuButton<int>(
      tooltip: '排序',
      popUpAnimationStyle: AnimationStyle.noAnimation,
      initialValue: _sort,
      onSelected: (v) => setState(() => _sort = v),
      itemBuilder: (context) => [
        for (var i = 0; i < labels.length; i++)
          PopupMenuItem<int>(
            value: i,
            child: Row(
              children: [
                Icon(icons[i], size: 18),
                const SizedBox(width: 10),
                Text(labels[i]),
              ],
            ),
          ),
      ],
      // 这个触发按钮**只放文字**：`Row(Icon, Text, Icon)`、`TextButton.icon` 两种写法
      // 在 release 构建里实测都只画得出文字，图标整个消失（红线 27 的又一例）。
      // 文字版没有这个风险，`▾` 用字符而不是 Icon，跟着文字一起画。
      child: IgnorePointer(
        child: TextButton(
          onPressed: () {},
          style: TextButton.styleFrom(
            padding: const EdgeInsets.symmetric(horizontal: 10),
            minimumSize: const Size(0, 36),
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            visualDensity: VisualDensity.compact,
          ),
          child: Text('排序：${labels[_sort]}  ▾',
              style: const TextStyle(fontSize: 13)),
        ),
      ),
    );
  }

  Widget _buildTrackList(
      BuildContext context, List<LocalTrack> tracks, String? currentPath) {
    if (tracks.isEmpty) {
      return ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        children: const [
          SizedBox(height: 80),
          PageEmptyState(
            icon: Icons.search_off_rounded,
            title: '没有匹配的曲目',
            subtitle: '换个关键词或检查搜索语法',
          ),
        ],
      );
    }
    return ListView.builder(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: EdgeInsets.fromLTRB(16, 0, 16, homeScrollBottom(context, 24)),
      itemCount: tracks.length,
      itemBuilder: (context, i) {
        final t = tracks[i];
        final playing = currentPath != null &&
            currentPath.toLowerCase() == t.path.toLowerCase();
        final selecting = _selection.active;
        final selected = selecting && _selection.isSelected(t);
        return LocalTrackTile(
          track: t,
          playing: playing,
          showCover: true,
          playCount: PlayStatsService.instance.countOf(t.path),
          checked: selecting ? selected : null,
          onTap: selecting ? () => _toggleSelected(t) : () => _play(tracks, i),
          onLongPress: _canSelect
              ? () {
                  if (_selection.active) {
                    _toggleSelected(t);
                  } else {
                    setState(() => _selection = _selection.enter().toggle(t));
                  }
                }
              : null,
          onMenu: selecting ? null : () => showLocalTrackMenu(context, [t]),
          contextMenuBuilder: (_) {
            if (_selection.active && _selection.isSelected(t)) {
              final selectedTracks = _selection.resolve(tracks);
              if (selectedTracks.isNotEmpty) {
                return buildLocalTrackContextMenuItems(
                    context, selectedTracks);
              }
            }
            return buildLocalTrackContextMenuItems(context, [t]);
          },
        );
      },
    );
  }

  /// 「最近」页签（S1.8）：按最后播放时间倒序，带清空入口。
  ///
  /// 只在 `PlayStatsService` 里有记录的曲目才出现在这里——
  /// 这个页签回答的是「我听过什么」，不是「我有什么」。
  Widget _recentList(BuildContext context, String? currentPath) {
    final scheme = Theme.of(context).colorScheme;
    // PeriodicRebuild：让「刚刚 / N 分钟前」自己往前走。
    // 它只包住这一页签，切到别的页签就整体 dispose，定时器跟着停。
    return PeriodicRebuild(
      builder: (context) => ListenableBuilder(
        listenable: PlayStatsService.instance,
        builder: (context, _) {
          final stats = PlayStatsService.instance.stats;
          final scoped = _recentWeekOnly ? recentWithin(stats, days: 7) : stats;
          int lastOf(LocalTrack t) => scoped[statKey(t.path)]?.lastMs ?? 0;
          int countOf(LocalTrack t) => scoped[statKey(t.path)]?.count ?? 0;

          final all = _lib.tracks.where((t) {
            final s = stats[statKey(t.path)];
            return s != null && s.lastMs > 0;
          }).toList();
          final list = _lib.tracks.where((t) => lastOf(t) > 0).toList()
            ..sort((a, b) {
              final byTime = lastOf(b).compareTo(lastOf(a));
              if (byTime != 0) return byTime;
              return a.title.toLowerCase().compareTo(b.title.toLowerCase());
            });
          // 一条记录都没有：这是「从没听过」，给的是引导，不给筛选开关。
          if (all.isEmpty) {
            return ListView(
              physics: const AlwaysScrollableScrollPhysics(),
              children: [
                const SizedBox(height: 120),
                Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.history_rounded,
                          size: 40, color: scheme.onSurfaceVariant),
                      const SizedBox(height: 12),
                      Text('还没有播放记录',
                          style: TextStyle(
                              fontSize: 15, color: scheme.onSurfaceVariant)),
                    ],
                  ),
                ),
              ],
            );
          }
          var total = 0;
          var listened = 0;
          for (final t in list) {
            total += countOf(t);
            listened += scoped[statKey(t.path)]?.listenedMs ?? 0;
          }
          // 本周回顾（S1.7 第四批）：只统计「7 天内、有真实时长」的记录。
          // 与上面的筛选开关解耦——「本周」一直是 7 天，不随「显示全部」变。
          final weekEntries = entriesWithin(<ListenEntry>[
            for (final t in all)
              ListenEntry(
                path: t.path,
                artist: t.artistText,
                album: t.album,
                listenedMs: stats[statKey(t.path)]?.listenedMs ?? 0,
                plays: stats[statKey(t.path)]?.count ?? 0,
                lastMs: stats[statKey(t.path)]?.lastMs ?? 0,
              ),
          ]);
          final weekly = _weeklyReview(weekEntries, scheme);
          // 续69 听歌打卡：今日已听 N 首 | 共听 X | 已连续打卡 M 天（没有每日记录则整行不出现）。
          final checkIn = checkInLine(PlayStatsService.instance.days);
          final listenedText = formatListenSummary(listened);
          return Column(
            children: [
              if (checkIn.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 2),
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: Text(
                      checkIn,
                      style: TextStyle(
                          fontSize: 12, color: scheme.onSurfaceVariant),
                    ),
                  ),
                ),
              if (weekly != null) weekly,
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 8, 2),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Row(
                      children: [
                        Text(
                            '共 ${list.length} 首 | 累计 $total 次'
                            '${listenedText.isEmpty ? '' : ' | $listenedText'}',
                            style: TextStyle(
                                fontSize: 12, color: scheme.onSurfaceVariant)),
                        const SizedBox(width: 4),
                        // 纯文字切换（红线 32：这类行内按钮别赌图标能画出来）。
                        TextButton(
                          onPressed: () => setState(
                              () => _recentWeekOnly = !_recentWeekOnly),
                          child: Text(_recentWeekOnly ? '显示全部' : '只看近 7 天'),
                        ),
                      ],
                    ),
                    TextButton(
                      onPressed: () => _clearRecent(context),
                      child: const Text('清空记录'),
                    ),
                  ],
                ),
              ),
              Expanded(
                child: list.isEmpty
                    ? ListView(
                        physics: const AlwaysScrollableScrollPhysics(),
                        children: [
                          const SizedBox(height: 120),
                          Center(
                            child: Text(
                              '近 7 天没有播放记录',
                              style: TextStyle(
                                  fontSize: 13, color: scheme.onSurfaceVariant),
                            ),
                          ),
                        ],
                      )
                    : ListView.builder(
                        physics: const AlwaysScrollableScrollPhysics(),
                        padding: EdgeInsets.fromLTRB(
                            16, 0, 16, homeScrollBottom(context, 24)),
                        itemCount: list.length,
                        itemBuilder: (context, i) {
                          final t = list[i];
                          final listenedTrack = formatListenSummary(
                              scoped[statKey(t.path)]?.listenedMs ?? 0);
                          return LocalTrackTile(
                            track: t,
                            playing: currentPath != null &&
                                currentPath.toLowerCase() ==
                                    t.path.toLowerCase(),
                            showCover: true,
                            playCount: countOf(t),
                            note: listenedTrack.isEmpty
                                ? relativePlayedAt(lastOf(t))
                                : '${relativePlayedAt(lastOf(t))} | $listenedTrack',
                            onTap: () => _play(list, i),
                            onMenu: () => showLocalTrackMenu(context, [t]),
                            contextMenuBuilder: (_) =>
                                buildLocalTrackContextMenuItems(context, [t]),
                          );
                        },
                      ),
              ),
            ],
          );
        },
      ),
    );
  }

  /// 本周回顾块：没有任何「7 天内、有真实时长」的记录时返回 null（不占位、不显示 0）。
  ///
  /// 纯文字，不用卡片/底色：这一页的信息密度已经够高，再加一块彩底会把
  /// 「最近播放」列表压成配角。追加值用 ` | ` 连，跟页头那句同一个语气。
  Widget? _weeklyReview(List<ListenEntry> week, ColorScheme scheme) {
    final sum = sumListened(week);
    if (sum <= 0) return null;
    final artists = topArtists(week, limit: 3, minListenedMs: 60000);
    final albums = topAlbums(week, limit: 2, minListenedMs: 60000);
    String line(ListenGroup g) => '${g.name} ${formatListenTime(g.listenedMs)}';
    final parts = <String>[
      '本周回顾',
      '共听 ${formatListenTime(sum)}',
      '${week.length} 首',
    ];
    if (artists.isNotEmpty) {
      parts.add('最常听 ${artists.map(line).join(' | ')}');
    }
    if (albums.isNotEmpty) {
      parts.add('常听专辑 ${albums.map(line).join(' | ')}');
    }
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 6),
      child: Align(
        alignment: Alignment.centerLeft,
        child: Text(
          parts.join(' | '),
          style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
        ),
      ),
    );
  }

  Future<void> _clearRecent(BuildContext context) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('清空播放记录？'),
        content: const Text('只清掉「听了几次、什么时候听的」'),
        actions: [
          TextButton(
              onPressed: TouchFeedback.onTap(() => Navigator.pop(c, false)),
              child: const Text('取消')),
          FilledButton(
              onPressed: TouchFeedback.onTap(() => Navigator.pop(c, true),
                  haptic: TouchHaptic.heavy),
              child: const Text('清空')),
        ],
      ),
    );
    if (ok != true) return;
    await PlayStatsService.instance.clear();
    if (!context.mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(const SnackBar(
        content: Text('播放记录已清空'),
        behavior: SnackBarBehavior.floating,
        duration: Duration(seconds: 3),
      ));
  }

  Widget _albumGrid(BuildContext context, ColorScheme scheme) {
    final albums = _lib.albums;
    if (albums.isEmpty) {
      return ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        children: const [
          SizedBox(height: 80),
          PageEmptyState(
            icon: Icons.album_outlined,
            title: '还没有识别到专辑',
            subtitle: '确保音乐文件里写入了专辑标签',
          ),
        ],
      );
    }
    final density = AppDensity.of(context);
    if (density.isDesktop) {
      return LayoutBuilder(
        builder: (context, constraints) {
          final columns = adaptiveGridColumns(constraints.maxWidth,
              isDesktop: true, minTileWidth: 176);
          return GridView.builder(
            key: const ValueKey('local-albums-desktop-grid'),
            physics: const AlwaysScrollableScrollPhysics(),
            padding: EdgeInsets.fromLTRB(density.pageGutter, 0,
                density.pageGutter, homeScrollBottom(context, 24)),
            gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: columns,
              childAspectRatio: 176 / 214,
              crossAxisSpacing: density.gridGap,
              mainAxisSpacing: density.gridGap,
            ),
            itemCount: albums.length,
            itemBuilder: (context, i) {
              final a = albums[i];
              return _AlbumCard(
                album: a,
                onTap: () => Navigator.of(context).push(
                  MaterialPageRoute(builder: (_) => LocalAlbumPage(album: a)),
                ),
              );
            },
          );
        },
      );
    }
    return GridView.builder(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: EdgeInsets.fromLTRB(16, 0, 16, homeScrollBottom(context, 24)),
      gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
        maxCrossAxisExtent: 176,
        mainAxisExtent: 214,
        crossAxisSpacing: 12,
        mainAxisSpacing: 12,
      ),
      itemCount: albums.length,
      itemBuilder: (context, i) {
        final a = albums[i];
        return _AlbumCard(
          album: a,
          onTap: () => Navigator.of(context).push(
            MaterialPageRoute(builder: (_) => LocalAlbumPage(album: a)),
          ),
        );
      },
    );
  }

  Widget _artistList(BuildContext context, ColorScheme scheme) {
    final artists = _lib.artists;
    if (artists.isEmpty) {
      return ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        children: const [
          SizedBox(height: 80),
          PageEmptyState(
            icon: Icons.person_outline_rounded,
            title: '还没有识别到艺术家',
            subtitle: '确保音乐文件里写入了歌手标签',
          ),
        ],
      );
    }
    return ListView.builder(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: EdgeInsets.fromLTRB(0, 0, 0, homeScrollBottom(context, 24)),
      itemCount: artists.length,
      itemBuilder: (context, i) {
        final a = artists[i];
        return ListTile(
          leading: LocalCover(path: a.coverPath, size: 44, circular: true),
          title: Text(a.name, maxLines: 1, overflow: TextOverflow.ellipsis),
          subtitle: Text('${a.albumCount} 张专辑 | ${a.tracks.length} 首'),
          trailing: const Icon(Icons.chevron_right_rounded),
          onTap: () => Navigator.of(context).push(
            MaterialPageRoute(builder: (_) => LocalArtistPage(artist: a)),
          ),
        );
      },
    );
  }

  /// 歌单页签（S1.4）：自建歌单列表 + 新建入口。
  ///
  /// 与「我的歌单」（在线）不是一回事：这里是本地歌单，只存路径，不依赖插件，
  /// 插件卸载后照常可用。
  Widget _playlistList(BuildContext context, ColorScheme scheme) {
    final lists = _lists.playlists;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: lists.isEmpty
              ? ListView(
                  physics: const AlwaysScrollableScrollPhysics(),
                  children: [
                    const SizedBox(height: 80),
                    PageEmptyState(
                      icon: Icons.queue_music_rounded,
                      title: '还没有歌单',
                      subtitle: '新建歌单来整理本地曲目',
                      actions: [
                        FilledButton.tonalIcon(
                          onPressed: () => _newPlaylist(context),
                          icon: const Icon(Icons.add_rounded, size: 18),
                          label: const Text('新建歌单'),
                        ),
                        OutlinedButton.icon(
                          onPressed: () => _importM3u(context),
                          icon:
                              const Icon(Icons.playlist_add_rounded, size: 18),
                          label: const Text('导入 M3U'),
                        ),
                      ],
                    ),
                  ],
                )
              : ListView.builder(
                  physics: const AlwaysScrollableScrollPhysics(),
                  padding: EdgeInsets.fromLTRB(
                      8, 0, 8, homeScrollBottom(context, 24)),
                  itemCount: lists.length,
                  itemBuilder: (context, i) {
                    final p = lists[i];
                    final resolved = _lists.tracksOf(p);
                    final missing = _lists.missingOf(p);
                    final firstCover =
                        resolved.isEmpty ? '' : resolved.first.coverPath;
                    final cover = resolvePlaylistCover(p.coverPath, firstCover);
                    final tile = PlaylistTile(
                      name: p.name,
                      count: p.count,
                      missing: missing,
                      coverPath: cover,
                      onTap: () => Navigator.of(context).push(
                        MaterialPageRoute(
                          builder: (_) => LocalPlaylistPage(playlistId: p.id),
                        ),
                      ),
                      onMenu: () => _playlistRowMenu(context, p),
                    );
                    return AdaptiveContextMenuRegion(
                      menuBuilder: (_) => [
                        ContextMenuItem(
                          label: '播放',
                          icon: Icons.play_arrow_rounded,
                          onSelected: () =>
                              _runPlaylistRowAction(context, p, 'play'),
                        ),
                        ContextMenuItem(
                          label: '打开',
                          icon: Icons.queue_music_rounded,
                          onSelected: () =>
                              _runPlaylistRowAction(context, p, 'open'),
                        ),
                        ContextMenuItem(
                          label: '歌单封面…',
                          icon: Icons.image_outlined,
                          onSelected: () =>
                              _runPlaylistRowAction(context, p, 'cover'),
                        ),
                        ContextMenuItem(
                          label: '重命名歌单',
                          icon: Icons.drive_file_rename_outline_rounded,
                          onSelected: () =>
                              _runPlaylistRowAction(context, p, 'rename'),
                        ),
                        ContextMenuItem(
                          label: '删除歌单',
                          icon: Icons.delete_outline_rounded,
                          destructive: true,
                          onSelected: () =>
                              _runPlaylistRowAction(context, p, 'delete'),
                        ),
                      ],
                      child: tile,
                    );
                  },
                ),
        ),
      ],
    );
  }

  /// 歌单行的「⋯」：重命名 / 删除，不用进详情页。
  ///
  /// 为什么放在列表而不只留在详情页：想改个名字得先点进去、再点右上角、
  /// 再选重命名，四步；管理入口跟着对象走才是正常预期。
  Future<void> _playlistRowMenu(BuildContext context, LocalPlaylist p) async {
    final scheme = Theme.of(context).colorScheme;
    final action = await showAdaptiveSheet<String>(
      context: context,
      useSafeArea: true,
      showDragHandle: true,
      builder: (sheetCtx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      p.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontWeight: FontWeight.w700),
                    ),
                  ),
                  Text('${p.count} 首',
                      style: TextStyle(
                          fontSize: 12, color: scheme.onSurfaceVariant)),
                ],
              ),
            ),
            ListTile(
              leading: const Icon(Icons.play_arrow_rounded),
              title: const Text('播放'),
              onTap: TouchFeedback.onTap(
                  () => Navigator.of(sheetCtx).pop('play')),
            ),
            ListTile(
              leading: const Icon(Icons.queue_music_rounded),
              title: const Text('打开'),
              onTap: TouchFeedback.onTap(
                  () => Navigator.of(sheetCtx).pop('open')),
            ),
            ListTile(
              leading: const Icon(Icons.image_outlined),
              title: const Text('歌单封面…'),
              onTap: TouchFeedback.onTap(
                  () => Navigator.of(sheetCtx).pop('cover')),
            ),
            ListTile(
              leading: const Icon(Icons.drive_file_rename_outline_rounded),
              title: const Text('重命名歌单'),
              onTap: TouchFeedback.onTap(
                  () => Navigator.of(sheetCtx).pop('rename')),
            ),
            ListTile(
              leading: Icon(Icons.delete_outline_rounded, color: scheme.error),
              title: Text('删除歌单', style: TextStyle(color: scheme.error)),
              onTap: TouchFeedback.onTap(
                  () => Navigator.of(sheetCtx).pop('delete')),
            ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
    if (action == null || !context.mounted) return;
    await _runPlaylistRowAction(context, p, action);
  }

  Future<void> _runPlaylistRowAction(
      BuildContext context, LocalPlaylist p, String action) async {
    if (!context.mounted) return;
    if (action == 'play') {
      final resolved = _lists.tracksOf(p);
      if (resolved.isEmpty) {
        _toastNotice(context, const RelinkNotice('歌单里还没有歌曲'));
        return;
      }
      context.read<PlayerController>().playQueue(
            [for (final t in resolved) t.toSong()],
            0,
          );
      return;
    }
    if (action == 'open') {
      await Navigator.of(context).push(
        MaterialPageRoute(builder: (_) => LocalPlaylistPage(playlistId: p.id)),
      );
      return;
    }
    if (action == 'cover') {
      await editPlaylistCover(context, p,
          onToast: (msg) => _toastNotice(context, RelinkNotice(msg)));
      return;
    }
    if (action == 'rename') {
      final name = await askPlaylistName(context, p.name);
      if (name == null || !context.mounted) return;
      final renamed = await _lists.renameDetailed(p.id, name);
      if (renamed == null || !context.mounted) return;
      _toastNotice(context, renameNoticeFor(renamed.newName),
          onUndo: () => _undoRename(context, renamed));
      return;
    }
    if (action == 'delete') {
      final ok = await confirmDeletePlaylist(context, p.name);
      if (!ok || !context.mounted) return;
      final deleted = await _lists.deleteDetailed(p.id);
      if (deleted == null || !context.mounted) return;
      _toastNotice(context, deletePlaylistNoticeFor(deleted.playlist.name),
          onUndo: () => _undoDeletePlaylist(context, deleted));
    }
  }
  /// 撤销「重命名歌单」（续63）：名字仍是当时改成的那个才改回原名，明说结果。
  Future<void> _undoRename(
      BuildContext context, RenamedPlaylist renamed) async {
    final ok = await _lists.restoreRenamed(renamed);
    if (!context.mounted) return;
    _toastNotice(context, undoRenameNoticeFor(ok, renamed.oldName));
  }

  /// 撤销「删除歌单」（续62）：按原位置放回，明说结果。
  Future<void> _undoDeletePlaylist(
      BuildContext context, DeletedPlaylist deleted) async {
    final ok = await _lists.restoreDeleted(deleted);
    if (!context.mounted) return;
    _toastNotice(
        context, undoDeletePlaylistNoticeFor(ok, deleted.playlist.name));
  }

  /// 页面级提示条（可选「撤销」，续62；构建逻辑与歌单页共用 playlistUndoSnackBar）。
  void _toastNotice(BuildContext context, RelinkNotice notice,
      {VoidCallback? onUndo}) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(playlistUndoSnackBar(notice, onUndo: onUndo));
  }

  /// 导入 M3U（S1.4.2）：只收曲库里认得的文件，跳过的条数如实报出来。
  Future<void> _importM3u(BuildContext context) async {
    // 没有原生对话框的平台（Linux）不能让按钮「点了没反应」：
    // 改成手动粘贴路径，功能照常成立（S2.3 第二批）。
    final String? path;
    if (PlatformShell.instance.hasNativeFileDialog) {
      path = await pickFile(
        title: '导入歌单',
        filter: 'M3U 歌单「*.m3u;*.m3u8」',
        pattern: '*.m3u;*.m3u8',
      );
    } else {
      path = await promptPath(
        context,
        title: '导入歌单',
        hint: r'/home/you/Music/list.m3u8',
        initial: _lib.dir,
      );
    }
    if (path == null || !context.mounted) return;
    try {
      final r = await _lists.importM3u(path);
      if (!context.mounted) return;
      final String msg;
      if (r.playlist == null) {
        msg =
            '没有可导入的曲目${r.skipped > 0 ? ' | ${r.skipped} 首不在曲库，先把目录加进扫描根' : ''}';
      } else {
        msg = '已导入「${r.playlist!.name}」 | ${r.playlist!.count} 首'
            '${r.skipped > 0 ? '，跳过 ${r.skipped} 首 | 不在曲库' : ''}';
      }
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(
          content: Text(msg),
          behavior: SnackBarBehavior.floating,
          duration: const Duration(seconds: 4),
        ));
    } catch (e) {
      if (!context.mounted) return;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(
          content: Text('导入失败：$e'),
          behavior: SnackBarBehavior.floating,
        ));
    }
  }

  Future<void> _newPlaylist(BuildContext context) async {
    final ctrl = TextEditingController();
    final name = await showDialog<String>(
      context: context,
      builder: (dialogCtx) => AlertDialog(
        title: const Text('新建歌单'),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          decoration: const InputDecoration(
            isDense: true,
            hintText: '歌单名',
            border: OutlineInputBorder(),
          ),
          onSubmitted: (v) => Navigator.of(dialogCtx).pop(v),
        ),
        actions: [
          TextButton(
              onPressed:
                  TouchFeedback.onTap(() => Navigator.of(dialogCtx).pop()),
              child: const Text('取消')),
          FilledButton(
            onPressed: TouchFeedback.onTap(
                () => Navigator.of(dialogCtx).pop(ctrl.text)),
            child: const Text('创建'),
          ),
        ],
      ),
    );
    ctrl.dispose();
    final n = (name ?? '').trim();
    if (n.isEmpty) return;
    if (!context.mounted) return;
    // 续66：新建歌单也能撤销——拿回新建存根，点「撤销」把这张空歌单删掉；
    // 被推上来的详情页会认出「被撤销新建的那张」并自动退回本页。
    final created = await _lists.createDetailed(n);
    if (!context.mounted) return;
    Navigator.of(context).push(
      MaterialPageRoute(
          builder: (_) => LocalPlaylistPage(playlistId: created.playlistId)),
    );
    _toastNotice(context, createPlaylistNoticeFor(created.name, created.count),
        onUndo: () => _undoCreatePlaylist(context, created));
  }

  /// 撤销「新建歌单」（续66）：刚建的空歌单没再被动过才整张删掉，明说结果。
  ///
  /// push 不 await：提示条要立刻浮在刚推上来的详情页上（App 级 messenger）；
  /// 撤销时详情页自动退回、本页 context 仍是活的，回执照样出在本页。
  Future<void> _undoCreatePlaylist(
      BuildContext context, CreatedPlaylist created) async {
    final out = await _lists.undoCreated(created);
    if (!context.mounted) return;
    _toastNotice(context, undoCreatePlaylistNoticeFor(out));
  }

  Widget _folderList(BuildContext context, ColorScheme scheme) {
    return ListView.builder(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: EdgeInsets.fromLTRB(0, 0, 0, homeScrollBottom(context, 24)),
      itemCount: _lib.folders.length,
      itemBuilder: (context, i) {
        final f = _lib.folders[i];
        return ListTile(
          leading: Icon(Icons.folder_rounded, color: scheme.primary),
          title: Text(f.name, maxLines: 1, overflow: TextOverflow.ellipsis),
          subtitle: Text(f.path,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 12.5)),
          trailing: Text('${f.tracks.length} 首',
              style: TextStyle(fontSize: 13, color: scheme.onSurfaceVariant)),
          onTap: () => setState(() {
            _folder = f;
            _selection = LocalSelection.idle;
          }),
        );
      },
    );
  }

  Widget _empty() {
    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      children: [
        const SizedBox(height: 80),
        PageEmptyState(
          icon: Icons.library_music_outlined,
          title: '还没有本地音乐',
          subtitle: '添加音乐文件夹后重新扫描即可开始播放',
          actions: [
            FilledButton.icon(
              onPressed: _lib.scanning ? null : _lib.scan,
              icon: const Icon(Icons.refresh_rounded, size: 18),
              label: const Text('开始扫描'),
            ),
            OutlinedButton.icon(
              onPressed: _lib.scanning ? null : _rootsDialog,
              icon: const Icon(Icons.create_new_folder_outlined, size: 18),
              label: const Text('指定文件夹'),
            ),
          ],
        ),
      ],
    );
  }

  // ------------------------------------------------------------ 目录管理

  Future<void> _rootsDialog() async {
    final ctrl = TextEditingController();
    String? hint;
    final nativeDir = PlatformShell.instance.hasNativeDirectoryDialog;
    await showDialog<void>(
      context: context,
      builder: (dialogCtx) => StatefulBuilder(
        builder: (dialogCtx, setDialogState) {
          final scheme = Theme.of(dialogCtx).colorScheme;
          final roots = _lib.roots;
          bool addPath(String p, {bool verifyExists = true}) {
            p = p.trim();
            if (p.isEmpty) return false;
            if ((verifyExists || !nativeDir) && !Directory(p).existsSync()) {
              setDialogState(() => hint = '目录不存在：$p');
              return false;
            }
            if (_lib.customRoots
                .any((e) => e.toLowerCase() == p.toLowerCase())) {
              setDialogState(() => hint = '该目录已在列表中');
              return false;
            }
            setDialogState(() => hint = null);
            _lib.addRoot(p);
            return true;
          }

          void add() {
            if (addPath(ctrl.text)) ctrl.clear();
          }

          Future<void> pickFromSystem() async {
            final picked = await PlatformShell.instance.pickDirectory();
            if (!dialogCtx.mounted) return;
            if (picked == null || picked.isEmpty) return;
            addPath(picked, verifyExists: false);
          }

          return AlertDialog(
            title: const Text('扫描目录'),
            content: SizedBox(
              width: 460,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    nativeDir ? '选择存放音乐的文件夹。' : '输入存放音乐的文件夹路径。',
                    style:
                        TextStyle(fontSize: 13, color: scheme.onSurfaceVariant),
                  ),
                  const SizedBox(height: 12),
                  if (nativeDir) ...[
                    SizedBox(
                      width: double.infinity,
                      child: FilledButton.tonalIcon(
                        onPressed: TouchFeedback.onTap(pickFromSystem),
                        icon: const Icon(Icons.folder_open_rounded, size: 20),
                        label: const Text('打开文件管理器选择文件夹'),
                      ),
                    ),
                  ] else
                    Row(
                      children: [
                        Expanded(
                          child: TextField(
                            controller: ctrl,
                            decoration: InputDecoration(
                              isDense: true,
                              hintText: '输入目录路径，如 D:\\Music',
                              border: const OutlineInputBorder(),
                            ),
                            onSubmitted: (_) => add(),
                          ),
                        ),
                        const SizedBox(width: 8),
                        FilledButton.tonal(
                            onPressed: TouchFeedback.onTap(add),
                            child: const Text('添加')),
                      ],
                    ),
                  if (hint != null) ...[
                    const SizedBox(height: 8),
                    Text(hint!,
                        style: TextStyle(fontSize: 13, color: scheme.error)),
                  ],
                  const SizedBox(height: 8),
                  Flexible(
                    child: ListView.builder(
                      shrinkWrap: true,
                      itemCount: roots.length,
                      itemBuilder: (_, i) {
                        final p = roots[i];
                        final custom = _lib.customRoots
                            .any((e) => e.toLowerCase() == p.toLowerCase());
                        final exists = Directory(p).existsSync();
                        return ListTile(
                          dense: true,
                          contentPadding: EdgeInsets.zero,
                          leading: Icon(
                            exists
                                ? Icons.folder_rounded
                                : Icons.folder_off_rounded,
                            color: exists ? scheme.primary : scheme.error,
                          ),
                          title: Text(p,
                              maxLines: 1, overflow: TextOverflow.ellipsis),
                          subtitle: Text(
                            custom ? '自定义' : '默认',
                            style: const TextStyle(fontSize: 12.5),
                          ),
                          trailing: custom
                              ? IconButton(
                                  tooltip: '移除',
                                  icon:
                                      const Icon(Icons.close_rounded, size: 18),
                                  onPressed: () => _lib.removeRoot(p),
                                )
                              : null,
                        );
                      },
                    ),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                  onPressed:
                      TouchFeedback.onTap(() => Navigator.of(dialogCtx).pop()),
                  child: const Text('关闭')),
            ],
          );
        },
      ),
    );
    ctrl.dispose();
  }
}

// ============================================================ 小组件

class _AlbumCard extends StatelessWidget {
  const _AlbumCard({required this.album, required this.onTap});

  final AlbumBucket album;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return InkWell(
      borderRadius: BorderRadius.circular(16),
      onTap: TouchFeedback.onTap(onTap),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          LayoutBuilder(
            builder: (context, box) => LocalCover(
              path: album.coverPath,
              size: box.maxWidth,
            ),
          ),
          const SizedBox(height: 8),
          Text(
            album.name,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 3),
          Text(
            '${album.artist} | ${album.tracks.length} 首',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 12.5, color: scheme.onSurfaceVariant),
          ),
        ],
      ),
    );
  }
}

