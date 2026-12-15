/// 应用版本口径（CalVer · 日期版）
///
/// 规则（参照 Ubuntu / VS Code 等大厂的日期版本实践，并兼容 Windows 版本资源四段格式）：
/// - 展示版本：`YYYY.MM.DD`，同一天有多次构建时追加 `.N`，如 `2026.12.13.2`
/// - 二进制四段：`YYYY.MM.DD.N`（写入 exe 版本资源与安装包 VersionInfo，由 rcedit / Inno Setup 设置）
/// - pubspec 构建号：`YYYYMMDDNN` 纯整数（Dart/Flutter 要求 build number 为整数）
///
/// **发布时五处必须同步**：本文件、`pubspec.yaml` 的 `version:`、`_setup\setup.iss` 的
/// `AppVersion` 与 `VersionInfoVersion`、`_setup\apply_exe_meta.ps1` 的 `$fileVer`、
/// `_setup\do_aot.bat` 里 `FLUTTER_BUILD_NAME` / `FLUTTER_BUILD_NUMBER` 两条 base64。
class AppVersion {
  /// 用户可见版本号：`2026.12.14`
  static const String display = '2026.12.14';

  /// 构建日期（用于关于页展示）
  static const String buildDate = '2026-12-14';

  /// 当日构建序号（同日多次发布递增）
  static const int buildNo = 22;

  /// 完整四段版本：`2026.12.14.22`
  static const String full = '2026.12.14.22';
}
