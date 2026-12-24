/// 本地曲目实体：以文件路径为主键的稳定记录。
///
/// 设计约束（S1）：
/// - **纯 Dart**，不依赖 Flutter、不依赖任何在线源，断网可用；
/// - 只描述「这一个文件是什么」，不掺播放状态、不掺 UI 偏好；
/// - 序列化必须稳定：索引落盘后重启读回，字段一个都不能漂。
library;

import '../models/models.dart';

/// FNV-1a 32 位：给本地文件一个**跨进程稳定**的 id。
///
/// 不能用 `String.hashCode`——Dart 的字符串哈希不保证跨进程一致，
/// 索引落盘后重启就换 id，红心/播放统计这类按 id 关联的数据会全部错位。
int fnv1a(String s) {
  var hash = 0x811C9DC5;
  for (final unit in s.codeUnits) {
    hash ^= unit;
    hash = (hash * 0x01000193) & 0xFFFFFFFF;
  }
  return hash & 0x7FFFFFFF;
}

/// 一个本地音频文件。
class LocalTrack {
  const LocalTrack({
    required this.path,
    required this.title,
    this.artists = const [],
    this.album = '',
    this.albumArtist = '',
    this.genre = '',
    this.trackNo = 0,
    this.discNo = 0,
    this.year = 0,
    this.durationMs = 0,
    this.bitrate = 0,
    this.sampleRate = 0,
    this.channels = 0,
    this.sizeBytes = 0,
    this.modifiedMs = 0,
    this.coverPath = '',
    this.hasLyrics = false,
    this.tagPending = false,
    this.sourceId = '',
  });

  /// 绝对路径。曲目的全局主键（大小写归一后比较）。
  final String path;

  final String title;
  final List<String> artists;

  /// 专辑名；空串表示无专辑信息。
  final String album;

  /// 专辑艺术家（ID3 TPE2 / FLAC ALBUMARTIST）；空串回落到首位艺术家。
  final String albumArtist;
  final String genre;

  /// 音轨号 / 碟号 / 年份；0 表示未知。
  final int trackNo;
  final int discNo;
  final int year;

  final int durationMs;

  /// 码率（bps）；0 表示未取到。
  final int bitrate;
  final int sampleRate;
  final int channels;

  final int sizeBytes;
  final int modifiedMs;

  /// 内嵌封面解析后落地的缓存文件路径；空串表示无封面。
  final String coverPath;

  /// 是否有可用的歌词（内嵌或同名 `.lrc`）。只存布尔，**歌词正文不进索引**：
  /// 上千首歌的歌词全塞进 index.json 会让索引膨胀几十 MB，正文改成播放时按需读。
  final bool hasLyrics;

  /// 加密格式在扫描阶段为了秒开曲库先按文件名落占位条目，标签仍在后台解码补齐。
  /// 该标记随索引持久化：应用在补齐完成前退出时，下次启动会继续补齐而不是永远停在占位。
  final bool tagPending;

  /// 下载/导入来源插件 id（旁挂 `.music.json` 的 `sourceId`）；空串表示未知。
  final String sourceId;

  /// 主键：路径小写归一。
  String get key => path.toLowerCase();

  /// 稳定数字 id（供 `Song.id` 与按 id 关联的集合使用）。
  int get numericId => fnv1a(key);

  /// 扩展名（小写，含点）。
  String get extension {
    final dot = path.lastIndexOf('.');
    return dot < 0 ? '' : path.substring(dot).toLowerCase();
  }

  String get fileName {
    final i = path.lastIndexOf(RegExp(r'[\\/]'));
    return i < 0 ? path : path.substring(i + 1);
  }

  /// 所在目录。
  String get folder {
    final i = path.lastIndexOf(RegExp(r'[\\/]'));
    return i <= 0 ? path : path.substring(0, i);
  }

  /// 排序用艺术家名：优先专辑艺术家，其次首位艺术家。
  String get sortArtist =>
      albumArtist.isNotEmpty ? albumArtist : (artists.isEmpty ? '' : artists.first);

  /// 专辑分组键：同名不同艺术家必须是两张专辑，故带上专辑艺术家。
  String get albumKey =>
      '${album.isEmpty ? '' : album}\u0000${sortArtist.isEmpty ? '' : sortArtist}';

  String get artistText => artists.isEmpty ? '未知歌手' : artists.join(' / ');

  /// 是否带着可用的元数据（标题不是从文件名硬拆出来的）。
  bool get hasTagTitle => title.isNotEmpty;

  /// 转成界面通用的 [Song]。
  ///
  /// `coverUrl` 直接放**本地封面文件路径**（内嵌封面已落地到 `library\covers\`）：
  /// `sourceImage` / 取色器 / 媒体卡缩略图都按「先判断是不是本地文件」处理，
  /// 因此播放页、迷你条、队列、SMTC 都能显示本地封面，不用各处再判一次平台。
  Song toSong() => Song(
        id: numericId,
        name: title,
        // 无艺人时给「未知歌手」而不是空列表：媒体卡（SMTC）与迷你条拿到的是
        // 同一份数据，空列表会让系统卡片那一行直接空着。
        artists: artists.isEmpty ? const ['未知歌手'] : artists,
        album: album.isEmpty ? '未知专辑' : album,
        coverUrl: coverPath,
        durationMs: durationMs,
        filePath: path,
        sourceId: sourceId,
      );

  Map<String, Object?> toJson() => {
        'path': path,
        'title': title,
        if (artists.isNotEmpty) 'artists': artists,
        if (album.isNotEmpty) 'album': album,
        if (albumArtist.isNotEmpty) 'albumArtist': albumArtist,
        if (genre.isNotEmpty) 'genre': genre,
        if (trackNo != 0) 'trackNo': trackNo,
        if (discNo != 0) 'discNo': discNo,
        if (year != 0) 'year': year,
        'durationMs': durationMs,
        if (bitrate != 0) 'bitrate': bitrate,
        if (sampleRate != 0) 'sampleRate': sampleRate,
        if (channels != 0) 'channels': channels,
        'sizeBytes': sizeBytes,
        'modifiedMs': modifiedMs,
        if (coverPath.isNotEmpty) 'coverPath': coverPath,
        if (hasLyrics) 'hasLyrics': true,
        if (tagPending) 'tagPending': true,
        if (sourceId.isNotEmpty) 'sourceId': sourceId,
      };

  static LocalTrack? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final path = raw['path']?.toString() ?? '';
    if (path.isEmpty) return null;
    final artists = <String>[];
    final a = raw['artists'];
    if (a is List) {
      for (final e in a) {
        final s = e?.toString() ?? '';
        if (s.isNotEmpty) artists.add(s);
      }
    }
    int intOf(Object? v) => v is num ? v.toInt() : 0;
    String strOf(Object? v) => v?.toString() ?? '';
    return LocalTrack(
      path: path,
      title: strOf(raw['title']),
      artists: artists,
      album: strOf(raw['album']),
      albumArtist: strOf(raw['albumArtist']),
      genre: strOf(raw['genre']),
      trackNo: intOf(raw['trackNo']),
      discNo: intOf(raw['discNo']),
      year: intOf(raw['year']),
      durationMs: intOf(raw['durationMs']),
      bitrate: intOf(raw['bitrate']),
      sampleRate: intOf(raw['sampleRate']),
      channels: intOf(raw['channels']),
      sizeBytes: intOf(raw['sizeBytes']),
      modifiedMs: intOf(raw['modifiedMs']),
      coverPath: strOf(raw['coverPath']),
      hasLyrics: raw['hasLyrics'] == true,
      tagPending: raw['tagPending'] == true,
      sourceId: strOf(raw['sourceId']).trim(),
    );
  }

  LocalTrack copyWith({
    String? title,
    List<String>? artists,
    String? album,
    String? albumArtist,
    String? genre,
    int? trackNo,
    int? discNo,
    int? year,
    int? durationMs,
    int? bitrate,
    int? sampleRate,
    int? channels,
    int? sizeBytes,
    int? modifiedMs,
    String? coverPath,
    bool? hasLyrics,
    bool? tagPending,
    String? sourceId,
  }) =>
      LocalTrack(
        path: path,
        title: title ?? this.title,
        artists: artists ?? this.artists,
        album: album ?? this.album,
        albumArtist: albumArtist ?? this.albumArtist,
        genre: genre ?? this.genre,
        trackNo: trackNo ?? this.trackNo,
        discNo: discNo ?? this.discNo,
        year: year ?? this.year,
        durationMs: durationMs ?? this.durationMs,
        bitrate: bitrate ?? this.bitrate,
        sampleRate: sampleRate ?? this.sampleRate,
        channels: channels ?? this.channels,
        sizeBytes: sizeBytes ?? this.sizeBytes,
        modifiedMs: modifiedMs ?? this.modifiedMs,
        coverPath: coverPath ?? this.coverPath,
        hasLyrics: hasLyrics ?? this.hasLyrics,
        tagPending: tagPending ?? this.tagPending,
        sourceId: sourceId ?? this.sourceId,
      );
}

/// 专辑聚合（界面「专辑」页签用）。
class AlbumBucket {
  AlbumBucket({required this.name, required this.artist, required this.tracks});

  final String name;
  final String artist;
  final List<LocalTrack> tracks;

  String get key => '$name\u0000$artist';
  int get year =>
      tracks.map((t) => t.year).firstWhere((y) => y > 0, orElse: () => 0);

  /// 专辑封面：取第一首有封面的曲目。
  String get coverPath =>
      tracks.map((t) => t.coverPath).firstWhere((p) => p.isNotEmpty, orElse: () => '');
}

/// 艺术家聚合（界面「艺术家」页签用）。
class ArtistBucket {
  ArtistBucket({required this.name, required this.tracks});

  final String name;
  final List<LocalTrack> tracks;

  int get albumCount => tracks.map((t) => t.albumKey).toSet().length;
  String get coverPath =>
      tracks.map((t) => t.coverPath).firstWhere((p) => p.isNotEmpty, orElse: () => '');

  /// 该艺术家的专辑（按年份、专辑名排序）。
  ///
  /// 艺术家页要「先列专辑、再列歌」，聚合逻辑留在模型层，页面不再自己 groupBy。
  List<AlbumBucket> get albums {
    final map = <String, List<LocalTrack>>{};
    for (final t in tracks) {
      map.putIfAbsent(t.albumKey, () => <LocalTrack>[]).add(t);
    }
    final out = <AlbumBucket>[];
    map.forEach((_, group) {
      group.sort((a, b) {
        if (a.discNo != b.discNo) return a.discNo.compareTo(b.discNo);
        if (a.trackNo != b.trackNo) return a.trackNo.compareTo(b.trackNo);
        return a.title.toLowerCase().compareTo(b.title.toLowerCase());
      });
      final first = group.first;
      out.add(AlbumBucket(
        name: first.album.isEmpty ? '未知专辑' : first.album,
        artist: first.sortArtist.isEmpty ? name : first.sortArtist,
        tracks: group,
      ));
    });
    out.sort((a, b) {
      if (a.year != b.year) {
        // 有年份的排前面，同年按名称。
        if (a.year == 0) return 1;
        if (b.year == 0) return -1;
        return a.year.compareTo(b.year);
      }
      return a.name.toLowerCase().compareTo(b.name.toLowerCase());
    });
    return out;
  }
}

/// 文件夹聚合（界面「文件夹」页签用）。
class FolderBucket {
  FolderBucket({required this.path, required this.tracks});

  final String path;
  final List<LocalTrack> tracks;

  String get name {
    final i = path.lastIndexOf(RegExp(r'[\\/]'));
    return i < 0 || i == path.length - 1 ? path : path.substring(i + 1);
  }
}
