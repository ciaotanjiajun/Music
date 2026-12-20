import 'dart:io';

import 'package:flutter/material.dart';

import '../framework/platform/file_picker.dart';
import '../framework/platform/platform_facts.dart';
import '../framework/platform/platform_shell.dart';
import '../framework/plugin/plugin_host.dart';
import '../framework/plugin/plugin_manifest.dart';
import '../services/app_settings.dart';
import 'path_prompt.dart';
import 'page_chrome.dart';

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

enum _InstallOrigin { local, url }

class _PluginsPageState extends State<PluginsPage> {
  List<PluginEntry> _entries = const [];
  bool _busy = false;
  String? _notice;

  @override
  void initState() {
    super.initState();
    _reload(refreshCatalog: true);
  }

  /// 重扫磁盘并按需刷新远程官方插件目录；所有变更都会发布到界面与主导航。
  Future<void> _reload({bool refreshCatalog = false}) async {
    setState(() => _busy = true);
    try {
      final host = PluginHost.instance;
      if (refreshCatalog) {
        await host.refreshOfficialCatalog(force: true);
      }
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

  Future<void> _installOfficial(OfficialPluginInfo official) async {
    setState(() {
      _busy = true;
      _notice = '正在下载官方插件「${official.name} .js」…';
    });
    try {
      final entry =
          await PluginHost.instance.installOfficialPlugin(official.id);
      if (!mounted) return;
      setState(() =>
          _notice = '已安装 ${entry.manifest.name} ${entry.manifest.version}');
    } catch (e) {
      if (!mounted) return;
      setState(() => _notice =
          '官方插件「${official.name}」安装失败：$e\n可改用「＋ → 从地址导入」或「从文件导入」安装 .js 脚本');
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
    final channel = AppSettings.instance.isBetaUpdateChannel ? '测试版' : '稳定版';
    setState(() {
      _busy = true;
      _notice = '正在按$channel渠道检查 ${e.manifest.name} 的更新…';
    });
    try {
      final v = await PluginHost.instance.checkUpdate(e);
      if (!mounted) return;
      setState(() => _notice = v == null
          ? '${e.manifest.name} 已是最新 | ${e.manifest.version}'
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
          ? '${e.manifest.name} 更新没装成 | 下载或校验失败，已保持原版'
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
              Text('删除插件及其在线音乐能力。',
                  style:
                      TextStyle(fontSize: 13, color: scheme.onSurfaceVariant)),
              const SizedBox(height: 8),
              CheckboxListTile(
                value: purge,
                onChanged: (v) => setLocal(() => purge = v ?? false),
                contentPadding: EdgeInsets.zero,
                controlAffinity: ListTileControlAffinity.leading,
                dense: true,
                title: const Text('同时删除插件数据', style: TextStyle(fontSize: 14)),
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
          setState(() => _notice = '脚本文件过大 | 超过 2MB');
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
    final installedIds = _entries.map((e) => e.id).toSet();
    final missingOfficial = [
      for (final official in PluginHost.officialPlugins)
        if (!installedIds.contains(official.id)) official,
    ];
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
            ],
          ),
          IconButton(
            onPressed: _busy ? null : () => _reload(refreshCatalog: true),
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
        padding: EdgeInsets.fromLTRB(20, 8, 20, pageBottomInset(context, 28)),
        children: [
          if (_busy) ...[
            const SizedBox(height: 4),
            LinearProgressIndicator(
              minHeight: 2,
              color: scheme.primary,
              backgroundColor: scheme.surfaceContainerHighest,
            ),
          ],
          if (missingOfficial.isNotEmpty) ...[
            const SizedBox(height: 8),
            _card(context, '官方插件', [
              for (var i = 0; i < missingOfficial.length; i++)
                Padding(
                  padding: EdgeInsets.fromLTRB(
                      16, 2, 16, i == missingOfficial.length - 1 ? 16 : 6),
                  child: _officialRow(context, missingOfficial[i]),
                ),
            ]),
          ],
          if (_notice != null) ...[
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              decoration: BoxDecoration(
                color: scheme.secondaryContainer,
                borderRadius: BorderRadius.circular(16),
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
                        style: TextStyle(
                            fontSize: 13, color: scheme.onSecondaryContainer)),
                  ),
                ],
              ),
            ),
          ],
          const SizedBox(height: 16),
          if (_entries.isEmpty)
            _card(context, '已安装', [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 2, 16, 18),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('还没有安装任何插件',
                        style: text.titleSmall
                            ?.copyWith(fontWeight: FontWeight.w700)),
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
                if (i > 0) const SizedBox(height: 6),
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
      padding: const EdgeInsets.fromLTRB(14, 10, 10, 12),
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
                  color: scheme.secondaryContainer,
                  borderRadius: BorderRadius.circular(20),
                ),
                child: Text(label,
                    style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: color)),
              ),
              const SizedBox(width: 4),
              Switch(
                value: e.enabled,
                onChanged: _busy ? null : (v) => _toggle(e, v),
              ),
            ],
          ),
          Padding(
            padding: const EdgeInsets.only(left: 30),
            child: Text('v${m.version}',
                style: TextStyle(fontSize: 13, color: scheme.onSurfaceVariant)),
          ),
          if (m.description.isNotEmpty) ...[
            const SizedBox(height: 6),
            Padding(
              padding: const EdgeInsets.only(left: 30),
              child: Text(m.description,
                  style: TextStyle(
                      fontSize: 13,
                      color: scheme.onSurfaceVariant,
                      height: 1.45)),
            ),
          ],
          if (m.capabilities.isNotEmpty) ...[
            const SizedBox(height: 8),
            Padding(
              padding: const EdgeInsets.only(left: 30),
              child: Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (final c in m.capabilities.take(8))
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 8, vertical: 3),
                      decoration: BoxDecoration(
                        color: scheme.surfaceContainerHighest,
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Text(c,
                          style: TextStyle(
                              fontSize: 12, color: scheme.onSurfaceVariant)),
                    ),
                ],
              ),
            ),
          ],
          if (e.error != null) ...[
            const SizedBox(height: 8),
            Text(e.error!, style: TextStyle(fontSize: 13, color: scheme.error)),
          ],
          const SizedBox(height: 4),
          Row(
            children: [
              if (m.canUpdate)
                TextButton.icon(
                  onPressed: _busy ? null : () => _checkUpdate(e),
                  icon: const Icon(Icons.system_update_alt_rounded, size: 18),
                  label: const Text('检查更新', style: TextStyle(fontSize: 13)),
                ),
              if (e.availableUpdate != null)
                Padding(
                  padding: const EdgeInsets.only(left: 4),
                  child: TextButton(
                    onPressed: _busy ? null : () => _applyUpdate(e),
                    child: Text('更新到 ${e.availableUpdate}',
                        style: const TextStyle(fontSize: 13)),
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
                  child: const Text('重启', style: TextStyle(fontSize: 13)),
                ),
              TextButton(
                onPressed: _busy ? null : () => _confirmUninstall(e),
                child: Text('卸载',
                    style: TextStyle(fontSize: 13, color: scheme.error)),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _officialRow(BuildContext context, OfficialPluginInfo official) {
    final scheme = Theme.of(context).colorScheme;
    return Row(
      children: [
        Container(
          width: 42,
          height: 42,
          decoration: BoxDecoration(
            color: scheme.secondaryContainer,
            shape: BoxShape.circle,
          ),
          child: Icon(Icons.cloud_download_rounded,
              color: scheme.onSecondaryContainer),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Text(official.name,
              style:
                  const TextStyle(fontSize: 15, fontWeight: FontWeight.w700)),
        ),
        FilledButton(
          onPressed: _busy ? null : () => _installOfficial(official),
          child: const Text('一键安装'),
        ),
      ],
    );
  }

  Widget _card(BuildContext context, String title, List<Widget> children) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(24),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 16, 20, 4),
            child: Text(title,
                style:
                    const TextStyle(fontSize: 15, fontWeight: FontWeight.w700)),
          ),
          ...children,
        ],
      ),
    );
  }
}
