import 'dart:convert';
import 'dart:io';

import '../ipc/json_rpc.dart';

/// 插件清单：`<插件目录>/manifest.json`。
///
/// 字段保持最小集，全部为 ASCII 键，值允许 UTF-8：
/// ```json
/// {
///   "id": "netease",
///   "name": "网易云音乐",
///   "version": "1.4.0",
///   "protocol": 1,
///   "entry": "netease_plugin.exe",
///   "args": [],
///   "capabilities": ["search", "playlist", "stream", "lyric", "login.qr"],
///   "description": "网易云音乐在线源",
///   "homepage": "https://github.com/ciaotanjiajun/music-plugin-netease",
///   "update": {
///     "kind": "github-release",
///     "repo": "ciaotanjiajun/music-plugin-netease",
///     "asset": "netease-plugin-{version}.zip"
///   },
///   "minAppVersion": "2026.12.13"
/// }
/// ```
class PluginManifest {
  PluginManifest({
    required this.id,
    required this.name,
    required this.version,
    required this.entry,
    this.protocol = kPluginProtocolVersion,
    this.args = const [],
    this.capabilities = const {},
    this.description = '',
    this.homepage,
    this.updateKind,
    this.updateRepo,
    this.updateAsset,
    this.minAppVersion,
    this.dir,
  });

  final String id;
  final String name;
  final String version;
  final String entry;
  final int protocol;
  final List<String> args;
  final Set<String> capabilities;
  final String description;
  final String? homepage;

  /// `github-release` 或空（不自动更新）。
  final String? updateKind;
  final String? updateRepo;
  final String? updateAsset;
  final String? minAppVersion;

  /// 清单所在目录（安装后由宿主填充）。
  final Directory? dir;

  String get entryPath =>
      dir == null ? entry : '${dir!.path}${Platform.pathSeparator}$entry';

  bool has(String capability) => capabilities.contains(capability);

  bool get canUpdate =>
      updateKind == 'github-release' &&
      (updateRepo ?? '').contains('/') &&
      (updateAsset ?? '').isNotEmpty;

  PluginManifest copyWith({Directory? dir}) => PluginManifest(
        id: id,
        name: name,
        version: version,
        entry: entry,
        protocol: protocol,
        args: args,
        capabilities: capabilities,
        description: description,
        homepage: homepage,
        updateKind: updateKind,
        updateRepo: updateRepo,
        updateAsset: updateAsset,
        minAppVersion: minAppVersion,
        dir: dir ?? this.dir,
      );

  /// 解析清单；任何必需字段缺失都返回 null，由宿主报告"清单不合法"。
  static PluginManifest? parse(String text) {
    Object? raw;
    try {
      raw = jsonDecode(text);
    } catch (_) {
      return null;
    }
    if (raw is! Map) return null;

    final id = (raw['id'] ?? '').toString().trim();
    final name = (raw['name'] ?? '').toString().trim();
    final version = (raw['version'] ?? '').toString().trim();
    final entry = (raw['entry'] ?? '').toString().trim();
    if (id.isEmpty || name.isEmpty || version.isEmpty || entry.isEmpty) {
      return null;
    }
    // id 会变成目录名与配置键，只允许安全字符。
    if (!RegExp(r'^[a-z0-9][a-z0-9._-]{1,40}$').hasMatch(id)) return null;

    final caps = <String>{};
    final rawCaps = raw['capabilities'];
    if (rawCaps is List) {
      for (final c in rawCaps) {
        final s = c.toString().trim();
        if (s.isNotEmpty) caps.add(s);
      }
    }

    final args = <String>[];
    final rawArgs = raw['args'];
    if (rawArgs is List) {
      for (final a in rawArgs) {
        args.add(a.toString());
      }
    }

    final update = raw['update'];
    String? kind, repo, asset;
    if (update is Map) {
      kind = update['kind']?.toString();
      repo = update['repo']?.toString();
      asset = update['asset']?.toString();
    }

    return PluginManifest(
      id: id,
      name: name,
      version: version,
      entry: entry,
      protocol: (raw['protocol'] as num?)?.toInt() ?? kPluginProtocolVersion,
      args: args,
      capabilities: caps,
      description: (raw['description'] ?? '').toString(),
      homepage: raw['homepage']?.toString(),
      updateKind: kind,
      updateRepo: repo,
      updateAsset: asset,
      minAppVersion: raw['minAppVersion']?.toString(),
    );
  }
}

/// 插件在宿主里的运行状态。
enum PluginState { discovered, starting, ready, failed, stopped }
