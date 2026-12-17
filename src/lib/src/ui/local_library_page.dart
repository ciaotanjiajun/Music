import 'dart:io';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../framework/platform/file_picker.dart';
import '../framework/platform/platform_shell.dart';
import '../library/library_service.dart';
import '../library/listen_review.dart';
import '../library/local_playlist.dart';
import '../library/local_playlist_service.dart';
import '../library/local_search.dart';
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
import 'local_playlist_page.dart';
import 'local_search_history_bar.dart';
import 'local_selection_bar.dart';
import 'local_track_menu.dart';
import 'local_widgets.dart';
import 'path_prompt.dart';
import 'playlist_actions.dart';
import 'playlist_cover_sheet.dart';
import 'playlist_tile.dart';
import 'playlist_undo_snackbar.dart';
import 'search_syntax_sheet.dart';
import 'tick.dart';

/// 本地曲库（播放器主体）。
///
/// 与旧实现的区别：旧版每次进页面全盘重扫、只按文件名拆「歌手 - 歌名」、
/// 没有标签/封面/专辑/艺术家维度。现在数据来自 [LibraryService]：
/// 增量索引 + 真标签 + 内嵌封面 + 四维浏览，断网与无插件时完全可用。
class LocalLibraryPage extends StatefulWidget {
  const LocalLibraryPage({super.key});

  @override
  State<LocalLibraryPage> createState() => _LocalLibraryPageState();
}

class _LocalLibraryPageState extends State<LocalLibraryPage> {
  final LibraryService _lib = LibraryService.instance;
  final LocalPlaylistService _lists = LocalPlaylistService.instance;
  final TextEditingController _search = TextEditingController();

  int _tab = 0;
  String _query = '';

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

  bool _booted = false;

  @override
  void initState() {
    super.initState();
    _boot();
  }

  Future<void> _boot() async {
    await Future.wait([
      _lib.ensureLoaded(),
      _lists.ensureLoaded(),
    ]);
    // 曲库扫完才有大小/时长，这时候给存量歌单补记快照才有意义（续51）。
    // 没有可补的条目不落盘、不通知，每次进页面调一次没有代价。
    await _lists.backfillSnapshots();
    // 曲库 ensureLoaded 里会把统计目录 bind 上；顺序反了统计会以为没有数据文件。
    await PlayStatsService.instance.ensureLoaded();
    await ResumeService.instance.ensureLoaded();
    if (mounted) setState(() => _booted = true);
  }

  @override
  void dispose() {
    _search.dispose();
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
                  : '已按顺序设为下一首（${tracks.length} 首）')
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

  Widget _selectionBar() {
    final pool = _selectionPool();
    return LocalSelectionBar(
      selectedCount: _selection.countIn(pool),
      allSelected: _selection.allSelected(pool),
      onToggleAll: _toggleSelectAll,
      onPlayNext: _selectionPlayNext,
      onAddToQueue: _selectionAddToQueue,
      onAddToPlaylist: _selectionAddToPlaylist,
      onExit: _exitSelection,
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
    final list = resumableCandidates(ResumeService.instance.points,
        exists: (path) => File(path).existsSync());
    if (list.isEmpty) return null;
    final p = list.first;
    final more = list.length - 1;
    // 「继续上次播放 · 3 分钟前」里的时间是相对值，坐着不动也会变，
    // 所以整张卡片套一层 30 秒 tick（红线 35），别让它永远停在「刚刚」。
    return PeriodicRebuild(
      builder: (context) {
        final ago = resumeSavedLabel(p.savedAtMs);
        return Container(
          margin: const EdgeInsets.fromLTRB(16, 0, 16, 10),
          padding: const EdgeInsets.fromLTRB(14, 8, 6, 8),
          decoration: BoxDecoration(
            color: scheme.surfaceContainerHigh,
            borderRadius: BorderRadius.circular(14),
          ),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(ago.isEmpty ? '继续上次播放' : '继续上次播放 · $ago',
                        style: TextStyle(
                            fontSize: 11, color: scheme.onSurfaceVariant)),
                    const SizedBox(height: 2),
                    Text(p.label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                            fontSize: 14, fontWeight: FontWeight.w500)),
                    const SizedBox(height: 2),
                    Text('停在 ${p.clock}${p.queueText}',
                        style: TextStyle(
                            fontSize: 11, color: scheme.onSurfaceVariant)),
                    // 还有别的没听完的：只给一行纯文字入口，点开选一条。
                    // 不塞进右边按钮排——那排已经两个按钮，第三个会被挤没（红线 22）。
                    if (more > 0)
                      InkWell(
                        onTap: () => _showResumePicker(context, list),
                        borderRadius: BorderRadius.circular(6),
                        child: Padding(
                          padding: const EdgeInsets.only(top: 4, right: 4),
                          child: Text('还有 $more 条未听完 · 换一个  ›',
                              style: TextStyle(
                                  fontSize: 11, color: scheme.primary)),
                        ),
                      ),
                  ],
                ),
              ),
              TextButton(
                onPressed: () => _resumeFrom(context, p),
                child: const Text('继续播放'),
              ),
              TextButton(
                onPressed: () => ResumeService.instance.clear(),
                child: const Text('忽略'),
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
    final picked = await showModalBottomSheet<ResumePoint>(
      context: context,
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
                        onTap: () => Navigator.of(ctx).pop(p),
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
                                '${ago.isEmpty ? '' : ' · $ago'}',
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
    final q = resumableQueue(p, exists: (path) => File(path).existsSync());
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
        final compact = MediaQuery.sizeOf(context).width < 520;
        final currentPath = context
            .select<PlayerController, String?>((p) => p.current?.filePath);
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _header(context, scheme),
            if (_lib.scanning && _lib.scanTotal > 0) _scanBar(scheme),
            if (_lib.error != null) _errorBar(scheme, _lib.error!),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 2, 16, 4),
              child: TextField(
                controller: _search,
                decoration: InputDecoration(
                  isDense: true,
                  hintText:
                      compact ? '搜索歌曲、歌手、专辑' : '搜索本地歌曲；支持 歌手: / 专辑: / 格式:',
                  hintStyle: TextStyle(
                    fontSize: compact ? 14 : 14,
                    color: scheme.onSurfaceVariant,
                  ),
                  contentPadding: const EdgeInsets.symmetric(vertical: 14),
                  prefixIcon: const Icon(Icons.search_rounded, size: 21),
                  suffixIcon: _query.isEmpty
                      ? null
                      : IconButton(
                          tooltip: '清除',
                          icon: const Icon(Icons.close_rounded, size: 18),
                          onPressed: () {
                            _search.clear();
                            setState(() {
                              _query = '';
                              _selection = LocalSelection.idle;
                            });
                          },
                        ),
                  filled: true,
                  fillColor: scheme.surfaceContainerHigh,
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(26),
                    borderSide: BorderSide.none,
                  ),
                ),
                textInputAction: TextInputAction.search,
                onSubmitted: _rememberSearch,
                onChanged: (v) => setState(() {
                  _query = v;
                  if (_selection.active) _selection = LocalSelection.idle;
                }),
              ),
            ),
            _searchHintRow(scheme),
            _searchHistoryBar(),
            ListenableBuilder(
              listenable: ResumeService.instance,
              builder: (context, _) =>
                  _resumeCard(context, scheme) ?? const SizedBox.shrink(),
            ),
            if (!_booted)
              const Expanded(child: Center(child: CircularProgressIndicator()))
            // 静默重扫（文件监听触发）没有进度可报，不要拿它去顶掉空态。
            else if (_lib.count == 0 && !(_lib.scanning && _lib.scanTotal > 0))
              Expanded(child: _empty(context, scheme))
            else
              Expanded(child: _content(context, scheme, currentPath)),
            if (_selection.active && _canSelect) _selectionBar(),
          ],
        );
      },
    );
  }

  // ------------------------------------------------------------ 头部

  /// 搜索框下的提示行：空输入时给可抄的示例；有字段条件时显示当前筛选摘要。
  Widget _searchHintRow(ColorScheme scheme) {
    final parsed = parseLocalSearchQuery(_query);
    final summary = localSearchFilterSummary(parsed);
    final hint = summary.isNotEmpty
        ? '当前筛选：$summary'
        : _query.trim().isNotEmpty
            ? '空格并列，- 排除；支持 歌手: / 专辑: / 格式:'
            : (MediaQuery.sizeOf(context).width < 520
                ? '支持 歌手: / 专辑: / 格式: 等高级搜索'
                : '示例：歌手:林火 专辑:"夜航 精选" -格式:mp3');
    return Padding(
      padding: const EdgeInsets.fromLTRB(18, 0, 12, 6),
      child: Row(
        children: [
          Expanded(
            child: Text(
              hint,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 11.5, color: scheme.onSurfaceVariant),
            ),
          ),
          if (!_selection.active && _canSelect && _selectionPool().isNotEmpty)
            TextButton(
              key: const ValueKey('local-selection-enter'),
              onPressed: _enterSelection,
              style: TextButton.styleFrom(
                padding: const EdgeInsets.symmetric(horizontal: 8),
                minimumSize: const Size(0, 30),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                visualDensity: VisualDensity.compact,
              ),
              child: const Text('多选', style: TextStyle(fontSize: 12)),
            ),
          if (!_selection.active)
            TextButton(
              onPressed: _openSearchSyntax,
              style: TextButton.styleFrom(
                padding: const EdgeInsets.symmetric(horizontal: 8),
                minimumSize: const Size(0, 30),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                visualDensity: VisualDensity.compact,
              ),
              child: const Text('搜索语法', style: TextStyle(fontSize: 12)),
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
    final sub = _folder != null
        ? '${_folder!.path} · ${_folder!.tracks.length} 首'
        : _lib.scanning && _lib.scanTotal > 0
            ? '扫描中 ${_lib.scannedCount}/${_lib.scanTotal}'
            : '共 ${_lib.count} 首 · ${_lib.albums.length} 张专辑';
    final current = _folder?.tracks;

    return LayoutBuilder(
      builder: (context, constraints) {
        // 手机竖屏（< 520dp）：参考简音 / Apple Music / YouTube Music 的
        // Large Title 布局 —— 大标题独占一行、右上/下方圆形 tonal 按钮，
        // 主操作「全部播放」用 primaryContainer 胶囊突出层次，绝不和标题抢宽度。
        final compact = constraints.maxWidth < 520;
        final titleBlock = Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: compact ? 30 : 20,
                height: 1.12,
                letterSpacing: compact ? -0.6 : 0,
                fontWeight: FontWeight.w800,
              ),
            ),
            SizedBox(height: compact ? 4 : 2),
            Text(
              sub,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: compact ? 12.5 : 12,
                color: scheme.onSurfaceVariant,
              ),
            ),
          ],
        );

        Widget tonalIcon({
          required IconData icon,
          required String tooltip,
          required VoidCallback? onPressed,
        }) {
          return IconButton(
            tooltip: tooltip,
            onPressed: onPressed,
            style: IconButton.styleFrom(
              backgroundColor: scheme.surfaceContainerHigh,
              foregroundColor: scheme.onSurface,
              disabledBackgroundColor: scheme.surfaceContainerLow,
              disabledForegroundColor: scheme.onSurface.withValues(alpha: 0.38),
              minimumSize: const Size(44, 44),
              maximumSize: const Size(44, 44),
              padding: EdgeInsets.zero,
            ),
            icon: Icon(icon, size: 22),
          );
        }

        Widget playButton({
          required String label,
          required VoidCallback? onPressed,
        }) {
          return FilledButton.icon(
            onPressed: onPressed,
            style: FilledButton.styleFrom(
              backgroundColor: scheme.primaryContainer,
              foregroundColor: scheme.onPrimaryContainer,
              disabledBackgroundColor: scheme.surfaceContainerHighest,
              disabledForegroundColor: scheme.onSurface.withValues(alpha: 0.38),
              minimumSize: Size(0, compact ? 46 : 48),
              padding: const EdgeInsets.symmetric(horizontal: 18),
              textStyle:
                  const TextStyle(fontSize: 14, fontWeight: FontWeight.w700),
              shape: const StadiumBorder(),
            ),
            icon: const Icon(Icons.play_arrow_rounded, size: 22),
            label: Text(label),
          );
        }

        final actions = <Widget>[];
        void addAction(Widget widget) {
          if (actions.isNotEmpty) actions.add(const SizedBox(width: 8));
          actions.add(widget);
        }

        if (current != null) {
          addAction(playButton(
            label: '播放',
            onPressed: () => _play(current, 0),
          ));
          addAction(tonalIcon(
            tooltip: '随机播放',
            onPressed: () => _shuffle(current),
            icon: Icons.shuffle_rounded,
          ));
        } else {
          addAction(playButton(
            label: '全部播放',
            onPressed: _lib.count == 0 ? null : () => _play(_lib.tracks, 0),
          ));
          addAction(tonalIcon(
            tooltip: '随机播放',
            onPressed: _lib.count == 0 ? null : () => _shuffle(_lib.tracks),
            icon: Icons.shuffle_rounded,
          ));
          addAction(tonalIcon(
            tooltip: '扫描目录',
            onPressed: _lib.scanning ? null : _rootsDialog,
            icon: Icons.create_new_folder_outlined,
          ));
          addAction(tonalIcon(
            tooltip: '重新扫描',
            onPressed: _lib.scanning ? null : _lib.scan,
            icon: Icons.refresh_rounded,
          ));
        }
        // 歌单页签的两个入口合成**一个菜单按钮**：新建 / 导入。
        // 不要拆成两个 IconButton——实测这一排的尾部控件在 release 下只画得出
        // 第一个，第二个直接不见（与「Row + Spacer 尾部按钮不渲染」同源）。
        if (!drilled && _tab == 4) {
          addAction(SizedBox(
            width: 44,
            height: 44,
            child: Material(
              color: scheme.surfaceContainerHigh,
              shape: const CircleBorder(),
              clipBehavior: Clip.antiAlias,
              child: PopupMenuButton<String>(
                tooltip: '歌单操作',
                padding: EdgeInsets.zero,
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

        if (compact) {
          return Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 12, 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (drilled)
                  Row(
                    children: [
                      tonalIcon(
                        icon: Icons.arrow_back_rounded,
                        tooltip: '返回',
                        onPressed: _closeDrill,
                      ),
                      const SizedBox(width: 10),
                      Expanded(child: titleBlock),
                    ],
                  )
                else
                  titleBlock,
                const SizedBox(height: 12),
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: actions,
                  ),
                ),
              ],
            ),
          );
        }
        return Padding(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
          child: Row(
            children: [
              if (drilled)
                Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: tonalIcon(
                    icon: Icons.arrow_back_rounded,
                    tooltip: '返回',
                    onPressed: _closeDrill,
                  ),
                ),
              Flexible(child: titleBlock),
              const SizedBox(width: 12),
              ...actions,
            ],
          ),
        );
      },
    );
  }

  Widget _scanBar(ColorScheme scheme) {
    final total = _lib.scanTotal;
    final ratio =
        total <= 0 ? null : (_lib.scannedCount / total).clamp(0.0, 1.0);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          LinearProgressIndicator(value: ratio, minHeight: 3),
          const SizedBox(height: 4),
          Text('正在解析标签与封面 ${_lib.scannedCount}/${total == 0 ? '…' : total}',
              style: TextStyle(fontSize: 11, color: scheme.onSurfaceVariant)),
        ],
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
                style: TextStyle(fontSize: 12, color: scheme.onErrorContainer)),
          ),
        ],
      ),
    );
  }

  // ------------------------------------------------------------ 内容

  Widget _content(
      BuildContext context, ColorScheme scheme, String? currentPath) {
    if (_folder != null) {
      return _trackList(context, _folder!.tracks, currentPath);
    }
    if (_query.trim().isNotEmpty) {
      return _trackList(context, _lib.search(_query), currentPath);
    }
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
          child: Row(
            children: [
              // 6 个分段在 360dp 竖屏放不下：放进横向滚动，保证每个 label 完整可读。
              Expanded(
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: SegmentedButton<int>(
                    showSelectedIcon: false,
                    segments: const [
                      ButtonSegment(value: 0, label: Text('歌曲')),
                      ButtonSegment(value: 1, label: Text('专辑')),
                      ButtonSegment(value: 2, label: Text('艺术家')),
                      ButtonSegment(value: 3, label: Text('文件夹')),
                      ButtonSegment(value: 4, label: Text('歌单')),
                      ButtonSegment(value: 5, label: Text('最近')),
                    ],
                    selected: {_tab},
                    onSelectionChanged: (s) => setState(() {
                      _tab = s.first;
                      _selection = LocalSelection.idle;
                    }),
                  ),
                ),
              ),
              // 排序只对「歌曲」页签有意义。放在这一行尾部而不是上方按钮排里：
              // 那一排已经四个控件，release 下尾部控件有只画第一个的前科（红线 27）。
              if (_tab == 0) ...[const SizedBox(width: 4), _sortButton()],
            ],
          ),
        ),
        Expanded(
          child: switch (_tab) {
            0 => _trackList(context, _lib.tracks, currentPath),
            1 => _albumGrid(context, scheme),
            2 => _artistList(context, scheme),
            3 => _folderList(context, scheme),
            4 => _playlistList(context, scheme),
            _ => _recentList(context, currentPath),
          },
        ),
      ],
    );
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
          child: Text('排序：${labels[_sort]}  ▾'),
        ),
      ),
    );
  }

  Widget _buildTrackList(
      BuildContext context, List<LocalTrack> tracks, String? currentPath) {
    if (tracks.isEmpty) {
      return Center(
        child: Text('没有匹配的曲目',
            style: TextStyle(
                color: Theme.of(context).colorScheme.onSurfaceVariant)),
      );
    }
    return ListView.builder(
      padding: const EdgeInsets.fromLTRB(8, 0, 8, 24),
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
            return Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.history_rounded,
                      size: 40, color: scheme.onSurfaceVariant),
                  const SizedBox(height: 12),
                  Text('还没有播放记录',
                      style: TextStyle(
                          fontSize: 15, color: scheme.onSurfaceVariant)),
                  const SizedBox(height: 6),
                  Text('在「歌曲」页签播几首，这里会按时间倒序列出来',
                      style: TextStyle(
                          fontSize: 12, color: scheme.onSurfaceVariant)),
                ],
              ),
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
          // 续69 听歌打卡：今日已听 N 首 · 共听 X · 已连续打卡 M 天（没有每日记录则整行不出现）。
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
                            '共 ${list.length} 首 · 累计 $total 次'
                            '${listenedText.isEmpty ? '' : ' · $listenedText'}',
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
                    ? Center(
                        child: Text(
                          '近 7 天没有播放记录',
                          style: TextStyle(
                              fontSize: 13, color: scheme.onSurfaceVariant),
                        ),
                      )
                    : ListView.builder(
                        padding: const EdgeInsets.fromLTRB(8, 0, 8, 24),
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
                                : '${relativePlayedAt(lastOf(t))} · $listenedTrack',
                            onTap: () => _play(list, i),
                            onMenu: () => showLocalTrackMenu(context, [t]),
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
  /// 「最近播放」列表压成配角。追加值用 `·` 连，跟页头那句同一个语气。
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
      parts.add('最常听 ${artists.map(line).join(' · ')}');
    }
    if (albums.isNotEmpty) {
      parts.add('常听专辑 ${albums.map(line).join(' · ')}');
    }
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 6),
      child: Align(
        alignment: Alignment.centerLeft,
        child: Text(
          parts.join(' · '),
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
        content: const Text('只清掉「听了几次、什么时候听的」，不会删歌曲文件，也不会动歌单。'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(c, false),
              child: const Text('取消')),
          FilledButton(
              onPressed: () => Navigator.pop(c, true), child: const Text('清空')),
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
      return Center(
          child: Text('还没有识别到专辑',
              style: TextStyle(color: scheme.onSurfaceVariant)));
    }
    return GridView.builder(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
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
      return Center(
          child: Text('还没有识别到艺术家',
              style: TextStyle(color: scheme.onSurfaceVariant)));
    }
    return ListView.builder(
      padding: const EdgeInsets.fromLTRB(8, 0, 8, 24),
      itemCount: artists.length,
      itemBuilder: (context, i) {
        final a = artists[i];
        return ListTile(
          leading: LocalCover(path: a.coverPath, size: 44, circular: true),
          title: Text(a.name, maxLines: 1, overflow: TextOverflow.ellipsis),
          subtitle: Text('${a.albumCount} 张专辑 · ${a.tracks.length} 首'),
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
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
          child: Text(
            lists.isEmpty ? '还没有歌单' : '${lists.length} 个歌单 · 新建 / 导入在右上角',
            style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
          ),
        ),
        Expanded(
          child: lists.isEmpty
              ? Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 420),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.queue_music_rounded,
                            size: 52, color: scheme.onSurfaceVariant),
                        const SizedBox(height: 12),
                        const Text('还没有歌单',
                            style: TextStyle(
                                fontSize: 16, fontWeight: FontWeight.w700)),
                        const SizedBox(height: 6),
                        Text(
                          '在任意曲目行尾点「⋯」→ 添加到歌单，或先在这里建一个空歌单。',
                          textAlign: TextAlign.center,
                          style: TextStyle(
                              fontSize: 12, color: scheme.onSurfaceVariant),
                        ),
                        const SizedBox(height: 14),
                        FilledButton.tonalIcon(
                          onPressed: () => _newPlaylist(context),
                          icon: const Icon(Icons.add_rounded, size: 18),
                          label: const Text('新建歌单'),
                        ),
                      ],
                    ),
                  ),
                )
              : ListView.builder(
                  padding: const EdgeInsets.fromLTRB(8, 0, 8, 24),
                  itemCount: lists.length,
                  itemBuilder: (context, i) {
                    final p = lists[i];
                    final resolved = _lists.tracksOf(p);
                    final missing = _lists.missingOf(p);
                    final firstCover =
                        resolved.isEmpty ? '' : resolved.first.coverPath;
                    final cover = resolvePlaylistCover(p.coverPath, firstCover);
                    return PlaylistTile(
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
    final action = await showModalBottomSheet<String>(
      context: context,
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
              leading: const Icon(Icons.image_outlined),
              title: const Text('歌单封面…'),
              onTap: () => Navigator.of(sheetCtx).pop('cover'),
            ),
            ListTile(
              leading: const Icon(Icons.drive_file_rename_outline_rounded),
              title: const Text('重命名歌单'),
              onTap: () => Navigator.of(sheetCtx).pop('rename'),
            ),
            ListTile(
              leading: Icon(Icons.delete_outline_rounded, color: scheme.error),
              title: Text('删除歌单', style: TextStyle(color: scheme.error)),
              onTap: () => Navigator.of(sheetCtx).pop('delete'),
            ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
    if (action == null || !context.mounted) return;

    if (action == 'cover') {
      await editPlaylistCover(context, p,
          onToast: (msg) => _toastNotice(context, RelinkNotice(msg)));
      return;
    }

    if (action == 'rename') {
      final name = await askPlaylistName(context, p.name);
      if (name == null || !context.mounted) return;
      // 续63：改名也能撤销——存根（原名 → 新名）交给提示条，点「撤销」改回原名。
      final renamed = await _lists.renameDetailed(p.id, name);
      if (renamed == null || !context.mounted) return;
      _toastNotice(context, renameNoticeFor(renamed.newName),
          onUndo: () => _undoRename(context, renamed));
      return;
    }

    if (action == 'delete') {
      final ok = await confirmDeletePlaylist(context, p.name);
      if (!ok || !context.mounted) return;
      // 续62：删整张歌单也能撤销——拿回存根（原下标 + 整张歌单），撤销时放回原位。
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
    // 没有原生对话框的平台（macOS/Linux）不能让按钮「点了没反应」：
    // 改成手动粘贴路径，功能照常成立（S2.3 第二批）。
    final String? path;
    if (PlatformShell.instance.hasNativeFileDialog) {
      path = await pickFile(
        title: '导入歌单',
        filter: 'M3U 歌单 (*.m3u;*.m3u8)',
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
            '没有可导入的曲目${r.skipped > 0 ? '（${r.skipped} 首不在曲库，先把目录加进扫描根）' : ''}';
      } else {
        msg = '已导入「${r.playlist!.name}」· ${r.playlist!.count} 首'
            '${r.skipped > 0 ? '，跳过 ${r.skipped} 首（不在曲库）' : ''}';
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
              onPressed: () => Navigator.of(dialogCtx).pop(),
              child: const Text('取消')),
          FilledButton(
            onPressed: () => Navigator.of(dialogCtx).pop(ctrl.text),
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
      padding: const EdgeInsets.fromLTRB(8, 0, 8, 24),
      itemCount: _lib.folders.length,
      itemBuilder: (context, i) {
        final f = _lib.folders[i];
        return ListTile(
          leading: Icon(Icons.folder_rounded, color: scheme.primary),
          title: Text(f.name, maxLines: 1, overflow: TextOverflow.ellipsis),
          subtitle: Text(f.path,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 11)),
          trailing: Text('${f.tracks.length} 首',
              style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant)),
          onTap: () => setState(() {
            _folder = f;
            _selection = LocalSelection.idle;
          }),
        );
      },
    );
  }

  Widget _empty(BuildContext context, ColorScheme scheme) {
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 460),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.library_music_outlined,
                size: 56, color: scheme.onSurfaceVariant),
            const SizedBox(height: 12),
            const Text('还没有本地音乐',
                style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
            const SizedBox(height: 6),
            Text(
              '把音乐放进用户「音乐」目录或各盘 Music 文件夹，\n'
              '也可以指定任意文件夹后重新扫描。',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
            ),
            const SizedBox(height: 16),
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                FilledButton.icon(
                  onPressed: _lib.scanning ? null : _lib.scan,
                  icon: const Icon(Icons.refresh_rounded, size: 18),
                  label: const Text('开始扫描'),
                ),
                const SizedBox(width: 8),
                OutlinedButton.icon(
                  onPressed: _lib.scanning ? null : _rootsDialog,
                  icon: const Icon(Icons.create_new_folder_outlined, size: 18),
                  label: const Text('指定文件夹'),
                ),
              ],
            ),
          ],
        ),
      ),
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
                    nativeDir
                        ? '通过系统文件管理器选择存放音乐的文件夹；也可以选择系统「音乐」目录或外置存储卡里的音乐文件夹。'
                        : '默认只扫用户「音乐」目录与各盘 Music / 音乐 / 歌曲；\n其他目录（下载、桌面等）请手动添加，避免把缓存和录屏当歌。',
                    style:
                        TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
                  ),
                  const SizedBox(height: 12),
                  if (nativeDir) ...[
                    SizedBox(
                      width: double.infinity,
                      child: FilledButton.tonalIcon(
                        onPressed: pickFromSystem,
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
                            onPressed: add, child: const Text('添加')),
                      ],
                    ),
                  if (hint != null) ...[
                    const SizedBox(height: 8),
                    Text(hint!,
                        style: TextStyle(fontSize: 12, color: scheme.error)),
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
                            style: const TextStyle(fontSize: 11),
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
                  onPressed: () => Navigator.of(dialogCtx).pop(),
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
      onTap: onTap,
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
          Text(album.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontWeight: FontWeight.w700)),
          const SizedBox(height: 2),
          Text(
            '${album.artist} · ${album.tracks.length} 首',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 11, color: scheme.onSurfaceVariant),
          ),
        ],
      ),
    );
  }
}
