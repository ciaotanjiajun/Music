/// 应用版本口径（CalVer · 日期版）
///
/// 规则（2026-12-18 起，正式版 / debug 版双通道）：
/// - **正式版**（[channel] = `release`）：版本号只有日期，如 `2026.12.18`
/// - **debug 版**（[channel] = `debug`）：日期后追加 `.1`，如 `2026.12.18.1`
///
/// 六处同步（一律走 `_setup\set_version.ps1 -Channel release|debug`）：
/// 本文件、`pubspec.yaml` 的 `version:`、`_setup\setup.iss` 的 `AppVersion` /
/// `AppFull`、`_setup\apply_exe_meta.ps1` 的 `$fileVer`、`_setup\do_aot.bat` 里
/// `FLUTTER_BUILD_NAME` / `FLUTTER_BUILD_NUMBER` 两条 base64、
/// `.github\workflows\build-windows.yml` 里 rcedit / zip 的版本串。
class AppVersion {
  /// 发布通道：`release` 正式版 / `debug` debug 版
  static const String channel = 'release';

  /// 版本日期：`YYYY.MM.DD`
  static const String date = '2026.12.18';

  /// 是否 debug 版
  static const bool isDebug = channel == 'debug';

  /// 完整版本号：正式版 = 日期；debug 版 = 日期 + `.1`
  static const String full = isDebug ? '$date.1' : date;

  /// 用户可见版本号（与 [full] 同值）
  static const String display = full;
}
