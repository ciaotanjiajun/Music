import '../models/models.dart';
import '../framework/source/music_source.dart';
import 'ncm_api.dart';

/// 网易云音乐源：把 [NcmApi] 的原始 JSON 收敛成界面认识的领域模型。
///
/// 界面不再 import 这个类，只 import [MusicSource]。换源时新写一个实现即可。
/// 转换只做一次、集中在这里，页面里不再出现 `ar[0]['name']` 这种取值。
class NeteaseSource implements MusicSource {
  NeteaseSource(this._api);

  final NcmApi _api;

  @override
  String get id => 'netease';

  @override
  String get displayName => '网易云音乐';

  @override
  String get version => '内置';

  @override
  Set<String> get capabilities => const {
        'search',
        'track',
        'stream',
        'lyric',
        'playlist',
        'recommend',
        'recommend.fm',
        'auth',
        'auth.qr',
        'comment',
        'artist',
        'album',
        'chart',
        'podcast',
      };

  @override
  bool supports(String capability) => capabilities.contains(capability);

  // ------------------------------------------------------------ 曲目

  @override
  Future<SourcePage<Song>> searchTracks(
    String keyword, {
    int limit = 30,
    int offset = 0,
  }) async {
    final r = await _api.search(keyword, type: 1, limit: limit, offset: offset);
    final result = r['result'];
    final songs = result is Map ? result['songs'] : null;
    final total = result is Map ? ((result['songCount'] as num?)?.toInt() ?? 0) : 0;
    return SourcePage<Song>(
      items: _songs(songs),
      total: total,
      hasMore: total > offset + limit,
    );
  }

  @override
  Future<SourcePage<Song>> searchPodcasts(
    String keyword, {
    int limit = 30,
    int offset = 0,
  }) async {
    final r = await _api.search(keyword, type: 1009, limit: limit, offset: offset);
    final result = r['result'];
    // 网易云 type=1009 返回 djRadios（电台），节目字段与曲目不同，这里统一成 Song 的可播形态。
    final radios = result is Map ? result['djRadios'] : null;
    final total =
        result is Map ? ((result['djRadiosCount'] as num?)?.toInt() ?? 0) : 0;
    return SourcePage<Song>(
      items: _programs(radios),
      total: total,
      hasMore: total > offset + limit,
    );
  }

  @override
  Future<List<Song>> dailySongs() async => _songs(await _api.dailySongs());

  @override
  Future<List<Song>> personalFm() async => _songs(await _api.personalFm());

  @override
  Future<List<Song>> songsDetail(List<int> ids) async =>
      _songs(await _api.songsDetail(ids));

  @override
  Future<Map<int, String>> songUrls(List<int> ids, {int br = 320000}) =>
      _api.songUrls(ids, br: br);

  @override
  Future<bool> probeStream(String url) => _api.probeStream(url);

  @override
  Future<SourceLyric> lyric(int id) async {
    final m = await _api.lyric(id);
    return SourceLyric(lrc: m['lrc'] ?? '', translated: m['tlyric'] ?? '');
  }

  @override
  Future<void> fmTrash(int id) => _api.fmTrash(id);

  // ------------------------------------------------------------ 歌单

  @override
  Future<List<Playlist>> userPlaylists(int uid, {int limit = 100, int offset = 0}) async =>
      _playlists(await _api.userPlaylists(uid, limit: limit, offset: offset));

  @override
  Future<SourcePlaylistDetail> playlistDetail(int id) async {
    final map = await _api.playlistDetail(id);
    final tracks = map['tracks'];
    return SourcePlaylistDetail(
      info: Playlist.fromJson(map),
      tracks: _songs(tracks),
    );
  }

  @override
  Future<List<Playlist>> recommendPlaylists() async =>
      _playlists(await _api.recommendPlaylists());

  @override
  Future<List<Playlist>> hotPlaylists({int limit = 30, int offset = 0}) async =>
      _playlists(await _api.hotPlaylists(limit: limit, offset: offset));

  @override
  Future<List<int>> likedSongIds(int uid) => _api.likedSongIds(uid);

  @override
  Future<void> likeSong(int id, {bool like = true}) =>
      _api.likeSong(id, like: like);

  @override
  Future<void> playlistTracks(int pid, List<int> trackIds, {required bool add}) =>
      _api.playlistTracks(pid, trackIds, add: add);

  @override
  Future<int> playlistCreate(String name) => _api.playlistCreate(name);

  @override
  Future<void> playlistSubscribe(int id, {required int t}) =>
      _api.playlistSubscribe(id, t: t);

  @override
  Future<void> playlistUpdate(int id, {String? name, String? description}) =>
      _api.playlistUpdate(id, name: name, description: description);

  @override
  Future<void> playlistDelete(int id) => _api.playlistDelete(id);

  @override
  Future<void> playlistReorder(int pid, List<int> orderedIds) =>
      _api.playlistReorder(pid, orderedIds);

  // ------------------------------------------------------------ 账号

  @override
  bool get hasLoginCookie => _api.hasLoginCookie;

  @override
  Future<SourceAccount> account() async {
    final p = await _api.account();
    if (p == null) return SourceAccount.anonymous;
    return SourceAccount(
      loggedIn: true,
      userId: (p['userId'] as num?)?.toInt() ?? 0,
      nickname: (p['nickname'] ?? '').toString(),
      avatarUrl: (p['avatarUrl'] ?? '').toString(),
      vip: ((p['vipType'] as num?)?.toInt() ?? 0) > 0,
    );
  }

  @override
  String qrUrl(String key) => _api.qrUrl(key);

  @override
  Future<String> qrKey() => _api.qrKey();

  @override
  Future<QrPollResult> qrCheck(String key) async {
    final r = await _api.qrCheck(key);
    final code = (r['code'] as num?)?.toInt() ?? -1;
    final status = switch (code) {
      800 => QrStatus.expired,
      801 => QrStatus.waiting,
      802 => QrStatus.scanned,
      803 => QrStatus.authorized,
      _ => QrStatus.failed,
    };
    return QrPollResult(
      status,
      message: r['message']?.toString() ?? r['msg']?.toString(),
    );
  }

  @override
  Future<void> loginWithCookie(String raw) async => _api.loginWithCookie(raw);

  @override
  Future<void> loginPhone(String phone, String password) async {
    await _api.phoneLogin(phone, password);
  }

  @override
  Future<void> sendSms(String phone) => _api.smsCaptchaSent(phone);

  @override
  Future<void> loginSms(String phone, String captcha) async {
    await _api.phoneLoginCaptcha(phone, captcha);
  }

  @override
  Future<void> logout() => _api.logout();

  @override
  Future<Object?> raw(String method, [Map<String, Object?>? params]) =>
      _api.rawCall(method, params?.cast<String, dynamic>());

  // ------------------------------------------------------------ 转换

  List<Song> _songs(Object? raw) {
    if (raw is! List) return const [];
    final out = <Song>[];
    for (final e in raw) {
      if (e is Map) {
        final s = Song.fromJson(Map<String, dynamic>.from(e));
        if (s.id != 0) out.add(s);
      }
    }
    return out;
  }

  /// 电台节目（`program.mainSong` 才是可播曲目，字段形状与曲目一致）。
  List<Song> _programs(Object? raw) {
    if (raw is! List) return const [];
    final out = <Song>[];
    for (final e in raw) {
      if (e is! Map) continue;
      final main = e['mainSong'];
      if (main is Map) {
        final s = Song.fromJson(Map<String, dynamic>.from(main));
        if (s.id != 0) {
          out.add(s);
          continue;
        }
      }
    }
    return out;
  }

  List<Playlist> _playlists(Object? raw) {
    if (raw is! List) return const [];
    final out = <Playlist>[];
    for (final e in raw) {
      if (e is Map) {
        final p = Playlist.fromJson(Map<String, dynamic>.from(e));
        if (p.id != 0) out.add(p);
      }
    }
    return out;
  }
}
