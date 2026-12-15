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
import 'missing_tracks_sheet.dart';
import 'relink_preview_sheet.dart';
import 'playlist_actions.dart';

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
        final currentPath =
            context.select<PlayerController, String?>((pl) => pl.current?.filePath);
        final total = localTotalDuration(tracks);
        final meta = [
          '${p.count} 首',
          if (total.isNotEmpty) total,
          if (missing > 0) '$missing 首暂不可用',
        ].join(' · ');
        final selectedCount =
            tracks.where((t) => _selected.contains(t.path.toLowerCase())).length;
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
                  title: Text(p.name, maxLines: 1, overflow: TextOverflow.ellipsis),
                  actions: [
                    PopupMenuButton<String>(
                      tooltip: '歌单操作',
                      onSelected: (v) async {
                        if (v == 'rename') {
                          final name = await askPlaylistName(context, p.name);
                          if (name != null) await svc.rename(p.id, name);
                        } else if (v == 'export') {
                          await _export(context, p);
                        } else if (v == 'delete') {
                          final ok = await confirmDeletePlaylist(context, p.name);
                          if (ok) {
                            await svc.delete(p.id);
                            if (context.mounted) Navigator.of(context).maybePop();
                          }
                        }
                      },
                      itemBuilder: (_) => const [
                        PopupMenuItem(value: 'rename', child: Text('重命名')),
                        PopupMenuItem(value: 'export', child: Text('导出为 M3U…')),
                        PopupMenuItem(value: 'delete', child: Text('删除歌单')),
                      ],
                    ),
                    const SizedBox(width: 4),
                  ],
                ),
          bottomNavigationBar: _selecting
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
                            icon: const Icon(Icons.playlist_add_rounded, size: 20),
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
                            icon: const Icon(Icons.remove_circle_outline_rounded,
                                size: 20),
                            label: const Text('从歌单移除'),
                          ),
                        ),
                      ],
                    ),
                  ),
                )
              : null,
          body: CustomScrollView(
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
                            path: tracks.isEmpty ? '' : tracks.first.coverPath,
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
                                    label: Text('$missing 首找不到文件 · 查看 / 清理',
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
                                              color: scheme.onSurfaceVariant)),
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
                                      icon: const Icon(Icons.play_arrow_rounded),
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
                                      icon: const Icon(Icons.checklist_rounded,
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
                                  fontSize: 12, color: scheme.onSurfaceVariant)),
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
                      child: Text(
                        '$missing 首曲目暂时找不到文件（可能在未挂载的磁盘上）',
                        textAlign: TextAlign.center,
                        style: TextStyle(
                            fontSize: 12, color: scheme.onSurfaceVariant),
                      ),
                    ),
                  ),
                )
              else
                SliverReorderableList(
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
                      checked:
                          _selecting ? _selected.contains(t.path.toLowerCase()) : null,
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
              const SliverToBoxAdapter(child: SizedBox(height: 24)),
            ],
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
        content: Text('把选中的 $count 首从「${p.name}」里移出？'
            '不会删除磁盘上的音乐文件。'),
        actions: [
          TextButton(
              onPressed: () => Navigator.of(dialogCtx).pop(false),
              child: const Text('取消')),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(dialogCtx).colorScheme.error,
              foregroundColor: Theme.of(dialogCtx).colorScheme.onError,
            ),
            onPressed: () => Navigator.of(dialogCtx).pop(true),
            child: const Text('移除'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    final tracks = LocalPlaylistService.instance.tracksOf(p);
    final paths = _selectedPathsOf(tracks);
    final n = await LocalPlaylistService.instance.removeTracks(p.id, paths);
    if (!mounted) return;
    _exitSelection();
    _toast('已移除 $n 首');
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
                    child: Text('${o.name}（${o.count} 首）',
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

    String targetId;
    if (target == '#new') {
      final name = await askPlaylistName(context, '', title: '新建歌单', confirmLabel: '创建');
      if (name == null || !mounted) return;
      final np = await svc.create(name);
      targetId = np.id;
    } else {
      targetId = target as String;
    }
    final added = await svc.addTracks(targetId, paths);
    if (!mounted) return;
    final dup = paths.length - added;
    final name = svc.byId(targetId)?.name ?? '';
    _exitSelection();
    _toast('已加入 $added 首到「$name」${dup > 0 ? '，$dup 首已在里面' : ''}');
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
    final paths = [for (final t in tracks) t.path];
    final moved = paths.removeAt(oldIndex);
    paths.insert(newIndex, moved);
    final ok =
        await LocalPlaylistService.instance.reorderVisible(widget.playlistId, paths);
    if (!ok && mounted) _toast('顺序没保存成功，已还原');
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
    final rawIndex = p.tracks.indexWhere(
        (e) => e.toLowerCase() == path.toLowerCase());
    if (rawIndex < 0) return;

    final svc = LocalPlaylistService.instance;
    final action = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (sheetCtx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              title: Text(resolved[shownIndex].title,
                  maxLines: 1, overflow: TextOverflow.ellipsis),
              subtitle: Text('第 ${shownIndex + 1} 首 · 共 ${p.count} 首'),
            ),
            const Divider(height: 1),
            ListTile(
              leading: const Icon(Icons.arrow_upward_rounded),
              title: const Text('上移'),
              enabled: rawIndex > 0,
              onTap: rawIndex > 0
                  ? () => Navigator.of(sheetCtx).pop('up')
                  : null,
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
              onTap: () => Navigator.of(sheetCtx).pop('remove'),
            ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
    switch (action) {
      case 'up':
        await svc.moveTrack(p.id, rawIndex, rawIndex - 1);
      case 'down':
        await svc.moveTrack(p.id, rawIndex, rawIndex + 1);
      case 'remove':
        await svc.removeTrackAt(p.id, rawIndex);
    }
  }

  // ------------------------------------------------------------------ 导出 / 命名 / 删除

  /// 逐条「重新定位」：选一个新文件，把歌单里那条路径指过去。
  ///
  /// 没有原生文件对话框的平台（macOS/Linux）退回手填路径，功能照常成立（S2.3）。
  /// 失败（新路径已指向歌单里另一条）如实说，不做静默替换。
  Future<bool> _relinkOne(LocalPlaylist p, String oldPath) async {
    final svc = LocalPlaylistService.instance;
    const filter =
        '音频文件 (*.mp3;*.flac;*.wav;*.m4a;*.aac;*.ogg;*.opus;*.wma)';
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
    if (picked == null || !mounted) return false;
    final ok = await svc.relinkTrack(p.id, oldPath, picked);
    if (!mounted) return false;
    _toast(ok
        ? '已重新定位到 ${playlistFileName(picked)}'
        : '没改动：这个路径已经指向歌单里的另一条');
    return ok;
  }

  /// 批量重新定位：一次选多个文件，按**文件名**自动配给失效条目。
  ///
  /// 只做无歧义配对（同名多份就不配），逐条仍走 `replaceTrackPath` 的四条规则。
  /// 返回真正修好的旧路径，供清单把对应行去掉。
  ///
  /// 续53：流程（选文件 → 配对 → 预览 → 落库）交给 `RelinkFlow`，这里只提供
  /// **只有页面层能提供**的东西：原生多选、磁盘大小、歌单快照、对话框、toast。
  /// 顺序约束（没配上不弹确认、没确认不落库）由流程层守，`verify_relink_flow` 钉住。
  Future<List<String>> _relinkMany(LocalPlaylist p, List<String> missing) async {
    const filter =
        '音频文件 (*.mp3;*.flac;*.wav;*.m4a;*.aac;*.ogg;*.opus;*.wma)';
    const pattern = '*.mp3;*.flac;*.wav;*.m4a;*.aac;*.ogg;*.opus;*.wma';
    if (!PlatformShell.instance.hasNativeFileDialog) {
      _toast('这个平台暂不支持一次选多个文件，请逐条重新定位');
      return const <String>[];
    }
    final flow = RelinkFlow(
      pick: (initialDir) => pickFiles(
        title: '选中这些歌的新位置（按文件名自动配对）',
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
      confirm: (items) async =>
          await showRelinkPreview(context, items) == true,
      apply: (pairs) => LocalPlaylistService.instance.relinkTracks(p.id, pairs),
    );
    final r = await flow.run(missing: missing, existing: p.tracks);
    if (!mounted) return const <String>[];
    // 续54：批量应用后给一次「撤销」——配错专辑是这类操作最贵的错误。
    // 撤销只针对**真的改成功**的条目，避免把没动过的路径也反向改坏。
    // 续55：弹什么、给不给撤销、停几秒，全部由 `relinkToastFor` 决定，页面只照画。
    _showRelinkToast(p, r);
    return r.outcome == RelinkOutcome.applied ? r.fixed : const <String>[];
  }

  /// 按流程层给的规格弹提示（续55）；`relinkToastFor` 返回 null 就什么都不弹。
  void _showRelinkToast(LocalPlaylist p, RelinkResult r) {
    final spec = relinkToastFor(r);
    if (spec == null) return;
    final undo = appliedPairsOf(r);
    if (spec.actionLabel != null && undo.isNotEmpty) {
      _toastWithAction(spec.message, spec.actionLabel!, () async {
        final n = await LocalPlaylistService.instance.undoRelink(p.id, undo);
        if (!mounted) return;
        _toast(n == 0 ? '没撤回：这些条目已经不在新位置上了' : '已撤销 $n 首，恢复原路径');
      }, seconds: spec.seconds);
    } else {
      _toast(spec.message, seconds: spec.seconds);
    }
  }

  /// 打开「失效条目」清单；清理要二次确认，且只动歌单不动文件。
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
      onRelinkMany: () => _relinkMany(p, paths),
      onClean: () async {
        final ok = await _confirmCleanMissing(context, paths.length);
        if (!ok || !context.mounted) return;
        final n = await svc.removeTracks(p.id, paths);
        if (!context.mounted) return;
        _toast(n == 0 ? '没有条目被移除' : '已清掉 $n 首失效条目 · 磁盘文件没动');
      },
    );
  }

  Future<bool> _confirmCleanMissing(BuildContext context, int n) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('清理失效条目'),
        content: Text('从歌单里去掉这 $n 首？只删歌单条目，不删磁盘上的文件；'
            '如果只是想等外置盘插回来，选取消。'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(c, false), child: const Text('取消')),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(c).colorScheme.error,
              foregroundColor: Theme.of(c).colorScheme.onError,
            ),
            onPressed: () => Navigator.pop(c, true),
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
    final musicDir = home.isEmpty
        ? null
        : '${home}${Platform.pathSeparator}Music';
    // 没有原生另存为对话框的平台（macOS/Linux）：手动给目标路径，导出照常成立。
    final String? target;
    if (PlatformShell.instance.hasNativeFileDialog) {
      target = await pickSaveFile(
        title: '导出歌单',
        filter: 'M3U 歌单 (*.m3u8)',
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

  void _toast(String msg, {int seconds = 3}) {
    final m = ScaffoldMessenger.maybeOf(context);
    if (m == null) return;
    m
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(
        content: Text(msg),
        behavior: SnackBarBehavior.floating,
        duration: Duration(seconds: seconds),
      ));
  }

  /// 带一个动作按钮的提示（目前只用于「撤销重新定位」）。
  ///
  /// 停留时长由调用方给（流程层的规格默认 8 秒：批量改完要看清「N 首」和目录，
  /// 3 秒来不及按）。动作只执行一次，点完立刻收起，避免连点触发两次撤回。
  void _toastWithAction(String msg, String label, VoidCallback onAction,
      {int seconds = 8}) {
    final m = ScaffoldMessenger.maybeOf(context);
    if (m == null) return;
    m
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(
        content: Text(msg),
        behavior: SnackBarBehavior.floating,
        duration: Duration(seconds: seconds),
        action: SnackBarAction(
          label: label,
          onPressed: () {
            m.hideCurrentSnackBar();
            onAction();
          },
        ),
      ));
  }
}