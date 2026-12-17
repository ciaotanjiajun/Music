import 'dart:io';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;

import '../framework/platform/file_picker.dart';
import '../framework/platform/platform_facts.dart';
import '../framework/platform/platform_shell.dart';
import 'path_prompt.dart';
import '../framework/plugin/plugin_host.dart';
import '../framework/plugin/plugin_manifest.dart';

/// 插件管理。
///
/// 插件是独立可执行文件 + `manifest.json`，放在
/// `%LOCALAPPDATA%\音乐\plugins\<id>\`。三条安装路径（参考落雪音乐等播放器的
/// 「自定义源」交互）：**本地导入**（选文件）、**在线导入**（粘贴地址）、
/// 以及把包直接丢进插件目录后重扫。插件可独立升级，不需要更新主程序。
class PluginsPage extends StatefulWidget {
  const PluginsPage({super.key});

  @override
  State<PluginsPage> createState() => _PluginsPageState();
}

class _PluginsPageState extends State<PluginsPage> {
  List<PluginEntry> _entries = const [];
  List<File> _pendingZips = const [];
  bool _busy = false;
  String? _notice;

  @override
  void initState() {
    super.initState();
    _reload();
  }

  /// 只重扫磁盘，不自动拉起进程：进程由宿主启动流程与开关负责，
  /// 页面刷新时再拉一次会造出重复进程（历史 bug，见协同文档 D.10）。
  Future<void> _reload() async {
    setState(() => _busy = true);
    try {
      final host = PluginHost.instance;
      await host.scan();
      final dir = Directory(host.pluginsDir);
      final zips = dir.existsSync()
          ? dir
              .listSync()
              .whereType<File>()
              .where((f) => f.path.toLowerCase().endsWith('.zip'))
              .toList()
          : <File>[];
      if (!mounted) return;
      setState(() {
        _entries = host.entries;
        _pendingZips = zips;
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

  Future<void> _install(File zip) async {
    setState(() {
      _busy = true;
      _notice = '正在安装 ${zip.uri.pathSegments.last}…';
    });
    try {
      final host = PluginHost.instance;
      final entry = await host.installZip(zip);
      // 装完清掉插件目录里的待安装包，否则每次刷新都还会挂在「待安装」。
      final pluginDir = Directory(host.pluginsDir).absolute.path.toLowerCase();
      if (zip.absolute.parent.path.toLowerCase() == pluginDir) {
        try {
          zip.deleteSync();
        } catch (_) {}
      }
      if (!mounted) return;
      setState(() => _notice = '已安装 ${entry.manifest.name} ${entry.manifest.version}');
    } catch (e) {
      if (!mounted) return;
      setState(() => _notice = '安装失败：$e');
    } finally {
      await _reload();
    }
  }

  Future<void> _toggle(PluginEntry e, bool on) async {
    setState(() => _busy = true);
    try {
      await PluginHost.instance.setEnabled(e, on);
    } catch (err) {
      setState(() => _notice = '切换失败：$err');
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
      setState(() => _notice =
          v == null ? '${e.manifest.name} 已是最新（${e.manifest.version}）' : '发现 ${e.manifest.name} $v');
    } catch (err) {
      setState(() => _notice = '检查失败：$err');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// 续67：把「检查更新」找到的那一版下载、校验、热更进插件目录。
  ///
  /// 走 `PluginHost.updatePlugin`（体积 + sha256 摘要 + 包内版本三道闸门），
  /// 成功后宿主 `changes` 会把在线请求切到新进程——主程序不动。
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
                '将从插件目录删除该插件。卸载后在线音乐能力随之消失，'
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
                  style: TextStyle(fontSize: 11, color: scheme.onSurfaceVariant),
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
      setState(() => _notice = '已卸载 ${e.manifest.name}');
    } catch (err) {
      setState(() => _notice = '卸载失败：$err');
    } finally {
      await _reload();
    }
  }

  Future<void> _openDir() async {
    final facts = PlatformFacts.current();
    if (!facts.isDesktop) {
      setState(() => _notice = '内置插件已打包在应用内，无需打开插件目录');
      return;
    }
    final dir = Directory(PluginHost.instance.pluginsDir);
    try {
      if (!dir.existsSync()) dir.createSync(recursive: true);
      // 命令按平台给（explorer / open / xdg-open），别在这里写死 explorer.exe。
      final cmd = facts.openDirCommand(dir.path);
      await Process.start(cmd.first, cmd.sublist(1));
    } catch (e) {
      if (!mounted) return;
      setState(() => _notice = '打不开文件管理器：$e\n目录：${dir.path}');
    }
  }

  /// 本地导入：选一个 zip 直接安装（不必先放进插件目录）。
  ///
  /// 没有原生对话框的平台（macOS/Linux）退回「手动输入路径」——
  /// 以前这里直接 return 并提示「暂不支持」，等于功能死掉（S2.3 第二批）。
  Future<void> _importLocal() async {
    final String? path;
    if (PlatformShell.instance.hasNativeFileDialog) {
      path = await pickFile(
        title: '选择插件包',
        filter: '插件包 (*.zip)',
        pattern: '*.zip',
        initialDir: PluginHost.instance.pluginsDir,
      );
    } else {
      path = await promptPath(
        context,
        title: '安装插件包',
        hint: '/home/you/Download/example-plugin-2026.01.01.zip',
        initial: PluginHost.instance.pluginsDir,
      );
    }
    if (path == null || path.isEmpty) return;
    final file = File(path);
    if (!file.existsSync()) {
      setState(() => _notice = '文件不存在：$path');
      return;
    }
    await _install(file);
  }

  /// 在线导入：粘贴地址 → 下载到插件目录 → 落到「待安装」由用户确认。
  ///
  /// 不在下载后自动安装：包来自网络，先让用户看到文件名与体积再点安装，
  /// 和落雪音乐的「在线导入后需勾选启用」是同一层确认语义。
  Future<void> _importUrl() async {
    final url = await _askUrl();
    if (url == null || url.trim().isEmpty) return;
    setState(() {
      _busy = true;
      _notice = '正在下载插件包…';
    });
    try {
      final res = await http
          .get(Uri.parse(url.trim()))
          .timeout(const Duration(seconds: 30));
      if (res.statusCode != 200) throw 'HTTP ${res.statusCode}';
      final bytes = res.bodyBytes;
      if (bytes.length < 4 || bytes[0] != 0x50 || bytes[1] != 0x4B) {
        throw '不是有效的 zip 包（缺少 ZIP 头）';
      }
      final dir = Directory(PluginHost.instance.pluginsDir);
      if (!dir.existsSync()) dir.createSync(recursive: true);
      final segs = Uri.parse(url.trim()).pathSegments;
      final rawName = segs.isEmpty ? '' : segs.last;
      final name = rawName.toLowerCase().endsWith('.zip')
          ? rawName
          : 'plugin-${DateTime.now().millisecondsSinceEpoch}.zip';
      final file = File('${dir.path}${Platform.pathSeparator}$name');
      await file.writeAsBytes(bytes, flush: true);
      setState(() => _notice = '已下载 $name（${(bytes.length / 1024).toStringAsFixed(0)} KB），点「待安装」条目完成安装');
    } catch (e) {
      setState(() => _notice = '下载失败：$e');
    } finally {
      await _reload();
    }
  }

  Future<String?> _askUrl() async {
    final ctrl = TextEditingController();
    final result = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('在线导入插件'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '粘贴插件包（.zip）的下载地址。下载完成后在「待安装」里确认安装。',
              style: Theme.of(ctx).textTheme.bodySmall?.copyWith(height: 1.6),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: ctrl,
              autofocus: true,
              decoration: const InputDecoration(
                labelText: '下载地址',
                hintText: 'https://…/example-plugin-2026.01.01.zip',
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
    final facts = PlatformFacts.current();
    final isDesktop = facts.isDesktop;
    return Scaffold(
      appBar: AppBar(
        title: const Text('插件'),
        actions: [
          if (isDesktop)
            PopupMenuButton<String>(
              enabled: !_busy,
              icon: const Icon(Icons.add_rounded),
              tooltip: '添加插件',
              onSelected: (v) {
                if (v == 'file') {
                  _importLocal();
                } else if (v == 'url') {
                  _importUrl();
                }
              },
              itemBuilder: (ctx) => const [
                PopupMenuItem(
                  value: 'file',
                  child: Row(
                    children: [
                      Icon(Icons.upload_file_rounded, size: 20),
                      SizedBox(width: 12),
                      Text('从文件导入'),
                    ],
                  ),
                ),
                PopupMenuItem(
                  value: 'url',
                  child: Row(
                    children: [
                      Icon(Icons.link_rounded, size: 20),
                      SizedBox(width: 12),
                      Text('从地址导入'),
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
            '内置在线源随主程序在所有平台统一提供，无需下载 exe 或 zip，'
            '可在下方开启或关闭。桌面端仍支持从右上角「＋」导入第三方插件包。'
            '在线能力只由插件提供，关闭全部插件后不显示在线分组。',
            style: text.bodySmall?.copyWith(color: scheme.onSurfaceVariant, height: 1.6),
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
                children: [
                  Icon(Icons.info_outline_rounded,
                      size: 18, color: scheme.onSecondaryContainer),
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
          const SizedBox(height: 16),
          if (_pendingZips.isNotEmpty) ...[
            _card(context, '待安装', [
              for (final z in _pendingZips)
                ListTile(
                  leading: Icon(Icons.inventory_2_outlined, color: scheme.primary),
                  title: Text(z.uri.pathSegments.last,
                      style: const TextStyle(fontSize: 14)),
                  subtitle: Text(
                      '${(z.lengthSync() / 1024).toStringAsFixed(0)} KB · 点击安装',
                      style: TextStyle(
                          fontSize: 12, color: scheme.onSurfaceVariant)),
                  trailing: const Icon(Icons.download_rounded, size: 20),
                  onTap: _busy ? null : () => _install(z),
                ),
            ]),
            const SizedBox(height: 16),
          ],
          if (_entries.isEmpty)
            _card(context, '已安装', [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 18, 16, 22),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('还没有安装任何插件',
                        style: text.titleSmall?.copyWith(fontWeight: FontWeight.w700)),
                    const SizedBox(height: 8),
                    Text(
                      '在线音乐能力由插件提供。装一个在线源插件，侧边栏才会出现'
                      '「流媒体」分组（发现 / 我的歌单 / 播客·听书 / 搜索）。\n\n'
                      '三种安装方式：右上角「＋ → 从文件导入」选 .zip；'
                      '「＋ → 从地址导入」粘贴下载链接；或把包放进插件目录后点刷新。',
                      style: text.bodySmall?.copyWith(
                          color: scheme.onSurfaceVariant, height: 1.6),
                    ),
                    const SizedBox(height: 14),
                    FilledButton.icon(
                      onPressed: _busy ? null : _importLocal,
                      icon: const Icon(Icons.upload_file_rounded, size: 18),
                      label: const Text('从文件导入'),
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
            'v${m.version} · ${e.builtin ? '跨平台内置' : '协议 ${m.protocol}'} · ${m.id}',
            style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
          ),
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
            Text(e.error!,
                style: TextStyle(fontSize: 12, color: scheme.error)),
          ],
          const SizedBox(height: 6),
          Row(
            children: [
              if (m.canUpdate)
                TextButton.icon(
                  onPressed: _busy ? null : () => _checkUpdate(e),
                  icon: const Icon(Icons.system_update_alt_rounded, size: 18),
                  label: const Text('检查更新',
                      style: TextStyle(fontSize: 12)),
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
              if (!e.builtin) ...[
                const Spacer(),
                if (e.state == PluginState.failed)
                  TextButton(
                    onPressed: _busy
                        ? null
                        : () async {
                            try {
                              await PluginHost.instance.start(e);
                            } catch (err) {
                              setState(() => _notice = '启动失败：$err');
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
