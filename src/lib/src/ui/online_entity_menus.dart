import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../framework/source/music_source.dart';
import '../models/models.dart';
import '../state/player_controller.dart';
import 'adaptive.dart';
import 'album_page.dart';
import 'artist_page.dart';
import 'playlist_detail_page.dart';

MusicSource? _readSource(BuildContext context) {
  try {
    return context.read<MusicSource>();
  } catch (_) {
    return null;
  }
}

void _toast(BuildContext context, String message) {
  ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(
    content: Text(message),
    behavior: SnackBarBehavior.floating,
    duration: const Duration(seconds: 2),
  ));
}

Future<void> _runWithSongs(
  BuildContext context,
  Future<List<Song>> Function() fetch, {
  required String action,
  String? emptyText,
}) async {
  try {
    final songs = await fetch();
    if (!context.mounted) return;
    if (songs.isEmpty) {
      _toast(context, emptyText ?? '暂时没有可播放的歌曲');
      return;
    }
    final player = context.read<PlayerController>();
    final messenger = ScaffoldMessenger.maybeOf(context);
    switch (action) {
      case 'next':
        await player.playNext(songs);
        messenger?.showSnackBar(const SnackBar(
          content: Text('已设为下一首'),
          behavior: SnackBarBehavior.floating,
          duration: Duration(seconds: 2),
        ));
        return;
      case 'queue':
        final added = await player.addToQueue(songs);
        messenger?.showSnackBar(SnackBar(
          content: Text(added > 0 ? '已添加到播放队列' : '歌曲已在播放队列中'),
          behavior: SnackBarBehavior.floating,
          duration: const Duration(seconds: 2),
        ));
        return;
      default:
        player.playQueue(songs, 0);
    }
  } catch (e) {
    if (!context.mounted) return;
    _toast(context, '操作失败：$e');
  }
}

/// 在线歌单卡片右键菜单：打开、播放、收藏或取消收藏、下一首播放、加入队列。
List<ContextMenuItem> onlinePlaylistContextMenuItems(
  BuildContext context,
  Playlist playlist, {
  MusicSource? source,
  VoidCallback? onOpen,
}) {
  final src = source ?? _readSource(context);
  void open() {
    if (onOpen != null) {
      onOpen();
      return;
    }
    if (src == null || !context.mounted) return;
    Navigator.of(context).push(MaterialPageRoute<void>(
      builder: (_) => Provider<MusicSource>.value(
        value: src,
        child: PlaylistDetailPage(playlist: playlist),
      ),
    ));
  }

  Future<List<Song>> fetch() async {
    if (src == null) return const <Song>[];
    final detail = await src.playlistDetail(playlist.id);
    return detail.tracks;
  }

  final canSubscribe = src != null &&
      src.supports('auth') &&
      src.canWritePlaylists;
  return <ContextMenuItem>[
    ContextMenuItem(
      label: '打开',
      icon: Icons.queue_music_rounded,
      onSelected: open,
    ),
    if (src != null)
      ContextMenuItem(
        label: '播放',
        icon: Icons.play_arrow_rounded,
        onSelected: () =>
            _runWithSongs(context, fetch, action: 'play', emptyText: '歌单里还没有歌曲'),
      ),
    if (canSubscribe)
      ContextMenuItem(
        label: playlist.subscribed ? '取消收藏' : '收藏歌单',
        icon: playlist.subscribed
            ? Icons.bookmark_remove_outlined
            : Icons.bookmark_add_outlined,
        onSelected: () async {
          try {
            await src.playlistSubscribe(playlist.id,
                t: playlist.subscribed ? 0 : 1);
            if (!context.mounted) return;
            _toast(context, playlist.subscribed ? '已取消收藏' : '已收藏歌单');
          } catch (e) {
            if (!context.mounted) return;
            _toast(context, '操作失败：$e');
          }
        },
      ),
    if (src != null)
      ContextMenuItem(
        label: '下一首播放',
        icon: Icons.playlist_play_rounded,
        onSelected: () => _runWithSongs(context, fetch, action: 'next'),
      ),
    if (src != null)
      ContextMenuItem(
        label: '添加到播放队列',
        icon: Icons.playlist_add_rounded,
        onSelected: () => _runWithSongs(context, fetch, action: 'queue'),
      ),
  ];
}

/// 在线专辑卡片右键菜单：打开、播放、下一首播放、加入队列。
List<ContextMenuItem> onlineAlbumContextMenuItems(
  BuildContext context,
  SourceAlbum album, {
  MusicSource? source,
  VoidCallback? onOpen,
}) {
  final src = source ?? _readSource(context);
  void open() {
    if (onOpen != null) {
      onOpen();
      return;
    }
    if (src == null || !context.mounted) return;
    Navigator.of(context).push(MaterialPageRoute<void>(
      builder: (_) => Provider<MusicSource>.value(
        value: src,
        child: AlbumPage(albumId: album.id, albumName: album.name),
      ),
    ));
  }

  Future<List<Song>> fetch() async {
    if (src == null) return const <Song>[];
    final detail = await src.albumDetail(album.id);
    return detail.tracks;
  }

  return <ContextMenuItem>[
    ContextMenuItem(
      label: '打开',
      icon: Icons.album_outlined,
      onSelected: open,
    ),
    if (src != null)
      ContextMenuItem(
        label: '播放',
        icon: Icons.play_arrow_rounded,
        onSelected: () =>
            _runWithSongs(context, fetch, action: 'play', emptyText: '专辑里还没有歌曲'),
      ),
    if (src != null)
      ContextMenuItem(
        label: '下一首播放',
        icon: Icons.playlist_play_rounded,
        onSelected: () => _runWithSongs(context, fetch, action: 'next'),
      ),
    if (src != null)
      ContextMenuItem(
        label: '添加到播放队列',
        icon: Icons.playlist_add_rounded,
        onSelected: () => _runWithSongs(context, fetch, action: 'queue'),
      ),
  ];
}

/// 在线歌手卡片右键菜单：打开、播放热门歌曲、下一首播放、加入队列。
List<ContextMenuItem> onlineArtistContextMenuItems(
  BuildContext context,
  SourceArtist artist, {
  MusicSource? source,
  VoidCallback? onOpen,
}) {
  final src = source ?? _readSource(context);
  void open() {
    if (onOpen != null) {
      onOpen();
      return;
    }
    if (src == null || !context.mounted) return;
    Navigator.of(context).push(MaterialPageRoute<void>(
      builder: (_) => Provider<MusicSource>.value(
        value: src,
        child: ArtistPage(artistId: artist.id, artistName: artist.name),
      ),
    ));
  }

  Future<List<Song>> fetch() async {
    if (src == null) return const <Song>[];
    final page = await src.artistSongs(artist.id, limit: 30);
    return page.items;
  }

  return <ContextMenuItem>[
    ContextMenuItem(
      label: '打开',
      icon: Icons.person_outline_rounded,
      onSelected: open,
    ),
    if (src != null)
      ContextMenuItem(
        label: '播放',
        icon: Icons.play_arrow_rounded,
        onSelected: () =>
            _runWithSongs(context, fetch, action: 'play', emptyText: '暂时没有歌曲'),
      ),
    if (src != null)
      ContextMenuItem(
        label: '下一首播放',
        icon: Icons.playlist_play_rounded,
        onSelected: () => _runWithSongs(context, fetch, action: 'next'),
      ),
    if (src != null)
      ContextMenuItem(
        label: '添加到播放队列',
        icon: Icons.playlist_add_rounded,
        onSelected: () => _runWithSongs(context, fetch, action: 'queue'),
      ),
  ];
}

/// 播客卡片右键菜单：打开、播放最新一期、下一首播放、加入队列。
List<ContextMenuItem> onlinePodcastContextMenuItems(
  BuildContext context,
  SourcePodcastShow show, {
  MusicSource? source,
  VoidCallback? onOpen,
}) {
  final src = source ?? _readSource(context);
  void open() {
    if (onOpen != null) {
      onOpen();
      return;
    }
    if (src == null || !context.mounted) return;
    Navigator.of(context).push(MaterialPageRoute<void>(
      builder: (_) => Provider<MusicSource>.value(
        value: src,
        child: AlbumPage(albumId: show.id, albumName: show.name),
      ),
    ));
  }

  Future<List<Song>> fetch() async {
    if (src == null) return const <Song>[];
    final episodes = await src.podcastEpisodes(
      show.id,
      limit: 30,
      showName: show.name,
    );
    return [for (final e in episodes) e.song];
  }

  return <ContextMenuItem>[
    ContextMenuItem(
      label: '打开',
      icon: Icons.podcasts_rounded,
      onSelected: open,
    ),
    if (src != null)
      ContextMenuItem(
        label: '播放',
        icon: Icons.play_arrow_rounded,
        onSelected: () =>
            _runWithSongs(context, fetch, action: 'play', emptyText: '还没有节目'),
      ),
    if (src != null)
      ContextMenuItem(
        label: '下一首播放',
        icon: Icons.playlist_play_rounded,
        onSelected: () => _runWithSongs(context, fetch, action: 'next'),
      ),
    if (src != null)
      ContextMenuItem(
        label: '添加到播放队列',
        icon: Icons.playlist_add_rounded,
        onSelected: () => _runWithSongs(context, fetch, action: 'queue'),
      ),
  ];
}
