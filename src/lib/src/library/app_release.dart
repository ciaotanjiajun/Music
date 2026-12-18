/// 主程序 Release 选择与 CalVer 比较（纯 Dart，续81；双通道规则见下）。
///
/// 版本通道（2026-12-18 定，续101 发布口径）：
/// - **正式版**：tag 形如 `vYYYY.MM.DD`（只有日期），如 `v2026.12.18`，发 GitHub Release
/// - **测试版（debug）**：tag 形如 `vYYYY.MM.DD.1`（日期后追加 `.1`），如 `v2026.12.18.1`，
///   只打 Git Tag、不发 Release（因此不会出现在 `/releases` 里）
///
/// 旧的四段序号 tag（`v2026.12.18.9` 这类）不再视为可更新版本：它们和新
/// debug 版同形，但数字比较里会压过新的日期正式版 `2026.12.18`（9 > 0），
/// 所以候选判定改成「三段的日期 tag，或四段且尾段恰为 1 的 debug tag」。
/// 实际在线更新只可能命中正式版 Release；保留 debug 分支是为兼容历史列表数据。
///
/// 选择规则：不信任 GitHub `/releases` 列表顺序（两位数序号时代实测乱序），
/// 扫描整个列表、按四段数字逐段比较取最大。
///
/// 只依赖 Dart 标准库，供 `services/update_service.dart` 与自检脚本共用。
library;

/// `v2026.12.13.3` → `2026.12.13.3`（只剥掉开头的 v/V）。
String normalizeAppTag(String raw) =>
    raw.trim().replaceFirst(RegExp(r'^[vV]'), '');

/// 正式版 tag 形状：`vYYYY.MM.DD`（只有日期，不带任何后缀）。
bool isStableAppReleaseTag(String tag) =>
    RegExp(r'^[vV]?\d{4}\.\d{1,2}\.\d{1,2}$').hasMatch(tag.trim());

/// debug 版 tag 形状：`vYYYY.MM.DD.1`（日期后追加 `.1`，且只能是 `.1`）。
bool isDebugAppReleaseTag(String tag) =>
    RegExp(r'^[vV]?\d{4}\.\d{1,2}\.\d{1,2}\.1$').hasMatch(tag.trim());

/// 主程序发布 tag 形状：正式版 `vYYYY.MM.DD` 或 debug 版 `vYYYY.MM.DD.1`。
///
/// 与 `framework\plugin\plugin_release.dart` 的 `isAppReleaseTag` 同一条判据；
/// 这里留一份是因为 `update_service.dart` 不依赖插件层。
bool isAppReleaseTag(String tag) =>
    isStableAppReleaseTag(tag) || isDebugAppReleaseTag(tag);

/// 四段 CalVer 逐段比较：>0 表示 [remote] 比 [local] 新。
///
/// 每段按十进制整数比较（因此 `.10` > `.9`，不是字符串字典序）；缺段补 0。
/// 正式版 `2026.12.18` 与 debug 版 `2026.12.18.1` 比：后者大（尾段 1 > 0）。
int compareAppVersions(String remote, String local) {
  final a = _appVersionSegments(remote);
  final b = _appVersionSegments(local);
  for (var i = 0; i < 4; i++) {
    if (a[i] != b[i]) return a[i] - b[i];
  }
  return 0;
}

bool isNewerAppVersion(String remote, String local) =>
    compareAppVersions(remote, local) > 0;

List<int> _appVersionSegments(String v) {
  final parts = normalizeAppTag(v).split(RegExp(r'[.\-+_ ]'));
  final out = <int>[];
  for (final p in parts) {
    final m = RegExp(r'^\d+').firstMatch(p);
    if (m == null) break;
    out.add(int.parse(m.group(0)!));
    if (out.length == 4) break;
  }
  while (out.length < 4) {
    out.add(0);
  }
  return out;
}

/// 从 GitHub `/releases` 返回的原始列表里选出**版本号最大**的候选主程序发布。
///
/// - 跳过非 Map、`draft=true`、tag 不是「正式版 `vYYYY.MM.DD`」或「debug 版
///   `vYYYY.MM.DD.1`」的条目（插件 tag、旧序号 tag `v2026.12.18.9` 都被排除）；
/// - [includeDebug] 为 false（正式版通道）：只认非 prerelease 的正式版 tag；
/// - [includeDebug] 为 true（debug 版通道）：正式版与 debug 版都认（debug 版发布
///   在 GitHub 上标 prerelease，但 debug 版客户端要能收到它）；
/// - 不信任列表顺序，逐条比较版本号取最大；版本号相同的保留靠前那条；
/// - 没有合格条目返回 null。
Map<String, dynamic>? pickLatestAppRelease(
  List<dynamic> rawList, {
  bool includeDebug = false,
}) {
  Map<String, dynamic>? best;
  String? bestVersion;
  for (final e in rawList) {
    if (e is! Map) continue;
    if (e['draft'] == true) continue;
    final rawTagField = e['tag_name'];
    final rawTag = rawTagField is String ? rawTagField : '';
    final stable = isStableAppReleaseTag(rawTag) && e['prerelease'] != true;
    final debug = includeDebug && isDebugAppReleaseTag(rawTag);
    if (!stable && !debug) continue;
    final version = normalizeAppTag(rawTag);
    if (best == null ||
        bestVersion == null ||
        compareAppVersions(version, bestVersion) > 0) {
      best = Map<String, dynamic>.from(e);
      bestVersion = version;
    }
  }
  return best;
}