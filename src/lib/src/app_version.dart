/// 应用版本口径（CalVer · 日期版）
///
/// 规则（2026-12-18 起，正式版 / debug 版双通道）：
/// - **正式版**（[channel] = `release`）：版本号只有日期，如 `2026.12.19`
/// - **debug 版**（[channel] = `debug`）：日期后追加 `.N`，表示当天第 N 版，如 `2026.12.19.2`
///
/// 六处同步（一律走 `_setup\set_version.ps1 -Channel release|debug [-Pre N]`）：
/// 本文件、`pubspec.yaml` 的 `version:`、`_setup\setup.iss` 的 `AppVersion` /
/// `AppFull`、`_setup\apply_exe_meta.ps1` 的 `$fileVer`、`_setup\do_aot.bat` 里
/// `FLUTTER_BUILD_NAME` / `FLUTTER_BUILD_NUMBER` 两条 base64、
/// `.github\workflows\build-windows.yml` 里 rcedit / zip 的版本串。
class AppVersion {
  /// 发布通道：`release` 正式版 / `debug` debug 版
  static const String channel = 'release';

  /// 版本日期：`YYYY.MM.DD`
  static const String date = '2026.12.27';

  /// 当天版本序号（仅 debug 版生效）：`.1` = 当天第 1 版，`.2` = 当天第 2 版…
  static const int pre = 0;

  /// 是否 debug 版
  static const bool isDebug = channel == 'debug';

  /// 完整版本号：正式版 = 日期；debug 版 = 日期 + `.<当天第几版>`
  static const String full = isDebug ? '$date.$pre' : date;

  /// 用户可见版本号（与 [full] 同值）
  static const String display = full;
}