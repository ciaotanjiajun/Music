import 'dart:io';

import 'package:flutter/material.dart';

import '../framework/platform/file_picker.dart';
import '../framework/platform/platform_facts.dart';
import '../framework/platform/platform_shell.dart';
import '../framework/plugin/plugin_host.dart';
import '../framework/plugin/plugin_manifest.dart';
import 'path_prompt.dart';

/// 插件管理。
///
/// 插件是可独立分发的 JavaScript 脚本（`.js`），由 QuickJS 引擎在 Windows /
/// Android 上动态加载，主程序不包含任何在线音源实现。三条安装路径（参考
/// MusicFree / 落雪音乐「自定义源」交互）：**从文件导入**、**从地址导入**，
/// 以及官方插件一键安装；插件可独立开关、更新、卸载，不需要重装主程序。
class PluginsPage extends StatefulWidget {
  const PluginsPage({super.key});

  @override
  State<PluginsPage> createState() => _PluginsPageState();
}

enum _InstallOrigin { local, url, official }

class _PluginsPageState extends State<PluginsPage> {
  List<PluginEntry> _entries = const [];
  bool _busy = false;
  String? _notice;

  @override
  void initState() {
    super.initState();
    _reload();
  }

  /// 只重扫磁盘，不重复创建 JS 运行时：运行中的条目由宿主保持不变。
  Future<void> _reload() async {
    setState(() => _busy = true);
    try {
      final host = PluginHost.instance;
      await host.scan();
      if (!mounted) return;
      setState(() {
        _entries = host.entries;
        _busy = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _notice = '扫描失败：$e';
      });
    }
  }

  Future<void> _installScriptText(String script, String name) async {
    setState(() {
      _busy = true;
      _notice = '正在安装 $name…';
    });
    try {
      final entry =
          await PluginHost.instance.installScript(script, fileName: name);
      if (!mounted) return;
      setState(() =>
          _notice = '已安装 ${entry.manifest.name} ${entry.manifest.version}');
    } catch (e) {
      if (!mounted) return;
      setState(() => _notice = '安装失败：$e');
    } finally {
      await _reload();
    }
  }

  Future<void> _installFromUrl(String url) async {
    final trimmed = url.trim();
    if (trimmed.isEmpty) return;
    setState(() {
      _busy = true;
      _notice = '正在下载并安装插件脚本…';
    });
    try {
      final entry = await PluginHost.instance.installScriptUrl(trimmed);
      if (!mounted) return;
      setState(() =>
          _notice = '已安装 ${entry.manifest.name} ${entry.manifest.version}');
    } catch (e) {
      if (!mounted) return;
      setState(() => _notice = '在线导入失败：$e');
    } finally {
      await _reload();
    }
  }

  Future<void> _installOfficial() async {
    setState(() {
      _busy = true;
      _notice = '正在下载官方插件（网易云音乐 .js）…';
    });
    try {
      final entry = await PluginHost.instance.installOfficialPlugin();
      if (!mounted) return;
      setState(() =>
          _notice = '已安装 ${entry.manifest.name} ${entry.manifest.version}');
    } catch (e) {
      if (!mounted) return;
      setState(() => _notice = '官方插件安装失败：$e\n可改用「＋ → 从地址导入」或「从文件导入」安装 .js 脚本');
    } finally {
      await _reload();
    }
  }

  Future<void> _toggle(PluginEntry e, bool on) async {
    setState(() => _busy = true);
    try {
      await PluginHost.instance.setEnabled(e, on);
    } catch (err) {
      if (mounted) setState(() => _notice = '切换失败：$err');
    } finally {
      await _reload();
    }
  }

  Future<void> _checkUpdate(PluginEntry e) async {
    setState(() {
      _busy = true;
      _notice = '正在检查 ${e.manifest.name} 的更新…';
    });
    try {
      final v = await PluginHost.instance.checkUpdate(e);
      if (!mounted) return;
      setState(() => _notice = v == null
          ? '${e.manifest.name} 已是最新（${e.manifest.version}）'
          : '发现 ${e.manifest.name} $v');
    } catch (err) {
      if (mounted) setState(() => _notice = '检查失败：$err');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _applyUpdate(PluginEntry e) async {
    setState(() {
      _busy = true;
      _notice = '正在更新 ${e.manifest.name}…';
    });
    try {
      final updated = await PluginHost.instance.updatePlugin(e);
      if (!mounted) return;
      setState(() => _notice = updated == null
          ? '${e.manifest.name} 更新没装成（下载或校验失败，已保持原版）'
          : '已更新 ${updated.manifest.name} 到 ${updated.manifest.version}');
    } catch (err) {
      if (mounted) setState(() => _notice = '更新失败：$err');
    } finally {
      await _reload();
    }
  }

  /// 卸载确认：默认保留插件数据，勾选后才清登录态与缓存。
  Future<void> _confirmUninstall(PluginEntry e) async {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    var purge = false;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => AlertDialog(
          title: Text('卸载 ${e.manifest.name}？'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '将从插件目录删除该插件脚本。卸载后在线音乐能力随之消失，'
                '侧边栏「流媒体」分组会隐藏；本地曲库不受影响。',
                style: text.bodySmall?.copyWith(height: 1.6),
              ),
              const SizedBox(height: 8),
              CheckboxListTile(
                value: purge,
                onChanged: (v) => setLocal(() => purge = v ?? false),
                contentPadding: EdgeInsets.zero,
                controlAffinity: ListTileControlAffinity.leading,
                dense: true,
                title: const Text('同时删除插件数据', style: TextStyle(fontSize: 13)),
                subtitle: Text(
                  purge ? '登录态与缓存将被清除，重装后需重新登录' : '保留登录态与缓存，重装后仍是登录状态',
                  style:
                      TextStyle(fontSize: 11, color: scheme.onSurfaceVariant),
                ),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: const Text('取消'),
            ),
            FilledButton(
              style: FilledButton.styleFrom(
                backgroundColor: scheme.error,
                foregroundColor: scheme.onError,
              ),
              onPressed: () => Navigator.of(ctx).pop(true),
              child: const Text('卸载'),
            ),
          ],
        ),
      ),
    );
    if (ok != true) return;
    setState(() {
      _busy = true;
      _notice = '正在卸载 ${e.manifest.name}…';
    });
    try {
      await PluginHost.instance.uninstall(e, purgeData: purge);
      if (mounted) setState(() => _notice = '已卸载 ${e.manifest.name}');
    } catch (err) {
      if (mounted) setState(() => _notice = '卸载失败：$err');
    } finally {
      await _reload();
    }
  }

  Future<void> _openDir() async {
    final facts = PlatformFacts.current();
    if (!facts.isDesktop) return;
    final dir = Directory(PluginHost.instance.pluginsDir);
    try {
      if (!dir.existsSync()) dir.createSync(recursive: true);
      final cmd = facts.openDirCommand(dir.path);
      await Process.start(cmd.first, cmd.sublist(1));
    } catch (e) {
      if (!mounted) return;
      setState(() => _notice = '打不开文件管理器：$e\n目录：${dir.path}');
    }
  }

  /// 本地导入：桌面走系统文件对话框；Android 走 SAF ACTION_OPEN_DOCUMENT；
  /// 其它桌面平台退回手动输入路径。
  Future<void> _importLocal() async {
    String? script;
    String name = 'plugin.js';
    if (PlatformShell.instance.hasPluginFilePicker) {
      final picked = await PlatformShell.instance.pickPluginFile();
      if (picked == null) return;
      script = picked['content'];
      name = picked['name'] ?? name;
    } else {
      final String? path;
      if (PlatformShell.instance.hasNativeFileDialog) {
        path = await pickFile(
          title: '选择插件脚本',
          filter: 'JavaScript 插件 (*.js)',
          pattern: '*.js',
          initialDir: PluginHost.instance.pluginsDir,
        );
      } else {
        path = await promptPath(
          context,
          title: '导入插件脚本',
          hint: '/home/you/Download/netease.js',
          initial: PluginHost.instance.pluginsDir,
        );
      }
      if (path == null || path.isEmpty) return;
      final file = File(path);
      if (!file.existsSync()) {
        setState(() => _notice = '文件不存在：$path');
        return;
      }
      try {
        if (file.lengthSync() > PluginHost.maxScriptBytes) {
          setState(() => _notice = '脚本文件过大（超过 2MB）');
          return;
        }
        script = await file.readAsString();
        name = file.uri.pathSegments.isEmpty
            ? 'plugin.js'
            : file.uri.pathSegments.last;
      } catch (e) {
        setState(() => _notice = '读取脚本失败：$e');
        return;
      }
    }
    if (script == null || script.trim().isEmpty) {
      setState(() => _notice = '脚本内容为空或读取被取消');
      return;
    }
    await _installScriptText(script, name);
  }

  Future<void> _importUrl() async {
    final url = await _askUrl();
    if (url == null || url.trim().isEmpty) return;
    await _installFromUrl(url);
  }

  Future<String?> _askUrl() async {
    final ctrl = TextEditingController();
    final result = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('从地址导入插件'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '粘贴插件脚本（.js）的下载地址，例如 GitHub Release 的插件直链。'
              '下载后会校验脚本元数据并立即安装。',
              style: Theme.of(ctx).textTheme.bodySmall?.copyWith(height: 1.6),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: ctrl,
              autofocus: true,
              decoration: const InputDecoration(
                labelText: '脚本地址',
                hintText: 'https://…/netease.js',
                border: OutlineInputBorder(),
              ),
              onSubmitted: (v) => Navigator.of(ctx).pop(v),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(ctrl.text),
            child: const Text('导入'),
          ),
        ],
      ),
    );
    ctrl.dispose();
    return result;
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final isDesktop = PlatformFacts.current().isDesktop;
    final hasOfficial = _entries.any((e) => e.id == 'netease');
    return Scaffold(
      appBar: AppBar(
        title: const Text('插件'),
        actions: [
          PopupMenuButton<_InstallOrigin>(
            enabled: !_busy,
            icon: const Icon(Icons.add_rounded),
            tooltip: '添加插件',
            onSelected: (v) {
              switch (v) {
                case _InstallOrigin.local:
                  _importLocal();
                  break;
                case _InstallOrigin.url:
                  _importUrl();
                  break;
                case _InstallOrigin.official:
                  _installOfficial();
                  break;
              }
            },
            itemBuilder: (ctx) => const [
              PopupMenuItem(
                value: _InstallOrigin.local,
                child: Row(
                  children: [
                    Icon(Icons.upload_file_rounded, size: 20),
                    SizedBox(width: 12),
                    Text('从文件导入 .js'),
                  ],
                ),
              ),
              PopupMenuItem(
                value: _InstallOrigin.url,
                child: Row(
                  children: [
                    Icon(Icons.link_rounded, size: 20),
                    SizedBox(width: 12),
                    Text('从地址导入 .js'),
                  ],
                ),
              ),
              PopupMenuItem(
                value: _InstallOrigin.official,
                child: Row(
                  children: [
                    Icon(Icons.verified_rounded, size: 20),
                    SizedBox(width: 12),
                    Text('安装官方网易云插件'),
                  ],
                ),
              ),
            ],
          ),
          IconButton(
            onPressed: _busy ? null : () => _reload(),
            icon: const Icon(Icons.refresh_rounded),
            tooltip: '重新扫描',
          ),
          if (isDesktop)
            IconButton(
              onPressed: _openDir,
              icon: const Icon(Icons.folder_open_rounded),
              tooltip: '打开插件目录',
            ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(20, 12, 20, 28),
        children: [
          Text(
            '插件是跨平台的 JavaScript 脚本（.js），由 QuickJS 在 Windows 与 Android 上动态加载，'
            '主程序不打包任何在线音源。每个源装在自己的独立文件夹 plugins/<id>/ 里'
            '（plugin.js、manifest.json、state.json），两端目录结构一致；可随时开关、更新、卸载。',
            style: text.bodySmall
                ?.copyWith(color: scheme.onSurfaceVariant, height: 1.6),
          ),
          if (_busy) ...[
            const SizedBox(height: 12),
            LinearProgressIndicator(
              minHeight: 2,
              color: scheme.primary,
              backgroundColor: scheme.surfaceContainerHighest,
            ),
          ],
          if (_notice != null) ...[
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              decoration: BoxDecoration(
                color: scheme.secondaryContainer,
                borderRadius: BorderRadius.circular(12),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Padding(
                    padding: const EdgeInsets.only(top: 1),
                    child: Icon(Icons.info_outline_rounded,
                        size: 18, color: scheme.onSecondaryContainer),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(_notice!,
                        style: text.bodySmall
                            ?.copyWith(color: scheme.onSecondaryContainer)),
                  ),
                ],
              ),
            ),
          ],
          if (!hasOfficial) ...[
            const SizedBox(height: 16),
            _card(context, '官方插件', [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 6, 16, 18),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Container(
                          width: 42,
                          height: 42,
                          decoration: BoxDecoration(
                            color: scheme.primaryContainer,
                            borderRadius: BorderRadius.circular(12),
                          ),
                          child: Icon(Icons.cloud_download_rounded,
                              color: scheme.onPrimaryContainer),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text('网易云音乐',
                                  style: text.titleSmall
                                      ?.copyWith(fontWeight: FontWeight.w700)),
                              const SizedBox(height: 2),
                              Text('官方 JavaScript 插件 · Windows / Android 通用',
                                  style: TextStyle(
                                      fontSize: 12,
                                      color: scheme.onSurfaceVariant)),
                            ],
                          ),
                        ),
                        FilledButton(
                          onPressed: _busy ? null : _installOfficial,
                          child: const Text('一键安装'),
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    Text(
                      '从 GitHub Release 下载 netease.js 并安装（与本地/在线导入的是同一份脚本）；'
                      '也可用右上角「＋」导入自行分发的 .js 插件。',
                      style: text.bodySmall?.copyWith(
                          color: scheme.onSurfaceVariant, height: 1.6),
                    ),
                  ],
                ),
              ),
            ]),
          ],
          const SizedBox(height: 16),
          if (_entries.isEmpty)
            _card(context, '已安装', [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 18, 16, 22),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('还没有安装任何插件',
                        style: text.titleSmall
                            ?.copyWith(fontWeight: FontWeight.w700)),
                    const SizedBox(height: 8),
                    Text(
                      '在线音乐能力由插件提供。装一个在线源插件，侧边栏才会出现'
                      '「流媒体」分组（发现 / 我的歌单 / 播客·听书 / 搜索）。\n\n'
                      '安装方式：点上方「官方插件 → 一键安装」；或右上角「＋ → 从文件导入 .js」'
                      '选择脚本文件；或使用「从地址导入 .js」粘贴下载链接。',
                      style: text.bodySmall?.copyWith(
                          color: scheme.onSurfaceVariant, height: 1.6),
                    ),
                    const SizedBox(height: 14),
                    Wrap(
                      spacing: 10,
                      runSpacing: 10,
                      children: [
                        FilledButton.icon(
                          onPressed: _busy ? null : _importLocal,
                          icon: const Icon(Icons.upload_file_rounded, size: 18),
                          label: const Text('从文件导入'),
                        ),
                        OutlinedButton.icon(
                          onPressed: _busy ? null : _importUrl,
                          icon: const Icon(Icons.link_rounded, size: 18),
                          label: const Text('从地址导入'),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ])
          else
            _card(context, '已安装', [
              for (var i = 0; i < _entries.length; i++) ...[
                if (i > 0) const Divider(height: 1),
                _entryTile(context, _entries[i]),
              ],
            ]),
        ],
      ),
    );
  }

  Widget _entryTile(BuildContext context, PluginEntry e) {
    final scheme = Theme.of(context).colorScheme;
    final m = e.manifest;
    final (label, color) = switch (e.state) {
      PluginState.ready => ('运行中', scheme.primary),
      PluginState.starting => ('启动中', scheme.tertiary),
      PluginState.failed => ('异常', scheme.error),
      PluginState.stopped => ('已停止', scheme.onSurfaceVariant),
      PluginState.discovered => ('未启动', scheme.onSurfaceVariant),
    };
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 14, 12, 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.extension_rounded, size: 20, color: scheme.primary),
              const SizedBox(width: 10),
              Expanded(
                child: Text(m.name,
                    style: const TextStyle(
                        fontSize: 15, fontWeight: FontWeight.w600)),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: scheme.surfaceContainerHighest,
                  borderRadius: BorderRadius.circular(20),
                ),
                child: Text(label,
                    style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                        color: color)),
              ),
              const SizedBox(width: 6),
              Switch(
                value: e.enabled,
                onChanged: _busy ? null : (v) => _toggle(e, v),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            'v${m.version} · JavaScript 插件 · 文件夹 plugins/${m.id}/',
            style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
          ),
          if (m.description.isNotEmpty) ...[
            const SizedBox(height: 6),
            Text(m.description,
                style: TextStyle(
                    fontSize: 12, color: scheme.onSurfaceVariant, height: 1.5)),
          ],
          if (m.capabilities.isNotEmpty) ...[
            const SizedBox(height: 8),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final c in m.capabilities.take(8))
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                    decoration: BoxDecoration(
                      color: scheme.surfaceContainerHighest,
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Text(c,
                        style: TextStyle(
                            fontSize: 11, color: scheme.onSurfaceVariant)),
                  ),
              ],
            ),
          ],
          if (e.error != null) ...[
            const SizedBox(height: 8),
            Text(e.error!, style: TextStyle(fontSize: 12, color: scheme.error)),
          ],
          const SizedBox(height: 6),
          Row(
            children: [
              if (m.canUpdate)
                TextButton.icon(
                  onPressed: _busy ? null : () => _checkUpdate(e),
                  icon: const Icon(Icons.system_update_alt_rounded, size: 18),
                  label: const Text('检查更新', style: TextStyle(fontSize: 12)),
                ),
              if (e.availableUpdate != null)
                Padding(
                  padding: const EdgeInsets.only(left: 4),
                  child: TextButton(
                    onPressed: _busy ? null : () => _applyUpdate(e),
                    child: Text('更新到 ${e.availableUpdate}',
                        style: const TextStyle(fontSize: 12)),
                  ),
                ),
              const Spacer(),
              if (e.state == PluginState.failed)
                TextButton(
                  onPressed: _busy
                      ? null
                      : () async {
                          try {
                            await PluginHost.instance.start(e);
                          } catch (err) {
                            if (mounted) {
                              setState(() => _notice = '启动失败：$err');
                            }
                          }
                          await _reload();
                        },
                  child: const Text('重启', style: TextStyle(fontSize: 12)),
                ),
              TextButton(
                onPressed: _busy ? null : () => _confirmUninstall(e),
                child: Text('卸载',
                    style: TextStyle(fontSize: 12, color: scheme.error)),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _card(BuildContext context, String title, List<Widget> children) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: scheme.outlineVariant),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 6),
            child: Text(title,
                style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                    color: scheme.primary)),
          ),
          ...children,
        ],
      ),
    );
  }
}
