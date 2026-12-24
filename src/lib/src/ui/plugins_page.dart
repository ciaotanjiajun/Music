import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';

import '../framework/platform/file_picker.dart';
import '../framework/platform/platform_facts.dart';
import '../framework/platform/platform_shell.dart';
import '../framework/plugin/plugin_host.dart';
import '../framework/plugin/plugin_manifest.dart';
import '../framework/plugin/plugin_sort.dart';
import '../framework/plugin/plugin_update_center.dart';
import '../services/app_settings.dart';
import 'path_prompt.dart';
import 'page_chrome.dart';
import 'pull_refresh.dart';
import 'touch_feedback.dart';

/// 插件管理。
///
/// 插件是可独立分发的 JavaScript 脚本（`.js`），由 QuickJS 引擎在 Windows /
/// Android 上动态加载，主程序不包含任何在线音源实现。三条安装路径（参考
/// MusicFree / 落雪音乐「自定义源」交互）：**从文件导入**、**从地址导入**，
/// 以及官方插件一键安装；插件可独立开关、更新、卸载，不需要重装主程序。
class PluginsPage extends StatefulWidget {
  const PluginsPage({super.key, this.debugEntries});

  /// 测试用：跳过磁盘扫描与远程目录刷新，直接渲染给定条目。
  final List<PluginEntry>? debugEntries;

  @override
  State<PluginsPage> createState() => _PluginsPageState();
}

enum _InstallOrigin { local, url }

class _PluginsPageState extends State<PluginsPage> {
  List<PluginEntry> _entries = const [];
  StreamSubscription<List<PluginEntry>>? _hostSub;
  bool _busy = false;
  String? _notice;

  /// 最近一次「一键检查更新」的汇总；null 表示本次进入页面后还没检查过。
  PluginUpdateSummary? _updateSummary;
  bool _checkingUpdates = false;
  bool _updatingAll = false;
  final _refreshGate = RefreshGate();

  @override
  void initState() {
    super.initState();
    // 插件启动/停止/安装/卸载/更新后宿主会广播新顺序，插件页实时重排。
    _hostSub = PluginHost.instance.changes.listen(_onHostChanged);
    final initial = widget.debugEntries;
    if (initial != null) {
      _entries = sortPluginEntries(initial);
    } else {
      _reload(refreshCatalog: true);
    }
  }

  @override
  void dispose() {
    _hostSub?.cancel();
    super.dispose();
  }

  void _onHostChanged(List<PluginEntry> entries) {
    if (!mounted) return;
    final sorted = sortPluginEntries(entries);
    final prev = _updateSummary;
    setState(() {
      _entries = sorted;
      _updateSummary = prev == null
          ? null
          : reconcilePluginUpdateSummary(prev, availableUpdateById: {
              for (final e in sorted) e.id: e.availableUpdate,
            });
    });
  }

  Future<void> _onRefresh() => _refreshGate.run(() async {
        final initial = widget.debugEntries;
        if (initial != null) {
          if (!mounted) return;
          setState(() {
            _entries = sortPluginEntries(initial);
            _notice = null;
          });
          return;
        }
        final host = PluginHost.instance;
        setState(() {
          _busy = true;
          _checkingUpdates = true;
        });
        try {
          await host.refreshOfficialCatalog(force: true);
          await host.scan();
          final entries = sortPluginEntries(host.entries);
          final summary = await host.checkAllPluginUpdates();
          if (!mounted) return;
          setState(() {
            _entries = entries;
            _updateSummary = summary;
            _notice = null;
            _busy = false;
            _checkingUpdates = false;
          });
        } catch (e) {
          if (!mounted) return;
          setState(() {
            _busy = false;
            _checkingUpdates = false;
            _notice = '刷新失败：$e';
          });
          showRefreshFailure(context, '刷新失败：$e');
        }
      });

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
      final entries = sortPluginEntries(host.entries);
      final prev = _updateSummary;
      setState(() {
        _entries = entries;
        _busy = false;
        // 已装完 / 已卸载的插件不再留在汇总里，避免卡片继续提示过期的更新。
        _updateSummary = prev == null
            ? null
            : reconcilePluginUpdateSummary(prev, availableUpdateById: {
                for (final e in entries) e.id: e.availableUpdate,
              });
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
          '官方插件「${official.name}」安装失败\n$e\n可改用「＋ → 从地址导入」或「从文件导入」安装 .js 脚本');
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

  Future<void> _setAutoUpdate(PluginEntry e, bool on) async {
    if (on) {
      setState(() => _notice = '正在按当前渠道检查 ${e.manifest.name} 的更新…');
    }
    final future = PluginHost.instance.setAutoUpdate(e, on);
    // ProfileStore 在调用瞬间已同步写入内存，先刷新界面让开关立即反馈。
    if (mounted) setState(() {});
    try {
      final result = await future;
      if (!mounted) return;
      setState(() {
        if (result != null) {
          _notice = result.message;
        } else if (!on) {
          _notice = '已关闭 ${e.manifest.name} 的自动更新';
        }
      });
    } catch (err) {
      if (mounted) setState(() => _notice = '切换自动更新失败：$err');
    }
    if (mounted) setState(() {});
  }

  /// 一键检查全部已装插件的更新：只检查、不安装，结果汇总在顶部「插件更新」卡片。
  Future<void> _checkAllUpdates() async {
    if (_checkingUpdates) return;
    final channel = AppSettings.instance.isBetaUpdateChannel ? '测试版' : '稳定版';
    setState(() {
      _busy = true;
      _checkingUpdates = true;
      _notice = '正在按$channel渠道检查全部已装插件的更新…';
    });
    try {
      final summary = await PluginHost.instance.checkAllPluginUpdates();
      if (!mounted) return;
      setState(() {
        _updateSummary = summary;
        _notice = null;
      });
    } catch (err) {
      if (mounted) setState(() => _notice = '检查更新失败：$err');
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _checkingUpdates = false;
        });
      }
    }
  }

  /// 一键更新全部已发现的可用更新（直接使用检查时抓到的脚本 / 发布项安装）。
  Future<void> _updateAllUpdates() async {
    if (_updatingAll) return;
    setState(() {
      _busy = true;
      _updatingAll = true;
      _notice = '正在更新全部可用更新…';
    });
    try {
      final outcomes = await PluginHost.instance.updateAllAvailablePlugins();
      if (!mounted) return;
      setState(() => _notice = summarizePluginUpdateOutcomes(outcomes));
    } catch (err) {
      if (mounted) setState(() => _notice = '更新失败：$err');
    } finally {
      await _reload();
      if (mounted) setState(() => _updatingAll = false);
    }
  }

  /// 从条目上现存的 availableUpdate 推出待更新汇总：
  /// 启动同步或单独检查留下的可用更新，打开插件页就能直接「全部更新」。
  PluginUpdateSummary? get _pendingSummary {
    final items = <PluginUpdateItem>[
      for (final e in _entries)
        if (e.availableUpdate != null)
          PluginUpdateItem(
            id: e.id,
            name: e.manifest.name,
            currentVersion: e.manifest.version,
            newVersion: e.availableUpdate!,
          ),
    ];
    if (items.isEmpty) return null;
    return PluginUpdateSummary(
      checked: _entries.where((e) => e.manifest.canUpdate).length,
      updates: List<PluginUpdateItem>.unmodifiable(items),
    );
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
          ? '${e.manifest.name} 更新没装成\n下载或校验失败，已保持原版'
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
          filter: 'JavaScript 插件「*.js」',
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
          setState(() => _notice = '脚本文件过大 · 超过 2MB');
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
            onPressed: TouchFeedback.onTap(() => Navigator.of(ctx).pop()),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed:
                TouchFeedback.onTap(() => Navigator.of(ctx).pop(ctrl.text)),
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
    final updatableCount = _entries.where((e) => e.manifest.canUpdate).length;
    final installedIds = _entries.map((e) => e.id).toSet();
    final missingOfficial = sortPluginDisplayOrder(
      [
        for (final official in PluginHost.officialPlugins)
          if (!installedIds.contains(official.id)) official,
      ],
      runningOf: (_) => false,
      idOf: (o) => o.id,
      nameOf: (o) => o.name,
    );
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
      body: RefreshIndicator(
        key: const ValueKey('plugins-refresh'),
        onRefresh: _onRefresh,
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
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
            if (updatableCount > 0) ...[
              const SizedBox(height: 8),
              _updateCard(context),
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
                padding:
                    const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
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
                      child: Text(_notice!.trim(),
                          style: TextStyle(
                              fontSize: 13,
                              height: 1.4,
                              color: scheme.onSecondaryContainer)),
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
                            icon:
                                const Icon(Icons.upload_file_rounded, size: 18),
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
      ),
    );
  }

  /// 顶部「插件更新」卡片：单一「一键检查更新」入口 + 汇总结果 + 「全部更新」。
  ///
  /// 汇总优先用本次检查结果；还没手动检查过时退回条目上的 availableUpdate
  /// （启动自动同步 / 单插件检查留下的可用更新），保证有更新就能直接一键装。
  Widget _updateCard(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final summary = _updateSummary ?? _pendingSummary;
    final channel = AppSettings.instance.isBetaUpdateChannel ? '测试版' : '稳定版';
    return _card(context, '插件更新', [
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 2, 16, 16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text('一次检查全部已装插件 · $channel渠道',
                      style: TextStyle(
                          fontSize: 13, color: scheme.onSurfaceVariant)),
                ),
                const SizedBox(width: 10),
                FilledButton.tonalIcon(
                  onPressed: _busy ? null : _checkAllUpdates,
                  icon: _checkingUpdates
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.system_update_alt_rounded, size: 18),
                  label: const Text('一键检查更新'),
                ),
              ],
            ),
            if (summary != null) ...[
              const SizedBox(height: 12),
              Text(summary.headline,
                  style:
                      text.titleSmall?.copyWith(fontWeight: FontWeight.w700)),
              for (final line in summary.detailLines) ...[
                const SizedBox(height: 6),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Padding(
                      padding: const EdgeInsets.only(top: 2),
                      child: Icon(Icons.arrow_forward_rounded,
                          size: 16, color: scheme.primary),
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(line, style: const TextStyle(fontSize: 14)),
                    ),
                  ],
                ),
              ],
              if (summary.failureNote != null) ...[
                const SizedBox(height: 6),
                Text(summary.failureNote!,
                    style: TextStyle(fontSize: 13, color: scheme.error)),
              ],
              if (summary.hasUpdates) ...[
                const SizedBox(height: 12),
                FilledButton.icon(
                  onPressed: _busy ? null : _updateAllUpdates,
                  icon: _updatingAll
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.download_rounded, size: 18),
                  label: Text('全部更新 · ${summary.updates.length}'),
                ),
              ],
            ],
          ],
        ),
      ),
    ]);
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
                child: InkWell(
                  borderRadius: BorderRadius.circular(8),
                  onTap: () => _showPluginDetails(context, e),
                  child: Text(m.name,
                      style: const TextStyle(
                          fontSize: 15, fontWeight: FontWeight.w600)),
                ),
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
            padding: const EdgeInsets.only(left: 30, right: 2),
            child: Row(
              children: [
                Expanded(
                  child: Text('v${m.version}',
                      style: TextStyle(
                          fontSize: 13, color: scheme.onSurfaceVariant)),
                ),
                Tooltip(
                  message: '启动时自动升级到新版本\n关闭后仅手动检查更新',
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text('自动更新',
                          style: TextStyle(
                              fontSize: 12, color: scheme.onSurfaceVariant)),
                      const SizedBox(width: 2),
                      SizedBox(
                        height: 30,
                        width: 46,
                        child: FittedBox(
                          fit: BoxFit.contain,
                          child: Switch(
                            key: ValueKey('plugin-auto-update-${e.id}'),
                            value: e.autoUpdate,
                            materialTapTargetSize:
                                MaterialTapTargetSize.shrinkWrap,
                            onChanged:
                                _busy ? null : (v) => _setAutoUpdate(e, v),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          if (e.futureVersionHint != null) ...[
            const SizedBox(height: 6),
            Padding(
              padding: const EdgeInsets.only(left: 30, right: 8),
              child: Text(e.futureVersionHint!,
                  style: TextStyle(
                      fontSize: 12, color: scheme.error, height: 1.4)),
            ),
          ] else if (e.lastUpdateError != null) ...[
            const SizedBox(height: 4),
            Padding(
              padding: const EdgeInsets.only(left: 30, right: 8),
              child: Text('最近失败：${e.lastUpdateError}',
                  style: TextStyle(
                      fontSize: 12, color: scheme.error, height: 1.4)),
            ),
          ],
          if (m.description.isNotEmpty) ...[
            const SizedBox(height: 6),
            Padding(
              padding: const EdgeInsets.only(left: 30, right: 8),
              child: InkWell(
                borderRadius: BorderRadius.circular(8),
                onTap: () => _showPluginDetails(context, e),
                child: Tooltip(
                  message: '查看插件详情',
                  child: Text(
                    m.description,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                        fontSize: 13,
                        color: scheme.onSurfaceVariant,
                        height: 1.45),
                  ),
                ),
              ),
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
          Row(
            children: [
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

  String _formatCheckTime(DateTime? t) {
    if (t == null) return '尚未检查';
    String two(int v) => v.toString().padLeft(2, '0');
    return '${t.year}-${two(t.month)}-${two(t.day)} '
        '${two(t.hour)}:${two(t.minute)}';
  }

  Future<void> _showPluginDetails(BuildContext context, PluginEntry e) async {
    final m = e.manifest;
    final scheme = Theme.of(context).colorScheme;
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(m.name),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('版本 ${m.version}',
                  style:
                      TextStyle(fontSize: 13, color: scheme.onSurfaceVariant)),
              const SizedBox(height: 12),
              Text(m.description.isEmpty ? '暂无插件说明' : m.description),
              const SizedBox(height: 14),
              Text('自动更新：${e.autoUpdate ? '已开启' : '已关闭'}',
                  style: const TextStyle(
                      fontSize: 13, fontWeight: FontWeight.w600)),
              const SizedBox(height: 4),
              Text('启动时自动升级到新版本\n关闭后仅手动检查更新',
                  style: TextStyle(
                      fontSize: 12,
                      height: 1.4,
                      color: scheme.onSurfaceVariant)),
              if (e.futureVersionHint != null) ...[
                const SizedBox(height: 6),
                Text(e.futureVersionHint!,
                    style: TextStyle(fontSize: 12, color: scheme.error)),
              ],
              const SizedBox(height: 8),
              Text('最近检查：${_formatCheckTime(e.lastUpdateCheckAt)}',
                  style:
                      TextStyle(fontSize: 12, color: scheme.onSurfaceVariant)),
              if (e.lastUpdateError != null) ...[
                const SizedBox(height: 4),
                Text('最近失败：${e.lastUpdateError}',
                    style: TextStyle(fontSize: 12, color: scheme.error)),
              ] else if (e.lastUpdateResult != null) ...[
                const SizedBox(height: 4),
                Text('最近结果：${e.lastUpdateResult}',
                    style: TextStyle(
                        fontSize: 12, color: scheme.onSurfaceVariant)),
              ],
            ],
          ),
        ),
        actions: [
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('知道了'),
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
