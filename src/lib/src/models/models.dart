/// 数据模型：歌曲 / 歌单 / 用户资料。
library;

/// 取第一个非空字符串。
String _firstNonEmpty(List<dynamic> vals) {
  for (final v in vals) {
    final s = (v ?? '').toString().trim();
    if (s.isNotEmpty) return s;
  }
  return '';
}

class Song {
  final int id;
  final String name;
  final List<String> artists;
  final String album;
  final String coverUrl;
  final int durationMs;

  /// 歌手 id 列表（与 [artists] 顺序对应，供「查看歌手」跳转；可能为空）。
  final List<int> artistIds;

  /// 专辑 id（供「查看专辑」跳转；0 表示未知）。
  final int albumId;

  /// 网易云 MV id（0 表示无 MV；仅在线源提供）。
  final int mvId;

  /// 本地文件路径（本地曲库用，非空表示直接播本地文件）。
  final String? filePath;

  /// 在线曲目所属插件 id（本地曲目为空）；用于多插件并存时把取流请求
  /// 路由回真正产出这首歌的插件。
  final String sourceId;

  /// 曲目标签（机器可读 key，见 `ui/song_tags.dart` 的映射表）：
  /// `original` 原曲 / `vip` 会员 / `sq` 无损 / `hires` 高解析 / `exclusive` 独家 …
  /// 由在线源在 Track 里给，本地曲目为空。
  final List<String> tags;

  const Song({
    required this.id,
    required this.name,
    required this.artists,
    required this.album,
    required this.coverUrl,
    required this.durationMs,
    this.artistIds = const [],
    this.albumId = 0,
    this.mvId = 0,
    this.filePath,
    this.sourceId = '',
    this.tags = const [],
  });

  Song withSource(String sourceId) => Song(
        id: id,
        name: name,
        artists: artists,
        album: album,
        coverUrl: coverUrl,
        durationMs: durationMs,
        artistIds: artistIds,
        albumId: albumId,
        mvId: mvId,
        filePath: filePath,
        sourceId: sourceId,
        tags: tags,
      );

  String get artistText =>
      artists.isEmpty ? '未知歌手' : artists.join(' / ');

  Duration get duration => Duration(milliseconds: durationMs);

  /// 在线源协议 v1 的 Track 结构（与具体音乐源无关的规范字段）：
  /// `{id, name, artists:[{id,name}], albumId, albumName, coverUrl, durationMs}`。
  factory Song.fromJson(Map<String, dynamic> json) {
    final artists = <String>[];
    final artistIds = <int>[];
    final list = json['artists'];
    if (list is List) {
      for (final a in list) {
        if (a is Map) {
          final name = (a['name'] ?? '').toString();
          if (name.isNotEmpty) {
            artists.add(name);
            artistIds.add((a['id'] as num?)?.toInt() ?? 0);
          }
        } else if (a != null) {
          final name = a.toString().trim();
          if (name.isNotEmpty) {
            artists.add(name);
            artistIds.add(0);
          }
        }
      }
    }
    return Song(
      id: (json['id'] as num?)?.toInt() ?? 0,
      name: (json['name'] ?? '').toString(),
      artists: artists,
      artistIds: artistIds,
      album: (json['albumName'] ?? '').toString(),
      albumId: (json['albumId'] as num?)?.toInt() ?? 0,
      coverUrl: _firstNonEmpty([json['coverUrl'], json['albumCoverUrl']]),
      durationMs: (json['durationMs'] as num?)?.toInt() ?? 0,
      mvId: (json['mvId'] as num?)?.toInt() ?? 0,
      sourceId: (json['sourceId'] ?? '').toString().trim(),
      tags: _parseTags(json['tags']),
    );
  }

  static List<String> _parseTags(Object? raw) {
    if (raw is! List) return const [];
    final out = <String>[];
    for (final e in raw) {
      final key = e?.toString().trim() ?? '';
      if (key.isNotEmpty && !out.contains(key)) out.add(key);
    }
    return out;
  }

  Map<String, dynamic> toSourceJson() => {
        'id': id,
        'name': name,
        'artists': [
          for (var i = 0; i < artists.length; i++)
            {
              'id': i < artistIds.length ? artistIds[i] : 0,
              'name': artists[i],
            },
        ],
        'albumId': albumId,
        'albumName': album,
        'coverUrl': coverUrl,
        'durationMs': durationMs,
        'mvId': mvId,
        if (sourceId.trim().isNotEmpty) 'sourceId': sourceId.trim(),
      };
}

class Playlist {
  final int id;
  final String name;
  final String coverUrl;
  final int trackCount;
  final String creatorName;
  final bool subscribed;

  const Playlist({
    required this.id,
    required this.name,
    required this.coverUrl,
    required this.trackCount,
    required this.creatorName,
    required this.subscribed,
  });

  /// 在线源协议 v1 的 Playlist 结构：
  /// `{id, name, coverUrl, trackCount, creatorName, subscribed}`。
  factory Playlist.fromJson(Map<String, dynamic> json) => Playlist(
        id: (json['id'] as num?)?.toInt() ?? 0,
        name: (json['name'] ?? '').toString(),
        coverUrl: (json['coverUrl'] ?? '').toString(),
        trackCount: (json['trackCount'] as num?)?.toInt() ?? 0,
        creatorName: (json['creatorName'] ?? '').toString(),
        subscribed: json['subscribed'] == true,
      );

  Map<String, dynamic> toSourceJson() => {
        'id': id,
        'name': name,
        'coverUrl': coverUrl,
        'trackCount': trackCount,
        'creatorName': creatorName,
        'subscribed': subscribed,
      };
}

class UserProfile {
  final int userId;
  final String nickname;
  final String avatarUrl;
  final int vipType;

  const UserProfile({
    required this.userId,
    required this.nickname,
    required this.avatarUrl,
    required this.vipType,
  });

  factory UserProfile.fromJson(Map<String, dynamic> json) => UserProfile(
        userId: (json['userId'] as num?)?.toInt() ?? 0,
        nickname: (json['nickname'] ?? '').toString(),
        avatarUrl: (json['avatarUrl'] ?? '').toString(),
        vipType: (json['vipType'] as num?)?.toInt() ?? 0,
      );
}