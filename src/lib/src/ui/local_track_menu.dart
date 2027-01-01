/// 本地曲目的「更多」菜单：下一首播放 / 添加到播放队列 / 添加到歌单 /
/// 歌词文件 / 匹配歌词与封面 / 编辑标签 / 歌曲百科 / 删除本地歌曲。
///
/// 桌面端行右键与行尾「⋯」按钮共用同一套动作定义：右键走 [ContextMenuItem]
/// 紧凑菜单，移动端保留「⋯」按钮与面板；批量入口复用 `tracks` 列表参数。
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../library/library_service.dart';
import '../library/local_playlist.dart';
import '../library/local_playlist_service.dart';
import '../library/local_track.dart';
import '../library/play_stats_service.dart';
import '../library/queue_append.dart';
import '../library/relink_flow.dart';
import '../library/resume_service.dart';
import '../state/player_controller.dart';
import 'lyric_file_sheet.dart';
import 'local_match_sheet.dart';
import 'local_tag_editor_sheet.dart';
import 'playlist_undo_snackbar.dart';
import 'track_info_sheet.dart';
import 'adaptive.dart';
import 'touch_feedback.dart';

/// 打开曲目「更多」菜单。[tracks] 是要操作的目标（一首或多首）。
Future<void> showLocalTrackMenu(
  BuildContext context,
  List<LocalTrack> tracks,
) async {
  if (tracks.isEmpty) return;
  final scheme = Theme.of(context).colorScheme;
  final action = await showAdaptiveSheet<String>(
    context: context,
    desktopScrollable: false,
    useSafeArea: true,
    showDragHandle: true,
    builder: (sheetCtx) => SafeArea(
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      tracks.length == 1
                          ? tracks.first.title
                          : '${tracks.length} 首曲目',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontWeight: FontWeight.w700),
                    ),
                  ),
                ],
              ),
            ),
            ListTile(
              leading: const Icon(Icons.playlist_play_rounded),
              title: const Text('下一首播放'),
              onTap:
                  TouchFeedback.onTap(() => Navigator.of(sheetCtx).pop('next')),
            ),
            ListTile(
              key: const ValueKey('local-menu-add-queue'),
              leading: const Icon(Icons.queue_music_rounded),
              title: const Text('添加到播放队列'),
              onTap: TouchFeedback.onTap(
                  () => Navigator.of(sheetCtx).pop('queue')),
            ),
            ListTile(
              leading: const Icon(Icons.playlist_add_rounded),
              title: const Text('添加到歌单…'),
              onTap:
                  TouchFeedback.onTap(() => Navigator.of(sheetCtx).pop('add')),
            ),
            if (tracks.length == 1)
              ListTile(
                leading: const Icon(Icons.lyrics_outlined),
                title: const Text('歌词文件…'),
                onTap: TouchFeedback.onTap(
                    () => Navigator.of(sheetCtx).pop('lyric')),
              ),
            if (tracks.length == 1)
              ListTile(
                key: const ValueKey('local-menu-match'),
                leading: const Icon(Icons.travel_explore_rounded),
                title: const Text('匹配歌词与封面'),
                onTap: TouchFeedback.onTap(
                    () => Navigator.of(sheetCtx).pop('match')),
              ),
            if (tracks.length == 1)
              ListTile(
                key: const ValueKey('local-menu-edit-tags'),
                leading: const Icon(Icons.edit_note_rounded),
                title: const Text('编辑标签'),
                onTap: TouchFeedback.onTap(
                    () => Navigator.of(sheetCtx).pop('tags')),
              ),
            if (tracks.length == 1)
              ListTile(
                leading: const Icon(Icons.info_outline_rounded),
                title: const Text('歌曲百科'),
                onTap: TouchFeedback.onTap(
                    () => Navigator.of(sheetCtx).pop('info')),
              ),
            ListTile(
              key: const ValueKey('local-menu-delete'),
              leading: Icon(Icons.delete_outline_rounded, color: scheme.error),
              title: Text('删除本地歌曲…', style: TextStyle(color: scheme.error)),
              onTap: TouchFeedback.onTap(
                  () => Navigator.of(sheetCtx).pop('delete')),
            ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    ),
  );
  if (action == null || !context.mounted) return;
  await runLocalTrackMenuAction(context, tracks, action);
}

/// 统一执行本地曲目菜单动作：底部面板与桌面右键菜单共用同一套语义。
Future<void> runLocalTrackMenuAction(
  BuildContext context,
  List<LocalTrack> tracks,
  String action,
) async {
  if (tracks.isEmpty || !context.mounted) return;

  if (action == 'lyric') {
    if (tracks.length == 1) {
      await showLyricFileSheet(context, tracks.first.toSong());
    }
    return;
  }

  if (action == 'info') {
    if (tracks.length == 1) {
      await showLocalTrackInfoSheet(context, tracks.first);
    }
    return;
  }

  if (action == 'match') {
    if (tracks.length == 1) {
      await showLocalMatchSheet(context, tracks.first);
    }
    return;
  }

  if (action == 'tags') {
    if (tracks.length == 1) {
      await showLocalTagEditorSheet(context, tracks.first);
    }
    return;
  }

  if (action == 'delete') {
    final ok = await confirmDeleteLocalTracks(context, tracks);
    if (!ok || !context.mounted) return;
    final outcome = await deleteLocalTracksWithCleanup(tracks);
    if (!context.mounted) return;
    _toast(context, deleteLocalTracksNotice(outcome));
    return;
  }

  if (action == 'next') {
    final player = context.read<PlayerController>();
    final ok = await player.playNext([for (final t in tracks) t.toSong()]);
    if (!context.mounted) return;
    _toast(context, ok ? '已设为下一首' : '这首正在播放');
    return;
  }

  if (action == 'queue') {
    final player = context.read<PlayerController>();
    final wasEmpty = player.queue.isEmpty;
    final songs = [for (final t in tracks) t.toSong()];
    final added = await player.addToQueue(songs);
    if (!context.mounted) return;
    _toast(
      context,
      queueAppendNotice(
        added: added,
        skipped: songs.length - added,
        started: wasEmpty && added > 0,
      ),
    );
    return;
  }

  if (action != 'add') return;
  final svc = LocalPlaylistService.instance;
  await svc.ensureLoaded();
  if (!context.mounted) return;
  await _addToPlaylistFlow(context, svc, tracks);
}

/// 桌面右键菜单项：与底部面板动作、隐藏规则完全一致，不写说明性小字。
List<ContextMenuItem> buildLocalTrackContextMenuItems(
  BuildContext context,
  List<LocalTrack> tracks,
) {
  if (tracks.isEmpty) return const <ContextMenuItem>[];
  final single = tracks.length == 1;
  void run(String action) {
    if (!context.mounted) return;
    unawaited(runLocalTrackMenuAction(context, tracks, action));
  }

  return <ContextMenuItem>[
    ContextMenuItem(
      label: '下一首播放',
      icon: Icons.playlist_play_rounded,
      onSelected: () => run('next'),
    ),
    ContextMenuItem(
      key: const ValueKey('local-menu-add-queue'),
      label: '添加到播放队列',
      icon: Icons.queue_music_rounded,
      onSelected: () => run('queue'),
    ),
    ContextMenuItem(
      label: '添加到歌单…',
      icon: Icons.playlist_add_rounded,
      onSelected: () => run('add'),
    ),
    if (single)
      ContextMenuItem(
        label: '歌词文件…',
        icon: Icons.lyrics_outlined,
        onSelected: () => run('lyric'),
      ),
    if (single)
      ContextMenuItem(
        key: const ValueKey('local-menu-match'),
        label: '匹配歌词与封面',
        icon: Icons.travel_explore_rounded,
        onSelected: () => run('match'),
      ),
    if (single)
      ContextMenuItem(
        key: const ValueKey('local-menu-edit-tags'),
        label: '编辑标签',
        icon: Icons.edit_note_rounded,
        onSelected: () => run('tags'),
      ),
    if (single)
      ContextMenuItem(
        label: '歌曲百科',
        icon: Icons.info_outline_rounded,
        onSelected: () => run('info'),
      ),
    ContextMenuItem(
      key: const ValueKey('local-menu-delete'),
      label: '删除本地歌曲…',
      icon: Icons.delete_outline_rounded,
      destructive: true,
      onSelected: () => run('delete'),
    ),
  ];
}
/// 多选等入口直接打开统一的「添加到歌单」面板：已有歌单列表 + 右上角新建歌单。
/// 返回值表示是否真的执行了一个动作（用于曲库页退出多选）；取消返回 false。
Future<bool> showLocalTracksToPlaylistSheet(
  BuildContext context,
  List<LocalTrack> tracks,
) async {
  if (tracks.isEmpty) return false;
  final svc = LocalPlaylistService.instance;
  await svc.ensureLoaded();
  if (!context.mounted) return false;
  return _addToPlaylistFlow(context, svc, tracks);
}

/// 删除确认：明确告知会删磁盘文件且不可恢复，默认按钮是「取消」。
Future<bool> confirmDeleteLocalTracks(
  BuildContext context,
  List<LocalTrack> tracks,
) async {
  if (tracks.isEmpty) return false;
  final label =
      tracks.length == 1 ? '「${tracks.first.title}」' : '这 ${tracks.length} 首歌曲';
  final ok = await showDialog<bool>(
    context: context,
    builder: (ctx) {
      final scheme = Theme.of(ctx).colorScheme;
      return AlertDialog(
        title: Text('删除$label？'),
        content: const Text('将删除磁盘上的音频、歌词与封面\n且无法恢复。'),
        actions: [
          TextButton(
            onPressed: TouchFeedback.onTap(() => Navigator.of(ctx).pop(false)),
            child: const Text('取消'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: scheme.error,
              foregroundColor: scheme.onError,
            ),
            onPressed: TouchFeedback.onTap(() => Navigator.of(ctx).pop(true),
                haptic: TouchHaptic.heavy),
            child: const Text('删除'),
          ),
        ],
      );
    },
  );
  return ok == true;
}

/// 删文件后顺手清掉歌单、播放统计、续播里对它的引用。
Future<LocalDeleteOutcome> deleteLocalTracksWithCleanup(
  List<LocalTrack> tracks,
) async {
  final outcome = await LibraryService.instance.deleteTracks(tracks);
  if (outcome.deleted.isNotEmpty) {
    await LocalPlaylistService.instance.removeTracksEverywhere(outcome.deleted);
    await PlayStatsService.instance.forgetPaths(outcome.deleted);
    await ResumeService.instance.forgetPaths(outcome.deleted);
  }
  return outcome;
}

String deleteLocalTracksNotice(LocalDeleteOutcome outcome) {
  if (outcome.deleted.isEmpty && outcome.failed.isNotEmpty) {
    return '删除失败\n文件可能被占用或没有写入权限';
  }
  if (outcome.failed.isNotEmpty) {
    return '已删除 ${outcome.deleted.length} 首 | ${outcome.failed.length} 首删除失败';
  }
  return '已删除 ${outcome.deleted.length} 首本地歌曲';
}

Future<bool> _createPlaylistAndAdd(
  BuildContext context,
  LocalPlaylistService svc,
  List<LocalTrack> tracks,
) async {
  final name = await _askName(context);
  if (name == null || !context.mounted) return false;
  final paths = [for (final t in tracks) t.path];
  // 续65：新建歌单并添加也能撤销——拿回新建存根，点「撤销」把整张歌单删掉
  // （前提是建完没再动过；动过由数据层拒绝并明说没撤成）。
  final created = await svc.createDetailed(name, tracks: paths);
  if (!context.mounted) return true;
  final messenger = ScaffoldMessenger.maybeOf(context);
  if (messenger == null) return true;
  messenger
    ..hideCurrentSnackBar()
    ..showSnackBar(playlistUndoSnackBar(
      createPlaylistNoticeFor(created.name, created.count),
      onUndo: () => _undoCreate(messenger, created),
    ));
  return true;
}

enum _PlaylistPick { create }

Future<bool> _addToPlaylistFlow(
  BuildContext context,
  LocalPlaylistService svc,
  List<LocalTrack> tracks,
) async {
  final paths = [for (final t in tracks) t.path];
  final picked = await _pickPlaylistSheet(context, svc.playlists, paths);
  if (picked == null || !context.mounted) return false;
  if (picked == _PlaylistPick.create) {
    return _createPlaylistAndAdd(context, svc, tracks);
  }
  final target = picked as LocalPlaylist;
  // 续64：加进已有歌单也能撤销——拿回真的加进去的那几条，点「撤销」按路径移出。
  final added = await svc.addTracksDetailed(target.id, paths);
  if (!context.mounted) return true;
  final messenger = ScaffoldMessenger.maybeOf(context);
  if (messenger == null) return true;
  messenger
    ..hideCurrentSnackBar()
    ..showSnackBar(playlistUndoSnackBar(
      addTracksNoticeFor(added.length, target.name,
          skipped: paths.length - added.length),
      onUndo:
          added.isEmpty ? null : () => _undoAdd(messenger, target.id, added),
    ));
  return true;
}

/// 撤销「添加到歌单」（续64）：把当时真加进去的那几条按路径移出目标歌单。
///
/// 菜单弹完就关、调用方页面还在，SnackBar 挂在 App 级 messenger 上；点「撤销」
/// 时只认 messenger，不碰可能已卸载的 context。
Future<void> _undoAdd(ScaffoldMessengerState messenger, String playlistId,
    List<String> added) async {
  final removed = await LocalPlaylistService.instance
      .removeTracksDetailed(playlistId, added);
  messenger
    ..hideCurrentSnackBar()
    ..showSnackBar(playlistUndoSnackBar(
        undoAddTracksNoticeFor([for (final r in removed) r.path])));
}

/// 撤销「新建歌单并添加」（续65）：把刚建好的整张歌单删掉。
///
/// 只撤「建完就没再动过」的那张：期间改过名 / 加过歌 / 移除过 / 排过序 →
/// `changed`，已经不在了 → `missing`，都明说没撤成，不替用户动歌单。
/// 与 [_undoAdd] 一样只认 messenger，不碰可能已卸载的 context。
Future<void> _undoCreate(
    ScaffoldMessengerState messenger, CreatedPlaylist created) async {
  final out = await LocalPlaylistService.instance.undoCreated(created);
  messenger
    ..hideCurrentSnackBar()
    ..showSnackBar(playlistUndoSnackBar(undoCreatePlaylistNoticeFor(out)));
}

void _toast(BuildContext context, String msg) {
  final m = ScaffoldMessenger.maybeOf(context);
  if (m == null) return;
  m
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(
      content: Text(msg),
      behavior: SnackBarBehavior.floating,
      duration: const Duration(seconds: 2),
    ));
}

Future<String?> _askName(BuildContext context) async {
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
            onPressed: TouchFeedback.onTap(() => Navigator.of(dialogCtx).pop()),
            child: const Text('取消')),
        FilledButton(
          onPressed:
              TouchFeedback.onTap(() => Navigator.of(dialogCtx).pop(ctrl.text)),
          child: const Text('创建'),
        ),
      ],
    ),
  );
  ctrl.dispose();
  final n = (name ?? '').trim();
  return n.isEmpty ? null : n;
}

/// 选一个已有歌单，或在右上角直接新建；单页完成，不再多套一层「已有/新建」二选一。
/// 已含全部目标曲目的歌单会标「已收录」，但仍可选（点进去是 0 新增）。
Future<Object?> _pickPlaylistSheet(
  BuildContext context,
  List<LocalPlaylist> all,
  List<String> paths,
) async {
  final scheme = Theme.of(context).colorScheme;
  final text = Theme.of(context).textTheme;
  return showAdaptiveSheet<Object>(
    context: context,
    desktopScrollable: false,
    useSafeArea: true,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (sheetCtx) => FractionallySizedBox(
      heightFactor: 0.72,
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 4, 20, 8),
            child: Row(
              children: [
                Text('添加到歌单',
                    style: text.titleMedium
                        ?.copyWith(fontWeight: FontWeight.w700)),
                const Spacer(),
                TextButton.icon(
                  onPressed: TouchFeedback.onTap(
                      () => Navigator.of(sheetCtx).pop(_PlaylistPick.create)),
                  icon: const Icon(Icons.add_rounded, size: 18),
                  label: const Text('新建歌单'),
                ),
              ],
            ),
          ),
          Expanded(
            child: all.isEmpty
                ? Center(
                    child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: Text(
                        '还没有可添加的歌单，点右上角「新建歌单」',
                        style: TextStyle(
                            fontSize: 12, color: scheme.onSurfaceVariant),
                      ),
                    ),
                  )
                : ListView.builder(
                    padding: const EdgeInsets.fromLTRB(12, 0, 12, 16),
                    itemCount: all.length,
                    itemBuilder: (_, i) {
                      final p = all[i];
                      final has = paths.isNotEmpty && paths.every(p.contains);
                      return ListTile(
                        leading: Icon(Icons.queue_music_rounded,
                            color:
                                has ? scheme.onSurfaceVariant : scheme.primary),
                        title: Text(p.name,
                            maxLines: 1, overflow: TextOverflow.ellipsis),
                        subtitle: Text('${p.count} 首',
                            style: const TextStyle(fontSize: 11)),
                        trailing: has
                            ? Text('已收录',
                                style: TextStyle(
                                    fontSize: 11,
                                    color: scheme.onSurfaceVariant))
                            : null,
                        onTap: TouchFeedback.onTap(
                            () => Navigator.of(sheetCtx).pop(p)),
                      );
                    },
                  ),
          ),
        ],
      ),
    ),
  );
}

