import 'package:flutter/foundation.dart';

import '../framework/source/music_source.dart';
import '../models/models.dart';
import '../framework/source/source_exception.dart';
import '../services/saved_cookie_store.dart';
import 'auth_phase.dart';
import 'mv_availability.dart';

export 'auth_phase.dart';

/// 登录状态管理：登录、登出、账号资料。
///
/// 只依赖 [MusicSource]：账号能力来自哪个源由装配层决定，这里不关心。
class AuthController extends ChangeNotifier {
  final MusicSource api;

  AuthController(this.api);

  UserProfile? profile;
  bool initialized = false;
  bool loading = false;
  String? error;

  /// 最近一次账号 Cookie 保存/补保存失败的脱敏原因；成功后清空。
  ///
  /// 不参与登录流程成败，但必须显示在账号页并保留重试入口，不能静默吞掉。
  String? cookieSaveError;

  /// 最近一次成功保存账号 Cookie 的时间（自动、登录、手动共用）。
  DateTime? cookieSaveAt;

  Future<bool>? _cookieSaveFuture;
  bool? _lastNotifiedSession;

  bool get isLoggedIn => profile != null;

  /// 插件在 ready 之后异步同步本地会话状态完成时调用：只有会话标记变化才通知界面，
  /// 让顶部头像 / 账号页从「未登录」刷新到正确的登录态。
  void refreshSession() {
    final current = hasSession;
    if (_lastNotifiedSession == current) return;
    _lastNotifiedSession = current;
    notifyListeners();
  }

  /// 本地是否还留着会话（cookie）。**不联网**。
  ///
  /// 与 [isLoggedIn] 的区别就是「离线」与「未登录」的分界：cookie 在、资料没拿到
  /// → 只要网络恢复就会自己好，不该让用户以为被登出。
  bool get hasSession => api.hasSession;

  /// 四态（booting / online / offline / signedOut）。
  AuthPhase get phase => resolveAuthPhase(
        initialized: initialized,
        hasProfile: profile != null,
        hasCookie: hasSession,
      );

  /// 启动时恢复登录态。
  ///
  /// 会话（cookie）由源自己持久化，`hasSession` 在插件启动时已同步到本地，
  /// 所以不等网络：立即放行首屏，再在后台确认「当前是谁」；拿到资料后
  /// 通过 `notifyListeners` 把顶部头像从「离线 / 未登录」补成在线昵称。
  Future<void> init() async {
    if (!initialized) {
      initialized = true;
      _lastNotifiedSession = hasSession;
      notifyListeners();
    }
    await _resolveProfile();
  }

  /// 手动重试账号确认。
  ///
  /// 离线态下界面给的是「重试」而不是「去登录」：会话还在，用户不需要重新扫码，
  /// 只需要再问一次接口。复用 [init] 即可（它立即放行，资料在后台补齐）。
  Future<void> retry() => init();

  /// 账号页下拉刷新：重新拉当前账号资料，失败时抛错由页面保留旧资料并提示。
  Future<void> refreshProfile() async {
    final a = await api.account();
    if (!a.loggedIn) {
      throw const SourceException('登录状态已失效，请重新登录');
    }
    profile = _toProfile(a);
    error = null;
    notifyListeners();
    await _ensureCookieSavedForAccount(a);
  }

  Future<void> _resolveProfile() async {
    try {
      final a = await api.account();
      if (a.loggedIn) {
        profile = _toProfile(a);
        notifyListeners();
        // 启动恢复已有登录态时补保存一次；已有当前账号有效 Cookie 时不会覆盖。
        await _ensureCookieSavedForAccount(a);
      }
    } catch (_) {
      // 网络异常时保持未登录状态，稍后可重试。
    }
  }

  UserProfile _toProfile(SourceAccount a) => UserProfile(
        userId: a.userId,
        nickname: a.nickname,
        avatarUrl: a.avatarUrl,
        vipType: a.vip ? 1 : 0,
      );

  void _clearMvCacheIfNetease() {
    if (api.id == 'netease') MvAvailability.instance.clear();
  }

  Future<bool> _afterLogin() async {
    try {
      final a = await api.account();
      if (a.loggedIn) {
        profile = _toProfile(a);
        error = null;
        _clearMvCacheIfNetease();
        notifyListeners();
        await _saveCookieAfterLogin(a);
        return true;
      }
    } catch (_) {}
    return false;
  }

  /// 登录成功后自动向插件导出 Cookie 并按当前音源保存；失败不阻塞登录。
  /// 日志与状态中绝不输出完整 Cookie，失败原因保存在 [cookieSaveError]。
  Future<void> _saveCookieAfterLogin(SourceAccount account) async {
    if (api is! CookieAuthSource) return;
    await _runCookieSave(account, force: true, manual: false);
  }

  /// 按当前登录态构造轻量账号对象，供补保存与账号页复用。
  SourceAccount _accountFromProfile() {
    final p = profile;
    return SourceAccount(
      loggedIn: p != null,
      userId: p?.userId ?? 0,
      nickname: p?.nickname ?? '',
      avatarUrl: p?.avatarUrl ?? '',
      vip: (p?.vipType ?? 0) > 0,
    );
  }

  String _accountKey(SourceAccount account) {
    if (account.userId != 0) return '${account.userId}';
    if (account.nickname.isNotEmpty) return account.nickname;
    return '${profile?.userId ?? ''}';
  }

  /// 是否已有当前 `sourceId + accountId` 且内容有效的已保存 Cookie。
  bool hasSavedCookieFor(SourceAccount account) {
    final saved = SavedCookieStore.load(api.id);
    return saved != null &&
        saved.accountId == _accountKey(account) &&
        saved.cookie.trim().isNotEmpty;
  }

  /// 已登录态启动、重试账号或打开账号页时调用：缺失或账号变化才补保存。
  ///
  /// 与登录成功、手动保存共用 [_persistCookieForAccount]，已存在有效 Cookie
  /// 时不重复导出覆盖。
  Future<bool> ensureCurrentAccountCookieSaved({SourceAccount? account}) =>
      _ensureCookieSavedForAccount(account);

  Future<bool> _ensureCookieSavedForAccount(SourceAccount? account) async {
    if (api is! CookieAuthSource) return false;
    var target = account;
    if (target == null) {
      if (profile != null) {
        target = _accountFromProfile();
      } else {
        try {
          target = await api.account();
        } on SourceException catch (e) {
          _recordCookieFailure(redactCookieText(e.message), manual: false);
          return false;
        } catch (e) {
          _recordCookieFailure(redactCookieText('获取账号信息失败：$e'), manual: false);
          return false;
        }
      }
    }
    if (!target.loggedIn) return false;
    if (hasSavedCookieFor(target)) {
      cookieSaveError = null;
      return true;
    }
    return _runCookieSave(target, force: false, manual: false);
  }

  Future<bool> _runCookieSave(
    SourceAccount account, {
    required bool force,
    required bool manual,
  }) {
    final active = _cookieSaveFuture;
    if (active != null) return active;
    final future = _persistCookieForAccount(
      account,
      force: force,
      manual: manual,
    );
    _cookieSaveFuture = future;
    return future.whenComplete(() {
      if (identical(_cookieSaveFuture, future)) _cookieSaveFuture = null;
    });
  }

  Future<bool> _persistCookieForAccount(
    SourceAccount account, {
    required bool force,
    required bool manual,
  }) async {
    final accountId = _accountKey(account);
    if (!force) {
      final existing = SavedCookieStore.load(api.id);
      if (existing != null &&
          existing.accountId == accountId &&
          existing.cookie.trim().isNotEmpty) {
        cookieSaveError = null;
        return true;
      }
    }
    try {
      final cookie = await exportCookie();
      await SavedCookieStore.save(SavedCookie(
        sourceId: api.id,
        accountId: accountId,
        nickname: account.nickname.isNotEmpty
            ? account.nickname
            : (profile?.nickname ?? ''),
        cookie: cookie,
        savedAt: DateTime.now(),
      ));
      cookieSaveError = null;
      cookieSaveAt = DateTime.now();
      if (manual) error = null;
      debugPrint('[AuthController] Cookie 已保存 source=${api.id} '
          'mode=${manual ? 'manual' : (force ? 'login' : 'auto')}');
      notifyListeners();
      return true;
    } on SourceException catch (e) {
      _recordCookieFailure(redactCookieText(e.message), manual: manual);
      return false;
    } catch (e) {
      _recordCookieFailure(redactCookieText('保存 Cookie 失败：$e'), manual: manual);
      return false;
    }
  }

  void _recordCookieFailure(String message, {required bool manual}) {
    final safe = redactCookieText(message);
    cookieSaveError = safe;
    if (manual) error = safe;
    debugPrint('[AuthController] Cookie ${manual ? '手动保存' : '自动补保存'}失败 '
        'source=${api.id} error=$safe');
    notifyListeners();
  }

  /// 主动导出当前登录账号完整 Cookie；失败抛可读 [SourceException]。
  Future<String> exportCookie() async {
    if (api is! CookieAuthSource) {
      throw const SourceException('当前插件不支持导出 Cookie');
    }
    final source = api as CookieAuthSource;
    try {
      final cookie = (await source.exportCookie()).trim();
      if (cookie.isEmpty) {
        throw const SourceException('当前未登录，无法导出 Cookie');
      }
      return cookie;
    } on SourceException catch (e) {
      throw SourceException(redactCookieText(e.message));
    } catch (e) {
      throw SourceException(redactCookieText('导出 Cookie 失败：$e'));
    }
  }

  /// 账号页「保存当前账号 Cookie」：与自动补保存、登录保存共用同一逻辑。
  Future<bool> saveCurrentAccountCookie() async {
    error = null;
    cookieSaveError = null;
    try {
      final account =
          profile == null ? await api.account() : _accountFromProfile();
      if (!account.loggedIn) {
        throw const SourceException('当前未登录，无法导出 Cookie');
      }
      final ok = await _runCookieSave(account, force: true, manual: true);
      if (!ok) error = cookieSaveError;
      return ok;
    } on SourceException catch (e) {
      final msg = redactCookieText(e.message);
      cookieSaveError = msg;
      error = msg;
      debugPrint('[AuthController] Cookie 手动保存失败 source=${api.id} error=$msg');
      notifyListeners();
      return false;
    } catch (e) {
      final msg = redactCookieText('获取账号信息失败：$e');
      cookieSaveError = msg;
      error = msg;
      debugPrint('[AuthController] Cookie 手动保存失败 source=${api.id} error=$msg');
      notifyListeners();
      return false;
    }
  }

  /// 二维码登录成功后刷新账号资料。
  Future<bool> onQrLoginSuccess() => _afterLogin();

  Future<bool> phoneLogin(String phone, String password) async {
    loading = true;
    error = null;
    notifyListeners();
    try {
      await api.loginPhone(phone, password);
      final ok = await _afterLogin();
      if (!ok) error = '登录失败，请检查手机号与密码';
      return ok;
    } on SourceException catch (e) {
      error = e.message;
      return false;
    } catch (e) {
      error = '登录失败：$e';
      return false;
    } finally {
      loading = false;
      notifyListeners();
    }
  }

  /// 发送短信验证码；成功返回 true。
  Future<bool> sendSmsCaptcha(String phone) async {
    try {
      await api.sendSms(phone);
      error = null;
      return true;
    } on SourceException catch (e) {
      error = e.message;
      return false;
    } catch (e) {
      error = '发送失败：$e';
      return false;
    }
  }

  /// 手机号 + 短信验证码登录。
  Future<bool> smsLogin(String phone, String captcha) async {
    loading = true;
    error = null;
    notifyListeners();
    try {
      await api.loginSms(phone, captcha);
      final ok = await _afterLogin();
      if (!ok) error = '登录失败，请检查手机号与验证码';
      return ok;
    } on SourceException catch (e) {
      error = e.message;
      return false;
    } catch (e) {
      error = '登录失败：$e';
      return false;
    } finally {
      loading = false;
      notifyListeners();
    }
  }

  /// 凭据（Cookie）登录，格式由当前在线源插件定义。
  Future<bool> loginWithCookie(String raw) async {
    loading = true;
    error = null;
    notifyListeners();
    try {
      await api.loginWithCookie(raw);
      final ok = await _afterLogin();
      if (!ok) {
        error = 'Cookie 无效或已过期，请重新填写';
      }
      return ok;
    } on SourceException catch (e) {
      error = redactCookieText(e.message, rawCookie: raw);
      return false;
    } catch (e) {
      error = redactCookieText('登录失败：$e', rawCookie: raw);
      return false;
    } finally {
      loading = false;
      notifyListeners();
    }
  }

  Future<void> logout() async {
    await api.logout();
    profile = null;
    cookieSaveError = null;
    _clearMvCacheIfNetease();
    notifyListeners();
  }
}
