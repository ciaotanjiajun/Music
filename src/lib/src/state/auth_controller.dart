import 'package:flutter/foundation.dart';

import '../models/models.dart';
import '../netease/ncm_api.dart';

/// 登录状态管理：登录、登出、账号资料。
class AuthController extends ChangeNotifier {
  final NcmApi api;

  AuthController(this.api);

  UserProfile? profile;
  bool initialized = false;
  bool loading = false;
  String? error;

  bool get isLoggedIn => profile != null;

  /// 启动时恢复登录态：加载本地 cookie 并校验。
  Future<void> init() async {
    try {
      await api.loadCookies();
      if (api.hasLoginCookie) {
        final p = await api.account();
        if (p != null) profile = UserProfile.fromJson(p);
      }
    } catch (_) {
      // 网络异常时保持未登录状态，稍后可重试。
    }
    initialized = true;
    notifyListeners();
  }

  Future<bool> _afterLogin([Map<String, dynamic>? fallback]) async {
    try {
      final p = await api.account();
      if (p != null) {
        profile = UserProfile.fromJson(p);
        error = null;
        notifyListeners();
        return true;
      }
    } catch (_) {}
    // 接口异常时退回登录响应里携带的资料。
    if (fallback != null && fallback['userId'] != null) {
      profile = UserProfile.fromJson(fallback);
      error = null;
      notifyListeners();
      return true;
    }
    return false;
  }

  /// 二维码登录成功后刷新账号资料（可携带扫码响应兜底）。
  Future<bool> onQrLoginSuccess([Map<String, dynamic>? qrResponse]) =>
      _afterLogin(qrResponse);

  Future<bool> phoneLogin(String phone, String password) async {
    loading = true;
    error = null;
    notifyListeners();
    try {
      await api.phoneLogin(phone, password);
      final ok = await _afterLogin();
      if (!ok) error = '登录失败，请检查手机号与密码';
      return ok;
    } on NcmException catch (e) {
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
      await api.smsCaptchaSent(phone);
      error = null;
      return true;
    } on NcmException catch (e) {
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
      await api.phoneLoginCaptcha(phone, captcha);
      final ok = await _afterLogin();
      if (!ok) error = '登录失败，请检查手机号与验证码';
      return ok;
    } on NcmException catch (e) {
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

  /// Cookie 登录（MUSIC_U 或完整 Cookie 串）。
  Future<bool> loginWithCookie(String raw) async {
    loading = true;
    error = null;
    notifyListeners();
    try {
      api.loginWithCookie(raw);
      final ok = await _afterLogin();
      if (!ok) error = 'Cookie 无效或已过期，请重新复制 MUSIC_U';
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
