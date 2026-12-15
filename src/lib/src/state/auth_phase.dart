/// 账号「四种状态」的纯规则（不 import Flutter，可直接被 `tool\verify_auth.dart` 引用）。
///
/// 为什么需要它：这个应用的主体是本地播放，在线账号只是附加能力。网络抽风时
/// `api.account()` 会挂住或失败，但**本地会话（cookie）还在**。过去这两种情况
/// 在界面上都显示成「未登录」，用户会以为被登出了，跑去重新扫码——实际只要
/// 网络恢复就自己好了。所以状态必须拆成四档：
///
/// | 状态 | 判据 | 界面 |
/// | --- | --- | --- |
/// | `booting` | 还没确认完（`initialized == false`） | 「正在连接…」 |
/// | `online` | 拿到了账号资料 | 昵称 + 头像 |
/// | `offline` | 有 cookie，但资料没拿到 | 「离线 · 账号未确认」 |
/// | `signedOut` | 连 cookie 都没有 | 「未登录」 |
///
/// 判据顺序不能改：**先看有没有资料，再看有没有 cookie**。反过来的话，登录成功
/// 但 cookie 还没落盘的那一瞬间会闪一下「未登录」。
library;

/// 账号状态。
enum AuthPhase {
  /// 启动阶段：还没确认完（`AuthController.initialized == false`）。
  booting,

  /// 已确认登录（拿到账号资料）。
  online,

  /// 有本地会话（cookie），但账号资料没拿到——网络不可用，**不是被登出**。
  offline,

  /// 没有本地会话，确实未登录。
  signedOut,
}

/// 点击账号卡片应该做什么。
enum AuthAction {
  /// 打开账号信息页。
  openAccount,

  /// 打开登录页。
  openLogin,

  /// 离线：只提示，不跳登录（本地播放不受影响）。
  showOfflineHint,

  /// 启动中：不响应。
  none,
}

/// 由三个事实推出状态。`hasCookie` 指本地会话存在（网易云是 `MUSIC_U`）。
AuthPhase resolveAuthPhase({
  required bool initialized,
  required bool hasProfile,
  required bool hasCookie,
}) {
  if (hasProfile) return AuthPhase.online;
  if (!initialized) return AuthPhase.booting;
  return hasCookie ? AuthPhase.offline : AuthPhase.signedOut;
}

/// 卡片第一行文案。
String authChipTitle(AuthPhase phase, {String? nickname}) {
  switch (phase) {
    case AuthPhase.online:
      final n = (nickname ?? '').trim();
      return n.isEmpty ? '已登录' : n;
    case AuthPhase.offline:
      return '离线';
    case AuthPhase.signedOut:
      return '未登录';
    case AuthPhase.booting:
      return '正在连接…';
  }
}

/// 卡片第二行（副标题）。只有离线态需要解释，其余返回 null。
String? authChipSubtitle(AuthPhase phase) =>
    phase == AuthPhase.offline ? '账号未确认' : null;

/// 点击行为。
AuthAction authActionFor(AuthPhase phase) {
  switch (phase) {
    case AuthPhase.online:
      return AuthAction.openAccount;
    case AuthPhase.offline:
      return AuthAction.showOfflineHint;
    case AuthPhase.signedOut:
      return AuthAction.openLogin;
    case AuthPhase.booting:
      return AuthAction.none;
  }
}

/// 离线时的提示语（避免用户以为被登出）。
const String kOfflineHint = '当前离线，账号资料确认不了；本地播放不受影响，联网后会自动恢复。';

/// 「这个功能要登录」的文案，**离线时改口**。
///
/// 用途：日报/歌单/喜欢等在线板块，过去一律写「登录后可…」。离线时这句话是错的
/// ——会话还在，只是确认不了；照原样写会把用户赶去重扫码。所以离线态换一句话，
/// 并把按钮从「去登录」改成「重试」。
///
/// `booting` 走 `signIn`：首屏只有几百毫秒，不值得为它引入第四种话术（否则
/// 启动瞬间会让文案抖一下）。
String authNeedLoginText(
  AuthPhase phase, {
  required String signIn,
  required String offline,
}) =>
    phase == AuthPhase.offline ? offline : signIn;

/// 是否需要给用户一个「重试」入口（而不是「去登录」）。
bool authWantsRetry(AuthPhase phase) => phase == AuthPhase.offline;