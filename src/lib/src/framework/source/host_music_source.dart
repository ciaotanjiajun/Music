import 'music_source.dart';
import 'plugin_music_source.dart';
import 'source_exception.dart';
import '../../models/models.dart';

/// 始终可注入给界面的在线源门面：把调用转发给当前就绪的插件。
///
/// 没有插件时所有在线方法抛出 [SourceException]；界面根据
/// `SourceHub.hasOnlineSource` 隐藏在线入口。插件在运行期安装/卸载后
/// 无需重建控制器，下一次调用自动走新插件。
///
/// 不直接依赖 `PluginHost`（只拿一个解析函数），因此本文件是纯 Dart，
/// 可被 `tool/verify_online_gate.dart` 直接用 `dart run` 验证门闸。
class HostMusicSource implements MusicSource, CookieAuthSource {
  HostMusicSource(this._resolve);

  final PluginMusicSource? Function() _resolve;

  PluginMusicSource? get _active => _resolve();

  PluginMusicSource _require() =>
      _active ?? (throw const SourceException('未安装在线源插件'));

  @override
  String get id => _active?.id ?? '';

  @override
  String get displayName => _active?.displayName ?? '';

  @override
  String get version => _active?.version ?? '';

  @override
  Set<String> get capabilities => _active?.capabilities ?? const {};

  @override
  bool supports(String capability) => _active?.supports(capability) ?? false;

  @override
  bool get hasSession => _active?.hasSession ?? false;

  @override
  Future<SourcePage<Song>> searchTracks(String keyword,
          {int limit = 30, int offset = 0}) =>
      _require().searchTracks(keyword, limit: limit, offset: offset);

  @override
  Future<SourcePage<SourceArtist>> searchArtists(String keyword,
          {int limit = 30, int offset = 0}) =>
      _require().searchArtists(keyword, limit: limit, offset: offset);

  @override
  Future<SourcePage<SourceUserInfo>> searchUsers(String keyword,
          {int limit = 30, int offset = 0}) =>
      _require().searchUsers(keyword, limit: limit, offset: offset);

  @override
  Future<List<Song>> dailySongs() => _require().dailySongs();

  @override
  Future<List<Song>> personalFm() => _require().personalFm();

  @override
  Future<List<Song>> songsDetail(List<int> ids) => _require().songsDetail(ids);

  @override
  Future<Map<int, SourceStream>> songUrls(List<int> ids, {int br = 320000}) =>
      _require().songUrls(ids, br: br);

  @override
  Future<StreamProbeResult> probeStream(
    String url, {
    Map<String, String> headers = const {},
  }) async {
    final active = _active;
    if (active == null) return StreamProbeResult.network;
    return active.probeStream(url, headers: headers);
  }

  @override
  Future<SourceLyric> lyric(int id, {bool withRomaji = false}) =>
      _require().lyric(id, withRomaji: withRomaji);

  @override
  Future<SourceMv> mvDetail(int id) => _require().mvDetail(id);

  @override
  Future<void> fmTrash(int id) => _require().fmTrash(id);

  @override
  Future<List<Playlist>> userPlaylists(int uid,
          {int limit = 100, int offset = 0}) =>
      _require().userPlaylists(uid, limit: limit, offset: offset);

  @override
  Future<SourcePlaylistDetail> playlistDetail(int id) =>
      _require().playlistDetail(id);

  @override
  Future<List<Playlist>> recommendPlaylists() =>
      _require().recommendPlaylists();

  @override
  Future<List<Playlist>> hotPlaylists({int limit = 30, int offset = 0}) =>
      _require().hotPlaylists(limit: limit, offset: offset);

  @override
  Future<SourcePage<Playlist>> searchPlaylists(String keyword,
          {int limit = 30, int offset = 0}) =>
      _require().searchPlaylists(keyword, limit: limit, offset: offset);

  @override
  Future<List<int>> likedSongIds(int uid) => _require().likedSongIds(uid);

  @override
  Future<void> likeSong(int id, {bool like = true}) =>
      _require().likeSong(id, like: like);

  @override
  Future<void> playlistTracks(int pid, List<int> trackIds,
          {required bool add}) =>
      _require().playlistTracks(pid, trackIds, add: add);

  @override
  Future<int> playlistCreate(String name) => _require().playlistCreate(name);

  @override
  Future<void> playlistSubscribe(int id, {required int t}) =>
      _require().playlistSubscribe(id, t: t);

  @override
  Future<void> playlistUpdate(int id, {String? name, String? description}) =>
      _require().playlistUpdate(id, name: name, description: description);

  @override
  Future<void> playlistDelete(int id) => _require().playlistDelete(id);

  @override
  Future<void> playlistReorder(int pid, List<int> orderedIds) =>
      _require().playlistReorder(pid, orderedIds);

  @override
  Future<List<SourceChart>> charts() => _require().charts();

  @override
  Future<SourceArtistDetail> artistDetail(int id) =>
      _require().artistDetail(id);

  @override
  Future<SourceSongWiki> songWiki(int id) => _require().songWiki(id);

  @override
  Future<SourcePage<Song>> artistSongs(int id,
          {int offset = 0, int limit = 100}) =>
      _require().artistSongs(id, offset: offset, limit: limit);

  @override
  Future<SourceAlbumDetail> albumDetail(int id) => _require().albumDetail(id);

  @override
  Future<SourceCommentsPage> comments(int songId,
          {int limit = 20, int offset = 0}) =>
      _require().comments(songId, limit: limit, offset: offset);

  @override
  Future<SourceComment?> postComment(int songId, String content) =>
      _require().postComment(songId, content);

  @override
  Future<void> deleteComment(int songId, String commentId) =>
      _require().deleteComment(songId, commentId);

  @override
  Future<List<SourcePodcastEpisode>> recommendPodcasts({int limit = 20}) =>
      _require().recommendPodcasts(limit: limit);

  @override
  Future<List<SourcePodcastEpisode>> podcastEpisodes(int showId,
          {int limit = 50,
          int offset = 0,
          bool asc = true,
          String showName = ''}) =>
      _require().podcastEpisodes(showId,
          limit: limit, offset: offset, asc: asc, showName: showName);

  @override
  Future<SourcePage<SourcePodcastShow>> searchPodcastShows(String keyword,
          {int limit = 30, int offset = 0}) =>
      _require().searchPodcastShows(keyword, limit: limit, offset: offset);

  @override
  Future<List<SourcePodcastShow>> subscribedPodcasts(
          {int limit = 30, int offset = 0}) =>
      _require().subscribedPodcasts(limit: limit, offset: offset);

  @override
  Future<List<SourcePodcastEpisode>> recentPodcastVoices({int limit = 50}) =>
      _require().recentPodcastVoices(limit: limit);

  @override
  Future<SourceAccount> account() => _require().account();

  @override
  Future<QrSession> createQr({String? channel}) =>
      _require().createQr(channel: channel);

  @override
  Future<QrPollResult> qrCheck(String key) => _require().qrCheck(key);

  @override
  Future<CookieHelp?> cookieHelp() async {
    final active = _active;
    if (active == null) return null;
    return active.cookieHelp();
  }

  @override
  Future<String> exportCookie() => _require().exportCookie();

  @override
  Future<void> loginWithCookie(String raw) => _require().loginWithCookie(raw);

  @override
  Future<void> loginPhone(String phone, String password) =>
      _require().loginPhone(phone, password);

  @override
  Future<void> sendSms(String phone) => _require().sendSms(phone);

  @override
  Future<void> loginSms(String phone, String captcha) =>
      _require().loginSms(phone, captcha);

  @override
  Future<void> logout() => _require().logout();

  @override
  Future<SourceUserInfo> userDetail(int uid) => _require().userDetail(uid);

  @override
  Future<SourceUserLevel> userLevel() => _require().userLevel();

  @override
  Future<List<SourceUserInfo>> userFollows(int uid,
          {int limit = 30, int offset = 0}) =>
      _require().userFollows(uid, limit: limit, offset: offset);

  @override
  Future<List<SourceUserInfo>> userFollowers(int uid,
          {int limit = 30, int offset = 0}) =>
      _require().userFollowers(uid, limit: limit, offset: offset);

  @override
  Future<List<SourceEvent>> userEvents(int uid,
          {int limit = 30, int offset = 0}) =>
      _require().userEvents(uid, limit: limit, offset: offset);

  @override
  Future<List<SourceArtist>> subscribedArtists(
          {int limit = 30, int offset = 0}) =>
      _require().subscribedArtists(limit: limit, offset: offset);

  @override
  Future<List<SourceAlbum>> subscribedAlbums(
          {int limit = 30, int offset = 0}) =>
      _require().subscribedAlbums(limit: limit, offset: offset);
}
