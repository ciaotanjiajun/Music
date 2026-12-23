/// 官方插件目录（远程 JSON 规则 + 内置兜底）。
///
/// 主程序不再把官方插件列表写死在二进制里：启动、插件页刷新与后台同步时
/// 拉取仓库根目录的 `official_plugins.json`，旧版主程序只要具备远程目录能力，
/// 之后新增官方插件只需要更新该 JSON，无需再发主程序版本。
///
/// 本文件是纯 Dart，不依赖 Flutter / 网络，供测试与自检脚本直接复用。
library;

import 'dart:convert';

/// 一个官方插件条目：一个插件一个独立仓库，仓库只发布自己的脚本资产。
class OfficialPluginInfo {
  const OfficialPluginInfo({
    required this.id,
    required this.name,
    required this.repo,
    required this.asset,
  });

  final String id;
  final String name;
  final String repo;
  final String asset;

  /// 稳定版渠道：仓库最新正式 Release 的固定资产地址。
  String get stableUrl =>
      'https://github.com/$repo/releases/latest/download/$asset';

  /// 插件仓库主页（元数据 / 文档入口，不在安装流程里自动打开）。
  String get repoUrl => 'https://github.com/$repo';
}

/// 远程目录尚未拉取或拉取失败时的内置兜底（只在离线 / 首次冷启动用）。
const List<OfficialPluginInfo> builtinOfficialPlugins = [
  OfficialPluginInfo(
    id: 'netease',
    name: '网易云音乐',
    repo: 'ciaotanjiajun/Music-Plugin-Netease',
    asset: 'netease.js',
  ),
  OfficialPluginInfo(
    id: 'bilibili',
    name: '哔哩哔哩',
    repo: 'ciaotanjiajun/Music-Plugin-Bilibili',
    asset: 'bilibili.js',
  ),
  OfficialPluginInfo(
    id: 'qqmusic',
    name: 'QQ音乐',
    repo: 'ciaotanjiajun/Music-Plugin-QQMusic',
    asset: 'qqmusic.js',
  ),
  OfficialPluginInfo(
    id: 'kugou',
    name: '酷狗音乐',
    repo: 'ciaotanjiajun/Music-Plugin-Kugou',
    asset: 'kugou.js',
  ),
  OfficialPluginInfo(
    id: 'ytmusic',
    name: 'YouTube Music',
    repo: 'ciaotanjiajun/Music-Plugin-YouTubeMusic',
    asset: 'ytmusic.js',
  ),
];

final RegExp _idPattern = RegExp(r'^[a-z0-9][a-z0-9._-]{1,40}$');
final RegExp _repoPattern =
    RegExp(r'^[A-Za-z0-9][A-Za-z0-9_.-]*/[A-Za-z0-9][A-Za-z0-9_.-]*$');
final RegExp _assetPattern = RegExp(r'^[A-Za-z0-9][A-Za-z0-9._-]*\.js$');

/// 解析官方插件目录 JSON。
///
/// 结构固定：
/// ```json
/// {
///   "schema": 1,
///   "plugins": [
///     {"id": "netease", "name": "网易云音乐",
///      "repo": "ciaotanjiajun/Music-Plugin-Netease", "asset": "netease.js"}
///   ]
/// }
/// ```
/// 整体非法（非 JSON、schema 不对、plugins 为空）返回 null，调用方保留
/// 本地缓存或内置兜底；单条非法 / 重复 id 只跳过该条，不拖垮整份目录。
List<OfficialPluginInfo>? parseOfficialPluginCatalog(String text) {
  Object? decoded;
  try {
    decoded = jsonDecode(text);
  } catch (_) {
    return null;
  }
  if (decoded is! Map) return null;
  if (decoded['schema'] != 1) return null;
  final rawPlugins = decoded['plugins'];
  if (rawPlugins is! List || rawPlugins.isEmpty) return null;

  final out = <OfficialPluginInfo>[];
  final seen = <String>{};
  for (final raw in rawPlugins) {
    if (raw is! Map) continue;
    final id = (raw['id'] ?? '').toString().trim();
    final name = (raw['name'] ?? '').toString().trim();
    final repo = (raw['repo'] ?? '').toString().trim();
    final asset = (raw['asset'] ?? '').toString().trim();
    if (!_idPattern.hasMatch(id) ||
        name.isEmpty ||
        name.length > 40 ||
        !_repoPattern.hasMatch(repo) ||
        !_assetPattern.hasMatch(asset)) {
      continue;
    }
    if (!seen.add(id)) continue;
    out.add(OfficialPluginInfo(
      id: id,
      name: name,
      repo: repo,
      asset: asset,
    ));
  }
  return out.isEmpty ? null : List.unmodifiable(out);
}
