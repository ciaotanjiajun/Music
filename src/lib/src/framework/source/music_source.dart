import '../../models/models.dart';
import '../plugin/plugin_process.dart';

/// 歌词（原文 + 译文），与来源无关。
class SourceLyric {
  const SourceLyric({this.lrc = '', this.translated = ''});
  final String lrc;
  final String translated;

  bool get isEmpty => lrc.trim().isEmpty;
  static const SourceLyric empty = SourceLyric();
}

/// 歌单元数据 + 曲目。
class SourcePlaylistDetail {
  const SourcePlaylistDetail({required this.info, this.tracks = const []});
  final Playlist info;
  final List<Song> tracks;
}

/// 一个在线音乐源必须提供的能力。
///
/// 界面只依赖这个接口，不认识任何具体实现（网易云、QQ 音乐、自建服务…）。
/// 新增一个源 = 新写一个实现类，界面一行不改。
///
/// 约定：
/// - 曲目、歌单、账号一律返回 [Song] / [Playlist] / [SourceAccount]，
///   不允许把上游原始 JSON 泄漏给界面；
/// - 尚未模型化的边角能力（评论、歌手详情、榜单、播客节目）走 [raw]，
///   这是明确的过渡通道，方法名与协议一致，后续逐个替换为强类型方法。
abstract interface class MusicSource {
  /// 源标识，与插件 id 一致（如 `netease`）。
  String get id;

  /// 展示名。
  String get displayName;

  /// 版本。
  String get version;

  /// 能力集合，界面据此显隐入口。
  Set<String> get capabilities;

  bool supports(String capability);

  // ------------------------------------------------------------ 曲目

  /// 搜索单曲。
  Future<SourcePage<Song>> searchTracks(
    String keyword, {
    int limit = 30,
    int offset = 0,
  });

  /// 搜索电台/播客节目。
  Future<SourcePage<Song>> searchPodcasts(
    String keyword, {
    int limit = 30,
    int offset = 0,
  });

  /// 每日推荐。
  Future<List<Song>> dailySongs();

  /// 私人 FM（一次若干首）。
  Future<List<Song>> personalFm();

  /// 按 id 批量取曲目详情（补封面、红心列表补全）。
  Future<List<Song>> songsDetail(List<int> ids);

  /// 批量取播放地址；取不到（无版权 / VIP）的 id 不出现在结果里。
  Future<Map<int, String>> songUrls(List<int> ids, {int br = 320000});

  /// 探测播放地址是否可拉流（部分 CDN 节点会直接断连）。
  Future<bool> probeStream(String url);

  /// 歌词（原文 + 译文）。
  Future<SourceLyric> lyric(int id);

  /// 私人 FM「不感兴趣」。
  Future<void> fmTrash(int id);

  // ------------------------------------------------------------ 歌单

  /// 用户歌单（含「我喜欢的音乐」与收藏）。
  Future<List<Playlist>> userPlaylists(int uid, {int limit = 100, int offset = 0});

  /// 歌单详情与曲目。
  Future<SourcePlaylistDetail> playlistDetail(int id);

  /// 推荐歌单。
  Future<List<Playlist>> recommendPlaylists();

  /// 热门歌单（游客可用）。
  Future<List<Playlist>> hotPlaylists({int limit = 30, int offset = 0});

  /// 我喜欢的曲目 id。
  Future<List<int>> likedSongIds(int uid);

  /// 喜欢 / 取消喜欢。
  Future<void> likeSong(int id, {bool like = true});

  /// 歌单增删曲目。
  Future<void> playlistTracks(int pid, List<int> trackIds, {required bool add});

  /// 新建歌单，返回新 id（失败 0）。
  Future<int> playlistCreate(String name);

  /// 收藏(1) / 取消收藏(0) / 删除(2)。
  Future<void> playlistSubscribe(int id, {required int t});

  /// 歌单改名 / 改描述。
  Future<void> playlistUpdate(int id, {String? name, String? description});

  /// 删除自己的歌单。
  Future<void> playlistDelete(int id);

  /// 调整歌单内顺序。
  Future<void> playlistReorder(int pid, List<int> orderedIds);

  // ------------------------------------------------------------ 账号

  /// 本地是否还留着登录会话（cookie）。
  ///
  /// **不联网、不校验有效性**，只回答「这台机器上还有没有登录凭据」。用途是把
  /// 「离线（有会话但确认不了）」和「未登录（没有会话）」分开——见
  /// `state\auth_phase.dart`。真正的「当前是谁」仍然只能问 [account]。
  bool get hasLoginCookie;

  /// 当前登录账号；未登录返回 [SourceAccount.anonymous]。
  Future<SourceAccount> account();

  /// 二维码内容（扫码后跳转的地址）。
  String qrUrl(String key);

  /// 申请二维码 key。
  Future<String> qrKey();

  /// 轮询扫码状态。
  Future<QrPollResult> qrCheck(String key);

  /// Cookie 登录（MUSIC_U 或完整 Cookie 串）。
  Future<void> loginWithCookie(String raw);

  /// 手机号 + 密码登录。
  Future<void> loginPhone(String phone, String password);

  /// 发送短信验证码。
  Future<void> sendSms(String phone);

  /// 手机号 + 短信验证码登录。
  Future<void> loginSms(String phone, String captcha);

  /// 退出登录并清本地会话。
  Future<void> logout();

  // ------------------------------------------------------------ 过渡通道

  /// 未模型化的边角能力（评论 / 歌手 / 专辑 / 榜单 / 播客 / 用户资料）。
  ///
  /// 方法名与协议 `api.call` 一致，返回原始结构。这是过渡方案，
  /// 不是为了绕过接口——每一项最终都会变成上面的强类型方法。
  Future<Object?> raw(String method, [Map<String, Object?>? params]);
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
}

/// 由通用插件协议（PLUGIN_PROTOCOL v1）支撑的来源。
///
/// 注意：它实现的是**协议层**方法（search / track.get / stream.resolve …），
/// 与界面使用的 [MusicSource] 不是同一层。第三方源接入时由适配层再包一次。
class PluginMusicSource {
  PluginMusicSource({
    required this.manifestId,
    required this.displayName,
    required this.version,
    required this.capabilities,
    required PluginProcess process,
  }) : _process = process;

  final PluginProcess _process;
  final String manifestId;
  final String displayName;
  final String version;
  final Set<String> capabilities;

  String get id => manifestId;

  bool supports(String capability) => capabilities.contains(capability);

  /// 任意协议方法透传，宿主做二次解析。
  Future<Object?> call(String method, [Map<String, Object?>? params]) =>
      _process.call(method, params);

  Future<void> logout() => _process.call('auth.logout');
}
