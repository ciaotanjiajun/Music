/// 与来源无关的音乐领域模型。
///
/// 这些类型是主程序与插件之间的**契约**：插件只需按 PLUGIN_PROTOCOL 返回
/// 同名字段，主程序不关心背后是网易云、本地文件还是别的东西。
///
/// 原则：所有 id 都带 `sourceId` 前缀语义 —— 单曲的 [SourceTrack.uid] 在全局唯一，
/// 形如 `netease:1234567`，避免不同插件撞号。
library;

/// 一个可播放的曲目。
class SourceTrack {
  const SourceTrack({
    required this.sourceId,
    required this.id,
    required this.title,
    this.artists = const [],
    this.album = '',
    this.albumId,
    this.durationMs = 0,
    this.coverUrl,
    this.fee = 0,
    this.available = true,
    this.extra = const {},
  });

  /// 插件 id，如 `netease`。
  final String sourceId;

  /// 插件内唯一 id（字符串，兼容数字与哈希两种风格）。
  final String id;

  final String title;
  final List<String> artists;
  final String album;
  final String? albumId;
  final int durationMs;
  final String? coverUrl;

  /// 0 免费 / 1 VIP / 4 付费专辑 / 8 低音质试听 —— 沿用网易云语义，其他插件可置 0。
  final int fee;

  /// 当前账号能否完整播放。
  final bool available;

  /// 插件私有字段，主程序原样透传（例如原始 JSON 里的音质信息）。
  final Map<String, Object?> extra;

  /// 全局唯一键：`<sourceId>:<id>`。
  String get uid => '$sourceId:$id';

  static SourceTrack? fromJson(String sourceId, Object? raw) {
    if (raw is! Map) return null;
    final id = raw['id']?.toString();
    if (id == null || id.isEmpty) return null;
    final artists = <String>[];
    final a = raw['artists'];
    if (a is List) {
      for (final e in a) {
        if (e is Map) {
          final n = (e['name'] ?? e['artistName'] ?? '').toString();
          if (n.isNotEmpty) artists.add(n);
        } else if (e is String && e.isNotEmpty) {
          artists.add(e);
        }
      }
    }
    return SourceTrack(
      sourceId: sourceId,
      id: id,
      title: (raw['title'] ?? raw['name'] ?? '').toString(),
      artists: artists,
      album: (raw['album'] ?? '').toString(),
      albumId: raw['albumId']?.toString(),
      durationMs: (raw['durationMs'] as num?)?.toInt() ?? 0,
      coverUrl: raw['coverUrl']?.toString(),
      fee: (raw['fee'] as num?)?.toInt() ?? 0,
      available: raw['available'] != false,
      extra: (raw['extra'] as Map?)?.cast<String, Object?>() ?? const {},
    );
  }

  Map<String, Object?> toJson() => {
        'id': id,
        'title': title,
        'artists': [for (final n in artists) {'name': n}],
        'album': album,
        if (albumId != null) 'albumId': albumId,
        'durationMs': durationMs,
        if (coverUrl != null) 'coverUrl': coverUrl,
        'fee': fee,
        'available': available,
        if (extra.isNotEmpty) 'extra': extra,
      };
}

/// 播放地址。
class SourceStream {
  const SourceStream({
    required this.url,
    this.headers = const {},
    this.format = 'mp3',
    this.bitrate = 0,
    this.expiresAt,
  });

  final String url;
  final Map<String, String> headers;
  final String format;
  final int bitrate;

  /// 链接过期时间；为空表示长期有效。
  final DateTime? expiresAt;

  bool get expired =>
      expiresAt != null && DateTime.now().isAfter(expiresAt!);

  static SourceStream? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final url = raw['url']?.toString();
    if (url == null || url.isEmpty) return null;
    final h = <String, String>{};
    final rawH = raw['headers'];
    if (rawH is Map) {
      rawH.forEach((k, v) => h['$k'] = '$v');
    }
    return SourceStream(
      url: url,
      headers: h,
      format: (raw['format'] ?? 'mp3').toString(),
      bitrate: (raw['bitrate'] as num?)?.toInt() ?? 0,
      expiresAt: DateTime.tryParse((raw['expiresAt'] ?? '').toString()),
    );
  }
}

/// 一行歌词。
class SourceLyricLine {
  const SourceLyricLine(this.timeMs, this.text, {this.translation, this.romaji});

  final int timeMs;
  final String text;
  final String? translation;
  final String? romaji;

  static SourceLyricLine? fromJson(Object? raw) {
    if (raw is! Map) return null;
    return SourceLyricLine(
      (raw['timeMs'] as num?)?.toInt() ?? 0,
      (raw['text'] ?? '').toString(),
      translation: raw['translation']?.toString(),
      romaji: raw['romaji']?.toString(),
    );
  }
}

/// 歌单（含「我喜欢的音乐」这类特殊歌单）。
class SourcePlaylist {
  const SourcePlaylist({
    required this.id,
    required this.name,
    this.coverUrl,
    this.trackCount = 0,
    this.creator = '',
    this.special = false,
  });

  final String id;
  final String name;
  final String? coverUrl;
  final int trackCount;
  final String creator;

  /// 特殊歌单（每日推荐、私人 FM、喜欢列表）不允许改名/删除。
  final bool special;

  static SourcePlaylist? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final id = raw['id']?.toString();
    if (id == null) return null;
    return SourcePlaylist(
      id: id,
      name: (raw['name'] ?? '').toString(),
      coverUrl: raw['coverUrl']?.toString(),
      trackCount: (raw['trackCount'] as num?)?.toInt() ?? 0,
      creator: (raw['creator'] ?? '').toString(),
      special: raw['special'] == true,
    );
  }
}

/// 分页结果。
class SourcePage<T> {
  const SourcePage({required this.items, this.total = 0, this.hasMore = false});
  final List<T> items;
  final int total;
  final bool hasMore;
}

/// 插件登录态。
class SourceAccount {
  const SourceAccount({
    this.loggedIn = false,
    this.userId = '',
    this.nickname = '',
    this.avatarUrl,
    this.vip = false,
  });

  final bool loggedIn;
  final String userId;
  final String nickname;
  final String? avatarUrl;
  final bool vip;

  static const SourceAccount anonymous = SourceAccount();

  static SourceAccount fromJson(Object? raw) {
    if (raw is! Map) return anonymous;
    return SourceAccount(
      loggedIn: raw['loggedIn'] == true,
      userId: (raw['userId'] ?? '').toString(),
      nickname: (raw['nickname'] ?? '').toString(),
      avatarUrl: raw['avatarUrl']?.toString(),
      vip: raw['vip'] == true,
    );
  }
}

/// 二维码登录会话。
class SourceQrSession {
  const SourceQrSession({required this.key, required this.qrContent, this.expiresInMs = 0});

  final String key;
  final String qrContent;
  final int expiresInMs;

  static SourceQrSession? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final key = raw['key']?.toString();
    final content = raw['qrContent']?.toString();
    if (key == null || content == null) return null;
    return SourceQrSession(
      key: key,
      qrContent: content,
      expiresInMs: (raw['expiresInMs'] as num?)?.toInt() ?? 0,
    );
  }
}

/// 二维码轮询状态。
enum QrStatus { waiting, scanned, authorized, expired, failed }

class SourceQrPoll {
  const SourceQrPoll(this.status, {this.account, this.message});

  final QrStatus status;
  final SourceAccount? account;
  final String? message;

  static SourceQrPoll fromJson(Object? raw) {
    if (raw is! Map) return const SourceQrPoll(QrStatus.failed, message: '空响应');
    final s = (raw['status'] ?? '').toString();
    final status = switch (s) {
      'waiting' => QrStatus.waiting,
      'scanned' => QrStatus.scanned,
      'authorized' => QrStatus.authorized,
      'expired' => QrStatus.expired,
      _ => QrStatus.failed,
    };
    return SourceQrPoll(
      status,
      account: raw['account'] == null ? null : SourceAccount.fromJson(raw['account']),
      message: raw['message']?.toString(),
    );
  }
}
