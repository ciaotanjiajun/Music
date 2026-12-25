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

/// 歌单的业务归属类型（在线源协议 v1 可选字段 `kind`）。
///
/// 新插件必须在 `playlist.user` / `playlist.get` 的歌单 DTO 中显式返回；
/// 旧插件未返回时宿主仅在兼容层根据既有字段兜底推断。
enum PlaylistKind {
  liked('liked'),
  created('created'),
  collected('collected'),
  systemDefault('systemDefault'),
  other('other');

  const PlaylistKind(this.wire);

  /// 协议 JSON 中的字符串值。
  final String wire;

  static PlaylistKind? tryParse(Object? raw) {
    final value = (raw ?? '').toString().trim();
    if (value.isEmpty) return null;
    for (final kind in PlaylistKind.values) {
      if (kind.wire == value) return kind;
    }
    return null;
  }
}

class Playlist {
  final int id;
  final String name;
  final String coverUrl;
  final int trackCount;
  final String creatorName;

  /// 旧协议字段：是否收藏/订阅他人的歌单。
  ///
  /// 新插件应同时返回 [kind]；此字段保留用于兼容旧宿主和旧插件。
  final bool subscribed;

  /// 歌单语义类型；旧插件可能为 null。
  final PlaylistKind? kind;

  const Playlist({
    required this.id,
    required this.name,
    required this.coverUrl,
    required this.trackCount,
    required this.creatorName,
    required this.subscribed,
    this.kind,
  });

  /// 在线源协议 v1 的 Playlist 结构：
  /// `{id, name, coverUrl, trackCount, creatorName, subscribed, kind?}`。
  factory Playlist.fromJson(Map<String, dynamic> json) => Playlist(
        id: (json['id'] as num?)?.toInt() ?? 0,
        name: (json['name'] ?? '').toString(),
        coverUrl: (json['coverUrl'] ?? '').toString(),
        trackCount: (json['trackCount'] as num?)?.toInt() ?? 0,
        creatorName: (json['creatorName'] ?? '').toString(),
        subscribed: json['subscribed'] == true,
        kind: PlaylistKind.tryParse(json['kind']),
      );

  Map<String, dynamic> toSourceJson() => {
        'id': id,
        'name': name,
        'coverUrl': coverUrl,
        'trackCount': trackCount,
        'creatorName': creatorName,
        'subscribed': subscribed,
        if (kind != null) 'kind': kind!.wire,
      };
}

/// 旧版插件没有 `kind` 时的兼容口径。
///
/// 这是给未升级插件用的最后兜底，新插件一旦返回 `kind`，宿主不再看歌单名
/// 或 `subscribed` 来猜测归属。
bool _legacyLikedPlaylistName(String name) {
  final n = name.trim();
  if (n.isEmpty) return false;
  if (n == '我喜欢' || n == '我喜欢的音乐' || n == '我喜欢的歌单') return true;
  return n.endsWith('喜欢的音乐') || n.endsWith('我喜欢的歌单');
}

extension PlaylistSemantics on Playlist {
  /// 统一业务类型：显式 `kind` 优先；缺省时才走旧插件兼容推断。
  PlaylistKind get effectiveKind {
    if (kind != null) return kind!;
    if (_legacyLikedPlaylistName(name)) return PlaylistKind.liked;
    return subscribed ? PlaylistKind.collected : PlaylistKind.created;
  }

  bool get isLikedPlaylist => effectiveKind == PlaylistKind.liked;
  bool get isCreatedPlaylist => effectiveKind == PlaylistKind.created;
  bool get isCollectedPlaylist => effectiveKind == PlaylistKind.collected;
  bool get isSystemDefaultPlaylist =>
      effectiveKind == PlaylistKind.systemDefault;

  /// 支持重命名 / 删除歌单信息。
  bool get canEditPlaylistInfo => effectiveKind == PlaylistKind.created;

  /// 支持取消收藏。
  bool get canUnsubscribePlaylist => effectiveKind == PlaylistKind.collected;

  /// 支持增删曲目、排序；系统默认收藏按平台能力可能允许管理曲目。
  bool get canManagePlaylistTracks =>
      effectiveKind == PlaylistKind.created ||
      effectiveKind == PlaylistKind.systemDefault;

  /// 可作为「添加到歌单」的目标。
  bool get canAddToPlaylist => canManagePlaylistTracks;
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