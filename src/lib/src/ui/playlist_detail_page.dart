import 'source_image.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models/models.dart';
import '../framework/source/music_source.dart';
import '../services/download_manager.dart';
import '../state/player_controller.dart';
import 'like_button.dart';
import 'mini_player.dart';
import 'song_sheets.dart';
import 'song_tags.dart';
import 'page_chrome.dart';
import 'pull_refresh.dart';
import 'touch_feedback.dart';

/// 歌单详情页：曲目列表 + 播放全部。
/// 自有歌单支持「排序」（拖动调序，实时保存）与「批量管理」（多选下载/加歌单/移除）。
class PlaylistDetailPage extends StatefulWidget {
  final Playlist playlist;
  const PlaylistDetailPage({super.key, required this.playlist});

  @override
  State<PlaylistDetailPage> createState() => _PlaylistDetailPageState();
}

class _PlaylistDetailPageState extends State<PlaylistDetailPage> {
  List<Song> _songs = [];
  bool _loading = true;
  String? _error;
  final _refreshGate = RefreshGate();

  /// 0=普通 1=排序 2=批量多选。
  int _mode = 0;
  final Set<int> _selected = {};

  /// 头部与曲目列表的垂直间距：头部底 16 + 列表顶 12 = 28。
  /// 列表滚动到顶部被裁切时，半行文字不会贴住「播放全部」按钮或歌手信息。
  static const double _headerBottomGap = 16;
  static const double _listTopGap = 12;

  /// 系统默认歌单（如酷狗默认收藏）和自建歌单允许曲目管理；
  /// 只有自建歌单才展示重命名 / 删除，收藏歌单展示取消收藏。
  bool get _own => widget.playlist.canManagePlaylistTracks;
  bool get _canEditInfo => widget.playlist.canEditPlaylistInfo;
  bool get _canUnsubscribe => widget.playlist.canUnsubscribePlaylist;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final detail =
          await context.read<MusicSource>().playlistDetail(widget.playlist.id);
      _songs = detail.tracks;
    } catch (e) {
      _error = '歌单加载失败：$e';
    }
    if (mounted) setState(() => _loading = false);
  }

  Future<void> _onRefresh() => _refreshGate.run(() async {
        final api = context.read<MusicSource>();
        try {
          final detail = await api.playlistDetail(widget.playlist.id);
          if (!mounted) return;
          setState(() {
            _songs = detail.tracks;
            _error = null;
          });
        } catch (e) {
          if (mounted) showRefreshFailure(context, '刷新失败：$e');
        }
      });

  Future<void> _reorder(int oldIndex, int newIndex) async {
    if (newIndex > oldIndex) newIndex -= 1;
    final api = context.read<MusicSource>();
    if (!api.canWritePlaylists) return;
    setState(() {
      final s = _songs.removeAt(oldIndex);
      _songs.insert(newIndex, s);
    });
    try {
      await api.playlistReorder(
          widget.playlist.id, _songs.map((s) => s.id).toList());
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('排序保存失败：$e')));
      }
    }
  }

  void _exitMode() {
    setState(() {
      _mode = 0;
      _selected.clear();
    });
  }

  @override
  Widget build(BuildContext context) {
    final p = widget.playlist;
    final text = Theme.of(context).textTheme;
    final scheme = Theme.of(context).colorScheme;
    final source = context.read<MusicSource>();
    final canLike = source.canLikeSongs;
    final canManagePlaylist =
        source.supports('auth') && source.canWritePlaylists;
    return Scaffold(
      appBar: AppBar(
        title: Text(p.name, maxLines: 1, overflow: TextOverflow.ellipsis),
        actions: [
          if (_mode != 0)
            TextButton(onPressed: _exitMode, child: const Text('完成'))
          else ...[
            if (_own && canManagePlaylist && _songs.isNotEmpty)
              IconButton(
                tooltip: '排序 | 拖动调整顺序',
                icon: const Icon(Icons.swap_vert_rounded),
                onPressed: () => setState(() => _mode = 1),
              ),
            if (_own && canManagePlaylist && _songs.isNotEmpty)
              IconButton(
                tooltip: '批量管理',
                icon: const Icon(Icons.checklist_rounded),
                onPressed: () => setState(() => _mode = 2),
              ),
            if (canManagePlaylist && (_canEditInfo || _canUnsubscribe))
              PopupMenuButton<String>(
                tooltip: '歌单操作',
                popUpAnimationStyle: AnimationStyle.noAnimation,
                onSelected: _menuAction,
                itemBuilder: (_) {
                  if (_canUnsubscribe) {
                    return const [
                      PopupMenuItem(value: 'unsubscribe', child: Text('取消收藏')),
                    ];
                  }
                  return [
                    if (_canEditInfo)
                      const PopupMenuItem(value: 'rename', child: Text('重命名')),
                    if (_canEditInfo)
                      const PopupMenuItem(value: 'delete', child: Text('删除歌单')),
                    if (_canEditInfo)
                      const PopupMenuItem(
                          value: 'subscribe', child: Text('收藏歌单')),
                  ];
                },
              ),
          ],
        ],
      ),
      body: _loading
          ? RefreshableStateView(
              refreshKey: const ValueKey('playlist-detail-refresh'),
              onRefresh: _onRefresh,
              child: const CircularProgressIndicator(),
            )
          : _error != null
              ? RefreshableStateView(
                  refreshKey: const ValueKey('playlist-detail-refresh'),
                  onRefresh: _onRefresh,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(_error!),
                      const SizedBox(height: 12),
                      FilledButton(onPressed: _load, child: const Text('重试')),
                    ],
                  ),
                )
              : RefreshIndicator(
                  key: const ValueKey('playlist-detail-refresh'),
                  onRefresh: _onRefresh,
                  child: Column(
                    children: [
                      if (_mode == 0) _header(text, scheme),
                      if (_mode == 1)
                        Padding(
                          padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
                          child: Row(
                            children: [
                              Icon(Icons.swap_vert_rounded,
                                  size: 18, color: scheme.primary),
                            ],
                          ),
                        ),
                      if (_mode == 2) _selectBar(scheme),
                      Expanded(
                        child: _mode == 1
                            ? ReorderableListView.builder(
                                physics: const AlwaysScrollableScrollPhysics(),
                                padding: EdgeInsets.fromLTRB(
                                    16, 4, 16, pageBottomInset(context, 24)),
                                itemCount: _songs.length,
                                onReorder: _reorder,
                                itemBuilder: (_, i) {
                                  final song = _songs[i];
                                  return KeyedSubtree(
                                    key: ValueKey('${song.id}-$i'),
                                    child: onlineSongContextMenuRegion(
                                      context: context,
                                      song: song,
                                      playlistId: p.id,
                                      ownPlaylist: _own,
                                      child: ListTile(
                                        contentPadding: EdgeInsets.zero,
                                        leading: const Icon(
                                            Icons.drag_handle_rounded),
                                        title: SongTitle(song: song),
                                        subtitle: Text(song.artistText,
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis),
                                        trailing: Text(
                                          _fmtDuration(song.duration),
                                          style: text.bodySmall,
                                        ),
                                      ),
                                    ),
                                  );
                                },
                              )
                            : ListView(
                                physics: const AlwaysScrollableScrollPhysics(),
                                padding: EdgeInsets.fromLTRB(16, _listTopGap,
                                    16, pageBottomInset(context, 24)),
                                children: [
                                  ..._songs.asMap().entries.map((entry) {
                                    final i = entry.key;
                                    final song = entry.value;
                                    final checked = _selected.contains(song.id);
                                    final tile = ListTile(
                                      contentPadding: EdgeInsets.zero,
                                      leading: _mode == 2
                                          ? Checkbox(
                                              value: checked,
                                              onChanged: (_) =>
                                                  _toggle(song.id),
                                            )
                                          : SizedBox(
                                              width: 32,
                                              child: Center(
                                                child: Text('${i + 1}',
                                                    style: text.bodyMedium),
                                              ),
                                            ),
                                      title: SongTitle(song: song),
                                      subtitle: Text(song.artistText,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis),
                                      trailing: Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          if (_mode == 0) ...[
                                            if (canLike)
                                              LikeButton(
                                                  songId: song.id,
                                                  sourceId: song.sourceId,
                                                  size: 22),
                                            const SizedBox(width: 4),
                                            IconButton(
                                              icon: const Icon(
                                                  Icons.more_vert_rounded,
                                                  size: 20),
                                              tooltip: '更多操作',
                                              onPressed: () => showSongActions(
                                                context,
                                                song,
                                                playlistId: p.id,
                                                ownPlaylist: _own,
                                              ),
                                            ),
                                            const SizedBox(width: 4),
                                          ],
                                          Text(
                                            _fmtDuration(song.duration),
                                            style: text.bodySmall,
                                          ),
                                        ],
                                      ),
                                      onTap: TouchFeedback.onTap(() {
                                        if (_mode == 2) {
                                          _toggle(song.id);
                                        } else {
                                          context
                                              .read<PlayerController>()
                                              .playQueue(_songs, i);
                                        }
                                      }),
                                    );
                                    return onlineSongContextMenuRegion(
                                      context: context,
                                      song: song,
                                      playlistId: p.id,
                                      ownPlaylist: _own,
                                      child: tile,
                                    );
                                  }),
                                ],
                              ),
                      ),
                    ],
                  ),
                ),
      bottomNavigationBar: PushedMiniPlayerBar(
        batchBar: _mode == 2 ? _batchBar(scheme) : null,
      ),
    );
  }

  Widget _header(TextTheme text, ColorScheme scheme) {
    final p = widget.playlist;
    // 榜单等插件来源的歌单 trackCount 常为 0：用实际加载到的曲目数兜底，
    // 不再显示「0 首」。
    final count = p.trackCount > 0 ? p.trackCount : _songs.length;
    final countLine =
        p.creatorName.isEmpty ? '$count 首' : '$count 首 | ${p.creatorName}';
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, _headerBottomGap),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(20),
            child: sourceImage(p.coverUrl,
                width: 110,
                height: 110,
                fit: BoxFit.cover,
                errorBuilder: (_, __, ___) =>
                    appIconFallback(width: 110, height: 110)),
          ),
          const SizedBox(width: 16),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(p.name, style: text.titleMedium, maxLines: 2),
                const SizedBox(height: 6),
                Text(countLine, style: text.bodySmall),
                const SizedBox(height: 12),
                FilledButton.icon(
                  onPressed: _songs.isEmpty
                      ? null
                      : TouchFeedback.onTap(
                          () => context
                              .read<PlayerController>()
                              .playQueue(_songs, 0),
                          haptic: TouchHaptic.medium),
                  icon: const Icon(Icons.play_arrow_rounded),
                  label: const Text('播放全部'),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  void _toggle(int id) {
    setState(() {
      if (!_selected.remove(id)) _selected.add(id);
    });
  }

  /// 批量模式顶部：已选计数 + 全选/反选。
  Widget _selectBar(ColorScheme scheme) {
    final all = _selected.length == _songs.length && _songs.isNotEmpty;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
      child: Row(
        children: [
          Text('已选 ${_selected.length} / ${_songs.length} 首',
              style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant)),
          const Spacer(),
          TextButton(
            onPressed: () => setState(() {
              if (all) {
                _selected.clear();
              } else {
                _selected
                  ..clear()
                  ..addAll(_songs.map((s) => s.id));
              }
            }),
            child: Text(all ? '取消全选' : '全选'),
          ),
        ],
      ),
    );
  }

  /// 批量模式底部操作条。
  Widget _batchBar(ColorScheme scheme) {
    final has = _selected.isNotEmpty;
    final canWrite = context.read<MusicSource>().canWritePlaylists;
    final picked = _songs.where((s) => _selected.contains(s.id)).toList();
    return SafeArea(
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        decoration: BoxDecoration(
          color: scheme.surfaceContainer,
          border: Border(top: BorderSide(color: scheme.outlineVariant)),
        ),
        child: Row(
          children: [
            if (canWrite)
              Expanded(
                child: TextButton.icon(
                  onPressed: has
                      ? () => showAddToPlaylistSongs(context, picked)
                      : null,
                  icon: const Icon(Icons.playlist_add_rounded, size: 20),
                  label: const Text('加入歌单'),
                ),
              ),
            Expanded(
              child: TextButton.icon(
                onPressed: has
                    ? () async {
                        final api = context.read<MusicSource>();
                        final ok = await DownloadManager.instance
                            .ensureWritableAccess();
                        if (!mounted) return;
                        if (!ok) {
                          ScaffoldMessenger.of(context).showSnackBar(
                              const SnackBar(
                                  content: Text(
                                      '未授予「所有文件访问权限」\n无法保存到 Music 文件夹，请授权或更改位置')));
                          return;
                        }
                        for (final s in picked) {
                          DownloadManager.instance.enqueue(s, api);
                        }
                        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
                            content: Text('已加入下载队列 ${picked.length} 首')));
                      }
                    : null,
                icon: const Icon(Icons.download_rounded, size: 20),
                label: const Text('下载'),
              ),
            ),
            if (_own && canWrite)
              Expanded(
                child: TextButton.icon(
                  onPressed: has
                      ? () async {
                          final api = context.read<MusicSource>();
                          if (!api.canWritePlaylists) return;
                          try {
                            await api.playlistTracks(widget.playlist.id,
                                picked.map((s) => s.id).toList(),
                                add: false);
                            if (mounted) {
                              ScaffoldMessenger.of(context).showSnackBar(
                                  SnackBar(
                                      content: Text('已移除 ${picked.length} 首')));
                              _selected.clear();
                              await _load();
                            }
                          } catch (e) {
                            if (mounted) {
                              ScaffoldMessenger.of(context).showSnackBar(
                                  SnackBar(content: Text('移除失败：$e')));
                            }
                          }
                        }
                      : null,
                  icon: Icon(Icons.remove_circle_outline_rounded,
                      size: 20, color: scheme.error),
                  label: Text('移除',
                      style: TextStyle(color: has ? scheme.error : null)),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Future<void> _menuAction(String v) async {
    final p = widget.playlist;
    final api = context.read<MusicSource>();
    if (!api.canWritePlaylists) return;
    try {
      if (v == 'subscribe') {
        await api.playlistSubscribe(p.id, t: 1);
        if (mounted) {
          ScaffoldMessenger.of(context)
              .showSnackBar(const SnackBar(content: Text('已收藏歌单')));
        }
      } else if (v == 'unsubscribe') {
        await api.playlistSubscribe(p.id, t: 0);
        if (mounted) {
          ScaffoldMessenger.of(context)
              .showSnackBar(const SnackBar(content: Text('已取消收藏')));
        }
      } else if (v == 'rename') {
        final ctrl = TextEditingController(text: p.name);
        final name = await showDialog<String>(
          context: context,
          builder: (d) => AlertDialog(
            title: const Text('重命名歌单'),
            content: TextField(controller: ctrl, autofocus: true),
            actions: [
              TextButton(
                  onPressed: () => Navigator.of(d).pop(),
                  child: const Text('取消')),
              FilledButton(
                  onPressed: () => Navigator.of(d).pop(ctrl.text.trim()),
                  child: const Text('保存')),
            ],
          ),
        );
        if (name != null && name.isNotEmpty && mounted) {
          await api.playlistUpdate(p.id, name: name);
          setState(() {});
          if (mounted) {
            ScaffoldMessenger.of(context)
                .showSnackBar(const SnackBar(content: Text('已重命名')));
          }
        }
      } else if (v == 'delete') {
        final ok = await showDialog<bool>(
          context: context,
          builder: (d) => AlertDialog(
            title: const Text('删除歌单'),
            content: Text('确定删除歌单「${p.name}」？\n此操作不可恢复。'),
            actions: [
              TextButton(
                  onPressed: () => Navigator.of(d).pop(false),
                  child: const Text('取消')),
              FilledButton(
                  onPressed: () => Navigator.of(d).pop(true),
                  child: const Text('删除')),
            ],
          ),
        );
        if (ok == true && mounted) {
          await api.playlistDelete(p.id);
          if (mounted) Navigator.of(context).pop();
        }
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('操作失败：$e')));
      }
    }
  }

  static String _fmtDuration(Duration d) =>
      '${d.inMinutes.remainder(60).toString().padLeft(2, '0')}:${d.inSeconds.remainder(60).toString().padLeft(2, '0')}';
}
