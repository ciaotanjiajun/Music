import '../../models/models.dart';

/// 歌词（原文 + 译文 + 罗马音），与来源无关。
class SourceLyric {
  const SourceLyric({
    this.lrc = '',
    this.translated = '',
    this.romaji = '',
    this.yrc = '',
    this.ytlrc = '',
    this.yromalrc = '',
    this.message = '',
  });
  final String lrc;
  final String translated;

  /// 罗马音歌词（网易云 `romalrc`；英语歌一般为空，日语等有）。
  final String romaji;

  /// 逐字/逐词歌词（网易云 YRC：`[行起始ms,行时长ms](词起始ms,词时长ms,标记)文字…`）。
  /// 插件拿不到时为空串，界面回退到行级 LRC 的线性进度。
  final String yrc;

  /// 与 `yrc` 行时间轴对齐的译文 / 罗马音（网易云 `ytlrc` / `yromalrc`，LRC 文本）。
  final String ytlrc;
  final String yromalrc;

  /// 语义化别名：与 `yrc` 配套的译文 / 罗马音。
  String get yTranslated => ytlrc;
  String get yRomaji => yromalrc;

  /// 插件给出的空歌词原因（`lyric.get` 的 `message`，例如「字幕需要登录后查看」
  /// 「该视频没有字幕」）。`lrc` 为空时由界面作为空态文案展示；有歌词时忽略。
  final String message;

  bool get isEmpty => lrc.trim().isEmpty && yrc.trim().isEmpty;
  static const SourceLyric empty = SourceLyric();
}

/// 一条在线播放流：地址 + 拉流所需请求头（由源插件决定，宿主原样使用）。
class SourceStream {
  const SourceStream({required this.url, this.headers = const {}});
  final String url;
  final Map<String, String> headers;

  factory SourceStream.fromJson(Map<String, dynamic> json) => SourceStream(
        url: (json['url'] ?? '').toString(),
        headers: {
          if (json['headers'] is Map)
            for (final e in (json['headers'] as Map).entries)
              if (e.value != null) e.key.toString(): e.value.toString(),
        },
      );
}

/// 播放地址探测结果。
///
/// 不再用单个 bool 表示失败原因：界面/诊断需要区分 HTTP 403、404、206、
/// 超时与网络异常，[statusCode] 有值时可直接按状态码判断。
class StreamProbeResult {
  const StreamProbeResult({
    required this.ok,
    this.statusCode,
    this.error,
  });

  final bool ok;
  final int? statusCode;

  /// 非 HTTP 失败原因：`timeout` / `network` / `invalidUrl`；HTTP 失败时为空。
  final String? error;

  bool get timedOut => error == 'timeout';

  /// 可读诊断文案，不包含任何 Cookie 等敏感请求头。
  String get description {
    if (ok) return statusCode == null ? '可播放' : 'HTTP $statusCode';
    if (statusCode != null) return 'HTTP $statusCode';
    return switch (error) {
      'timeout' => '请求超时',
      'invalidUrl' => '地址无效',
      'network' => '网络错误',
      _ => '探测失败',
    };
  }

  static const StreamProbeResult timeout =
      StreamProbeResult(ok: false, error: 'timeout');
  static const StreamProbeResult network =
      StreamProbeResult(ok: false, error: 'network');
  static const StreamProbeResult invalidUrl =
      StreamProbeResult(ok: false, error: 'invalidUrl');
}

/// `auth.cookie.help` 返回的 Cookie 获取说明。
///
/// 各音源字段名与获取路径由插件定义，主程序不再写死 `MUSIC_U` 等字段。
class CookieHelp {
  const CookieHelp({
    this.mode = 'single',
    this.fields = const [],
    this.summary = '',
    this.steps = '',
    this.placeholder = '',
  });

  /// `single` 单字段即可，`multi` 必须粘贴整串 Cookie。
  final String mode;
  final List<String> fields;
  final String summary;
  final String steps;
  final String placeholder;

  bool get isMulti => mode == 'multi';

  static CookieHelp? tryParse(Object? raw) {
    if (raw is! Map) return null;
    final json = Map<String, dynamic>.from(raw);
    final rawSteps = json['steps'];
    final steps = rawSteps is List
        ? rawSteps
            .map((e) => e.toString().trim())
            .where((e) => e.isNotEmpty)
            .join('\n')
        : (rawSteps ?? '').toString().trim();
    final fields = <String>[];
    if (json['fields'] is List) {
      for (final e in json['fields'] as List) {
        final value = e.toString().trim();
        if (value.isNotEmpty) fields.add(value);
      }
    }
    final help = CookieHelp(
      mode: json['mode'] == 'multi' ? 'multi' : 'single',
      fields: List.unmodifiable(fields),
      summary: (json['summary'] ?? '').toString().trim(),
      steps: steps,
      placeholder: (json['placeholder'] ?? '').toString().trim(),
    );
    if (help.summary.isEmpty &&
        help.steps.isEmpty &&
        help.placeholder.isEmpty &&
        help.fields.isEmpty) {
      return null;
    }
    return help;
  }
}

/// 旧插件可只实现 [MusicSource]；声明并实现 `auth.cookie.help/export` 的
/// 源额外实现本接口，主程序按 `api is CookieAuthSource` 探测，避免破坏旧源。
abstract class CookieAuthSource {
  /// 返回 null 表示插件不支持或未给出有效说明，界面使用通用回退文案。
  Future<CookieHelp?> cookieHelp();

  /// 已登录返回完整 Cookie 字符串；未登录抛 [SourceException]。
  /// 任何日志、错误提示都不得输出完整 Cookie。
  Future<String> exportCookie();
}

/// 扫码通道：id 用于传给插件，label 用于界面展示。
class QrChannel {
  const QrChannel({required this.id, required this.label});
  final String id;
  final String label;
}

/// 二维码登录会话：key 用于轮询，url 生成二维码内容。
/// hint / channel / channels 为可选扩展字段，旧插件不返回时保持原有行为。
class QrSession {
  const QrSession({
    required this.key,
    required this.url,
    this.hint,
    this.channel,
    this.channels = const [],
  });
  final String key;
  final String url;
  final String? hint;
  final String? channel;
  final List<QrChannel> channels;
}

/// 歌单元数据 + 曲目。
class SourcePlaylistDetail {
  const SourcePlaylistDetail({required this.info, this.tracks = const []});
  final Playlist info;
  final List<Song> tracks;
}

/// 用户资料（账号页 / 评论区资料卡 / 关注列表共用）。
class SourceUserInfo {
  const SourceUserInfo({
    this.userId = 0,
    this.nickname = '',
    this.avatarUrl = '',
    this.signature = '',
    this.follows = 0,
    this.followeds = 0,
    this.eventCount = 0,
    this.listenSongs = 0,
    this.birthdayMs = 0,
    this.province = 0,
    this.city = 0,
    this.recentSongs = const [],
  });

  final int userId;
  final String nickname;
  final String avatarUrl;
  final String signature;
  final int follows;
  final int followeds;
  final int eventCount;
  final int listenSongs;
  final int birthdayMs;
  final int province;
  final int city;
  final List<Song> recentSongs;

  factory SourceUserInfo.fromJson(Map<String, dynamic> json,
      {String sourceId = ''}) {
    final songs = <Song>[];
    final raw = json['recentSongs'];
    if (raw is List) {
      for (final e in raw) {
        if (e is Map) {
          var s = Song.fromJson(Map<String, dynamic>.from(e));
          if (sourceId.isNotEmpty) s = s.withSource(sourceId);
          if (s.id != 0) songs.add(s);
        }
      }
    }
    return SourceUserInfo(
      userId: (json['userId'] as num?)?.toInt() ?? 0,
      nickname: (json['nickname'] ?? '').toString(),
      avatarUrl: (json['avatarUrl'] ?? '').toString(),
      signature: (json['signature'] ?? '').toString(),
      follows: (json['follows'] as num?)?.toInt() ?? 0,
      followeds: (json['followeds'] as num?)?.toInt() ?? 0,
      eventCount: (json['eventCount'] as num?)?.toInt() ?? 0,
      listenSongs: (json['listenSongs'] as num?)?.toInt() ?? 0,
      birthdayMs: (json['birthdayMs'] as num?)?.toInt() ?? 0,
      province: (json['province'] as num?)?.toInt() ?? 0,
      city: (json['city'] as num?)?.toInt() ?? 0,
      recentSongs: songs,
    );
  }
}

/// 用户动态（关注 / 粉丝 / 动态页共用）。
class SourceEvent {
  const SourceEvent({
    this.id = '',
    this.type = '',
    this.text = '',
    this.timeMs = 0,
    this.imageUrls = const [],
  });

  final Object id;
  final String type;
  final String text;
  final int timeMs;
  final List<String> imageUrls;

  factory SourceEvent.fromJson(Map<String, dynamic> json) {
    final rawImages = json['imageUrls'] ?? json['pics'];
    final images = <String>[];
    if (rawImages is List) {
      for (final e in rawImages) {
        String url = '';
        if (e is String) {
          url = e.trim();
        } else if (e is Map) {
          url = (e['url'] ?? e['imageUrl'] ?? e['originUrl'] ?? '')
              .toString()
              .trim();
        }
        if (url.isNotEmpty) images.add(url);
      }
    }
    int ms = 0;
    final rawTime = json['timeMs'] ?? json['timestamp'] ?? json['time'];
    if (rawTime is num) {
      ms = rawTime.toInt();
    } else if (rawTime is String) {
      ms = int.tryParse(rawTime.trim()) ?? 0;
    }
    return SourceEvent(
      id: (json['id'] ?? json['eventId'] ?? '').toString(),
      type: (json['type'] ?? '').toString(),
      text: (json['text'] ?? json['content'] ?? '').toString(),
      timeMs: ms,
      imageUrls: List.unmodifiable(images),
    );
  }
}

/// 账号等级与听歌量。
class SourceUserLevel {
  const SourceUserLevel({
    this.level = 0,
    this.progress = 0,
    this.listenSongs = 0,
    this.nextPlayCount = 0,
  });

  final int level;
  final double progress;
  final int listenSongs;
  final int nextPlayCount;

  factory SourceUserLevel.fromJson(Map<String, dynamic> json) =>
      SourceUserLevel(
        level: (json['level'] as num?)?.toInt() ?? 0,
        progress: (json['progress'] as num?)?.toDouble() ?? 0,
        listenSongs: (json['listenSongs'] as num?)?.toInt() ?? 0,
        nextPlayCount: (json['nextPlayCount'] as num?)?.toInt() ?? 0,
      );
}

class SourceArtist {
  const SourceArtist({
    this.id = 0,
    this.name = '',
    this.avatarUrl = '',
    this.briefDesc = '',
    this.albumCount = 0,
    this.mvCount = 0,
  });

  final int id;
  final String name;
  final String avatarUrl;
  final String briefDesc;
  final int albumCount;
  final int mvCount;

  factory SourceArtist.fromJson(Map<String, dynamic> json) => SourceArtist(
        id: (json['id'] as num?)?.toInt() ?? 0,
        name: (json['name'] ?? '').toString(),
        avatarUrl: (json['avatarUrl'] ?? '').toString(),
        briefDesc: (json['briefDesc'] ?? '').toString(),
        albumCount: (json['albumCount'] as num?)?.toInt() ?? 0,
        mvCount: (json['mvCount'] as num?)?.toInt() ?? 0,
      );
}

/// 歌曲百科的一个条目（如 曲风 / 语种 / BPM / 推荐标签）。
class SourceSongWikiSection {
  const SourceSongWikiSection({required this.title, this.values = const []});
  final String title;
  final List<String> values;

  factory SourceSongWikiSection.fromJson(Map<String, dynamic> json) {
    final list = <String>[];
    final raw = json['values'];
    if (raw is List) {
      for (final e in raw) {
        final t = e == null ? '' : e.toString().trim();
        if (t.isNotEmpty) list.add(t);
      }
    }
    return SourceSongWikiSection(
      title: (json['title'] ?? '').toString(),
      values: list,
    );
  }
}

/// 在线曲目的「歌曲百科」数据（音乐百科）。
class SourceSongWiki {
  const SourceSongWiki({this.title = '音乐百科', this.sections = const []});
  final String title;
  final List<SourceSongWikiSection> sections;

  bool get isEmpty => sections.isEmpty;

  factory SourceSongWiki.fromJson(Map<String, dynamic> json) {
    final out = <SourceSongWikiSection>[];
    final raw = json['sections'];
    if (raw is List) {
      for (final e in raw) {
        if (e is Map) {
          final sec =
              SourceSongWikiSection.fromJson(Map<String, dynamic>.from(e));
          if (sec.title.isNotEmpty && sec.values.isNotEmpty) out.add(sec);
        }
      }
    }
    return SourceSongWiki(
      title: (json['title'] ?? '音乐百科').toString(),
      sections: out,
    );
  }
}

class SourceArtistDetail {
  const SourceArtistDetail({required this.artist, this.hotSongs = const []});
  final SourceArtist artist;
  final List<Song> hotSongs;

  factory SourceArtistDetail.fromJson(Map<String, dynamic> json,
      {String sourceId = ''}) {
    final songs = <Song>[];
    final raw = json['hotSongs'];
    if (raw is List) {
      for (final e in raw) {
        if (e is Map) {
          var s = Song.fromJson(Map<String, dynamic>.from(e));
          if (sourceId.isNotEmpty) s = s.withSource(sourceId);
          if (s.id != 0) songs.add(s);
        }
      }
    }
    return SourceArtistDetail(
      artist: SourceArtist.fromJson(json['artist'] is Map
          ? Map<String, dynamic>.from(json['artist'] as Map)
          : const {}),
      hotSongs: songs,
    );
  }
}

class SourceAlbum {
  const SourceAlbum({
    this.id = 0,
    this.name = '',
    this.coverUrl = '',
    this.artistName = '',
    this.publishTimeMs = 0,
  });

  final int id;
  final String name;
  final String coverUrl;
  final String artistName;
  final int publishTimeMs;

  factory SourceAlbum.fromJson(Map<String, dynamic> json) => SourceAlbum(
        id: (json['id'] as num?)?.toInt() ?? 0,
        name: (json['name'] ?? '').toString(),
        coverUrl: (json['coverUrl'] ?? '').toString(),
        artistName: (json['artistName'] ?? '').toString(),
        publishTimeMs: (json['publishTimeMs'] as num?)?.toInt() ?? 0,
      );
}

class SourceAlbumDetail {
  const SourceAlbumDetail({required this.album, this.tracks = const []});
  final SourceAlbum album;
  final List<Song> tracks;

  factory SourceAlbumDetail.fromJson(Map<String, dynamic> json,
      {String sourceId = ''}) {
    final songs = <Song>[];
    final raw = json['tracks'];
    if (raw is List) {
      for (final e in raw) {
        if (e is Map) {
          var s = Song.fromJson(Map<String, dynamic>.from(e));
          if (sourceId.isNotEmpty) s = s.withSource(sourceId);
          if (s.id != 0) songs.add(s);
        }
      }
    }
    return SourceAlbumDetail(
      album: SourceAlbum.fromJson(json['album'] is Map
          ? Map<String, dynamic>.from(json['album'] as Map)
          : const {}),
      tracks: songs,
    );
  }
}

class SourceChart {
  const SourceChart({required this.playlist, this.updateFrequency = ''});
  final Playlist playlist;
  final String updateFrequency;
}

class SourceComment {
  const SourceComment({
    this.commentId = '',
    this.userId = 0,
    this.nickname = '匿名用户',
    this.avatarUrl = '',
    this.content = '',
    this.ipLocation = '',
    this.likedCount = 0,
    this.timeMs = 0,
  });

  /// 评论 ID（字符串保存，避免大整数经过 JSON/JS 时丢精度）。
  final String commentId;
  final int userId;
  final String nickname;
  final String avatarUrl;
  final String content;
  final String ipLocation;
  final int likedCount;
  final int timeMs;

  factory SourceComment.fromJson(Map<String, dynamic> json) => SourceComment(
        commentId: (json['commentId'] ?? '').toString().trim(),
        userId: (json['userId'] as num?)?.toInt() ?? 0,
        nickname: (json['nickname'] ?? '匿名用户').toString(),
        avatarUrl: (json['avatarUrl'] ?? '').toString(),
        content: (json['content'] ?? '').toString(),
        ipLocation: _ipLocationText(json['ipLocation']),
        likedCount: (json['likedCount'] as num?)?.toInt() ?? 0,
        timeMs: (json['timeMs'] as num?)?.toInt() ?? 0,
      );
}

/// 网易云评论的 ipLocation 在不同版本里可能是字符串或
/// `{ip, location}` 对象；插件用 String() 透传对象时会变成 `[object Object]`。
String _ipLocationText(Object? raw) {
  if (raw is String) {
    final s = raw.trim();
    return s == '[object Object]' ? '' : s;
  }
  if (raw is Map) {
    for (final key in const ['location', 'name', 'text', 'city', 'province']) {
      final v = raw[key];
      if (v is String && v.trim().isNotEmpty) return v.trim();
    }
  }
  return '';
}

class SourceCommentsPage {
  const SourceCommentsPage({
    this.hot = const [],
    this.items = const [],
    this.total = 0,
  });

  final List<SourceComment> hot;
  final List<SourceComment> items;
  final int total;

  factory SourceCommentsPage.fromJson(Map<String, dynamic> json) {
    List<SourceComment> parse(Object? raw) {
      if (raw is! List) return const [];
      return [
        for (final e in raw)
          if (e is Map) SourceComment.fromJson(Map<String, dynamic>.from(e)),
      ];
    }

    return SourceCommentsPage(
      hot: parse(json['hot']),
      items: parse(json['items']),
      total: (json['total'] as num?)?.toInt() ?? 0,
    );
  }
}

/// 播客 / 电台节目（节目本身可作为可播曲目）。
class SourcePodcastEpisode {
  const SourcePodcastEpisode({
    required this.song,
    this.showId = 0,
    this.showName = '',
  });
  final Song song;
  final int showId;
  final String showName;

  factory SourcePodcastEpisode.fromJson(Map<String, dynamic> json,
      {String sourceId = ''}) {
    final songMap = json['song'] is Map
        ? Map<String, dynamic>.from(json['song'] as Map)
        : <String, dynamic>{};
    var song = Song.fromJson(songMap);
    if (sourceId.isNotEmpty) song = song.withSource(sourceId);
    return SourcePodcastEpisode(
      song: song,
      showId: (json['showId'] as num?)?.toInt() ?? 0,
      showName: (json['showName'] ?? '').toString(),
    );
  }
}

/// 播客 / 电台节目单。
class SourcePodcastShow {
  const SourcePodcastShow({
    this.id = 0,
    this.name = '',
    this.coverUrl = '',
    this.description = '',
  });
  final int id;
  final String name;
  final String coverUrl;
  final String description;

  factory SourcePodcastShow.fromJson(Map<String, dynamic> json) =>
      SourcePodcastShow(
        id: (json['id'] as num?)?.toInt() ?? 0,
        name: (json['name'] ?? '').toString(),
        coverUrl: (json['coverUrl'] ?? '').toString(),
        description: (json['description'] ?? '').toString(),
      );
}

/// 在线 MV 详情（含可直接播放的 mp4 地址）。
class SourceMv {
  const SourceMv({
    this.id = 0,
    this.name = '',
    this.artistName = '',
    this.artistId = 0,
    this.coverUrl = '',
    this.durationMs = 0,
    this.playCount = 0,
    this.publishTime = '',
    this.url = '',
    this.urls = const {},
    this.headers = const {},
  });

  final int id;
  final String name;
  final String artistName;
  final int artistId;
  final String coverUrl;
  final int durationMs;
  final int playCount;
  final String publishTime;
  final String url;
  final Map<String, String> urls;

  /// 拉取 MV 视频流需要的请求头（`mv.detail` 的 `headers`，如 B 站 CDN 的
  /// `Referer` + `User-Agent`）；宿主原样带给播放器请求，没有时为空表。
  final Map<String, String> headers;

  factory SourceMv.fromJson(Map<String, dynamic> json) {
    final rawUrls = json['urls'];
    final urls = <String, String>{};
    if (rawUrls is Map) {
      rawUrls.forEach((k, v) {
        final s = (v ?? '').toString();
        if (s.isNotEmpty) urls[k.toString()] = s;
      });
    }
    final rawHeaders = json['headers'];
    final headers = <String, String>{};
    if (rawHeaders is Map) {
      rawHeaders.forEach((k, v) {
        if (v != null) headers[k.toString()] = v.toString();
      });
    }
    return SourceMv(
      id: (json['id'] as num?)?.toInt() ?? 0,
      name: (json['name'] ?? '').toString(),
      artistName: (json['artistName'] ?? '').toString(),
      artistId: (json['artistId'] as num?)?.toInt() ?? 0,
      coverUrl: (json['coverUrl'] ?? '').toString(),
      durationMs: (json['durationMs'] as num?)?.toInt() ?? 0,
      playCount: (json['playCount'] as num?)?.toInt() ?? 0,
      publishTime: (json['publishTime'] ?? '').toString(),
      url: (json['url'] ?? '').toString(),
      urls: urls,
      headers: headers,
    );
  }
}

/// 一个在线音乐源必须提供的能力。
///
/// 界面只依赖这个接口，不认识任何具体实现与上游协议；
/// 所有数据都是与来源无关的领域模型。新增一个源 = 写一个插件 + 实现该协议。
abstract interface class MusicSource {
  /// 源标识，与插件 id 一致。
  String get id;

  /// 展示名。
  String get displayName;

  /// 版本。
  String get version;

  /// 能力集合，界面据此显隐入口。
  Set<String> get capabilities;

  bool supports(String capability);

  // ------------------------------------------------------------ 曲目

  Future<SourcePage<Song>> searchTracks(
    String keyword, {
    int limit = 30,
    int offset = 0,
  });

  Future<SourcePage<SourceArtist>> searchArtists(
    String keyword, {
    int limit = 30,
    int offset = 0,
  });

  Future<SourcePage<SourceUserInfo>> searchUsers(
    String keyword, {
    int limit = 30,
    int offset = 0,
  });

  /// 取 MV 详情与可播放 mp4 直链；无 MV 时抛异常。
  Future<SourceMv> mvDetail(int id);

  Future<List<Song>> dailySongs();

  Future<List<Song>> personalFm();

  Future<List<Song>> songsDetail(List<int> ids);

  /// 批量取播放流（地址 + 请求头）；取不到的 id 不出现在结果里。
  Future<Map<int, SourceStream>> songUrls(List<int> ids, {int br = 320000});

  /// 探测播放地址是否可拉流；[headers] 应传入 `stream.resolve` 返回的完整
  /// 请求头（Referer / User-Agent / Cookie 等），没有请求头时才使用默认 UA。
  Future<StreamProbeResult> probeStream(
    String url, {
    Map<String, String> headers = const {},
  });

  /// 歌词（原文 + 译文）；[withRomaji] 为 true 时再按需拉取罗马音。
  Future<SourceLyric> lyric(int id, {bool withRomaji = false});

  /// 私人 FM「不感兴趣」。
  Future<void> fmTrash(int id);

  // ------------------------------------------------------------ 歌单

  Future<List<Playlist>> userPlaylists(int uid,
      {int limit = 100, int offset = 0});

  Future<SourcePlaylistDetail> playlistDetail(int id);

  Future<List<Playlist>> recommendPlaylists();

  Future<List<Playlist>> hotPlaylists({int limit = 30, int offset = 0});

  Future<SourcePage<Playlist>> searchPlaylists(String keyword,
      {int limit = 30, int offset = 0});

  Future<List<int>> likedSongIds(int uid);

  Future<void> likeSong(int id, {bool like = true});

  Future<void> playlistTracks(int pid, List<int> trackIds, {required bool add});

  Future<int> playlistCreate(String name);

  /// 收藏(1) / 取消收藏(0) / 删除(2)。
  Future<void> playlistSubscribe(int id, {required int t});

  Future<void> playlistUpdate(int id, {String? name, String? description});

  Future<void> playlistDelete(int id);

  Future<void> playlistReorder(int pid, List<int> orderedIds);

  // ------------------------------------------------------------ 内容发现

  /// 排行榜（歌单形态 + 更新频率）。
  Future<List<SourceChart>> charts();

  Future<SourceArtistDetail> artistDetail(int id);

  /// 歌曲百科（音乐百科）；旧版插件没有该能力时抛 [SourceException]。
  Future<SourceSongWiki> songWiki(int id);

  Future<SourcePage<Song>> artistSongs(int id,
      {int offset = 0, int limit = 100});

  Future<SourceAlbumDetail> albumDetail(int id);

  Future<SourceCommentsPage> comments(int songId,
      {int limit = 20, int offset = 0});

  /// 发布一条歌曲评论（需当前在线源已登录）；返回服务端创建的评论（含 commentId），旧插件可能返回 null。
  Future<SourceComment?> postComment(int songId, String content);

  /// 撤回自己的一条歌曲评论（需当前在线源已登录）。
  Future<void> deleteComment(int songId, String commentId);

  // ------------------------------------------------------------ 播客

  Future<List<SourcePodcastEpisode>> recommendPodcasts({int limit = 20});

  Future<List<SourcePodcastEpisode>> podcastEpisodes(
    int showId, {
    int limit = 50,
    int offset = 0,
    bool asc = true,
    String showName = '',
  });

  Future<SourcePage<SourcePodcastShow>> searchPodcastShows(
    String keyword, {
    int limit = 30,
    int offset = 0,
  });

  /// 当前登录账号订阅的播客（「我的播客」）。
  Future<List<SourcePodcastShow>> subscribedPodcasts({
    int limit = 30,
    int offset = 0,
  });

  /// 当前登录账号最近听过的声音 / 有声书（「我的听书」）。
  Future<List<SourcePodcastEpisode>> recentPodcastVoices({
    int limit = 50,
  });

  // ------------------------------------------------------------ 账号 / 社交

  /// 插件本地是否保存着登录会话（不联网）。
  bool get hasSession;

  Future<SourceAccount> account();

  /// 创建登录二维码；[channel] 为可选通道 id，不传时按旧调用方式由插件选择默认通道。
  Future<QrSession> createQr({String? channel});

  /// 轮询扫码状态。
  Future<QrPollResult> qrCheck(String key);

  /// Cookie 登录（源定义的凭据串）。
  Future<void> loginWithCookie(String raw);

  Future<void> loginPhone(String phone, String password);

  Future<void> sendSms(String phone);

  Future<void> loginSms(String phone, String captcha);

  Future<void> logout();

  Future<SourceUserInfo> userDetail(int uid);

  Future<SourceUserLevel> userLevel();

  Future<List<SourceUserInfo>> userFollows(int uid,
      {int limit = 30, int offset = 0});

  /// 当前/指定用户的粉丝列表（插件声明 `user.followers` 时可用）。
  Future<List<SourceUserInfo>> userFollowers(int uid,
      {int limit = 30, int offset = 0});

  /// 当前/指定用户发布的动态（插件声明 `user.events` 时可用）。
  Future<List<SourceEvent>> userEvents(int uid,
      {int limit = 30, int offset = 0});

  Future<List<SourceArtist>> subscribedArtists(
      {int limit = 30, int offset = 0});

  Future<List<SourceAlbum>> subscribedAlbums({int limit = 30, int offset = 0});
}

/// 歌单写入权限判断。
///
/// 只有显式声明 `playlist.readOnly` 的音源才按只读处理；未声明该能力的旧
/// 插件，以及 QQ 音乐等可写音源，保持原有的写入入口。
extension MusicSourcePlaylistAccess on MusicSource {
  /// 当前音源是否显式声明歌单只读。
  bool get isPlaylistReadOnly => supports('playlist.readOnly');

  /// 当前音源是否允许新建、编辑、删除、收藏歌单以及增删歌曲、排序。
  bool get canWritePlaylists =>
      supports('playlist') && !supports('playlist.readOnly');

  /// 当前音源是否允许点击红心喜欢歌曲。
  ///
  /// 新插件可显式声明可选能力 `like`（对应 `like.set`），即使歌单只读也允许
  /// 喜欢；未声明 `like` 的旧插件保持原有「账号 + 可写歌单」判断。
  bool get canLikeSongs {
    if (!supports('auth')) return false;
    if (supports('like')) return true;
    return canWritePlaylists;
  }

  /// 插件是否按新歌单分区契约显式声明可用分区。
  bool get hasExplicitPlaylistSections => supports('playlist.sections');

  bool get hasLikedPlaylistSection =>
      !hasExplicitPlaylistSections || supports('playlist.liked');

  bool get hasCreatedPlaylistSection =>
      !hasExplicitPlaylistSections || supports('playlist.created');

  bool get hasCollectedPlaylistSection =>
      !hasExplicitPlaylistSections || supports('playlist.collected');

  bool get hasSubscribedPlaylistExtrasSection =>
      !hasExplicitPlaylistSections ||
      supports('user.subscribedArtists') ||
      supports('user.subscribedAlbums');

  /// 当前音源是否应展示账号「歌单」页。
  ///
  /// 旧插件未声明 `playlist.sections` 时按旧行为展示；新插件显式声明后，
  /// 只有至少声明一个可用分区才展示，避免像 YouTube Music 这类只支持
  /// 浏览公开歌单、不支持读取账号歌单的音源进入后四个页签全部报错。
  bool get hasAccountPlaylistSections {
    if (!supports('playlist')) return false;
    if (!hasExplicitPlaylistSections) return true;
    return supports('playlist.liked') ||
        supports('playlist.created') ||
        supports('playlist.collected') ||
        supports('user.subscribedArtists') ||
        supports('user.subscribedAlbums');
  }
}

/// 二维码轮询结果。
enum QrStatus { waiting, scanned, authorized, expired, failed }

class QrPollResult {
  const QrPollResult(this.status, {this.account, this.message});
  final QrStatus status;
  final SourceAccount? account;
  final String? message;
}

/// 分页结果。
class SourcePage<T> {
  const SourcePage({required this.items, this.total = 0, this.hasMore = false});
  final List<T> items;
  final int total;
  final bool hasMore;
}

/// 登录态。
class SourceAccount {
  const SourceAccount({
    this.loggedIn = false,
    this.userId = 0,
    this.nickname = '',
    this.avatarUrl = '',
    this.vip = false,
  });

  final bool loggedIn;
  final int userId;
  final String nickname;
  final String avatarUrl;
  final bool vip;

  static const SourceAccount anonymous = SourceAccount();

  factory SourceAccount.fromJson(Map<String, dynamic> json) => SourceAccount(
        loggedIn: json['loggedIn'] == true,
        userId: (json['userId'] as num?)?.toInt() ?? 0,
        nickname: (json['nickname'] ?? '').toString(),
        avatarUrl: (json['avatarUrl'] ?? '').toString(),
        vip: json['vip'] == true,
      );
}
