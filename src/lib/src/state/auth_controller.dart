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

  bool get isLoggedIn => profile != null;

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
      notifyListeners();
    }
    await _resolveProfile();
  }

  /// 手动重试账号确认。
  ///
  /// 离线态下界面给的是「重试」而不是「去登录」：会话还在，用户不需要重新扫码，
  /// 只需要再问一次接口。复用 [init] 即可（它立即放行，资料在后台补齐）。
  Future<void> retry() => init();

  Future<void> _resolveProfile() async {
    try {
      final a = await api.account();
      if (a.loggedIn) {
        profile = _toProfile(a);
        notifyListeners();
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

  /// 登录成功后自动向插件导出 Cookie 并按当前音源保存；失败静默，不阻塞登录。
  /// 日志与状态中绝不输出完整 Cookie。
  Future<void> _saveCookieAfterLogin(SourceAccount account) async {
    if (api is! CookieAuthSource) return;
    final source = api as CookieAuthSource;
    try {
      final cookie = (await source.exportCookie()).trim();
      if (cookie.isEmpty) return;
      final accountId = account.userId != 0
          ? '${account.userId}'
          : (account.nickname.isNotEmpty
              ? account.nickname
              : '${profile?.userId ?? ''}');
      await SavedCookieStore.save(SavedCookie(
        sourceId: api.id,
        accountId: accountId,
        nickname: account.nickname.isNotEmpty
            ? account.nickname
            : (profile?.nickname ?? ''),
        cookie: cookie,
        savedAt: DateTime.now(),
      ));
    } catch (_) {
      // 旧插件不支持 auth.cookie.export 或导出失败：不影响已完成的登录。
    }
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

  /// 账号页「保存当前账号 Cookie」：导出并覆盖保存到 [SavedCookieStore]。
  Future<bool> saveCurrentAccountCookie() async {
    error = null;
    try {
      var account = profile == null
          ? await api.account()
          : SourceAccount(
              loggedIn: true,
              userId: profile!.userId,
              nickname: profile!.nickname,
              avatarUrl: profile!.avatarUrl,
              vip: profile!.vipType > 0,
            );
      if (!account.loggedIn) {
        throw const SourceException('当前未登录，无法导出 Cookie');
      }
      final cookie = await exportCookie();
      final accountId = account.userId != 0
          ? '${account.userId}'
          : (account.nickname.isNotEmpty ? account.nickname : '${profile?.userId ?? ''}');
      await SavedCookieStore.save(SavedCookie(
        sourceId: api.id,
        accountId: accountId,
        nickname: account.nickname.isNotEmpty
            ? account.nickname
            : (profile?.nickname ?? ''),
        cookie: cookie,
        savedAt: DateTime.now(),
      ));
      notifyListeners();
      return true;
    } on SourceException catch (e) {
      error = redactCookieText(e.message);
      notifyListeners();
      return false;
    } catch (e) {
      error = redactCookieText('保存 Cookie 失败：$e');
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
    _clearMvCacheIfNetease();
    notifyListeners();
  }
}
