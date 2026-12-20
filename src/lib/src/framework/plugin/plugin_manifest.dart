import 'dart:convert';
import 'dart:io';

import '../ipc/json_rpc.dart';

/// 插件清单：`<插件目录>/manifest.json`。
///
/// 当前插件统一是**跨平台 JavaScript 脚本插件**（`kind: js`，入口 `plugin.js`），
/// 由一个满足协议的可独立分发 `.js` 文件导入后自动生成目录与清单：
/// `<数据根>/plugins/<id>/plugin.js` + `<数据根>/plugins/<id>/manifest.json`。
///
/// 脚本头部注释声明元数据（与落雪音乐自定义源同款约定）：
/// ```js
/// /**
///  * @id netease
///  * @name 网易云音乐
///  * @version 2026.12.18.11
///  * @description 网易云音乐在线源
///  * @author ciaotanjiajun
///  * @homepage https://github.com/ciaotanjiajun/Music
///  * @updateUrl https://github.com/ciaotanjiajun/Music-Plugin-Netease/releases/latest/download/netease.js
///  * @capabilities search,track,stream,lyric,playlist,recommend,podcast,auth
///  */
/// module.exports = { dispatch };
/// ```
///
/// 旧的可执行文件插件（`kind: exe`）仅保留清单解析兼容，界面不再分发或推荐。
class PluginManifest {
  PluginManifest({
    required this.id,
    required this.name,
    required this.version,
    required this.entry,
    this.kind = 'js',
    this.protocol = kPluginProtocolVersion,
    this.args = const [],
    this.capabilities = const {},
    this.description = '',
    this.author,
    this.homepage,
    this.updateKind,
    this.updateRepo,
    this.updateAsset,
    this.updateUrl,
    this.minAppVersion,
    this.dir,
  });

  final String id;
  final String name;
  final String version;
  final String entry;

  /// `js`（跨平台 JavaScript 插件脚本）或 `exe`（历史桌面外部进程插件）。
  final String kind;
  final int protocol;
  final List<String> args;
  final Set<String> capabilities;
  final String description;
  final String? author;
  final String? homepage;

  /// 历史 GitHub Release 更新配置（仅 exe 插件使用）。
  final String? updateKind;
  final String? updateRepo;
  final String? updateAsset;

  /// JS 插件更新地址：GET 返回最新版 `.js` 脚本（脚本 `@updateUrl`）。
  final String? updateUrl;
  final String? minAppVersion;

  /// 清单所在目录（安装后由宿主填充）。
  final Directory? dir;

  bool get isScript => kind == 'js';

  String get entryPath =>
      dir == null ? entry : '${dir!.path}${Platform.pathSeparator}$entry';

  bool has(String capability) => capabilities.contains(capability);

  bool get canUpdate => isScript
      ? (updateUrl ?? '').trim().isNotEmpty
      : updateKind == 'github-release' &&
          (updateRepo ?? '').contains('/') &&
          (updateAsset ?? '').isNotEmpty;

  PluginManifest copyWith({Directory? dir}) => PluginManifest(
        id: id,
        name: name,
        version: version,
        entry: entry,
        kind: kind,
        protocol: protocol,
        args: args,
        capabilities: capabilities,
        description: description,
        author: author,
        homepage: homepage,
        updateKind: updateKind,
        updateRepo: updateRepo,
        updateAsset: updateAsset,
        updateUrl: updateUrl,
        minAppVersion: minAppVersion,
        dir: dir ?? this.dir,
      );

  Map<String, Object?> toJson() => {
        'id': id,
        'name': name,
        'version': version,
        'entry': entry,
        'kind': kind,
        'protocol': protocol,
        if (args.isNotEmpty) 'args': args,
        if (capabilities.isNotEmpty) 'capabilities': capabilities.toList(),
        if (description.isNotEmpty) 'description': description,
        if (author != null && author!.isNotEmpty) 'author': author,
        if (homepage != null && homepage!.isNotEmpty) 'homepage': homepage,
        if (updateKind != null)
          'update': {
            'kind': updateKind,
            'repo': updateRepo,
            'asset': updateAsset,
          },
        if (updateUrl != null && updateUrl!.isNotEmpty) 'updateUrl': updateUrl,
        if (minAppVersion != null && minAppVersion!.isNotEmpty)
          'minAppVersion': minAppVersion,
      };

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

    final kindRaw = (raw['kind'] ?? '').toString().trim().toLowerCase();
    final kind = kindRaw.isNotEmpty
        ? kindRaw
        : (entry.toLowerCase().endsWith('.js') ? 'js' : 'exe');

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
    String? kindUpdate, repo, asset, updateUrl;
    if (update is Map) {
      kindUpdate = update['kind']?.toString();
      repo = update['repo']?.toString();
      asset = update['asset']?.toString();
      updateUrl = update['url']?.toString();
    }
    final topUpdateUrl = raw['updateUrl']?.toString().trim();
    if (topUpdateUrl != null && topUpdateUrl.isNotEmpty) {
      updateUrl = topUpdateUrl;
    }

    return PluginManifest(
      id: id,
      name: name,
      version: version,
      entry: entry,
      kind: kind,
      protocol: (raw['protocol'] as num?)?.toInt() ?? kPluginProtocolVersion,
      args: args,
      capabilities: caps,
      description: (raw['description'] ?? '').toString(),
      author: raw['author']?.toString(),
      homepage: raw['homepage']?.toString(),
      updateKind: kindUpdate,
      updateRepo: repo,
      updateAsset: asset,
      updateUrl: updateUrl,
      minAppVersion: raw['minAppVersion']?.toString(),
    );
  }

  /// 从 `.js` 插件脚本头部注释解析清单。
  ///
  /// 支持声明字段：`id / name / version / description / author / homepage /
  /// capabilities / updateUrl / minAppVersion`。`id` 缺省时由文件名推导；
  /// 名称与版本必须声明，且脚本必须导出 `dispatch`（我们的 JS 插件协议）。
  static PluginManifest? parseScript(String script, {String? fileName}) {
    if (script.trim().isEmpty) return null;
    if (script.length > 2 * 1024 * 1024) return null;
    // 明显的 HTML/错误页不是插件脚本。
    final head = script.trimLeft();
    if (head.startsWith('<')) return null;

    final comment = RegExp(r'/\*([\s\S]*?)\*/').firstMatch(script);
    if (comment == null) return null;
    final meta = <String, String>{};
    for (final rawLine in comment.group(1)!.split('\n')) {
      var line = rawLine.trim();
      if (line.startsWith('*')) line = line.substring(1).trim();
      if (!line.startsWith('@')) continue;
      final m = RegExp(r'^@([A-Za-z][A-Za-z0-9_-]*)\s+(.+)$').firstMatch(line);
      if (m == null) continue;
      meta[m.group(1)!.toLowerCase()] = m.group(2)!.trim();
    }

    final name = (meta['name'] ?? '').trim();
    final version = (meta['version'] ?? '').trim();
    if (name.isEmpty || version.isEmpty) return null;
    if (!RegExp(r'^\d+(\.\d+){1,3}$').hasMatch(version)) return null;

    // 插件协议哨兵：必须导出 CommonJS `dispatch`，拒绝把普通脚本/HTML 当插件。
    final hasExport = RegExp(r'module\.exports\s*=').hasMatch(script) ||
        RegExp(r'exports\.dispatch\s*=').hasMatch(script);
    if (!hasExport || !RegExp(r'\bdispatch\b').hasMatch(script)) return null;

    var id = (meta['id'] ?? '').trim().toLowerCase();
    if (id.isEmpty) {
      var base = (fileName ?? '').split(RegExp(r'[\\/]')).last;
      base = base.replaceAll(RegExp(r'\.js$', caseSensitive: false), '');
      base = base.toLowerCase().replaceAll(RegExp(r'[^a-z0-9._-]+'), '-');
      base = base.replaceAll(RegExp(r'^[^a-z0-9]+'), '');
      id = base.length >= 2 ? base : 'plugin-${base.isEmpty ? 'js' : base}';
    }
    id = id.replaceAll(RegExp(r'[^a-z0-9._-]+'), '-');
    if (id.length > 41) id = id.substring(0, 41);
    if (!RegExp(r'^[a-z0-9][a-z0-9._-]{1,40}$').hasMatch(id)) return null;

    final caps = <String>{};
    final rawCaps = meta['capabilities'] ?? '';
    for (final c in rawCaps.split(RegExp(r'[,\s]+'))) {
      final s = c.trim();
      if (s.isNotEmpty) caps.add(s);
    }

    final entry = (fileName == null || fileName.trim().isEmpty)
        ? 'plugin.js'
        : fileName.trim();

    return PluginManifest(
      id: id,
      name: name,
      version: version,
      entry: entry,
      kind: 'js',
      protocol: kPluginProtocolVersion,
      capabilities: caps,
      description: meta['description'] ?? '',
      author: meta['author'],
      homepage: meta['homepage'],
      updateUrl: meta['updateurl'] ?? meta['update_url'],
      minAppVersion: meta['minappversion'],
    );
  }
}

/// 插件在宿主里的运行状态。
enum PluginState { discovered, starting, ready, failed, stopped }
