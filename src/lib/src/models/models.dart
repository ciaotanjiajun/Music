/// 数据模型：歌曲 / 歌单 / 用户资料。
library;

/// 取第一个非空字符串（接口里 picUrl 常为 null 或空串，空串不能当有效值）。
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

  /// 本地文件路径（本地曲库用，非空表示直接播本地文件）。
  final String? filePath;

  const Song({
    required this.id,
    required this.name,
    required this.artists,
    required this.album,
    required this.coverUrl,
    required this.durationMs,
    this.artistIds = const [],
    this.albumId = 0,
    this.filePath,
  });

  String get artistText =>
      artists.isEmpty ? '未知歌手' : artists.join(' / ');

  Duration get duration => Duration(milliseconds: durationMs);

  /// 兼容两种字段风格：
  /// v6/v3 新接口 `ar` / `al` / `dt`，旧接口 `artists` / `album` / `duration`。
  factory Song.fromJson(Map<String, dynamic> json) {
    final artists = <String>[];
    final artistIds = <int>[];
    final ar = json['ar'] ?? json['artists'];
    if (ar is List) {
      for (final a in ar) {
        if (a is Map && a['name'] != null) {
          artists.add(a['name'].toString());
          artistIds.add((a['id'] as num?)?.toInt() ?? 0);
        }
      }
    }

    Map<String, dynamic>? albumMap;
    final al = json['al'] ?? json['album'];
    if (al is Map<String, dynamic>) albumMap = al;

    final dt = json['dt'] ?? json['duration'] ?? 0;

    return Song(
      id: (json['id'] as num?)?.toInt() ?? 0,
      name: (json['name'] ?? '').toString(),
      artists: artists,
      artistIds: artistIds,
      album: (albumMap?['name'] ?? '').toString(),
      albumId: (albumMap?['id'] as num?)?.toInt() ?? 0,
      coverUrl: _firstNonEmpty([
        albumMap?['picUrl'],
        json['picUrl'],
        json['coverImgUrl'],
        json['blurPicUrl'],
      ]),
      durationMs: (dt as num?)?.toInt() ?? 0,
    );
  }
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

  factory Playlist.fromJson(Map<String, dynamic> json) {
    final creator = json['creator'];
    return Playlist(
      id: (json['id'] as num?)?.toInt() ?? 0,
      name: (json['name'] ?? '').toString(),
      coverUrl: (json['coverImgUrl'] ?? json['picUrl'] ?? '').toString(),
      trackCount: (json['trackCount'] as num?)?.toInt() ?? 0,
      creatorName: creator is Map ? (creator['nickname'] ?? '').toString() : '',
      subscribed: json['subscribed'] == true,
    );
  }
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
