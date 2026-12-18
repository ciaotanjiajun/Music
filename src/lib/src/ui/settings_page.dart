import 'dart:io';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../app_version.dart';
import '../framework/platform/platform_shell.dart';
import '../framework/source/music_source.dart';
import '../library/lyric_font_size.dart';
import '../library/playback_speed.dart';
import '../library/playback_volume.dart';
import '../services/app_settings.dart';
import '../services/download_manager.dart';
import '../services/source_hub.dart';
import '../services/update_service.dart';
import '../utils/quality_labels.dart';
import '../state/player_controller.dart';
import 'brand_mark.dart';
import 'equalizer_sheet.dart';
import 'keyboard_shortcuts_sheet.dart';
import 'media_diag_page.dart';
import 'page_chrome.dart';
import 'playback_speed_sheet.dart';
import 'plugins_page.dart';
import 'settings_subpages.dart';
import 'settings_widgets.dart';
import 'volume_sheet.dart';

/// 设置页：主入口采用分组卡片 + 二级菜单，避免选项过长堆在一屏。
class SettingsPage extends StatefulWidget {
  const SettingsPage({super.key});

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  String _qualityLabel(int br) => qualityLabel(br);

  // ---- 更新检查状态 ----
  bool _checking = false;
  bool _downloading = false;
  bool _verifying = false;
  double _progress = 0;
  UpdateInfo? _latest;
  String? _updateError;
  DateTime? _lastCheckAt;

  String get _updateTitle {
    if (_verifying) return '正在校验安装包…';
    if (_downloading) {
      return _progress > 0
          ? '正在下载 ${(_progress * 100).toStringAsFixed(0)}%'
          : '正在下载…';
    }
    if (_checking) return '正在检查更新…';
    if (_latest != null) return '发现新版本 ${_latest!.version}';
    return '检查更新';
  }

  String get _updateSubtitle {
    if (_updateError != null) return _updateError!;
    if (_latest != null) {
      final info = _latest!;
      final asset =
          Platform.isAndroid ? info.androidApk : (info.setup ?? info.portable);
      final size = asset?.sizeText ?? '';
      final action = asset != null ? '点击下载并安装' : '点击打开 Release 页面';
      return '当前 ${AppVersion.full} → 最新 ${info.version}'
          '${size.isEmpty ? '' : ' · $size'} · $action';
    }
    final t = _lastCheckAt;
    final tail = t == null
        ? ''
        : ' · 上次检查 ${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';
    return '当前 ${AppVersion.full}$tail · 通过 GitHub Releases 分发';
  }

  Future<void> _checkUpdate() async {
    if (_checking) return;
    setState(() {
      _checking = true;
      _updateError = null;
    });
    try {
      final info = await UpdateService.instance.fetchLatest();
      if (!mounted) return;
      setState(() {
        _lastCheckAt = DateTime.now();
        _latest = (info != null &&
                UpdateService.isNewer(info.version, AppVersion.full))
            ? info
            : null;
        if (info == null) {
          _updateError = '已是最新版本（${AppVersion.full}）';
        } else if (_latest == null) {
          _updateError = '已是最新版本（${AppVersion.full}）';
        }
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _latest = null;
        _lastCheckAt = DateTime.now();
        _updateError = '检查失败：$e';
      });
    } finally {
      if (mounted) setState(() => _checking = false);
    }
  }

  Future<void> _startUpdate() async {
    final info = _latest;
    if (info == null || _downloading || _verifying) return;
    final isAndroid = Platform.isAndroid;
    final asset = isAndroid ? info.androidApk : (info.setup ?? info.portable);
    if (asset == null) {
      if (isAndroid) {
        final ok = await PlatformShell.instance.openExternalUrl(info.pageUrl);
        if (!ok && mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(content: Text('无法打开浏览器，请手动访问 ${info.pageUrl}')));
        }
      } else {
        await _launchSettings(info.pageUrl);
      }
      return;
    }
    setState(() {
      _downloading = true;
      _progress = 0;
      _updateError = null;
    });
    try {
      final file = await UpdateService.instance.download(
        asset,
        onProgress: (received, total) {
          if (!mounted || total <= 0) return;
          setState(() => _progress = received / total);
        },
      );
      if (!mounted) return;
      setState(() {
        _verifying = true;
        _downloading = false;
      });
      final ok = await UpdateService.instance.verifyChecksum(file, info);
      if (!mounted) return;
      if (ok == false) {
        setState(() {
          _verifying = false;
          _downloading = false;
          _updateError = '安装包校验失败，已中止（请到 Release 页手动下载）';
        });
        return;
      }
      if (isAndroid) {
        setState(() {
          _verifying = false;
          _downloading = false;
        });
        final result = await PlatformShell.instance.installApk(file.path);
        if (!mounted) return;
        final msg = switch (result) {
          'started' => '已打开系统安装器，请确认安装',
          'permission' => '请在「安装未知应用」中允许本应用，返回后自动继续安装',
          'missing' => '安装包文件不存在，请重新下载',
          _ => '无法打开系统安装器，请到 GitHub Releases 手动下载',
        };
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(msg)));
        return;
      }
      if (info.setup == null) {
        await Process.start('explorer.exe', ['/select,', file.path]);
        if (!mounted) return;
        setState(() {
          _verifying = false;
          _downloading = false;
        });
        return;
      }
      await UpdateService.instance.launchInstaller(file);
      await Future<void>.delayed(const Duration(milliseconds: 700));
      exit(0);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _verifying = false;
        _downloading = false;
        _updateError = '下载失败：$e';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final api = context.watch<AppSettings>();
    final player = context.watch<PlayerController>();
    final scheme = Theme.of(context).colorScheme;
    final android = PlatformShell.instance.id == 'android';
    final online = SourceHub.instance.hasOnlineSource;
    final effectsSummary = api.smartFade
        ? '智能过渡'
        : (api.fadeInOut ? '淡入淡出 · ${api.fadeDurationSeconds}秒' : '关闭');
    final appearanceSummary =
        '${api.monet ? '莫奈' : '固定配色'} · ${api.coverStyle == 'round' ? '圆形封面' : '方形封面'}';

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // 与本地曲库 / 插件页同一套页头：同一字号、同一左基线、同一上下留白。
        const PageHeader(title: '设置', subtitle: '播放 · 外观 · 插件 · 关于'),
        Expanded(
          child: ListView(
            padding:
                const EdgeInsets.fromLTRB(kPageGutter, 0, kPageGutter, 32),
            children: [
              if (online) ...[
          SettingsSectionCard(
            title: '流媒体',
            subtitle: '仅作用于在线流媒体插件；本地播放按歌曲文件本身的音质',
            child: Column(
              children: [
                SettingsNavRow(
                  icon: Icons.high_quality_rounded,
                  title: '播放音质',
                  value: _qualityLabel(api.qualityBr),
                  onTap: () => _showQualitySheet(context, api),
                ),
                const Divider(height: 1),
                SettingsNavRow(
                  icon: Icons.download_rounded,
                  title: '下载任务',
                  onTap: () => _showDownloads(context),
                ),
              ],
            ),
          ),
          const SizedBox(height: 16),
        ],
        SettingsSectionCard(
          title: '播放与音效',
          child: Column(
            children: [
              SettingsNavRow(
                icon: volumeIconFor(player.volume, muted: player.muted),
                title: '音量',
                value: volumeLabel(player.volume, muted: player.muted),
                onTap: () => showVolumeSheet(context, player),
              ),
              const Divider(height: 1),
              SettingsNavRow(
                icon: Icons.graphic_eq_rounded,
                title: '均衡器',
                value: player.eqEnabled ? player.eqSummaryText : '已关闭',
                onTap: () => showEqualizerSheet(context, player),
              ),
              const Divider(height: 1),
              SettingsNavRow(
                icon: Icons.speed_rounded,
                title: '播放速度',
                value: playbackSpeedLabel(player.playbackSpeed),
                onTap: () => showPlaybackSpeedSheet(context, player),
              ),
              const Divider(height: 1),
              SettingsNavRow(
                icon: Icons.compare_arrows_rounded,
                title: '播放效果',
                value: effectsSummary,
                onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(
                    builder: (_) => const PlaybackEffectsPage())),
              ),
              // 系统音频焦点：只在 Android 上有这条开关（桌面本来就是共享混音）。
              if (android) ...[
                const Divider(height: 1),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  secondary: const SettingsIconBox(Icons.call_merge_rounded),
                  value: api.simultaneousPlayback,
                  title: const Text('允许与其他应用同时播放',
                      style: TextStyle(fontSize: 15)),
                  subtitle: Text(
                      '开启后不独占系统音频焦点，可与视频、游戏等同时出声',
                      style: TextStyle(
                          fontSize: 12, color: scheme.onSurfaceVariant)),
                  onChanged: (v) {
                    api.setSimultaneousPlayback(v);
                    player.applySimultaneousPlayback();
                    setState(() {});
                  },
                ),
              ],
            ],
          ),
        ),
        const SizedBox(height: 16),
        SettingsSectionCard(
          title: '个性化',
          child: Column(
            children: [
              SettingsNavRow(
                icon: Icons.lyrics_rounded,
                title: '歌词设置',
                value: '字号 ${lyricFontSizeLabel(api.lyricFontSize)}',
                onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(
                    builder: (_) => const LyricsSettingsPage())),
              ),
              const Divider(height: 1),
              SettingsNavRow(
                icon: Icons.palette_rounded,
                title: '外观设置',
                value: appearanceSummary,
                onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(
                    builder: (_) => const AppearanceSettingsPage())),
              ),
              const Divider(height: 1),
              SettingsNavRow(
                icon: Icons.extension_rounded,
                title: '插件管理',
                subtitle: '在线能力由插件提供',
                onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(
                    builder: (_) => const PluginsPage())),
              ),
            ],
          ),
        ),
        if (!android) ...[
          const SizedBox(height: 16),
          SettingsSectionCard(
            title: '桌面',
            child: Column(
              children: [
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  secondary: const SettingsIconBox(Icons.minimize_rounded),
                  value: api.closeToTray,
                  title:
                      const Text('关闭窗口时最小化到托盘', style: TextStyle(fontSize: 15)),
                  subtitle: Text('关闭后音乐继续播放，双击托盘图标恢复；关闭此项则关窗即退出',
                      style: TextStyle(
                          fontSize: 12, color: scheme.onSurfaceVariant)),
                  onChanged: (v) {
                    api.setCloseToTray(v);
                    PlatformShell.instance.setCloseToTray(v);
                    setState(() {});
                  },
                ),
                const Divider(height: 1),
                SettingsNavRow(
                  icon: Icons.keyboard_rounded,
                  title: '键盘快捷键',
                  onTap: () => showKeyboardShortcutsSheet(context),
                ),
                const Divider(height: 1),
                SettingsNavRow(
                  icon: Icons.monitor_heart_outlined,
                  title: '媒体会话诊断',
                  onTap: () => Navigator.of(context).push(
                      MaterialPageRoute<void>(
                          builder: (_) => const MediaSessionDiagPage())),
                ),
                const Divider(height: 1),
                SettingsNavRow(
                  icon: Icons.audio_file_rounded,
                  title: '设为默认音频播放器',
                  onTap: _openDefaultApps,
                ),
                const Divider(height: 1),
                SettingsNavRow(
                  icon: Icons.rule_rounded,
                  title: '按文件类型指定默认应用',
                  onTap: _openDefaultAppsByType,
                ),
              ],
            ),
          ),
        ],
        const SizedBox(height: 16),
        SettingsSectionCard(
          title: '关于与更新',
          child: Column(
            children: [
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const BrandMark(size: 44),
                title: const Text('音乐',
                    style:
                        TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
                subtitle: Text(
                    '版本 ${AppVersion.display}（build ${AppVersion.buildDate}.${AppVersion.buildNo}）\n'
                    '本地优先的音乐管理器 · 可自扩展流媒体源',
                    style: TextStyle(
                        fontSize: 12,
                        color: scheme.onSurfaceVariant,
                        height: 1.5)),
              ),
              const Divider(height: 1),
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const SettingsIconBox(Icons.system_update_alt_rounded),
                title: Text(_updateTitle, style: const TextStyle(fontSize: 15)),
                subtitle: Text(_updateSubtitle,
                    style: TextStyle(
                        fontSize: 12, color: scheme.onSurfaceVariant)),
                trailing: _checking || _downloading || _verifying
                    ? SizedBox(
                        width: 20,
                        height: 20,
                        child: CircularProgressIndicator(
                            strokeWidth: 2.4,
                            value: _downloading && _progress > 0
                                ? _progress
                                : null,
                            color: scheme.primary))
                    : Icon(Icons.chevron_right_rounded,
                        size: 20, color: scheme.onSurfaceVariant),
                onTap: _checking || _downloading || _verifying
                    ? null
                    : (_latest != null ? _startUpdate : () => _checkUpdate()),
              ),
              const Divider(height: 1),
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const SettingsIconBox(Icons.code_rounded),
                title: const Text('GitHub 仓库', style: TextStyle(fontSize: 15)),
                subtitle: Text(
                    '${UpdateService.owner}/${UpdateService.repo} · 源码与发布记录',
                    style: TextStyle(
                        fontSize: 12, color: scheme.onSurfaceVariant)),
                trailing: Icon(Icons.open_in_new_rounded,
                    size: 18, color: scheme.onSurfaceVariant),
                onTap: () => _launchSettings(UpdateService.repoUrl),
              ),
            ],
          ),
        ),
            ],
          ),
        ),
      ],
    );
  }

  void _showQualitySheet(BuildContext context, AppSettings api) {
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (sheetContext) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('流媒体播放音质',
                  style: Theme.of(sheetContext)
                      .textTheme
                      .titleMedium
                      ?.copyWith(fontWeight: FontWeight.w700)),
              const SizedBox(height: 4),
              Text('仅作用于在线流媒体插件；本地播放按歌曲文件本身的音质',
                  style: TextStyle(
                      fontSize: 12,
                      color:
                          Theme.of(sheetContext).colorScheme.onSurfaceVariant)),
              const SizedBox(height: 8),
              for (final (br, label, desc) in kQualityTiers)
                RadioListTile<int>(
                  contentPadding: EdgeInsets.zero,
                  value: br,
                  groupValue: api.qualityBr,
                  title: Text(label),
                  subtitle: Text(desc,
                      style: TextStyle(
                          fontSize: 12,
                          color: Theme.of(sheetContext)
                              .colorScheme
                              .onSurfaceVariant)),
                  onChanged: (v) {
                    if (v != null) api.setQualityBr(v);
                    Navigator.of(sheetContext).pop();
                  },
                ),
            ],
          ),
        ),
      ),
    );
  }

  /// 打开「默认应用」设置页（ms-settings 协议，Win10 1809+ 通用）。
  void _openDefaultApps() => _launchSettings('ms-settings:defaultapps');

  /// 打开「按文件类型指定默认应用」（逐扩展名精确设置）。
  void _openDefaultAppsByType() =>
      _launchSettings('ms-settings:defaultapps?registeredAppUser=音乐');

  Future<void> _launchSettings(String uri) async {
    if (Platform.isAndroid) {
      final ok = await PlatformShell.instance.openExternalUrl(uri);
      if (!ok && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('无法打开链接：$uri')),
        );
      }
      return;
    }
    try {
      await Process.start('explorer.exe', [uri]);
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('无法打开系统设置：$e')),
      );
    }
  }

  void _showDownloads(BuildContext context) {
    final api = context.read<MusicSource>();
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (_) => FractionallySizedBox(
        heightFactor: 0.72,
        child: ListenableBuilder(
          listenable: DownloadManager.instance,
          builder: (context, _) {
            final dm = DownloadManager.instance;
            return Column(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 4, 12, 8),
                  child: Row(
                    children: [
                      Text('下载任务',
                          style: Theme.of(context)
                              .textTheme
                              .titleMedium
                              ?.copyWith(fontWeight: FontWeight.w700)),
                      const Spacer(),
                      TextButton(
                        onPressed: dm.clearDone,
                        child: const Text('清空已完成'),
                      ),
                    ],
                  ),
                ),
                Expanded(
                  child: dm.tasks.isEmpty
                      ? const Center(child: Text('暂无下载任务'))
                      : ListView.builder(
                          padding: const EdgeInsets.fromLTRB(12, 0, 12, 16),
                          itemCount: dm.tasks.length,
                          itemBuilder: (_, i) {
                            final t = dm.tasks[i];
                            final (icon, statusText) = switch (t.status) {
                              DownloadStatus.waiting => (
                                  Icons.schedule_rounded,
                                  '排队中'
                                ),
                              DownloadStatus.downloading => (
                                  Icons.downloading_rounded,
                                  '下载中 ${(t.progress * 100).toStringAsFixed(0)}%'
                                ),
                              DownloadStatus.done => (
                                  Icons.check_circle_outline_rounded,
                                  '已完成'
                                ),
                              DownloadStatus.error => (
                                  Icons.error_outline_rounded,
                                  t.error ?? '失败'
                                ),
                              DownloadStatus.canceled => (
                                  Icons.cancel_outlined,
                                  '已取消'
                                ),
                            };
                            return ListTile(
                              dense: true,
                              leading: Icon(icon,
                                  color: t.status == DownloadStatus.error
                                      ? Theme.of(context).colorScheme.error
                                      : null),
                              title: Text(t.song.name,
                                  maxLines: 1, overflow: TextOverflow.ellipsis),
                              subtitle: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(statusText,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(fontSize: 11)),
                                  if (t.status == DownloadStatus.downloading)
                                    Padding(
                                      padding: const EdgeInsets.only(top: 4),
                                      child: LinearProgressIndicator(
                                          value: t.progress, minHeight: 4),
                                    ),
                                ],
                              ),
                              trailing: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  if (t.canRetry)
                                    IconButton(
                                      tooltip: '重试',
                                      icon: const Icon(Icons.refresh_rounded,
                                          size: 20),
                                      onPressed: () => dm.retry(t, api),
                                    ),
                                  if (t.isActive)
                                    IconButton(
                                      tooltip: '取消下载',
                                      icon: const Icon(
                                          Icons.stop_circle_outlined,
                                          size: 20),
                                      onPressed: () => dm.cancel(t),
                                    ),
                                  IconButton(
                                    tooltip: '移除记录',
                                    icon: const Icon(Icons.close_rounded,
                                        size: 20),
                                    onPressed: () => dm.remove(t),
                                  ),
                                ],
                              ),
                            );
                          },
                        ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}
