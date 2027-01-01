import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models/models.dart';
import '../framework/source/music_source.dart';
import '../library/library_service.dart';
import '../library/local_track.dart';
import '../services/download_manager.dart';
import '../state/auth_controller.dart';
import '../state/liked_controller.dart';
import '../state/mv_availability.dart';
import '../state/lyric_controller.dart';
import '../state/player_controller.dart';
import 'ab_repeat_sheet.dart';
import 'source_image.dart';
import 'adaptive.dart';
import 'touch_feedback.dart';
import 'song_source_route.dart';
import 'artist_page.dart';
import 'song_artists_text.dart';
import 'album_page.dart';
import 'local_album_page.dart';
import 'local_artist_page.dart';
import 'lyric_file_sheet.dart';
import 'lyric_offset_sheet.dart';
import 'mv_player.dart';
import 'track_info_sheet.dart';
import 'cross_source_sheet.dart';
import 'local_match_sheet.dart';
import 'local_tag_editor_sheet.dart';

/// 歌曲「更多操作」面板：添加到歌单 / 歌曲百科 / 从歌单移除。
///
/// [includeAddToPlaylist] 供播放页关闭：播放页已有独立「添加到歌单」图标入口，
/// 更多面板里不再重复出现同名入口。
MusicSource? _readSource(BuildContext context) {
  try {
    return context.read<MusicSource>();
  } catch (_) {
    return null;
  }
}

void showSongActions(BuildContext context, Song song,
    {int? playlistId,
    bool ownPlaylist = false,
    bool includeAddToPlaylist = true,
    MusicSource? source}) {
  final scheme = Theme.of(context).colorScheme;
  final lyric = context.read<LyricController>();
  final player = context.read<PlayerController>();
  final cur = lyric.current;
  final isCurrentSong =
      cur != null && cur.id == song.id && cur.filePath == song.filePath;
  final src =
      resolveSongSourceOrNull(context, song, preferred: source, action: '歌曲操作');
  MusicSource? mvSource = song.mvId > 0 ? src : null;
  if (mvSource != null && song.mvId > 0) {
    unawaited(MvAvailability.instance.ensure(mvSource, song.mvId));
  }
  final canPlaylist = src != null &&
      src.supports('auth') &&
      src.canWritePlaylists &&
      (song.sourceId.isEmpty || song.sourceId == src.id);
  final canManagePlaylist =
      src != null && src.canWritePlaylists && ownPlaylist && playlistId != null;
  showAdaptiveSheet<void>(
    context: context,
    desktopScrollable: false,
    useSafeArea: true,
    showDragHandle: true,
    builder: (sheetCtx) => SafeArea(
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: ClipRRect(
                borderRadius: BorderRadius.circular(8),
                child: sourceImage(song.coverUrl,
                    width: 48, height: 48, fit: BoxFit.cover),
              ),
              title:
                  Text(song.name, maxLines: 1, overflow: TextOverflow.ellipsis),
              subtitle: Text(song.artistText,
                  maxLines: 1, overflow: TextOverflow.ellipsis),
            ),
            const Divider(height: 1),
            if (song.mvId > 0)
              AnimatedBuilder(
                animation: MvAvailability.instance,
                builder: (_, __) {
                  final src = mvSource;
                  if (src == null ||
                      !MvAvailability.instance.isPlayable(src.id, song.mvId)) {
                    return const SizedBox.shrink();
                  }
                  return ListTile(
                    leading: const Icon(Icons.smart_display_rounded),
                    title: const Text('观看 MV'),
                    onTap: TouchFeedback.onTap(() {
                      Navigator.of(sheetCtx).pop();
                      playSongMv(context, song);
                    }),
                  );
                },
              ),
            if (includeAddToPlaylist && canPlaylist)
              ListTile(
                leading: const Icon(Icons.playlist_add_rounded),
                title: const Text('添加到歌单'),
                onTap: TouchFeedback.onTap(() {
                  Navigator.of(sheetCtx).pop();
                  showAddToPlaylist(context, song, source: src);
                }),
              ),
            if (song.filePath == null)
              ListTile(
                leading: const Icon(Icons.download_rounded),
                title: const Text('下载'),
                onTap: TouchFeedback.onTap(() async {
                  Navigator.of(sheetCtx).pop();
                  await downloadSongFromMenu(context, song, source: src);
                }),
              ),
            if (isCurrentSong)
              ListTile(
                leading: const Icon(Icons.repeat_one_rounded),
                title: const Text('A-B 循环'),
                onTap: TouchFeedback.onTap(() {
                  Navigator.of(sheetCtx).pop();
                  showAbRepeatSheet(context, player);
                }),
              ),
            if (isCurrentSong)
              ListTile(
                leading: const Icon(Icons.lyrics_outlined),
                title: const Text('歌词偏移'),
                onTap: TouchFeedback.onTap(() {
                  Navigator.of(sheetCtx).pop();
                  showLyricOffsetSheet(context, lyric);
                }),
              ),
            if (song.filePath != null && song.filePath!.trim().isNotEmpty)
              ListTile(
                leading: const Icon(Icons.lyrics_outlined),
                title: const Text('歌词文件…'),
                onTap: TouchFeedback.onTap(() {
                  Navigator.of(sheetCtx).pop();
                  showLyricFileSheet(context, song);
                }),
              ),
            if (song.filePath != null && song.filePath!.trim().isNotEmpty) ...[
              ListTile(
                key: const ValueKey('song-action-match-local'),
                leading: const Icon(Icons.travel_explore_rounded),
                title: const Text('匹配歌词与封面'),
                onTap: TouchFeedback.onTap(() async {
                  Navigator.of(sheetCtx).pop();
                  final path = song.filePath!.trim();
                  final track = LibraryService.instance.trackOf(path) ??
                      await LibraryService.instance.readOne(path);
                  if (context.mounted && track != null) {
                    showLocalMatchSheet(context, track);
                  }
                }),
              ),
              ListTile(
                key: const ValueKey('song-action-edit-tags'),
                leading: const Icon(Icons.edit_note_rounded),
                title: const Text('编辑标签'),
                onTap: TouchFeedback.onTap(() async {
                  Navigator.of(sheetCtx).pop();
                  final path = song.filePath!.trim();
                  final track = LibraryService.instance.trackOf(path) ??
                      await LibraryService.instance.readOne(path);
                  if (context.mounted && track != null) {
                    showLocalTagEditorSheet(context, track);
                  }
                }),
              ),
            ],
            if (song.filePath == null)
              ListTile(
                key: const ValueKey('song-action-find-other-source'),
                leading: const Icon(Icons.travel_explore_rounded),
                title: const Text('在其他音源查找'),
                onTap: TouchFeedback.onTap(() {
                  Navigator.of(sheetCtx).pop();
                  showCrossSourceSheet(context, song);
                }),
              ),
            ListTile(
              leading: const Icon(Icons.info_outline_rounded),
              title: const Text('歌曲百科'),
              onTap: TouchFeedback.onTap(() {
                Navigator.of(sheetCtx).pop();
                showSongInfo(context, song, source: src);
              }),
            ),
            if (canManagePlaylist)
              ListTile(
                leading: Icon(Icons.remove_circle_outline_rounded,
                    color: scheme.error),
                title: Text('从歌单移除', style: TextStyle(color: scheme.error)),
                onTap: TouchFeedback.onTap(() async {
                  Navigator.of(sheetCtx).pop();
                  final api = resolveSongSourceOrNull(context, song,
                      preferred: src, action: '从歌单移除');
                  if (api == null) return;
                  try {
                    await api.playlistTracks(playlistId, [song.id], add: false);
                    if (context.mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(content: Text('已从歌单移除')));
                    }
                  } catch (e) {
                    if (context.mounted) {
                      ScaffoldMessenger.of(context)
                          .showSnackBar(SnackBar(content: Text('移除失败：$e')));
                    }
                  }
                }),
              ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    ),
  );
}

/// 下载在线歌曲：确认写入权限后加入下载队列，底部面板与右键菜单共用。
Future<void> downloadSongFromMenu(
  BuildContext context,
  Song song, {
  MusicSource? source,
}) async {
  final src = source ??
      resolveSongSourceOrNull(context, song, preferred: source, action: '下载');
  if (src == null) return;
  final ok = await DownloadManager.instance.ensureWritableAccess();
  if (!context.mounted) return;
  if (!ok) {
    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
      content: Text('未授予「所有文件访问权限」\n无法保存到 Music 文件夹，请授权或更改位置'),
    ));
    return;
  }
  DownloadManager.instance.enqueue(song, src);
  ScaffoldMessenger.of(context)
      .showSnackBar(SnackBar(content: Text('已加入下载队列：${song.name}')));
}

/// 在线歌曲右键菜单：动作与底部「更多操作」一致，并补齐下一首、队列、喜欢、
/// MV、歌词偏移、其他音源查找、从可编辑歌单移除等已有能力；不显示本地专属动作。
List<ContextMenuItem> buildOnlineSongContextMenuItems(
  BuildContext context,
  Song song, {
  int? playlistId,
  bool ownPlaylist = false,
  bool includeAddToPlaylist = true,
  MusicSource? source,
}) {
  final lyric = context.read<LyricController>();
  final player = context.read<PlayerController>();
  final cur = lyric.current;
  final isCurrentSong =
      cur != null && cur.id == song.id && cur.filePath == song.filePath;
  final src =
      resolveSongSourceOrNull(context, song, preferred: source, action: '歌曲操作');
  final mvSource = song.mvId > 0 ? src : null;
  if (mvSource != null && song.mvId > 0) {
    unawaited(MvAvailability.instance.ensure(mvSource, song.mvId));
  }
  final canPlaylist = src != null &&
      src.supports('auth') &&
      src.canWritePlaylists &&
      (song.sourceId.isEmpty || song.sourceId == src.id);
  final canManagePlaylist =
      src != null && src.canWritePlaylists && ownPlaylist && playlistId != null;

  bool canLike = false;
  bool liked = false;
  AuthController? auth;
  LikedController? likedCtl;
  String likeSourceId = '';
  int likeUid = 0;
  try {
    auth = context.read<AuthController>();
    likedCtl = context.read<LikedController>();
    final likeApi = src ?? auth.api;
    final supported =
        !(likeApi.supports('playlist.readOnly') && !likeApi.supports('like'));
    likeSourceId = song.sourceId.trim().isNotEmpty
        ? song.sourceId.trim()
        : likeApi.id;
    likeUid = auth.api.id == likeSourceId
        ? (auth.profile?.userId ?? 0)
        : likedCtl.activeUidForSource(likeSourceId);
    canLike = auth.isLoggedIn &&
        supported &&
        song.id > 0 &&
        likeSourceId.isNotEmpty;
    liked = canLike &&
        likedCtl.isLiked(song.id, sourceId: likeSourceId, uid: likeUid);
  } catch (_) {
    canLike = false;
  }

  final items = <ContextMenuItem>[
    ContextMenuItem(
      label: '下一首播放',
      icon: Icons.playlist_play_rounded,
      onSelected: () {
        player.playNext([song]);
      },
    ),
    ContextMenuItem(
      label: '添加到播放队列',
      icon: Icons.queue_music_rounded,
      onSelected: () {
        player.addToQueue([song]);
      },
    ),
    if (includeAddToPlaylist && canPlaylist)
      ContextMenuItem(
        label: '添加到歌单',
        icon: Icons.playlist_add_rounded,
        onSelected: () => showAddToPlaylist(context, song, source: src),
      ),
    if (canLike)
      ContextMenuItem(
        label: liked ? '取消喜欢' : '添加到我喜欢的音乐',
        icon: liked
            ? Icons.favorite_rounded
            : Icons.favorite_outline_rounded,
        onSelected: () async {
          final a = auth;
          final l = likedCtl;
          if (a == null || l == null) return;
          final messenger = ScaffoldMessenger.maybeOf(context);
          try {
            final nowLiked = await l.toggle(song.id,
                sourceId: likeSourceId, uid: likeUid);
            messenger?.showSnackBar(SnackBar(
                content: Text(nowLiked ? '已添加到我喜欢' : '已取消喜欢')));
          } catch (_) {
            messenger?.showSnackBar(
                const SnackBar(content: Text('操作失败，请重试')));
          }
        },
      ),
    if (song.filePath == null)
      ContextMenuItem(
        label: '下载',
        icon: Icons.download_rounded,
        onSelected: () => downloadSongFromMenu(context, song, source: src),
      ),
    if (song.mvId > 0 &&
        mvSource != null &&
        MvAvailability.instance.isPlayable(mvSource.id, song.mvId))
      ContextMenuItem(
        label: '观看 MV',
        icon: Icons.live_tv_rounded,
        onSelected: () => playSongMv(context, song),
      ),
    if (isCurrentSong)
      ContextMenuItem(
        label: 'A-B 循环',
        icon: Icons.repeat_one_rounded,
        onSelected: () => showAbRepeatSheet(context, player),
      ),
    if (isCurrentSong)
      ContextMenuItem(
        label: '歌词偏移',
        icon: Icons.lyrics_outlined,
        onSelected: () => showLyricOffsetSheet(context, lyric),
      ),
    if (song.filePath == null)
      ContextMenuItem(
        label: '在其他音源查找',
        icon: Icons.travel_explore_rounded,
        onSelected: () => showCrossSourceSheet(context, song),
      ),
    ContextMenuItem(
      label: '歌曲百科',
      icon: Icons.info_outline_rounded,
      onSelected: () => showSongInfo(context, song, source: src),
    ),
    if (canManagePlaylist)
      ContextMenuItem(
        label: '从歌单移除',
        icon: Icons.remove_circle_outline_rounded,
        destructive: true,
        onSelected: () async {
          final api = resolveSongSourceOrNull(context, song,
              preferred: src, action: '从歌单移除');
          if (api == null) return;
          try {
            await api.playlistTracks(playlistId, [song.id], add: false);
            if (context.mounted) {
              ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(content: Text('已从歌单移除')));
            }
          } catch (e) {
            if (context.mounted) {
              ScaffoldMessenger.of(context)
                  .showSnackBar(SnackBar(content: Text('移除失败：$e')));
            }
          }
        },
      ),
  ];
  return items;
}
/// 页面复用的在线曲目右键包裹：桌面右键弹出统一菜单，手机端完全透传。
Widget onlineSongContextMenuRegion({
  required BuildContext context,
  required Song song,
  required Widget child,
  int? playlistId,
  bool ownPlaylist = false,
  bool includeAddToPlaylist = true,
  MusicSource? source,
}) {
  return AdaptiveContextMenuRegion(
    menuBuilder: (_) => buildOnlineSongContextMenuItems(
      context,
      song,
      playlistId: playlistId,
      ownPlaylist: ownPlaylist,
      includeAddToPlaylist: includeAddToPlaylist,
      source: source,
    ),
    child: child,
  );
}

/// 歌曲信息面板：在线曲目看基本信息 + 跳歌手 / 专辑；
/// 本地曲目（能按 `filePath` 在本地曲库查到）直接展示本地详情面板（续82）。
void showSongInfo(BuildContext context, Song song, {MusicSource? source}) {
  final src = source ?? _readSource(context);
  showAdaptiveSheet<void>(
    context: context,
    isScrollControlled: true,
    desktopScrollable: false,
    useSafeArea: true,
    showDragHandle: true,
    builder: (_) => _SongInfoSheet(song: song, source: src),
  );
}

class _SongInfoSheet extends StatefulWidget {
  final Song song;
  final MusicSource? source;
  const _SongInfoSheet({required this.song, this.source});

  @override
  State<_SongInfoSheet> createState() => _SongInfoSheetState();
}

class _SongInfoSheetState extends State<_SongInfoSheet> {
  SourceSongWiki? _wiki;
  bool _wikiLoading = false;
  bool _wikiFailed = false;

  Song get song => widget.song;

  @override
  void initState() {
    super.initState();
    _loadWiki();
  }

  Future<void> _loadWiki() async {
    if (song.filePath != null || song.id <= 0) return;
    setState(() => _wikiLoading = true);
    try {
      final api = resolveSongSource(context, song,
          preferred: widget.source, action: '歌曲百科');
      final wiki = await api.songWiki(song.id);
      if (!mounted) return;
      setState(() {
        _wiki = wiki;
        _wikiLoading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _wikiFailed = true;
        _wikiLoading = false;
      });
    }
  }

  String _fmt(Duration d) {
    final m = d.inMinutes.remainder(60).toString().padLeft(2, '0');
    final s = d.inSeconds.remainder(60).toString().padLeft(2, '0');
    return '$m:$s';
  }

  @override
  Widget build(BuildContext context) {
    // 续82：本地曲目展示完整本地详情（标签 / 音频参数 / 路径 / 复制与定位），
    // 并修掉原先「本地歌曲不支持跳转」的误导文案——本地也有专辑 / 歌手页。
    final filePath = song.filePath;
    final local = (filePath != null && filePath.isNotEmpty)
        ? LibraryService.instance.trackOf(filePath)
        : null;
    if (local != null) return _localPanel(context, local);
    return _onlinePanel(context);
  }

  Widget _localPanel(BuildContext context, LocalTrack local) {
    final lib = LibraryService.instance;
    AlbumBucket? album;
    for (final a in lib.albums) {
      if (a.tracks.any((t) => t.key == local.key)) {
        album = a;
        break;
      }
    }
    ArtistBucket? artist;
    for (final a in lib.artists) {
      if (a.tracks.any((t) => t.key == local.key)) {
        artist = a;
        break;
      }
    }
    void goLocalAlbum() {
      final nav = Navigator.of(context, rootNavigator: true);
      nav.pop();
      nav.push(
          MaterialPageRoute(builder: (_) => LocalAlbumPage(album: album!)));
    }

    void goLocalArtist() {
      final nav = Navigator.of(context, rootNavigator: true);
      nav.pop();
      nav.push(
          MaterialPageRoute(builder: (_) => LocalArtistPage(artist: artist!)));
    }

    return TrackInfoPanel(
      track: local,
      onViewAlbum: album == null ? null : goLocalAlbum,
      onViewArtist: artist == null ? null : goLocalArtist,
    );
  }

  Widget _onlinePanel(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final scheme = Theme.of(context).colorScheme;
    final albumId = song.albumId;
    final pageSource = resolveSongSource(context, song,
        preferred: widget.source, action: '歌曲百科');

    void goAlbum() {
      if (albumId == 0) return;
      final nav = Navigator.of(context, rootNavigator: true);
      nav.pop();
      nav.push(MaterialPageRoute(
          builder: (_) => Provider<MusicSource>.value(
                value: pageSource,
                child: AlbumPage(albumId: albumId, albumName: song.album),
              )));
    }

    final wiki = _wiki;
    final hasWiki = wiki != null && !wiki.isEmpty;
    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 4, 20, 20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.auto_stories_outlined,
                    size: 20, color: scheme.primary),
                const SizedBox(width: 8),
                Text('歌曲百科',
                    style: text.titleMedium
                        ?.copyWith(fontWeight: FontWeight.w800)),
              ],
            ),
            const SizedBox(height: 4),
            Text(
              song.album.isEmpty
                  ? song.artistText
                  : '${song.name} | ${song.artistText} | ${song.album}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: text.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
            ),
            if (_wikiLoading) ...[
              const SizedBox(height: 10),
              ClipRRect(
                borderRadius: BorderRadius.circular(4),
                child: const LinearProgressIndicator(minHeight: 3),
              ),
            ],
            if (hasWiki) ...[
              const SizedBox(height: 8),
              // 与基本信息同一套 label/value 行：不再给每个栏目和值套卡片/胶囊，
              // 视觉只保留「标题 + 内容」一种层级。
              for (final sec in wiki.sections)
                _infoRow(context, sec.title, sec.values.join(' / ')),
            ] else if (!_wikiLoading && (_wikiFailed || _wiki != null)) ...[
              const SizedBox(height: 12),
              Text('该歌曲暂无百科资料',
                  style:
                      text.bodySmall?.copyWith(color: scheme.onSurfaceVariant)),
            ],
            const SizedBox(height: 8),
            Text('基本信息',
                style: text.labelLarge?.copyWith(
                    color: scheme.primary, fontWeight: FontWeight.w700)),
            const SizedBox(height: 2),
            _infoRow(context, '歌曲名', song.name),
            _infoRow(context, '歌手', song.artistText,
                valueWidget: SongArtistsText(
                  song,
                  style: text.bodyMedium,
                  linkStyle: text.bodyMedium?.copyWith(
                      color: scheme.primary, fontWeight: FontWeight.w600),
                  textAlign: TextAlign.right,
                  onOpenArtist: (_, id, name) {
                    final nav = Navigator.of(context, rootNavigator: true);
                    nav.pop();
                    nav.push(MaterialPageRoute<void>(
                        builder: (_) => Provider<MusicSource>.value(
                              value: pageSource,
                              child: ArtistPage(artistId: id, artistName: name),
                            )));
                  },
                )),
            _infoRow(context, '专辑', song.album.isEmpty ? '—' : song.album,
                onTap: albumId == 0 || song.album.isEmpty ? null : goAlbum),
            _infoRow(context, '时长', _fmt(song.duration)),
            _infoRow(context, '歌曲 ID', '${song.id}'),
          ],
        ),
      ),
    );
  }

  Widget _infoRow(BuildContext context, String label, String value,
      {VoidCallback? onTap, Widget? valueWidget}) {
    final text = Theme.of(context).textTheme;
    final scheme = Theme.of(context).colorScheme;
    final isLink = onTap != null;
    final valueText = Text(
      value,
      textAlign: TextAlign.right,
      style: text.bodyMedium?.copyWith(
        color: isLink ? scheme.primary : null,
        fontWeight: isLink ? FontWeight.w600 : null,
      ),
    );
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          SizedBox(
            width: 80,
            child: Text(label,
                style:
                    text.bodyMedium?.copyWith(color: scheme.onSurfaceVariant)),
          ),
          Expanded(
            child: valueWidget != null
                ? Align(
                    alignment: Alignment.centerRight,
                    child: valueWidget,
                  )
                : isLink
                    ? Align(
                        alignment: Alignment.centerRight,
                        child: InkWell(
                          onTap: TouchFeedback.onTap(onTap),
                          borderRadius: BorderRadius.circular(8),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 4, vertical: 4),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              mainAxisAlignment: MainAxisAlignment.end,
                              children: [
                                Flexible(child: valueText),
                                const SizedBox(width: 1),
                                Icon(Icons.chevron_right_rounded,
                                    size: 17, color: scheme.primary),
                              ],
                            ),
                          ),
                        ),
                      )
                    : valueText,
          ),
        ],
      ),
    );
  }
}

/// 添加到歌单面板：列出我的歌单（指定哪个加哪个），顶部可新建歌单。
void showAddToPlaylist(BuildContext context, Song song,
        {MusicSource? source}) =>
    showAddToPlaylistSongs(context, [song], source: source);

/// 批量版：一次把多首歌加进歌单。
void showAddToPlaylistSongs(BuildContext context, List<Song> songs,
    {MusicSource? source}) {
  if (songs.isEmpty) return;
  final routeSong = songs.firstWhere(
    (s) => s.sourceId.trim().isNotEmpty,
    orElse: () => songs.first,
  );
  final src = resolveSongSourceOrNull(context, routeSong,
          preferred: source, action: '添加到歌单') ??
      _readSource(context);
  if (src == null || !src.supports('auth') || !src.supports('playlist')) {
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
      const SnackBar(content: Text('当前在线源暂不支持歌单管理')),
    );
    return;
  }
  if (!src.canWritePlaylists) {
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
      const SnackBar(content: Text('当前音源仅支持浏览歌单')),
    );
    return;
  }
  showAdaptiveSheet<void>(
    context: context,
    useSafeArea: true,
    showDragHandle: true,
    isScrollControlled: true,
    desktopScrollable: false,
    builder: (_) => FractionallySizedBox(
      heightFactor: 0.72,
      child: _AddToPlaylistSheet(songs: songs, source: src),
    ),
  );
}

class _AddToPlaylistSheet extends StatefulWidget {
  final List<Song> songs;
  final MusicSource source;
  const _AddToPlaylistSheet({required this.songs, required this.source});

  @override
  State<_AddToPlaylistSheet> createState() => _AddToPlaylistSheetState();
}

class _AddToPlaylistSheetState extends State<_AddToPlaylistSheet> {
  List<Playlist> _playlists = [];
  bool _loading = true;
  int? _addingPlaylistId;
  bool _creating = false;

  bool get _busy => _addingPlaylistId != null || _creating;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final api = widget.source;
    final uid = context.read<AuthController>().profile?.userId ?? 0;
    try {
      final raw = await api.userPlaylists(uid);
      _playlists = raw
          .where((p) => p.canAddToPlaylist) // 只能加进自建或可管理的系统歌单
          .toList();
    } catch (_) {}
    if (mounted) setState(() => _loading = false);
  }

  Future<void> _addTo(Playlist p) async {
    final api = widget.source;
    if (_busy || !api.canWritePlaylists) return;
    // 在 await 前保存 root ScaffoldMessenger / Navigator：面板关闭后仍能可靠提示。
    final messenger = ScaffoldMessenger.maybeOf(context);
    final nav = Navigator.of(context);
    final count = widget.songs.length;
    setState(() => _addingPlaylistId = p.id);
    try {
      await api.playlistTracks(p.id, widget.songs.map((s) => s.id).toList(),
          add: true);
      if (mounted) nav.pop();
      messenger?.showSnackBar(SnackBar(
        content:
            Text(count == 1 ? '已添加到「${p.name}」' : '已添加 $count 首到「${p.name}」'),
      ));
    } catch (e) {
      messenger?.showSnackBar(
        SnackBar(content: Text('添加到歌单失败：$e')),
      );
      if (mounted) setState(() => _addingPlaylistId = null);
    }
  }

  Future<void> _createAndAdd() async {
    if (_busy || !widget.source.canWritePlaylists) return;
    final messenger = ScaffoldMessenger.maybeOf(context);
    final nav = Navigator.of(context);
    final ctrl = TextEditingController();
    final name = await showDialog<String>(
      context: context,
      builder: (dialogCtx) => AlertDialog(
        title: const Text('新建歌单'),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          decoration: const InputDecoration(hintText: '歌单名称'),
        ),
        actions: [
          TextButton(
              onPressed:
                  TouchFeedback.onTap(() => Navigator.of(dialogCtx).pop()),
              child: const Text('取消')),
          FilledButton(
              onPressed: TouchFeedback.onTap(
                  () => Navigator.of(dialogCtx).pop(ctrl.text.trim())),
              child: const Text('创建')),
        ],
      ),
    );
    if (name == null || name.isEmpty || !mounted) return;
    setState(() => _creating = true);
    final api = widget.source;
    try {
      final id = await api.playlistCreate(name);
      if (id == 0) throw StateError('新建歌单失败');
      await api.playlistTracks(id, widget.songs.map((s) => s.id).toList(),
          add: true);
      if (mounted) nav.pop();
      messenger?.showSnackBar(
        SnackBar(content: Text('已新建「$name」并添加')),
      );
    } catch (e) {
      messenger?.showSnackBar(
        SnackBar(content: Text('新建失败：$e')),
      );
      if (mounted) setState(() => _creating = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 4, 20, 8),
          child: Row(
            children: [
              Text('添加到歌单',
                  style:
                      text.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
              const Spacer(),
              TextButton.icon(
                key: const ValueKey('add-playlist-create'),
                onPressed: _busy ? null : TouchFeedback.onTap(_createAndAdd),
                icon: _creating
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.add_rounded, size: 18),
                label: const Text('新建歌单'),
              ),
            ],
          ),
        ),
        Expanded(
          child: _loading
              ? const Center(child: CircularProgressIndicator())
              : ListView(
                  padding: const EdgeInsets.fromLTRB(12, 0, 12, 16),
                  children: [
                    for (final p in _playlists)
                      Builder(builder: (_) {
                        final adding = _addingPlaylistId == p.id;
                        return ListTile(
                          key: ValueKey('add-playlist-item-${p.id}'),
                          enabled: !_busy || adding,
                          leading: ClipRRect(
                            borderRadius: BorderRadius.circular(8),
                            child: sourceImage(p.coverUrl,
                                width: 44,
                                height: 44,
                                fit: BoxFit.cover,
                                errorBuilder: (_, __, ___) =>
                                    appIconFallback(width: 44, height: 44)),
                          ),
                          title: Text(p.name,
                              maxLines: 1, overflow: TextOverflow.ellipsis),
                          subtitle: Text('${p.trackCount} 首'),
                          trailing: adding
                              ? const SizedBox(
                                  key: ValueKey('add-playlist-spinner'),
                                  width: 20,
                                  height: 20,
                                  child:
                                      CircularProgressIndicator(strokeWidth: 2),
                                )
                              : null,
                          onTap: _busy
                              ? null
                              : TouchFeedback.onTap(() => _addTo(p)),
                        );
                      }),
                    if (_playlists.isEmpty && !_loading)
                      const Padding(
                        padding: EdgeInsets.all(24),
                        child: Center(child: Text('还没有可添加的歌单，点右上角新建')),
                      ),
                  ],
                ),
        ),
      ],
    );
  }
}


