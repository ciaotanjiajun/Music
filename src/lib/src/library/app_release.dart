/// 主程序 Release 选择与 CalVer 比较（纯 Dart，续81）。
///
/// 为什么单独抽出来：续81 发布 `.10` 时，`fetchLatest` 直接取 GitHub Releases
/// 列表里**第一条**符合 `v<CalVer>` 的条目；但 GitHub 列表在两位数构建号下
/// 并不按版本号大小排序（实测 `.10` 落在 `.9` 之后），导致 `.10` 明明已发布，
/// 检查更新却仍把 `.9` 当最新。这里改成扫描整个列表、按四段数字逐段比较取最大，
/// 并用 `tool/verify_update_order.dart` 固化回归。
///
/// 只依赖 Dart 标准库，供 `services/update_service.dart` 与自检脚本共用。
library;

/// `v2026.12.13.3` → `2026.12.13.3`（只剥掉开头的 v/V）。
String normalizeAppTag(String raw) =>
    raw.trim().replaceFirst(RegExp(r'^[vV]'), '');

/// 主程序发布 tag 形状：`v` + 四位年份开头的 CalVer（`v2026.12.14.32`）。
///
/// 与 `framework\plugin\plugin_release.dart` 的 `isAppReleaseTag` 同一条正则；
/// 这里留一份是因为 `update_service.dart` 不依赖插件层。
bool isAppReleaseTag(String tag) =>
    RegExp(r'^[vV]?\d{4}\.\d{1,2}\.\d{1,2}(\.\d+)?$').hasMatch(tag.trim());

/// 四段 CalVer 逐段比较：>0 表示 [remote] 比 [local] 新。
///
/// 每段按十进制整数比较（因此 `.10` > `.9`，不是字符串字典序）；缺段补 0。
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

/// 从 GitHub `/releases` 返回的原始列表里选出**版本号最大**的正式主程序发布。
///
/// 规则：
/// - 跳过非 Map、`draft=true`、`prerelease=true`、tag 不符合 `v<CalVer>` 的条目
///   （插件 tag 如 `netease-v2026.12.16` 自然被排除）；
/// - 不信任列表顺序，逐条比较版本号取最大；版本号相同的保留靠前那条；
/// - 没有合格条目返回 null。
Map<String, dynamic>? pickLatestAppRelease(List<dynamic> rawList) {
  Map<String, dynamic>? best;
  String? bestVersion;
  for (final e in rawList) {
    if (e is! Map) continue;
    if (e['draft'] == true || e['prerelease'] == true) continue;
    final rawTagField = e['tag_name'];
    final rawTag = rawTagField is String ? rawTagField : '';
    if (!isAppReleaseTag(rawTag)) continue;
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