/// 插件发布（GitHub Release）的纯规则：tag 约定、候选筛选、版本比较、摘要校验。
///
/// 为什么不能直接读 `/releases/latest`：仓库里同时存在主程序发布
/// （tag 形如 `v2026.12.14.32`，CalVer）与插件发布（如 `demo-v2026.01.01`）。
/// `latest` 只按创建时间给最近一条：插件检查更新拿到主程序的 CalVer 去和
/// 自己的版本比，永远「有新版」，再去找对应的插件资产
/// 必然缺失。所以插件只看带自己 tag 前缀 `<id>-v` 的 release，主程序的
/// `update_service.dart` 也只认 `v<CalVer>` 形状的 tag（`isAppReleaseTag`）。
///
/// 本文件不 import Flutter、不碰磁盘，`dart run tool\verify_plugin_release.dart` 直接可测。
library;

import 'dart:convert';

import 'package:crypto/crypto.dart';

/// 插件发布的 tag 约定：`<id>-v<version>`，如 `demo-v2026.01.01`。
String pluginReleaseTag(String id, String version) => '$id-v$version';

/// 从 tag 取版本号：必须以 `<id>-v` 开头、后面是 2–4 段数字版本。
///
/// 不是这个插件的 tag（主程序的 `v2026.x.y`、别的插件）一律返回 null。
String? pluginVersionFromTag(String id, String tag) {
  final prefix = '$id-v';
  final t = tag.trim();
  if (!t.startsWith(prefix)) return null;
  final v = t.substring(prefix.length);
  if (!RegExp(r'^\d+(\.\d+){1,3}$').hasMatch(v)) return null;
  return v;
}

/// 主程序发布的 tag 形状（2026-12-18 双通道口径；2026-12-19 起支持预发布序号叠加）：
/// 正式版 `vYYYY.MM.DD`（只有日期）或 debug 版 `vYYYY.MM.DD.N`（N≥1，如 `.1` `.2`）。
///
/// 与 `library\app_release.dart` 的 `isAppReleaseTag` 同一条判据；
/// 插件 tag（如 `demo-v2026.01.01`）不以年份开头，不匹配。
bool isAppReleaseTag(String tag) =>
    RegExp(r'^[vV]?\d{4}\.\d{1,2}\.\d{1,2}(\.[1-9]\d*)?$').hasMatch(tag.trim());

/// 一条插件自己的 release（已经从 release 列表里筛出来的候选）。
class PluginRelease {
  const PluginRelease({
    required this.id,
    required this.version,
    required this.tag,
    required this.assetName,
    required this.assetUrl,
    this.sizeBytes = 0,
    this.digest,
  });

  final String id;
  final String version;
  final String tag;
  final String assetName;
  final String assetUrl;
  final int sizeBytes;

  /// GitHub 给的资产摘要，形如 `sha256:<64 位十六进制>`；老资产可能为 null。
  final String? digest;
}

/// 把 `/releases` 返回的 JSON 列表筛成该插件自己的候选版本。
///
/// 跳过：draft、tag 不是 `<id>-v<ver>` 的（含主程序发布）、
/// 以及资产列表里找不到 `assetTemplate`（`{version}` 已替换）的 release。
/// [includePrerelease] 为 true（测试版渠道）时一并接收 `prerelease=true` 的发布。
List<PluginRelease> pluginReleasesFromJson(
  String id,
  String assetTemplate,
  Object? decoded, {
  bool includePrerelease = false,
}) {
  final out = <PluginRelease>[];
  if (decoded is! List) return out;
  for (final raw in decoded) {
    if (raw is! Map) continue;
    if (raw['draft'] == true) continue;
    if (raw['prerelease'] == true && !includePrerelease) continue;
    final tag = (raw['tag_name'] as String? ?? '').trim();
    final version = pluginVersionFromTag(id, tag);
    if (version == null) continue;
    final assetName = assetTemplate.replaceAll('{version}', version);
    Map<dynamic, dynamic>? hit;
    for (final a in (raw['assets'] as List? ?? const [])) {
      if (a is Map && (a['name'] as String?) == assetName) {
        hit = a;
        break;
      }
    }
    if (hit == null) continue;
    final url = (hit['browser_download_url'] as String? ?? '').trim();
    if (url.isEmpty) continue;
    out.add(PluginRelease(
      id: id,
      version: version,
      tag: tag,
      assetName: assetName,
      assetUrl: url,
      sizeBytes: (hit['size'] as num?)?.toInt() ?? 0,
      digest: hit['digest'] as String?,
    ));
  }
  return out;
}

/// 解码 UTF-8 文本：容错替换坏字节，并剥掉可能存在的 UTF-8 BOM。
String decodeUtf8Text(List<int> bytes) {
  final text = utf8.decode(bytes, allowMalformed: true);
  return text.startsWith('\uFEFF') ? text.substring(1) : text;
}

/// 从 GitHub `releases.atom` XML 解析该插件的候选发布。
///
/// 这条路径不访问 `api.github.com`：API 403 rate limit / 超时 / 非 200 时，
/// 仍可通过 HTML 域的 atom feed 拿到最新含 Pre-release 的 tag，再按固定规则
/// 拼出资产地址 `https://github.com/<repo>/releases/download/<tag>/<asset>`。
/// `releases.atom` 的每个 `<entry>` 只保证有 release tag 与标题，没有资产
/// 大小 / digest，因此 [PluginRelease.sizeBytes] 为 0、[PluginRelease.digest]
/// 为 null（脚本插件安装只下载单文件，不依赖摘要校验）。
List<PluginRelease> pluginReleasesFromAtom(
  String id,
  String assetTemplate,
  String repo,
  String atomXml,
) {
  final out = <PluginRelease>[];
  final entryRe =
      RegExp(r'<entry\b[^>]*>([\s\S]*?)</entry>', caseSensitive: false);
  final linkRe = RegExp(
      r'''<link\b[^>]*href=["']([^"']*/releases/tag/[^"']+)["']''',
      caseSensitive: false);
  final idRe = RegExp(r'<id>\s*([^<]+?)\s*</id>', caseSensitive: false);
  final seen = <String>{};
  for (final m in entryRe.allMatches(atomXml)) {
    final block = m.group(1) ?? '';
    var tag = '';
    final link = linkRe.firstMatch(block);
    if (link != null) {
      final href = link.group(1) ?? '';
      final parts = Uri.tryParse(href)?.pathSegments ?? const <String>[];
      final i = parts.indexOf('tag');
      if (i >= 0 && i + 1 < parts.length) tag = parts[i + 1];
    }
    if (tag.isEmpty) {
      final raw = (idRe.firstMatch(block)?.group(1) ?? '').trim();
      final slash = raw.lastIndexOf('/');
      if (raw.startsWith('tag:github.com') && slash >= 0) {
        tag = raw.substring(slash + 1);
      }
    }
    if (tag.isEmpty) continue;
    final version = pluginVersionFromTag(id, tag);
    if (version == null) continue;
    final assetName = assetTemplate.replaceAll('{version}', version);
    final assetUrl = 'https://github.com/$repo/releases/download/'
        '${Uri.encodeComponent(tag)}/${Uri.encodeComponent(assetName)}';
    if (!seen.add(assetUrl)) continue;
    out.add(PluginRelease(
      id: id,
      version: version,
      tag: tag,
      assetName: assetName,
      assetUrl: assetUrl,
    ));
  }
  return out;
}

/// 从 `releases.atom` 候选里挑最新一版（含 Pre-release）；无匹配返回 null。
PluginRelease? latestPluginReleaseFromAtom(
  String id,
  String assetTemplate,
  String repo,
  String atomXml,
) =>
    pickPluginUpdate(
      pluginReleasesFromAtom(id, assetTemplate, repo, atomXml),
      '0',
    );

/// 从候选里挑出可升级的最新一版：必须比 [currentVersion] 新，多版并存取最高。
PluginRelease? pickPluginUpdate(
  List<PluginRelease> releases,
  String currentVersion,
) {
  PluginRelease? best;
  for (final r in releases) {
    if (comparePluginVersions(r.version, currentVersion) <= 0) continue;
    if (best == null || comparePluginVersions(r.version, best.version) > 0) {
      best = r;
    }
  }
  return best;
}

/// 判断插件版本号前三段日期是否晚于 [today]（`YYYY.MM.DD`）。
///
/// 旧版本号曾错误使用未来日期（如 `2026.12.25`、`2026.12.26`、`2026.12.27`），
/// 这类已安装版本不能靠版本比较自动降级，需要提示用户手动卸载重装修正后的版本。
bool pluginVersionHasFutureDate(String version, String today) {
  List<int>? dateParts(String raw) {
    final parts = raw.trim().replaceFirst(RegExp(r'^[vV]'), '').split(RegExp(r'[.\-+_]'));
    if (parts.length < 3) return null;
    final out = <int>[];
    for (var i = 0; i < 3; i++) {
      final m = RegExp(r'^\d+$').firstMatch(parts[i]);
      if (m == null) return null;
      out.add(int.parse(parts[i]));
    }
    if (out[1] < 1 || out[1] > 12 || out[2] < 1 || out[2] > 31) return null;
    return out;
  }

  final v = dateParts(version);
  final t = dateParts(today);
  if (v == null || t == null) return false;
  final vDate = v[0] * 10000 + v[1] * 100 + v[2];
  final tDate = t[0] * 10000 + t[1] * 100 + t[2];
  return vDate > tDate;
}

/// 版本比较：按 `.` `-` `+` `_` 拆段，取每段开头的数字，不足 4 段补 0。
///
/// 返回 >0 表示 [a] 更新；<=0 表示不是。与主程序 CalVer 的比较口径一致。
int comparePluginVersions(String a, String b) {
  List<int> seg(String v) {
    final out = <int>[];
    final parts =
        v.trim().replaceFirst(RegExp(r'^[vV]'), '').split(RegExp(r'[.\-+_]'));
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

  final x = seg(a);
  final y = seg(b);
  for (var i = 0; i < 4; i++) {
    if (x[i] != y[i]) return x[i] - y[i];
  }
  return 0;
}

/// `sha256:<64 位 hex>` → 小写 hex；格式不对返回 null（当没有摘要）。
String? sha256HexFromDigest(String? digest) {
  if (digest == null) return null;
  final d = digest.trim().toLowerCase();
  if (!d.startsWith('sha256:')) return null;
  final hex = d.substring(7);
  return RegExp(r'^[0-9a-f]{64}$').hasMatch(hex) ? hex : null;
}

/// 下载完的插件包是否可信：体积对得上（release 给了非 0 大小时），
/// 且摘要对得上（release 给了合法 `sha256:` 摘要时）。两项都缺省视为无法核对 → 放行。
bool pluginArchiveOk(
  PluginRelease release, {
  required int bytes,
  required String actualSha256,
}) {
  if (release.sizeBytes > 0 && bytes != release.sizeBytes) return false;
  final expect = sha256HexFromDigest(release.digest);
  if (expect != null && expect != actualSha256.trim().toLowerCase()) {
    return false;
  }
  return true;
}

/// 把字节数组算成小写 hex（与 GitHub 摘要同口径）。
String sha256HexOf(List<int> bytes) =>
    sha256.convert(bytes).toString().toLowerCase();
