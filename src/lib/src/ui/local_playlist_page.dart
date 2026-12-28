/// 本地歌单详情页（S1.4 / S1.4.1）。
///
/// 与专辑页的区别：专辑的曲目顺序来自标签（碟号/音轨号），**歌单的顺序是用户
/// 自己排的**，所以这里必须让用户能改顺序（S1.4.1：长按整行拖动；行尾菜单里的
/// 上移/下移保留，键盘与读屏用户也用得上）。
///
/// 找不到文件的条目**不静默消失**：页头会写明「N 首暂不可用」，条目仍留在歌单里
/// （只是不显示、拖不到），外置盘插回来就自动恢复——这是本地播放器该有的脾气。
/// 因此拖拽重排只作用于「看得见的那些」，缺失条目的槽位冻结，见
/// `applyVisibleOrder` 的注释。
library;

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../framework/platform/file_picker.dart';
import '../framework/platform/platform_facts.dart';
import '../framework/platform/platform_shell.dart';
import '../library/library_service.dart';
import '../library/local_playlist.dart';
import '../library/local_playlist_service.dart';
import '../library/local_track.dart';
import '../library/m3u.dart';
import '../library/relink_flow.dart';
import 'path_prompt.dart';
import '../models/models.dart';
import '../state/player_controller.dart';
import 'local_widgets.dart';
import 'mini_player.dart';
import 'missing_tracks_sheet.dart';
import 'playlist_undo_snackbar.dart';
import 'relink_preview_sheet.dart';
import 'playlist_actions.dart';
import 'playlist_cover_sheet.dart';
import 'adaptive.dart';
import 'page_chrome.dart';
import 'pull_refresh.dart';
import 'touch_feedback.dart';

class LocalPlaylistPage extends StatefulWidget {
  const LocalPlaylistPage({super.key, required this.playlistId});

  final String playlistId;

  @override
  State<LocalPlaylistPage> createState() => _LocalPlaylistPageState();
}

class _LocalPlaylistPageState extends State<LocalPlaylistPage> {
  /// 多选模式：选中集合按**小写路径**存（大小写不敏感，与歌单去重口径一致）。
  bool _selecting = false;
  final Set<String> _selected = <String>{};
  final _refreshGate = RefreshGate();

  Future<void> _onRefresh() => _refreshGate.run(() async {
        try {
          await LocalPlaylistService.instance.reload();
          if (mounted) setState(() {});
        } catch (e) {
          if (mounted) showRefreshFailure(context, '刷新失败：$e');
        }
      });

  /// 续66：已经安排了「因撤销新建而退回」，同一帧多次重建不再重复 pop。
  bool _leavingAfterUndoCreate = false;

  @override
  void initState() {
    super.initState();
    // 直接打开详情页（深链、恢复上次页签）时列表页的 initState 不一定跑过，
    // ensureLoaded 自身幂等，这里补一次，避免先闪一下「这个歌单已被删除」。
    LocalPlaylistService.instance.ensureLoaded();
  }

  @override
  Widget build(BuildContext context) {
    final svc = LocalPlaylistService.instance;
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;

    return AnimatedBuilder(
      animation: svc,
      builder: (context, _) {
        final p = svc.byId(widget.playlistId);
        if (p == null) {
          // 续66：曲库页「新建歌单」建完就把本页推了上来；点提示条上的「撤销」
          // 会把这张空歌单整张摘掉——本页认出自己是「被撤销新建的那张」后
          // 自动退回上一页，不停在「这个歌单已被删除」的占位页。别的原因删掉
          // 的歌单（行菜单删除等）仍显示占位页，不乱退。
          if (!_leavingAfterUndoCreate &&
              shouldLeaveMissingPlaylist(
                  svc.undoneCreateId, widget.playlistId)) {
            _leavingAfterUndoCreate = true;
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (mounted) Navigator.of(context).maybePop();
            });
          }
          return Scaffold(
            appBar: AppBar(title: const Text('歌单')),
            body: Center(
              child: Text('这个歌单已被删除',
                  style: TextStyle(color: scheme.onSurfaceVariant)),
            ),
          );
        }
        final tracks = svc.tracksOf(p);
        final missing = svc.missingOf(p);
        final currentPath = context
            .select<PlayerController, String?>((pl) => pl.current?.filePath);
        final total = localTotalDuration(tracks);
        final meta = [
          '${p.count} 首',
          if (total.isNotEmpty) total,
          if (missing > 0) '$missing 首暂不可用',
        ].join(' | ');
        final selectedCount = tracks
            .where((t) => _selected.contains(t.path.toLowerCase()))
            .length;
        final allSelected = tracks.isNotEmpty && selectedCount == tracks.length;

        return Scaffold(
          appBar: _selecting
              ? AppBar(
                  leading: IconButton(
                    tooltip: '退出多选',
                    icon: const Icon(Icons.close_rounded),
                    onPressed: _exitSelection,
                  ),
                  title: Text('已选 $selectedCount 首'),
                  actions: [
                    TextButton(
                      onPressed: tracks.isEmpty
                          ? null
                          : () => _toggleSelectAll(tracks, allSelected),
                      child: Text(allSelected ? '取消全选' : '全选'),
                    ),
                    const SizedBox(width: 8),
                  ],
                )
              : AppBar(
                  title: Text(p.name,
                      maxLines: 1, overflow: TextOverflow.ellipsis),
                  actions: [
                    PopupMenuButton<String>(
                      tooltip: '歌单操作',
                      popUpAnimationStyle: AnimationStyle.noAnimation,
                      onSelected: (v) async {
                        if (v == 'cover') {
                          await editPlaylistCover(context, p, onToast: _toast);
                        } else if (v == 'rename') {
                          final name = await askPlaylistName(context, p.name);
                          if (name == null || !mounted) return;
                          // 续63：改名也能撤销——存根（原名 → 新名）交给提示条，
                          // 点「撤销」改回原名（页面还在，走本页 _showNotice）。
                          final renamed = await svc.renameDetailed(p.id, name);
                          if (renamed == null || !mounted) return;
                          _showNotice(renameNoticeFor(renamed.newName),
                              onUndo: () => _undoRename(renamed));
                        } else if (v == 'export') {
                          await _export(context, p);
                        } else if (v == 'delete') {
                          final ok =
                              await confirmDeletePlaylist(context, p.name);
                          if (!ok || !context.mounted) return;
                          // 续62：删整张歌单也能撤销。提示挂在 App 级 ScaffoldMessenger
                          // 上——本页马上 pop 掉，SnackBar 会跟着回到上一页继续显示。
                          final messenger = ScaffoldMessenger.maybeOf(context);
                          final deleted = await svc.deleteDetailed(p.id);
                          if (deleted == null || !context.mounted) return;
                          if (messenger != null) {
                            messenger
                              ..hideCurrentSnackBar()
                              ..showSnackBar(playlistUndoSnackBar(
                                deletePlaylistNoticeFor(deleted.playlist.name),
                                onUndo: () =>
                                    _undoDeletePlaylist(messenger, deleted),
                              ));
                          }
                          Navigator.of(context).maybePop();
                        }
                      },
                      itemBuilder: (_) => const [
                        PopupMenuItem(value: 'cover', child: Text('歌单封面…')),
                        PopupMenuItem(value: 'rename', child: Text('重命名')),
                        PopupMenuItem(value: 'export', child: Text('导出为 M3U…')),
                        PopupMenuItem(value: 'delete', child: Text('删除歌单')),
                      ],
                    ),
                    const SizedBox(width: 4),
                  ],
                ),
          bottomNavigationBar: PushedMiniPlayerBar(
            batchBar: _selecting
                ? SafeArea(
                    top: false,
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
                      child: Row(
                        children: [
                          Expanded(
                            child: OutlinedButton.icon(
                              onPressed: selectedCount == 0
                                  ? null
                                  : () => _batchAddToPlaylist(p),
                              icon: const Icon(Icons.playlist_add_rounded,
                                  size: 20),
                              label: const Text('加入其他歌单'),
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: FilledButton.icon(
                              style: FilledButton.styleFrom(
                                backgroundColor: scheme.errorContainer,
                                foregroundColor: scheme.onErrorContainer,
                              ),
                              onPressed: selectedCount == 0
                                  ? null
                                  : () => _batchRemove(p, selectedCount),
                              icon: const Icon(
                                  Icons.remove_circle_outline_rounded,
                                  size: 20),
                              label: const Text('从歌单移除'),
                            ),
                          ),
                        ],
                      ),
                    ),
                  )
                : null,
          ),
          body: RefreshIndicator(
            key: const ValueKey('local-playlist-refresh'),
            onRefresh: _onRefresh,
            child: CustomScrollView(
              physics: const AlwaysScrollableScrollPhysics(),
              slivers: [
                SliverPadding(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                  sliver: SliverToBoxAdapter(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            LocalCover(
                              path: resolvePlaylistCover(
                                p.coverPath,
                                tracks.isEmpty ? '' : tracks.first.coverPath,
                              ),
                              size: 150,
                              radius: 20,
                            ),
                            const SizedBox(width: 20),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(p.name,
                                      style: text.titleLarge,
                                      maxLines: 2,
                                      overflow: TextOverflow.ellipsis),
                                  const SizedBox(height: 6),
                                  Text(meta,
                                      style: text.bodySmall?.copyWith(
                                          color: scheme.onSurfaceVariant)),
                                  if (missing > 0) ...[
                                    const SizedBox(height: 4),
                                    // 只报个数等于「知道坏了但没法修」：给一条能点开的清单。
                                    TextButton.icon(
                                      style: TextButton.styleFrom(
                                        visualDensity: VisualDensity.compact,
                                        padding: const EdgeInsets.symmetric(
                                            horizontal: 6),
                                        foregroundColor: scheme.error,
                                      ),
                                      onPressed: () => _openMissing(context, p),
                                      icon: Icon(Icons.help_outline_rounded,
                                          size: 16, color: scheme.error),
                                      label: Text('$missing 首找不到文件 | 查看 / 清理',
                                          style: const TextStyle(fontSize: 12)),
                                    ),
                                  ],
                                  if (tracks.length >= 2) ...[
                                    const SizedBox(height: 4),
                                    Row(
                                      children: [
                                        Icon(Icons.drag_indicator_rounded,
                                            size: 14,
                                            color: scheme.onSurfaceVariant),
                                        const SizedBox(width: 2),
                                        Text('长按任意一行可拖动排序',
                                            style: TextStyle(
                                                fontSize: 11,
                                                color:
                                                    scheme.onSurfaceVariant)),
                                      ],
                                    ),
                                  ],
                                  const SizedBox(height: 14),
                                  Wrap(
                                    spacing: 8,
                                    runSpacing: 8,
                                    children: [
                                      FilledButton.icon(
                                        onPressed: tracks.isEmpty
                                            ? null
                                            : () => _play(context, tracks, 0),
                                        icon: const Icon(
                                            Icons.play_arrow_rounded),
                                        label: const Text('播放全部'),
                                      ),
                                      OutlinedButton.icon(
                                        onPressed: tracks.isEmpty
                                            ? null
                                            : () => _shuffle(context, tracks),
                                        icon: const Icon(Icons.shuffle_rounded,
                                            size: 18),
                                        label: const Text('随机播放'),
                                      ),
                                      OutlinedButton.icon(
                                        onPressed: tracks.isEmpty || _selecting
                                            ? null
                                            : () => setState(() {
                                                  _selecting = true;
                                                  _selected.clear();
                                                }),
                                        icon: const Icon(
                                            Icons.checklist_rounded,
                                            size: 18),
                                        label: const Text('多选'),
                                      ),
                                    ],
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 16),
                        Divider(height: 1, color: scheme.outlineVariant),
                        const SizedBox(height: 8),
                      ],
                    ),
                  ),
                ),
                if (tracks.isEmpty && p.count == 0)
                  SliverToBoxAdapter(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 40),
                      child: Center(
                        child: Column(
                          children: [
                            Icon(Icons.queue_music_rounded,
                                size: 48, color: scheme.onSurfaceVariant),
                            const SizedBox(height: 10),
                            const Text('歌单还是空的',
                                style: TextStyle(fontWeight: FontWeight.w700)),
                            const SizedBox(height: 4),
                            Text('在曲库任意曲目行尾点「⋯」→ 添加到歌单',
                                style: TextStyle(
                                    fontSize: 12,
                                    color: scheme.onSurfaceVariant)),
                          ],
                        ),
                      ),
                    ),
                  )
                else if (tracks.isEmpty)
                  SliverToBoxAdapter(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 32),
                      child: Center(
                        child: Text('$missing 首曲目暂时找不到文件\n可能在未挂载的磁盘上',
                            textAlign: TextAlign.center,
                            style: TextStyle(
                                fontSize: 12,
                                height: 1.4,
                                color: scheme.onSurfaceVariant)),
                      ),
                    ),
                  )
                else
                  SliverPadding(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    sliver: SliverReorderableList(
                      itemCount: tracks.length,
                      onReorder: (oldIndex, newIndex) =>
                          _onReorder(tracks, oldIndex, newIndex),
                      proxyDecorator: (child, index, animation) => Material(
                        color: scheme.surfaceContainerHigh,
                        elevation: 6,
                        shadowColor: scheme.shadow,
                        borderRadius: BorderRadius.circular(12),
                        child: child,
                      ),
                      itemBuilder: (context, i) {
                        final t = tracks[i];
                        final key = ValueKey<String>(t.path.toLowerCase());
                        final tile = LocalTrackTile(
                          key: key,
                          track: t,
                          playing: currentPath != null &&
                              currentPath.toLowerCase() == t.path.toLowerCase(),
                          indexLabel: '${i + 1}',
                          checked: _selecting
                              ? _selected.contains(t.path.toLowerCase())
                              : null,
                          onTap: _selecting
                              ? () => _toggle(t)
                              : () => _play(context, tracks, i),
                          onMenu: _selecting
                              ? null
                              : () => _trackMenu(context, p, tracks, i),
                        );
                        if (_selecting) return tile;
                        // 整行长按拖动：不新增尾部按钮（release 下尾部并排控件会只剩
                        // 第一个可见，见交接文档红线 22），序号的命中区顺手放大到整行。
                        return ReorderableDelayedDragStartListener(
                          key: key,
                          index: i,
                          child: tile,
                        );
                      },
                    ),
                  ),
                SliverToBoxAdapter(
                  child: SizedBox(height: pageBottomInset(context, 24)),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  // ------------------------------------------------------------------ 播放

  void _play(BuildContext context, List<LocalTrack> tracks, int index) {
    if (tracks.isEmpty) return;
    final songs = <Song>[for (final t in tracks) t.toSong()];
    context
        .read<PlayerController>()
        .playQueue(songs, index.clamp(0, songs.length - 1));
  }

  void _shuffle(BuildContext context, List<LocalTrack> tracks) {
    final copy = List<LocalTrack>.from(tracks)..shuffle();
    _play(context, copy, 0);
  }

  // ------------------------------------------------------------------ 多选

  void _exitSelection() {
    if (!_selecting && _selected.isEmpty) return;
    setState(() {
      _selecting = false;
      _selected.clear();
    });
  }

  void _toggle(LocalTrack t) {
    final k = t.path.toLowerCase();
    setState(() {
      if (!_selected.remove(k)) _selected.add(k);
    });
  }

  void _toggleSelectAll(List<LocalTrack> tracks, bool allSelected) {
    setState(() {
      if (allSelected) {
        _selected.clear();
      } else {
        _selected
          ..clear()
          ..addAll(tracks.map((t) => t.path.toLowerCase()));
      }
    });
  }

  List<String> _selectedPathsOf(List<LocalTrack> tracks) => [
        for (final t in tracks)
          if (_selected.contains(t.path.toLowerCase())) t.path,
      ];

  Future<void> _batchRemove(LocalPlaylist p, int count) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (dialogCtx) => AlertDialog(
        title: const Text('从歌单移除'),
        content: Text('把选中的 $count 首从「${p.name}」里移出？\n'
            '不会删除磁盘上的音乐文件。'),
        actions: [
          TextButton(
              onPressed:
                  TouchFeedback.onTap(() => Navigator.of(dialogCtx).pop(false)),
              child: const Text('取消')),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(dialogCtx).colorScheme.error,
              foregroundColor: Theme.of(dialogCtx).colorScheme.onError,
            ),
            onPressed: TouchFeedback.onTap(
                () => Navigator.of(dialogCtx).pop(true),
                haptic: TouchHaptic.heavy),
            child: const Text('移除'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    final tracks = LocalPlaylistService.instance.tracksOf(p);
    final paths = _selectedPathsOf(tracks);
    // 续60：移除也能撤销——拿回被移走的明细（原下标 + 快照），撤销时按原位置放回。
    final removed =
        await LocalPlaylistService.instance.removeTracksDetailed(p.id, paths);
    if (!mounted) return;
    _exitSelection();
    if (removed.isEmpty) {
      _showNotice(removeNoticeFor(0));
      return;
    }
    _showNotice(removeNoticeFor(removed.length),
        onUndo: () => _undoRemove(p, removed));
  }

  Future<void> _batchAddToPlaylist(LocalPlaylist p) async {
    final svc = LocalPlaylistService.instance;
    final tracks = svc.tracksOf(p);
    final paths = _selectedPathsOf(tracks);
    if (paths.isEmpty) return;
    final others = svc.playlists.where((e) => e.id != p.id).toList();

    final target = await showDialog<Object>(
      context: context,
      builder: (dialogCtx) => SimpleDialog(
        title: Text('把 ${paths.length} 首加入…'),
        children: [
          for (final o in others)
            SimpleDialogOption(
              onPressed: () => Navigator.of(dialogCtx).pop(o.id),
              child: Row(
                children: [
                  const Icon(Icons.queue_music_rounded, size: 20),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text('${o.name} | ${o.count} 首',
                        maxLines: 1, overflow: TextOverflow.ellipsis),
                  ),
                ],
              ),
            ),
          SimpleDialogOption(
            onPressed: () => Navigator.of(dialogCtx).pop('#new'),
            child: const Row(
              children: [
                Icon(Icons.add_rounded, size: 20),
                SizedBox(width: 10),
                Text('新建歌单…'),
              ],
            ),
          ),
        ],
      ),
    );
    if (target == null || !mounted) return;

    if (target == '#new') {
      final name =
          await askPlaylistName(context, '', title: '新建歌单', confirmLabel: '创建');
      if (name == null || !mounted) return;
      // 续65：新建歌单并加入也能撤销——一步建好（与曲目行菜单同一条
      // createDetailed），拿回新建存根，点「撤销」把整张歌单删掉。
      final created = await svc.createDetailed(name, tracks: paths);
      if (!mounted) return;
      _exitSelection();
      _showNotice(
        createPlaylistNoticeFor(created.name, created.count),
        onUndo: () => _undoCreate(created),
      );
      return;
    }
    final targetId = target as String;
    // 续64：加进已有歌单也能撤销——拿回真的加进去的那几条，点「撤销」按路径移出。
    final added = await svc.addTracksDetailed(targetId, paths);
    if (!mounted) return;
    final name = svc.byId(targetId)?.name ?? '';
    _exitSelection();
    _showNotice(
      addTracksNoticeFor(added.length, name,
          skipped: paths.length - added.length),
      onUndo: () => _undoAddTracks(targetId, added),
    );
  }

  /// 撤销「新建歌单并加入」（续65）：刚建好的歌单没再被动过才整张删掉。
  ///
  /// 期间改过名 / 加减过歌 / 排过序 / 重新定位过 → 数据层拒绝（changed），
  /// 已经不在了 → missing；都走 `undoCreatePlaylistNoticeFor` 出回执。
  Future<void> _undoCreate(CreatedPlaylist created) async {
    final out = await LocalPlaylistService.instance.undoCreated(created);
    if (!mounted) return;
    _showNotice(undoCreatePlaylistNoticeFor(out));
  }

  /// 撤销「加入其他歌单」（续64）：把当时真加进去的那几条按路径移出目标歌单。
  ///
  /// 复用 `removeTracksDetailed`：已经不在歌单里的（被手动移除过）自然移不掉，
  /// 空表时由 `undoAddTracksNoticeFor` 明说没撤成，不假装成功。
  Future<void> _undoAddTracks(String targetId, List<String> added) async {
    final removed = await LocalPlaylistService.instance
        .removeTracksDetailed(targetId, added);
    if (!mounted) return;
    _showNotice(undoAddTracksNoticeFor([for (final r in removed) r.path]));
  }

  // ------------------------------------------------------------------ 排序

  /// 拖拽落点：`newIndex` 是「移除前」的插入位置，需要先按老下标修正。
  ///
  /// 只把**看得见的曲目**按新顺序交给数据层，缺失条目的槽位由
  /// [applyVisibleOrder] 冻结——传错集合时它返回 false，界面顺序不动。
  Future<void> _onReorder(
      List<LocalTrack> tracks, int oldIndex, int newIndex) async {
    if (newIndex > oldIndex) newIndex -= 1;
    if (oldIndex == newIndex ||
        oldIndex < 0 ||
        oldIndex >= tracks.length ||
        newIndex < 0 ||
        newIndex >= tracks.length) {
      return;
    }
    final p = LocalPlaylistService.instance.byId(widget.playlistId);
    if (p == null) return;
    // 续61：排序也能撤销——先记住改动前整表顺序（含缺失条目），撤销时整表放回。
    final before = List<String>.from(p.tracks);
    final paths = [for (final t in tracks) t.path];
    final moved = paths.removeAt(oldIndex);
    paths.insert(newIndex, moved);
    final ok = await LocalPlaylistService.instance
        .reorderVisible(widget.playlistId, paths);
    if (!mounted) return;
    if (!ok) {
      _toast('顺序没保存成功，已还原');
      return;
    }
    _showNotice(reorderNoticeFor(), onUndo: () => _undoReorder(p, before));
  }

  // ------------------------------------------------------------------ 行菜单

  /// 行尾菜单：只给「排序」和「移除」——歌单里不需要再来一次「添加到歌单」。
  Future<void> _trackMenu(
    BuildContext context,
    LocalPlaylist p,
    List<LocalTrack> resolved,
    int shownIndex,
  ) async {
    // 注意：界面列表按下标算，但数据层的下标要对应到原始 tracks。
    // 解析时跳过了缺失条目，所以这里用路径反查原始下标，避免移除错歌。
    final path = resolved[shownIndex].path;
    final rawIndex =
        p.tracks.indexWhere((e) => e.toLowerCase() == path.toLowerCase());
    if (rawIndex < 0) return;

    final svc = LocalPlaylistService.instance;
    final action = await showAdaptiveSheet<String>(
      context: context,
      useSafeArea: true,
      showDragHandle: true,
      builder: (sheetCtx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              title: Text(resolved[shownIndex].title,
                  maxLines: 1, overflow: TextOverflow.ellipsis),
              subtitle: Text('第 ${shownIndex + 1} 首 | 共 ${p.count} 首'),
            ),
            const Divider(height: 1),
            ListTile(
              leading: const Icon(Icons.arrow_upward_rounded),
              title: const Text('上移'),
              enabled: rawIndex > 0,
              onTap:
                  rawIndex > 0 ? () => Navigator.of(sheetCtx).pop('up') : null,
            ),
            ListTile(
              leading: const Icon(Icons.arrow_downward_rounded),
              title: const Text('下移'),
              enabled: rawIndex < p.tracks.length - 1,
              onTap: rawIndex < p.tracks.length - 1
                  ? () => Navigator.of(sheetCtx).pop('down')
                  : null,
            ),
            ListTile(
              leading: const Icon(Icons.remove_circle_outline_rounded),
              title: const Text('从歌单移除'),
              onTap: TouchFeedback.onTap(
                  () => Navigator.of(sheetCtx).pop('remove')),
            ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
    switch (action) {
      case 'up':
      case 'down':
        {
          // 续61：上移 / 下移与拖拽共用同一套「撤销排序」——记住改动前整表顺序。
          final before = List<String>.from(p.tracks);
          final to = action == 'up' ? rawIndex - 1 : rawIndex + 1;
          final ok = await svc.moveTrack(p.id, rawIndex, to);
          if (ok && mounted) {
            _showNotice(reorderNoticeFor(),
                onUndo: () => _undoReorder(p, before));
          }
        }
      case 'remove':
        {
          // 续60：单条移除也给「撤销」——拿回带原下标 + 快照的明细，按原位置放回。
          final removed = await svc.removeTrackAtDetailed(p.id, rawIndex);
          if (removed == null || !mounted) return;
          _showNotice(removeNoticeFor(1),
              onUndo: () => _undoRemove(p, [removed]));
        }
    }
  }

  /// 撤销排序（拖拽 / 上移 / 下移共用，续61）。
  ///
  /// 把改动前记下的整表顺序交回数据层：只有此刻歌单仍是同一批条目才会真的
  /// 重排（排序之后又加/删过歌就拒绝覆盖，返回 false、明说没撤成）。
  Future<void> _undoReorder(LocalPlaylist p, List<String> previousOrder) async {
    final ok = await LocalPlaylistService.instance
        .restoreTracksOrder(p.id, previousOrder);
    if (!mounted) return;
    _showNotice(undoReorderNoticeFor(ok));
  }

  /// 撤销「从歌单移除」（单条 / 多选共用，续60）。
  ///
  /// 走与清理撤销同一个 `restoreRemovedTracks`（按原下标升序插回、快照还原）；
  /// 返回真的恢复的路径，0 条时明说「没撤回」而不是假装成功。
  Future<void> _undoRemove(LocalPlaylist p, List<RemovedTrack> removed) async {
    final restored =
        await LocalPlaylistService.instance.restoreRemovedTracks(p.id, removed);
    if (!mounted) return;
    _showNotice(undoRemoveNoticeFor(restored));
  }

  /// 撤销「重命名歌单」（续63）：名字仍是当时改成的那个才改回原名，明说结果。
  ///
  /// 页面还在（改名不关页），直接走本页 `_showNotice`；歌单不在或名字又改过 →
  /// `restoreRenamed` 返回 false，提示「没撤回」，不假装成功。
  Future<void> _undoRename(RenamedPlaylist renamed) async {
    final ok = await LocalPlaylistService.instance.restoreRenamed(renamed);
    if (!mounted) return;
    _showNotice(undoRenameNoticeFor(ok, renamed.oldName));
  }

  /// 撤销「删除歌单」（续62）：按原位置放回，结果交给 App 级 [messenger] 回报。
  ///
  /// 做成静态、不碰本页 State：删完本页已经 pop 了，点「撤销」时本页早已卸载；
  /// 根 ScaffoldMessenger 是 App 级、一直活着。
  static Future<void> _undoDeletePlaylist(
      ScaffoldMessengerState messenger, DeletedPlaylist deleted) async {
    final ok = await LocalPlaylistService.instance.restoreDeleted(deleted);
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(playlistUndoSnackBar(
          undoDeletePlaylistNoticeFor(ok, deleted.playlist.name)));
  }

  // ------------------------------------------------------------------ 导出 / 命名 / 删除

  /// 逐条「重新定位」：选一个新文件，把歌单里那条路径指过去。
  ///
  /// 没有原生文件对话框的平台（macOS/Linux）退回手填路径，功能照常成立（S2.3）。
  /// 失败（新路径已指向歌单里另一条）如实说，不做静默替换。
  ///
  /// 续57：只回**结局**，不再在这里弹 SnackBar——它会被失效清单（modal sheet）
  /// 挡住；提示与「撤销」统一由清单顶部那条给。成功时把新路径带回去，清单据此
  /// 记下「旧 → 新」用于撤销回填。
  Future<SingleRelinkResult> _relinkOne(LocalPlaylist p, String oldPath) async {
    final svc = LocalPlaylistService.instance;
    const filter = '音频文件「*.mp3;*.flac;*.wav;*.m4a;*.aac;*.ogg;*.opus;*.wma」';
    const pattern = '*.mp3;*.flac;*.wav;*.m4a;*.aac;*.ogg;*.opus;*.wma';
    final String? picked;
    if (PlatformShell.instance.hasNativeFileDialog) {
      picked = await pickFile(
        title: '重新定位这一首',
        filter: filter,
        pattern: pattern,
        initialDir: playlistParentDir(oldPath),
      );
    } else {
      picked = await promptPath(
        context,
        title: '重新定位这一首',
        hint: r'/mnt/disk/Music/01.flac',
        initial: oldPath,
      );
    }
    if (picked == null || !mounted) {
      return const SingleRelinkResult(SingleRelinkOutcome.pickedNothing);
    }
    final ok = await svc.relinkTrack(p.id, oldPath, picked);
    if (!mounted) {
      return const SingleRelinkResult(SingleRelinkOutcome.pickedNothing);
    }
    return ok
        ? SingleRelinkResult(SingleRelinkOutcome.applied, newPath: picked)
        : const SingleRelinkResult(SingleRelinkOutcome.rejected);
  }

  /// 批量重新定位：一次选多个文件，按**文件名**自动配给失效条目。
  ///
  /// 只做无歧义配对（同名多份就不配），逐条仍走 `replaceTrackPath` 的四条规则。
  /// 返回结局（`fixed` 是真正修好的旧路径），供清单去掉对应行并挂「撤销」。
  ///
  /// 续53：流程（选文件 → 配对 → 预览 → 落库）交给 `RelinkFlow`，这里只提供
  /// **只有页面层能提供**的东西：原生多选、磁盘大小、歌单快照、对话框。
  /// 顺序约束（没配上不弹确认、没确认不落库）由流程层守，`verify_relink_flow` 钉住。
  /// 续57：结局原样交回清单，由清单顶部的提示条出文案与「撤销」（SnackBar 在
  /// modal sheet 下面看不见）；平台不支持多选也走同一条路（`unsupported`）。
  Future<RelinkResult> _relinkMany(
      LocalPlaylist p, List<String> missing) async {
    const filter = '音频文件「*.mp3;*.flac;*.wav;*.m4a;*.aac;*.ogg;*.opus;*.wma」';
    const pattern = '*.mp3;*.flac;*.wav;*.m4a;*.aac;*.ogg;*.opus;*.wma';
    if (!PlatformShell.instance.hasNativeFileDialog) {
      return const RelinkResult(outcome: RelinkOutcome.unsupported);
    }
    final flow = RelinkFlow(
      pick: (initialDir) => pickFiles(
        title: '选中这些歌的新位置 | 按文件名自动配对',
        filter: filter,
        pattern: pattern,
        initialDir: initialDir,
      ),
      sizeOf: (path) {
        try {
          return File(path).lengthSync();
        } catch (_) {
          return 0;
        }
      },
      snapshotOf: (oldPath) => snapshotOf(p, oldPath),
      confirm: (items) async => await showRelinkPreview(context, items) == true,
      apply: (pairs) => LocalPlaylistService.instance.relinkTracks(p.id, pairs),
    );
    final r = await flow.run(missing: missing, existing: p.tracks);
    if (!mounted) return const RelinkResult(outcome: RelinkOutcome.cancelled);
    return r;
  }

  /// 打开「失效条目」清单；清理要二次确认，且只动歌单不动文件。
  ///
  /// 续57：撤销（单条与批量共用一条路）由清单顶部「撤销」触发 → 带着它记下的
  /// 「旧 → 新」回到这里 → `svc.undoRelinkDetailed` 返回真的撤回的旧路径 →
  /// 清单据此按原位置回填（不回填 0 条时明说没撤成）。
  Future<void> _openMissing(BuildContext context, LocalPlaylist p) async {
    final svc = LocalPlaylistService.instance;
    final paths = svc.missingPathsOf(p);
    if (paths.isEmpty) {
      _toast('这些条目现在又能找到了，无需清理');
      return;
    }
    await showMissingTracksSheet(
      context,
      paths: paths,
      onRelink: (oldPath) => _relinkOne(p, oldPath),
      // 续58：批量与清理都用清单**此刻**剩下的条目（可能已经单条修好 / 撤销
      // 回填过），不再用上面那份打开清单时的快照 `paths`——它只用来判断
      // 「一开始有没有可修的」。
      onRelinkMany: (missing) => _relinkMany(p, missing),
      onUndo: (oldToNew) => svc.undoRelinkDetailed(p.id, oldToNew),
      // 续59：清理改成「先确认、再把移走的条目交回清单」——取消（返回 null）时
      // 清单不关（以前是先 pop 清单再问确认，点取消清单就没了）；确认后由清单
      // 自己删行、挂「已清掉 N 首 | 撤销」，撤销走 onUndoClean 按原位置放回。
      onClean: (live) async {
        final ok = await _confirmCleanMissing(context, live.length);
        if (!ok || !context.mounted) return null;
        return svc.removeTracksDetailed(p.id, live);
      },
      onUndoClean: (removed) => svc.restoreRemovedTracks(p.id, removed),
    );
  }

  Future<bool> _confirmCleanMissing(BuildContext context, int n) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('清理失效条目'),
        content: Text('从歌单里去掉这 $n 首？\n'
            '只删歌单条目，不删磁盘上的文件。\n'
            '如果只是想等外置盘插回来，选取消。'),
        actions: [
          TextButton(
              onPressed: TouchFeedback.onTap(() => Navigator.pop(c, false)),
              child: const Text('取消')),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(c).colorScheme.error,
              foregroundColor: Theme.of(c).colorScheme.onError,
            ),
            onPressed: TouchFeedback.onTap(() => Navigator.pop(c, true),
                haptic: TouchHaptic.heavy),
            child: const Text('清理'),
          ),
        ],
      ),
    );
    return ok == true;
  }

  /// 导出为 M3U8：先弹系统「另存为」，再写文件。
  ///
  /// 默认文件名用歌单名（去掉 Windows 不允许的字符），默认目录给系统的「音乐」，
  /// 这样导出完用户能直接在资源管理器里看到。
  Future<void> _export(BuildContext context, LocalPlaylist p) async {
    final svc = LocalPlaylistService.instance;
    final home = PlatformFacts.current().homeDir;
    final musicDir =
        home.isEmpty ? null : '${home}${Platform.pathSeparator}Music';
    // 没有原生另存为对话框的平台（macOS/Linux）：手动给目标路径，导出照常成立。
    final String? target;
    if (PlatformShell.instance.hasNativeFileDialog) {
      target = await pickSaveFile(
        title: '导出歌单',
        filter: 'M3U 歌单「*.m3u8」',
        pattern: '*.m3u8',
        defaultName: m3uFileNameFor(p.name),
        defExt: 'm3u8',
        initialDir: musicDir != null && Directory(musicDir).existsSync()
            ? musicDir
            : null,
      );
    } else {
      final sep = Platform.pathSeparator;
      target = await promptPath(
        context,
        title: '导出歌单到…',
        hint: '/home/you/Music/${m3uFileNameFor(p.name)}',
        initial: '${LibraryService.instance.dir}$sep${m3uFileNameFor(p.name)}',
        mustExist: false,
      );
    }
    if (target == null || !context.mounted) return;
    try {
      final n = await svc.exportM3u(p.id, target);
      if (!context.mounted) return;
      _toast('已导出 $n 首到 ${_shortPath(target)}');
    } catch (e) {
      if (!context.mounted) return;
      _toast('导出失败：$e');
    }
  }

  String _shortPath(String p) {
    final i = p.lastIndexOf(RegExp(r'[\\/]'));
    return i < 0 ? p : p.substring(i + 1);
  }

  void _toast(String msg, {int seconds = 3}) =>
      _showNotice(RelinkNotice(msg, seconds: seconds));

  /// 页面级提示条（可选「撤销」，续60）。
  ///
  /// 新提示会顶掉旧提示（SnackBar 语义：只保留最近一次可撤销动作）；「撤销」
  /// 只在 `canUndo` 且回调齐全时才挂（判定在 [playlistUndoSnackBar]）。
  void _showNotice(RelinkNotice notice, {Future<void> Function()? onUndo}) {
    final m = ScaffoldMessenger.maybeOf(context);
    if (m == null) return;
    m
      ..hideCurrentSnackBar()
      ..showSnackBar(playlistUndoSnackBar(
        notice,
        onUndo: onUndo == null ? null : () => onUndo(),
      ));
  }
}
