import 'dart:async';

import 'package:flutter/foundation.dart';

import '../framework/source/music_source.dart';
import '../models/models.dart';
import '../framework/source/source_exception.dart';
import 'auth_phase.dart';

export 'auth_phase.dart';

/// 登录状态管理：登录、登出、账号资料。
///
/// 只依赖 [MusicSource]：账号能力来自哪个源由装配层决定，这里不关心。
class AuthController extends ChangeNotifier {
  final MusicSource api;

  AuthController(this.api);

  /// 启动时最多等账号接口这么久，超时就先放行界面。
  ///
  /// 为什么必须有这个上限：`api.account()` 走插件进程 + 外网，网络抽风时
  /// 它能挂几分钟不返回；而 `main.dart` 在 `initialized` 为 false 时**只画一个
  /// 转圈**（连侧边栏都没有）。本应用的主体是本地播放，在线账号只是附加能力——
  /// 一个挂住的在线请求不该让本地曲库开不了门。2026-12-14 实测：外网卡住时
  /// 应用一直停在转圈页，等到超时值才自己好。
  static const Duration kInitTimeout = Duration(seconds: 5);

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
  /// 会话（cookie）由源自己持久化，这里只问「当前是谁」——
  /// 不再需要"先 loadCookies 再判断 hasLoginCookie"这套本地先验条件。
  ///
  /// 两条路径：
  /// - 5 秒内问到 → 照旧，`profile` 就位后开门；
  /// - 超时 / 网络异常 → 先开门（未登录态），**请求继续在后台跑**，
  ///   真回来了再把 `profile` 补上并通知界面，不需要用户重启。
  Future<void> init() async {
    final pending = _resolveProfile();
    try {
      await pending.timeout(kInitTimeout);
    } catch (_) {
      // 超时或异常：先把界面放出来，别让用户对着转圈等网络。
    }
    initialized = true;
    notifyListeners();
    // 迟到的结果仍然要落到界面（`_resolveProfile` 自己会 notify）。
    unawaited(pending);
  }

  /// 手动重试账号确认。
  ///
  /// 离线态下界面给的是「重试」而不是「去登录」：会话还在，用户不需要重新扫码，
  /// 只需要再问一次接口。复用 [init] 即可（它自带 5 s 闸门，不会卡住界面）。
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

  Future<bool> _afterLogin() async {
    try {
      final a = await api.account();
      if (a.loggedIn) {
        profile = _toProfile(a);
        error = null;
        notifyListeners();
        return true;
      }
    } catch (_) {}
    return false;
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
      if (!ok) error = 'Cookie 无效或已过期，请重新填写 Cookie';
      return ok;
    } catch (e) {
      error = '登录失败：$e';
      return false;
    } finally {
      loading = false;
      notifyListeners();
    }
  }

  Future<void> logout() async {
    await api.logout();
    profile = null;
    notifyListeners();
  }
}
