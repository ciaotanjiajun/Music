import 'dart:async';

import '../../models/models.dart';
import '../../services/network_router.dart';
import '../ipc/json_rpc.dart';
import '../plugin/plugin_process.dart';
import 'music_source.dart';
import 'source_exception.dart';

Map<String, dynamic> _asMap(Object? v) =>
    v is Map ? Map<String, dynamic>.from(v) : <String, dynamic>{};

List<Map<String, dynamic>> _asMapList(Object? v) {
  if (v is! List) return const [];
  return [
    for (final e in v)
      if (e is Map) Map<String, dynamic>.from(e),
  ];
}

List<Song> _songs(Object? raw, {String sourceId = ''}) {
  final out = <Song>[];
  for (final m in _asMapList(raw)) {
    final s = Song.fromJson(m);
    if (s.id != 0) out.add(sourceId.isEmpty ? s : s.withSource(sourceId));
  }
  return out;
}

List<Playlist> _playlists(Object? raw) {
  final out = <Playlist>[];
  for (final m in _asMapList(raw)) {
    final p = Playlist.fromJson(m);
    if (p.id != 0) out.add(p);
  }
  return out;
}

/// 没有传入任何请求头时使用的浏览器 UA。
const String kDefaultProbeUserAgent =
    'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
    '(KHTML, like Gecko) Chrome/122.0.0.0 Safari/537.36';

/// 按歌曲流的完整请求头探测地址；保留 1500ms 超时并返回可区分状态码的结果。
///
/// 请求头中的 Referer / User-Agent / Cookie 等原样透传；仅当 [headers] 为空时
/// 才补默认 UA。探测用的 `Range` 若插件未提供则补 `bytes=0-1023`。
Future<StreamProbeResult> probeStreamWithHeaders(
  String url, {
  Map<String, String> headers = const {},
  String? sourceId,
}) async {
  final Uri uri;
  try {
    uri = Uri.parse(url);
  } catch (_) {
    return StreamProbeResult.invalidUrl;
  }
  if (!uri.hasScheme || uri.host.isEmpty) {
    return StreamProbeResult.invalidUrl;
  }
  final reqHeaders = <String, String>{};
  headers.forEach((key, value) {
    final k = key.trim();
    if (k.isEmpty || value.isEmpty) return;
    reqHeaders[k] = value;
  });
  final hasRange = reqHeaders.keys.any((k) => k.toLowerCase() == 'range');
  if (!hasRange) reqHeaders['Range'] = 'bytes=0-1023';
  if (headers.isEmpty) {
    reqHeaders['User-Agent'] = kDefaultProbeUserAgent;
  }
  try {
    final resp = await NetworkRouter.instance.get(
      uri,
      purpose: NetworkRouter.instance.purposeForSource(sourceId, url: uri),
      sourceId: sourceId,
      headers: reqHeaders,
      timeout: const Duration(milliseconds: 1500),
    );
    final ok = resp.statusCode == 200 || resp.statusCode == 206;
    return StreamProbeResult(ok: ok, statusCode: resp.statusCode);
  } on TimeoutException {
    return StreamProbeResult.timeout;
  } catch (_) {
    return StreamProbeResult.network;
  }
}

/// 一个已启动插件进程对 [MusicSource] 的实现。
///
/// 只认识 `docs/PLUGIN_PROTOCOL.md` 定义的通用协议与领域模型，
/// 不包含任何具体音乐源的接口路径、响应字段或加密逻辑——那些全在插件里。
class PluginMusicSource implements MusicSource, CookieAuthSource {
  PluginMusicSource({
    required this.manifestId,
    required this.displayName,
    required this.version,
    required this.capabilities,
    required PluginProcessHandle process,
  }) : _process = process;

  final PluginProcessHandle _process;
  final String manifestId;
  @override
  final String displayName;
  @override
  final String version;
  @override
  final Set<String> capabilities;

  bool _hasSession = false;
  final Map<String, String> _qrUrls = {};

  /// 启动后同步会话状态的短超时；只读插件本地凭据，绝不使用 30 秒默认 RPC 超时
  /// 卡住插件 ready。测试可临时调短。
  static Duration syncSessionTimeout = const Duration(seconds: 2);

  @override
  String get id => manifestId;

  @override
  bool supports(String capability) => capabilities.contains(capability);

  @override
  bool get hasSession => _hasSession;

  Future<Object?> _call(String method, [Map<String, Object?>? params]) async {
    try {
      return await _process.call(method, params);
    } on RpcException catch (e) {
      throw SourceException(
        e.message,
        code: e.code,
        data: e.data is Map ? Map<String, Object?>.from(e.data as Map) : null,
      );
    }
  }

  /// 启动后同步一次会话状态（只读插件本地凭据，不联网）。
  ///
  /// 使用 [syncSessionTimeout]（默认 2 秒）而不是 30 秒默认 RPC 超时，
  /// 由宿主在插件进入 ready 之后异步调用，失败不影响插件可用。
  Future<void> syncSession() async {
    try {
      final r = _asMap(await _process
          .call('auth.state', null, syncSessionTimeout)
          .timeout(syncSessionTimeout));
      _hasSession = r['hasSession'] == true || r['loggedIn'] == true;
    } catch (_) {
      _hasSession = false;
    }
  }

  // ------------------------------------------------------------ 曲目

  @override
  Future<SourcePage<Song>> searchTracks(String keyword,
      {int limit = 30, int offset = 0}) async {
    final r = _asMap(await _call(
        'search.tracks', {'q': keyword, 'limit': limit, 'offset': offset}));
    return SourcePage<Song>(
      items: _songs(r['items'], sourceId: manifestId),
      total: (r['total'] as num?)?.toInt() ?? 0,
      hasMore: r['hasMore'] == true,
    );
  }

  @override
  Future<SourcePage<SourceArtist>> searchArtists(String keyword,
      {int limit = 30, int offset = 0}) async {
    final r = _asMap(await _call(
        'search.artists', {'q': keyword, 'limit': limit, 'offset': offset}));
    return SourcePage<SourceArtist>(
      items: [
        for (final m in _asMapList(r['items'])) SourceArtist.fromJson(m),
      ],
      total: (r['total'] as num?)?.toInt() ?? 0,
      hasMore: r['hasMore'] == true,
    );
  }

  @override
  Future<SourcePage<SourceUserInfo>> searchUsers(String keyword,
      {int limit = 30, int offset = 0}) async {
    final r = _asMap(await _call(
        'search.users', {'q': keyword, 'limit': limit, 'offset': offset}));
    return SourcePage<SourceUserInfo>(
      items: [
        for (final m in _asMapList(r['items']))
          SourceUserInfo.fromJson(m, sourceId: manifestId),
      ],
      total: (r['total'] as num?)?.toInt() ?? 0,
      hasMore: r['hasMore'] == true,
    );
  }

  @override
  Future<SourceMv> mvDetail(int id) async {
    final r = _asMap(await _call('mv.detail', {'id': id}));
    final mv = SourceMv.fromJson(r);
    if (mv.url.isEmpty) {
      throw Exception('该歌曲暂无可用 MV');
    }
    return mv;
  }

  @override
  Future<List<Song>> dailySongs() async =>
      _songs(await _call('recommend.daily'), sourceId: manifestId);

  @override
  Future<List<Song>> personalFm() async =>
      _songs(await _call('recommend.fm'), sourceId: manifestId);

  @override
  Future<List<Song>> songsDetail(List<int> ids) async =>
      _songs(await _call('track.detail', {'ids': ids}), sourceId: manifestId);

  @override
  Future<Map<int, SourceStream>> songUrls(List<int> ids,
      {int br = 320000}) async {
    final raw = _asMap(await _call('stream.resolve', {'ids': ids, 'br': br}));
    final out = <int, SourceStream>{};
    for (final e in raw.entries) {
      final id = int.tryParse(e.key);
      if (id == null || e.value is! Map) continue;
      final s =
          SourceStream.fromJson(Map<String, dynamic>.from(e.value as Map));
      if (s.url.isNotEmpty) out[id] = s;
    }
    return out;
  }

  @override
  Future<StreamProbeResult> probeStream(
    String url, {
    Map<String, String> headers = const {},
  }) =>
      probeStreamWithHeaders(url, headers: headers, sourceId: manifestId);

  @override
  Future<SourceLyric> lyric(int id, {bool withRomaji = false}) async {
    final r = _asMap(await _call('lyric.get', {
      'id': id,
      'withRomaji': withRomaji,
    }));
    return SourceLyric(
      lrc: (r['lrc'] ?? '').toString(),
      translated: (r['translated'] ?? '').toString(),
      romaji: (r['romaji'] ?? '').toString(),
      // YRC 逐字歌词（可选扩展）：旧插件不返回时为空串，宿主自动回退线性进度。
      yrc: (r['yrc'] ?? '').toString(),
      ytlrc: (r['ytlrc'] ?? r['yTranslated'] ?? '').toString(),
      yromalrc: (r['yromalrc'] ?? r['yRomaji'] ?? '').toString(),
      message: (r['message'] ?? '').toString(),
    );
  }

  @override
  Future<void> fmTrash(int id) async {
    await _call('fm.trash', {'id': id});
  }

  // ------------------------------------------------------------ 歌单

  @override
  Future<List<Playlist>> userPlaylists(int uid,
          {int limit = 100, int offset = 0}) async =>
      _playlists(await _call(
          'playlist.user', {'uid': uid, 'limit': limit, 'offset': offset}));

  @override
  Future<SourcePlaylistDetail> playlistDetail(int id) async {
    final r = _asMap(await _call('playlist.get', {'id': id}));
    return SourcePlaylistDetail(
      info: Playlist.fromJson(_asMap(r['info'])),
      tracks: _songs(r['tracks'], sourceId: manifestId),
    );
  }

  @override
  Future<List<Playlist>> recommendPlaylists() async =>
      _playlists(await _call('recommend.playlists'));

  @override
  Future<List<Playlist>> hotPlaylists({int limit = 30, int offset = 0}) async =>
      _playlists(
          await _call('playlist.hot', {'limit': limit, 'offset': offset}));

  @override
  Future<SourcePage<Playlist>> searchPlaylists(String keyword,
      {int limit = 30, int offset = 0}) async {
    final r = _asMap(await _call(
        'search.playlists', {'q': keyword, 'limit': limit, 'offset': offset}));
    return SourcePage<Playlist>(
      items: _playlists(r['items']),
      total: (r['total'] as num?)?.toInt() ?? 0,
      hasMore: r['hasMore'] == true,
    );
  }

  @override
  Future<List<int>> likedSongIds(int uid) async {
    final raw = await _call('playlist.likedIds', {'uid': uid});
    return raw is List ? raw.map((e) => (e as num).toInt()).toList() : const [];
  }

  @override
  Future<void> likeSong(int id, {bool like = true}) async {
    await _call('like.set', {'id': id, 'like': like});
  }

  @override
  Future<void> playlistTracks(int pid, List<int> trackIds,
      {required bool add}) async {
    await _call('playlist.tracks', {'pid': pid, 'ids': trackIds, 'add': add});
  }

  @override
  Future<int> playlistCreate(String name) async {
    final r = await _call('playlist.create', {'name': name});
    return (r as num?)?.toInt() ?? 0;
  }

  @override
  Future<void> playlistSubscribe(int id, {required int t}) async {
    await _call('playlist.subscribe', {'id': id, 't': t});
  }

  @override
  Future<void> playlistUpdate(int id,
      {String? name, String? description}) async {
    await _call('playlist.update', {
      'id': id,
      if (name != null) 'name': name,
      if (description != null) 'description': description,
    });
  }

  @override
  Future<void> playlistDelete(int id) async {
    await _call('playlist.delete', {'id': id});
  }

  @override
  Future<void> playlistReorder(int pid, List<int> orderedIds) async {
    await _call('playlist.reorder', {'pid': pid, 'ids': orderedIds});
  }

  // ------------------------------------------------------------ 内容发现

  @override
  Future<List<SourceChart>> charts() async {
    final raw = await _call('charts.list');
    return [
      for (final m in _asMapList(raw))
        SourceChart(
          playlist: Playlist.fromJson(_asMap(m['playlist'])),
          updateFrequency: (m['updateFrequency'] ?? '').toString(),
        ),
    ];
  }

  @override
  Future<SourceArtistDetail> artistDetail(int id) async =>
      SourceArtistDetail.fromJson(
          _asMap(await _call('artist.detail', {'id': id})),
          sourceId: manifestId);

  @override
  Future<SourceSongWiki> songWiki(int id) async =>
      SourceSongWiki.fromJson(_asMap(await _call('track.wiki', {'id': id})));

  @override
  Future<SourcePage<Song>> artistSongs(int id,
      {int offset = 0, int limit = 100}) async {
    final r = _asMap(await _call(
        'artist.songs', {'id': id, 'offset': offset, 'limit': limit}));
    return SourcePage<Song>(
      items: _songs(r['items'], sourceId: manifestId),
      total: (r['total'] as num?)?.toInt() ?? 0,
      hasMore: r['hasMore'] == true,
    );
  }

  @override
  Future<SourceAlbumDetail> albumDetail(int id) async =>
      SourceAlbumDetail.fromJson(
          _asMap(await _call('album.detail', {'id': id})),
          sourceId: manifestId);

  @override
  Future<SourceCommentsPage> comments(int songId,
          {int limit = 20, int offset = 0}) async =>
      SourceCommentsPage.fromJson(_asMap(await _call(
          'comments.get', {'id': songId, 'limit': limit, 'offset': offset})));

  @override
  Future<SourceComment?> postComment(int songId, String content) async {
    final raw =
        _asMap(await _call('comments.add', {'id': songId, 'content': content}));
    final c = raw['comment'];
    if (c is Map) {
      return SourceComment.fromJson(Map<String, dynamic>.from(c));
    }
    return null;
  }

  @override
  Future<void> deleteComment(int songId, String commentId) async {
    await _call('comments.delete', {
      'id': songId,
      'commentId': commentId,
    });
  }

  // ------------------------------------------------------------ 播客

  @override
  Future<List<SourcePodcastEpisode>> recommendPodcasts({int limit = 20}) async {
    final raw = await _call('podcast.recommend', {'limit': limit});
    return [
      for (final m in _asMapList(raw))
        SourcePodcastEpisode.fromJson(m, sourceId: manifestId),
    ];
  }

  @override
  Future<List<SourcePodcastEpisode>> podcastEpisodes(int showId,
      {int limit = 50,
      int offset = 0,
      bool asc = true,
      String showName = ''}) async {
    final raw = await _call('podcast.episodes', {
      'showId': showId,
      'showName': showName,
      'limit': limit,
      'offset': offset,
      'asc': asc,
    });
    return [
      for (final m in _asMapList(raw))
        SourcePodcastEpisode.fromJson(m, sourceId: manifestId),
    ];
  }

  @override
  Future<SourcePage<SourcePodcastShow>> searchPodcastShows(String keyword,
      {int limit = 30, int offset = 0}) async {
    final r = _asMap(await _call('search.podcastShows',
        {'q': keyword, 'limit': limit, 'offset': offset}));
    return SourcePage<SourcePodcastShow>(
      items: [
        for (final m in _asMapList(r['items'])) SourcePodcastShow.fromJson(m),
      ],
      total: (r['total'] as num?)?.toInt() ?? 0,
      hasMore: r['hasMore'] == true,
    );
  }

  @override
  Future<List<SourcePodcastShow>> subscribedPodcasts(
      {int limit = 30, int offset = 0}) async {
    final raw =
        await _call('podcast.subscribed', {'limit': limit, 'offset': offset});
    final list = raw is Map ? (raw['djRadios'] ?? raw['items'] ?? raw) : raw;
    return [
      for (final m in _asMapList(list)) SourcePodcastShow.fromJson(m),
    ];
  }

  @override
  Future<List<SourcePodcastEpisode>> recentPodcastVoices(
      {int limit = 50}) async {
    final raw = await _call('podcast.recentVoices', {'limit': limit});
    final list = raw is Map ? (raw['items'] ?? raw['list'] ?? raw) : raw;
    return [
      for (final m in _asMapList(list))
        SourcePodcastEpisode.fromJson(m, sourceId: manifestId),
    ];
  }

  // ------------------------------------------------------------ 账号

  @override
  Future<SourceAccount> account() async {
    final r = _asMap(await _call('auth.account'));
    final a = SourceAccount.fromJson(r);
    if (a.loggedIn) _hasSession = true;
    return a;
  }

  @override
  Future<QrSession> createQr({String? channel}) async {
    final selectedChannel = channel?.trim();
    // 旧插件不认识 channel 参数：未指定通道时保持原调用方式，不额外发送空参数。
    final r = _asMap(await _call(
      'auth.qr.create',
      selectedChannel == null || selectedChannel.isEmpty
          ? null
          : {'channel': selectedChannel},
    ));
    final key = (r['key'] ?? '').toString();
    final url = (r['url'] ?? '').toString();
    final hintRaw = (r['hint'] ?? '').toString().trim();
    final channelRaw = (r['channel'] ?? '').toString().trim();
    final channels = <QrChannel>[];
    final seenChannelIds = <String>{};
    for (final m in _asMapList(r['channels'])) {
      final id = (m['id'] ?? '').toString().trim();
      final label = (m['label'] ?? '').toString().trim();
      if (id.isEmpty || label.isEmpty || !seenChannelIds.add(id)) continue;
      channels.add(QrChannel(id: id, label: label));
    }
    if (key.isNotEmpty) _qrUrls[key] = url;
    return QrSession(
      key: key,
      url: url,
      hint: hintRaw.isEmpty ? null : hintRaw,
      channel: channelRaw.isEmpty ? null : channelRaw,
      channels: channels,
    );
  }

  @override
  Future<QrPollResult> qrCheck(String key) async {
    final r = _asMap(await _call('auth.qr.poll', {'key': key}));
    final status = switch ((r['status'] ?? '').toString()) {
      'waiting' => QrStatus.waiting,
      'scanned' => QrStatus.scanned,
      'authorized' => QrStatus.authorized,
      'expired' => QrStatus.expired,
      _ => QrStatus.failed,
    };
    if (status == QrStatus.authorized) _hasSession = true;
    _qrUrls.remove(key);
    return QrPollResult(
      status,
      message: r['message']?.toString(),
      account: r['account'] is Map
          ? SourceAccount.fromJson(_asMap(r['account']))
          : null,
    );
  }

  @override
  Future<CookieHelp?> cookieHelp() async {
    try {
      return CookieHelp.tryParse(await _call('auth.cookie.help'));
    } catch (_) {
      // 旧插件未实现或调用失败：由界面回退到通用 Cookie 提示。
      return null;
    }
  }

  @override
  Future<String> exportCookie() async {
    final r = _asMap(await _call('auth.cookie.export'));
    final cookie = (r['cookie'] ?? '').toString().trim();
    if (cookie.isEmpty) {
      throw const SourceException('当前未登录，无法导出 Cookie');
    }
    return cookie;
  }

  @override
  Future<void> loginWithCookie(String raw) async {
    await _call('auth.login.cookie', {'raw': raw});
    _hasSession = true;
  }

  @override
  Future<void> loginPhone(String phone, String password) async {
    await _call('auth.login.phone', {'phone': phone, 'password': password});
    _hasSession = true;
  }

  @override
  Future<void> sendSms(String phone) async {
    await _call('auth.sms.send', {'phone': phone});
  }

  @override
  Future<void> loginSms(String phone, String captcha) async {
    await _call('auth.login.sms', {'phone': phone, 'captcha': captcha});
    _hasSession = true;
  }

  @override
  Future<void> logout() async {
    try {
      await _call('auth.logout');
    } finally {
      _hasSession = false;
    }
  }

  @override
  Future<SourceUserInfo> userDetail(int uid) async =>
      SourceUserInfo.fromJson(_asMap(await _call('user.detail', {'uid': uid})),
          sourceId: manifestId);

  @override
  Future<SourceUserLevel> userLevel() async =>
      SourceUserLevel.fromJson(_asMap(await _call('user.level')));

  @override
  Future<List<SourceUserInfo>> userFollows(int uid,
      {int limit = 30, int offset = 0}) async {
    final raw = await _call(
        'user.follows', {'uid': uid, 'limit': limit, 'offset': offset});
    return [
      for (final m in _asMapList(raw))
        SourceUserInfo.fromJson(m, sourceId: manifestId),
    ];
  }

  @override
  Future<List<SourceUserInfo>> userFollowers(int uid,
      {int limit = 30, int offset = 0}) async {
    final raw = await _call(
        'user.followers', {'uid': uid, 'limit': limit, 'offset': offset});
    return [
      for (final m in _asMapList(raw))
        SourceUserInfo.fromJson(m, sourceId: manifestId),
    ];
  }

  @override
  Future<List<SourceEvent>> userEvents(int uid,
      {int limit = 30, int offset = 0}) async {
    final raw = await _call(
        'user.events', {'uid': uid, 'limit': limit, 'offset': offset});
    return [
      for (final m in _asMapList(raw)) SourceEvent.fromJson(m),
    ];
  }

  @override
  Future<List<SourceArtist>> subscribedArtists(
      {int limit = 30, int offset = 0}) async {
    final raw = await _call(
        'user.subscribedArtists', {'limit': limit, 'offset': offset});
    return [
      for (final m in _asMapList(raw)) SourceArtist.fromJson(m),
    ];
  }

  @override
  Future<List<SourceAlbum>> subscribedAlbums(
      {int limit = 30, int offset = 0}) async {
    final raw = await _call(
        'user.subscribedAlbums', {'limit': limit, 'offset': offset});
    return [
      for (final m in _asMapList(raw)) SourceAlbum.fromJson(m),
    ];
  }
}
