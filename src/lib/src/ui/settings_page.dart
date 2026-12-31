import 'dart:io';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../app_version.dart';
import '../framework/platform/platform_links.dart';
import '../framework/platform/platform_shell.dart';
import '../framework/source/music_source.dart';
import '../library/lyric_font_size.dart';
import '../library/playback_speed.dart';
import '../library/playback_volume.dart';
import '../services/app_settings.dart';
import '../services/audio_cache_service.dart';
import '../services/download_manager.dart';
import '../services/source_hub.dart';
import '../services/update_service.dart';
import '../utils/quality_labels.dart';
import '../state/player_controller.dart';
import 'brand_mark.dart';
import 'download_dir_sheet.dart';
import 'equalizer_sheet.dart';
import 'keyboard_shortcuts_sheet.dart';
import 'page_chrome.dart';
import 'playback_speed_sheet.dart';
import 'plugins_page.dart';
import 'settings_subpages.dart';
import 'settings_widgets.dart';
import 'adaptive.dart';
import 'touch_feedback.dart';
import 'volume_sheet.dart';

/// 设置行只展示目录末尾两级，完整路径在保存位置面板里看。
String _dirTail(String path) {
  final parts = path
      .split(RegExp(r'[\\/]+'))
      .where((e) => e.trim().isNotEmpty)
      .toList(growable: false);
  if (parts.isEmpty) return path;
  if (parts.length == 1) return parts.first;
  return '${parts[parts.length - 2]}/${parts.last}';
}

/// 设置页更新行右侧状态文字。
///
/// 有新版时按更新阶段切换状态词并保留包大小；没有新版时固定显示当前版本。
String? formatUpdateRowValue({
  required UpdateInfo? latest,
  required UpdatePlatform platform,
  required String currentVersion,
  required bool checking,
  required bool downloading,
  required bool verifying,
  required bool installing,
}) {
  if (latest == null) return 'v$currentVersion';
  final asset = latest.assetFor(platform) ?? latest.currentAsset;
  final size = asset?.sizeText ?? '';
  final status = verifying
      ? '校验中'
      : installing
          ? '安装中'
          : downloading
              ? '下载中'
              : checking
                  ? '检查中'
                  : '点击更新';
  return size.isEmpty ? status : '$size | $status';
}

/// 设置页：主入口采用分组卡片 + 二级菜单，避免选项过长堆在一屏。
class SettingsPage extends StatefulWidget {
  const SettingsPage({
    super.key,
    this.pendingUpdate,
    this.updateService,
    this.updatePlatform,
  });

  /// 启动更新弹窗点「去更新」时带入的新版本：进入设置页直接显示「发现新版本」
  /// 并可点击更新，不用再手动点一次「检查更新」。
  final UpdateInfo? pendingUpdate;

  /// 测试可注入的更新服务；生产默认使用 [UpdateService.instance]。
  final UpdateService? updateService;

  /// 测试可注入的更新平台；生产默认使用 [UpdateInfo.currentPlatform]。
  final UpdatePlatform? updatePlatform;

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  static String _formatCacheSize(int bytes) {
    if (bytes <= 0) return '0 MB';
    final mb = bytes / (1024 * 1024);
    if (mb >= 1024) return '${(mb / 1024).toStringAsFixed(2)} GB';
    if (mb >= 10) return '${mb.toStringAsFixed(0)} MB';
    return '${mb.toStringAsFixed(1)} MB';
  }

  void _showAudioCacheSheet(BuildContext context, AppSettings api) {
    showAdaptiveSheet<void>(
      context: context,
      useSafeArea: true,
      showDragHandle: true,
      builder: (sheetCtx) => ListenableBuilder(
        listenable: AudioCacheService.instance,
        builder: (sheetCtx, _) {
          final cache = AudioCacheService.instance;
          final scheme = Theme.of(sheetCtx).colorScheme;
          return SafeArea(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('歌曲自动缓存',
                      style: Theme.of(sheetCtx).textTheme.titleLarge),
                  const SizedBox(height: 8),
                  Text(
                    '在线歌曲播放时自动在后台存一份\n下次播放直接本地秒开。'
                    '已缓存 ${cache.count} 首 · ${_formatCacheSize(cache.totalBytes)}\n'
                    '上限 ${cache.limitMb} MB，超出后自动淘汰最久未播放的歌曲',
                    style: Theme.of(sheetCtx)
                        .textTheme
                        .bodyMedium
                        ?.copyWith(color: scheme.onSurfaceVariant, height: 1.4),
                  ),
                  const SizedBox(height: 14),
                  Text('容量上限', style: Theme.of(sheetCtx).textTheme.labelLarge),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (final mb in const <int>[512, 1024, 2048, 4096, 8192])
                        ChoiceChip(
                          label:
                              Text(mb >= 1024 ? '${mb ~/ 1024} GB' : '$mb MB'),
                          selected: cache.limitMb == mb,
                          onSelected: (_) async {
                            await api.setAudioCacheLimitMb(mb);
                            await cache.applyLimitChange();
                          },
                        ),
                    ],
                  ),
                  const SizedBox(height: 18),
                  Row(
                    children: [
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed:
                              cache.count == 0 && cache.activeDownloads == 0
                                  ? null
                                  : () async {
                                      await cache.clearAll();
                                      if (sheetCtx.mounted) {
                                        ScaffoldMessenger.of(context)
                                            .showSnackBar(const SnackBar(
                                                content: Text('已清除在线歌曲缓存')));
                                      }
                                    },
                          icon: const Icon(Icons.delete_sweep_rounded),
                          label: const Text('清除在线缓存'),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed: () async {
                            await cache.clearDecodedCache();
                            if (sheetCtx.mounted) {
                              ScaffoldMessenger.of(context).showSnackBar(
                                  const SnackBar(content: Text('已清除加密歌曲解码缓存')));
                            }
                          },
                          icon: const Icon(Icons.cleaning_services_rounded),
                          label: const Text('清除解码缓存'),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  String _qualityLabel(int br) => qualityLabel(br);

  // ---- 更新检查状态 ----
  bool _checking = false;
  bool _downloading = false;
  bool _verifying = false;
  bool _installing = false;
  double _progress = 0;
  UpdateInfo? _latest;
  String? _updateError;

  UpdateService get _updateService =>
      widget.updateService ?? UpdateService.instance;

  UpdatePlatform get _updatePlatform =>
      widget.updatePlatform ?? UpdateInfo.currentPlatform;

  @override
  void initState() {
    super.initState();
    _adoptPendingUpdate(widget.pendingUpdate);
  }

  @override
  void didUpdateWidget(covariant SettingsPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.pendingUpdate != null &&
        widget.pendingUpdate != oldWidget.pendingUpdate) {
      _adoptPendingUpdate(widget.pendingUpdate);
    }
  }

  /// 吸收启动更新弹窗带过来的新版本：只认确实比当前版本新的结果。
  void _adoptPendingUpdate(UpdateInfo? info) {
    if (info == null) return;
    if (!UpdateService.isNewer(info.version, AppVersion.full)) return;
    _latest = info;
    _updateError = null;
  }

  String get _updateTitle {
    if (_verifying) return '正在校验安装包…';
    if (_installing) return '正在安装更新…';
    if (_downloading) {
      return _progress > 0
          ? '正在下载 ${(_progress * 100).toStringAsFixed(0)}%'
          : '正在下载…';
    }
    if (_checking) return '正在检查更新…';
    if (_latest != null) return '发现新版本 ${_latest!.version}';
    if (_updateError != null) {
      return _updateError!.startsWith('已是最新') ? '已是最新版本' : '检查更新失败';
    }
    return '检查更新';
  }

  String? get _updateValue => formatUpdateRowValue(
        latest: _latest,
        platform: _updatePlatform,
        currentVersion: AppVersion.full,
        checking: _checking,
        downloading: _downloading,
        verifying: _verifying,
        installing: _installing,
      );

  String? get _updateNotice {
    final err = _updateError;
    if (err == null || err.startsWith('已是最新')) return null;
    return err;
  }

  Future<void> _checkUpdate() async {
    if (_checking) return;
    setState(() {
      _checking = true;
      _updateError = null;
    });
    try {
      final channel = context.read<AppSettings>().updateChannel;
      final info = await _updateService.fetchLatest(channel: channel);
      if (!mounted) return;
      setState(() {
        _latest = (info != null &&
                UpdateService.isNewer(info.version, AppVersion.full))
            ? info
            : null;
        if (info == null) {
          _updateError = '已是最新版本 | ${AppVersion.full}';
        } else if (_latest == null) {
          _updateError = '已是最新版本 | ${AppVersion.full}';
        }
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _latest = null;
        _updateError = e is UpdateException ? e.message : '检查失败：$e';
      });
    } finally {
      if (mounted) setState(() => _checking = false);
    }
  }

  Future<void> _startUpdate() async {
    final info = _latest;
    if (info == null || _downloading || _verifying || _installing) return;
    final platform = _updatePlatform;
    final asset = info.assetFor(platform);
    if (asset == null) {
      if (platform == UpdatePlatform.android) {
        final ok = await PlatformShell.instance.openExternalUrl(info.pageUrl);
        if (!ok && mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(content: Text('无法打开浏览器\n请手动访问 ${info.pageUrl}')));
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
      final file = await _updateService.download(
        asset,
        info: info,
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
      final ok = await _updateService.verifyChecksum(file, info);
      if (!mounted) return;
      if (ok == false) {
        setState(() {
          _verifying = false;
          _downloading = false;
          _updateError = '安装包校验失败，已中止\n请到 Release 页手动下载';
        });
        return;
      }
      if (platform == UpdatePlatform.android) {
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
      if (platform == UpdatePlatform.linux) {
        // Linux 独立安装分支：不调用 Inno 安装器 / explorer.exe / exit(0)。
        setState(() {
          _verifying = false;
          _downloading = false;
          _installing = true;
        });
        final outcome = await _updateService.installLinuxDeb(file);
        if (!mounted) return;
        setState(() => _installing = false);
        final msg = switch (outcome) {
          LinuxDebInstallOutcome.installed => '更新已安装，请重启应用生效',
          LinuxDebInstallOutcome.manualOpened => '已打开安装包，请手动确认安装',
          LinuxDebInstallOutcome.manualPath => '无法自动打开安装包，请手动安装 ${file.path}',
        };
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(msg)));
        return;
      }
      if (info.setup == null) {
        if (Platform.isWindows) {
          try {
            await Process.start('explorer.exe', ['/select,', file.path]);
          } catch (e) {
            if (mounted) {
              ScaffoldMessenger.of(context).showSnackBar(
                SnackBar(content: Text('无法打开保存位置：$e')),
              );
            }
          }
        } else {
          final ok =
              await PlatformShell.instance.openDirectory(file.parent.path);
          if (!ok && mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(content: Text('无法打开保存位置：${file.parent.path}')),
            );
          }
        }
        if (!mounted) return;
        setState(() {
          _verifying = false;
          _downloading = false;
        });
        return;
      }
      await _updateService.launchInstaller(file);
      await Future<void>.delayed(const Duration(milliseconds: 700));
      exit(0);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _verifying = false;
        _downloading = false;
        _installing = false;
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
        : (api.fadeInOut ? '淡入淡出 | ${api.fadeDurationSeconds}秒' : '关闭');
    final appearanceSummary =
        '${api.monet ? '莫奈' : '固定配色'} | ${api.coverStyle == 'round' ? '圆形封面' : '方形封面'}';

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // 与本地曲库 / 插件页同一套页头：同一字号、同一左基线、同一上下留白。
        const PageHeader(title: '设置'),
        Expanded(
          child: AdaptiveContent(
            kind: AdaptivePageKind.reading,
            child: ListView(
              padding: EdgeInsets.fromLTRB(
                  AppDensity.of(context).pageGutter,
                  4,
                  AppDensity.of(context).pageGutter,
                  homeScrollBottom(context, 32)),
              children: [
              if (online) ...[
                SettingsSectionCard(
                  title: '流媒体',
                  child: Column(
                    children: [
                      SettingsNavRow(
                        icon: Icons.high_quality_rounded,
                        title: '播放音质',
                        value: _qualityLabel(api.qualityBr),
                        onTap: () => _showQualitySheet(context, api),
                      ),
                      SettingsNavRow(
                        icon: Icons.download_rounded,
                        title: '下载任务',
                        onTap: () => _showDownloads(context),
                      ),
                      ListenableBuilder(
                        listenable: DownloadManager.instance,
                        builder: (context, _) => SettingsNavRow(
                          key: const Key('settings-download-dir'),
                          icon: Icons.drive_folder_upload_outlined,
                          title: '下载保存位置',
                          value: _dirTail(DownloadManager.instance.dir),
                          onTap: () => showDownloadDirSheet(context),
                        ),
                      ),
                      ListenableBuilder(
                        listenable: AudioCacheService.instance,
                        builder: (context, _) {
                          final cache = AudioCacheService.instance;
                          return Column(
                            children: [
                              SettingsSwitchRow(
                                icon: Icons.auto_awesome_motion_rounded,
                                title: '自动缓存歌曲',
                                value: api.audioCacheEnabled,
                                onChanged: (v) => api.setAudioCacheEnabled(v),
                              ),
                              SettingsNavRow(
                                icon: Icons.cached_rounded,
                                title: '歌曲缓存',
                                value:
                                    '${cache.count} 首 | ${_formatCacheSize(cache.totalBytes)}',
                                onTap: () => _showAudioCacheSheet(context, api),
                              ),
                            ],
                          );
                        },
                      ),
                      SettingsSwitchRow(
                        key: const Key('settings-auto-source'),
                        icon: Icons.swap_horiz_rounded,
                        title: '自动换源',
                        value: api.autoSourceEnabled,
                        onChanged: (v) => api.setAutoSourceEnabled(v),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 12),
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
                    SettingsNavRow(
                      icon: Icons.graphic_eq_rounded,
                      title: '均衡器',
                      value: player.eqEnabled ? player.eqSummaryText : '已关闭',
                      onTap: () => showEqualizerSheet(context, player),
                    ),
                    SettingsSwitchRow(
                      key: const Key('settings-replay-gain'),
                      icon: Icons.balance_rounded,
                      title: '响度均衡',
                      value: api.replayGainEnabled,
                      onChanged: (v) {
                        api.setReplayGainEnabled(v);
                        player.onReplayGainSettingChanged();
                        setState(() {});
                      },
                    ),
                    SettingsNavRow(
                      icon: Icons.speed_rounded,
                      title: '播放速度',
                      value: playbackSpeedLabel(player.playbackSpeed),
                      onTap: () => showPlaybackSpeedSheet(context, player),
                    ),
                    SettingsNavRow(
                      icon: Icons.compare_arrows_rounded,
                      title: '播放效果',
                      value: effectsSummary,
                      onTap: () => Navigator.of(context).push(
                          MaterialPageRoute<void>(
                              builder: (_) => const PlaybackEffectsPage())),
                    ),
                    // 系统音频焦点：只在 Android 上有这条开关（桌面本来就是共享混音）。
                    if (android)
                      SettingsSwitchRow(
                        icon: Icons.call_merge_rounded,
                        title: '允许与其他应用同时播放',
                        value: api.simultaneousPlayback,
                        onChanged: (v) {
                          api.setSimultaneousPlayback(v);
                          player.applySimultaneousPlayback();
                          setState(() {});
                        },
                      ),
                  ],
                ),
              ),
              const SizedBox(height: 12),
              SettingsSectionCard(
                title: '个性化',
                child: Column(
                  children: [
                    SettingsNavRow(
                      icon: Icons.lyrics_rounded,
                      title: '歌词设置',
                      value: '字号 ${lyricFontSizeLabel(api.lyricFontSize)}',
                      onTap: () => Navigator.of(context).push(
                          MaterialPageRoute<void>(
                              builder: (_) => const LyricsSettingsPage())),
                    ),
                    SettingsNavRow(
                      icon: Icons.palette_rounded,
                      title: '外观设置',
                      value: appearanceSummary,
                      onTap: () => Navigator.of(context).push(
                          MaterialPageRoute<void>(
                              builder: (_) => const AppearanceSettingsPage())),
                    ),
                    SettingsNavRow(
                      icon: Icons.extension_rounded,
                      title: '插件管理',
                      onTap: () => Navigator.of(context).push(
                          MaterialPageRoute<void>(
                              builder: (_) => const PluginsPage())),
                    ),
                  ],
                ),
              ),
              if (!android) ...[
                const SizedBox(height: 12),
                SettingsSectionCard(
                  title: '桌面',
                  child: Column(
                    children: [
                      SettingsSwitchRow(
                        icon: Icons.minimize_rounded,
                        title: '关闭窗口时最小化到托盘',
                        value: api.closeToTray,
                        onChanged: (v) {
                          api.setCloseToTray(v);
                          PlatformShell.instance.setCloseToTray(v);
                          setState(() {});
                        },
                      ),
                      SettingsNavRow(
                        icon: Icons.keyboard_rounded,
                        title: '键盘快捷键',
                        onTap: () => showKeyboardShortcutsSheet(context),
                      ),
                      SettingsNavRow(
                        icon: Icons.audio_file_rounded,
                        title: '设为默认音频播放器',
                        onTap: _openDefaultApps,
                      ),
                      SettingsNavRow(
                        icon: Icons.rule_rounded,
                        title: '按文件类型指定默认应用',
                        onTap: _openDefaultAppsByType,
                      ),
                    ],
                  ),
                ),
              ],
              const SizedBox(height: 12),
              SettingsSectionCard(
                title: '关于与更新',
                child: Column(
                  children: [
                    Padding(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 8, vertical: 9),
                      child: Row(
                        children: [
                          // 与其它设置图标同为 38dp 圆形底座；圆形 BrandMark 默认使用表面容器圆底与主题色音符。
                          const BrandMark.circle(size: 38),
                          const SizedBox(width: 14),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                const Text('音乐',
                                    style: TextStyle(
                                        fontSize: 16,
                                        fontWeight: FontWeight.w700)),
                                const SizedBox(height: 2),
                                Text('版本 ${AppVersion.full}',
                                    style: TextStyle(
                                        fontSize: 13,
                                        color: scheme.onSurfaceVariant)),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                    SettingsNavRow(
                      icon: Icons.swap_vert_rounded,
                      title: '更新渠道',
                      value: api.isBetaUpdateChannel ? '测试版' : '稳定版',
                      onTap: () => _showUpdateChannelSheet(context, api),
                    ),
                    SettingsSwitchRow(
                      key: const Key('settings-update-notifications'),
                      icon: Icons.notifications_active_rounded,
                      title: '接收更新通知',
                      value: api.updateNotifications,
                      onChanged: (v) => api.setUpdateNotifications(v),
                    ),
                    SettingsNavRow(
                      icon: Icons.system_update_alt_rounded,
                      title: _updateTitle,
                      value: _updateValue,
                      trailing:
                          _checking || _downloading || _verifying || _installing
                              ? SizedBox(
                                  width: 20,
                                  height: 20,
                                  child: CircularProgressIndicator(
                                      strokeWidth: 2.4,
                                      value: _downloading && _progress > 0
                                          ? _progress
                                          : null,
                                      color: scheme.primary))
                              : null,
                      onTap:
                          _checking || _downloading || _verifying || _installing
                              ? null
                              : (_latest != null
                                  ? _startUpdate
                                  : () => _checkUpdate()),
                    ),
                    if (_updateNotice != null)
                      Padding(
                        padding: const EdgeInsets.fromLTRB(8, 2, 8, 6),
                        child: Text(_updateNotice!,
                            style: TextStyle(
                                fontSize: 13, color: scheme.error)),
                      ),
                    SettingsNavRow(
                      icon: Icons.code_rounded,
                      title: 'GitHub 仓库',
                      value: '${UpdateService.owner}/${UpdateService.repo}',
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
        ),
      ],
    );
  }

  void _showUpdateChannelSheet(BuildContext context, AppSettings api) {
    showAdaptiveSheet<void>(
      context: context,
      useSafeArea: true,
      showDragHandle: true,
      builder: (sheetContext) {
        final scheme = Theme.of(sheetContext).colorScheme;
        Widget option({
          required String value,
          required String title,
          required String desc,
        }) {
          final selected = api.updateChannel == value;
          return ListTile(
            contentPadding: const EdgeInsets.symmetric(horizontal: 8),
            shape:
                RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
            selected: selected,
            selectedTileColor: scheme.secondaryContainer.withValues(alpha: 0.5),
            leading: Icon(
              selected
                  ? Icons.radio_button_checked_rounded
                  : Icons.radio_button_unchecked_rounded,
              color: selected ? scheme.primary : scheme.onSurfaceVariant,
            ),
            title: Text(title,
                style: const TextStyle(fontWeight: FontWeight.w600)),
            subtitle: Text(desc,
                style:
                    TextStyle(fontSize: 12.5, color: scheme.onSurfaceVariant)),
            onTap: () async {
              TouchFeedback.fire(TouchHaptic.selection);
              Navigator.of(sheetContext).pop();
              await api.setUpdateChannel(value);
              if (mounted) {
                setState(() {
                  _latest = null;
                  _updateError = null;
                });
              }
            },
          );
        }

        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('更新渠道 | 应用与插件',
                    style: Theme.of(sheetContext)
                        .textTheme
                        .titleMedium
                        ?.copyWith(fontWeight: FontWeight.w700)),
                const SizedBox(height: 4),
                Text('应用更新与插件更新共用此渠道设置。',
                    style: TextStyle(
                        fontSize: 12.5,
                        color: Theme.of(sheetContext)
                            .colorScheme
                            .onSurfaceVariant)),
                const SizedBox(height: 10),
                option(
                  value: AppSettings.updateChannelStable,
                  title: '稳定版',
                  desc: '应用与插件只接收正式版更新',
                ),
                option(
                  value: AppSettings.updateChannelBeta,
                  title: '测试版',
                  desc: '应用与插件提前接收\n预发布「Pre-release」更新',
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  void _showQualitySheet(BuildContext context, AppSettings api) {
    final selected = api.qualityBr;
    showAdaptiveSheet<void>(
      context: context,
      useSafeArea: true,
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
              const SizedBox(height: 12),
              for (final (br, label, _) in kQualityTiers)
                RadioListTile<int>(
                  contentPadding: EdgeInsets.zero,
                  value: br,
                  groupValue: selected,
                  title: Text(label),
                  onChanged: (v) async {
                    if (v == null) return;
                    TouchFeedback.fire(TouchHaptic.selection);
                    await api.setQualityBr(v);
                    if (sheetContext.mounted) Navigator.of(sheetContext).pop();
                  },
                ),
            ],
          ),
        ),
      ),
    );
  }

  /// Linux 上注册为默认音频播放器用的 MIME 类型（与 deb 的 .desktop 一致）。
  static const List<String> _linuxAudioMimes = <String>[
    'audio/mpeg',
    'audio/flac',
    'audio/x-flac',
    'audio/wav',
    'audio/x-wav',
    'audio/ogg',
    'audio/aac',
    'audio/mp4',
  ];

  /// 打开「默认应用」设置页（ms-settings 协议，Win10 1809+ 通用）。
  /// Linux 没有 ms-settings：直接用 xdg-mime 把 music.desktop 注册为默认音频播放器。
  void _openDefaultApps() {
    if (Platform.isLinux) {
      _applyLinuxDefaultPlayer();
      return;
    }
    _launchSettings('ms-settings:defaultapps');
  }

  /// 打开「按文件类型指定默认应用」（逐扩展名精确设置）。
  void _openDefaultAppsByType() {
    if (Platform.isLinux) {
      _applyLinuxDefaultPlayer();
      return;
    }
    _launchSettings('ms-settings:defaultapps?registeredAppUser=音乐');
  }

  Future<void> _applyLinuxDefaultPlayer() async {
    final messenger = ScaffoldMessenger.maybeOf(context);
    try {
      final r = await Process.run(
        'xdg-mime',
        <String>['default', 'music.desktop', ..._linuxAudioMimes],
      );
      if (!mounted) return;
      final err = (r.stderr as String).trim();
      if (r.exitCode == 0 && err.isEmpty) {
        messenger?.showSnackBar(const SnackBar(content: Text('已设为默认音频播放器')));
      } else {
        messenger?.showSnackBar(SnackBar(
            content:
                Text('设置默认播放器失败：${err.isEmpty ? '退出码 ${r.exitCode}' : err}')));
      }
    } catch (e) {
      if (!mounted) return;
      messenger?.showSnackBar(SnackBar(content: Text('设置默认播放器失败：$e')));
    }
  }

  Future<void> _launchSettings(String uri) async {
    final result = await openPlatformLink(uri);
    if (result.ok || !mounted) return;
    final message =
        usesWindowsExplorer ? '无法打开系统设置：${result.error ?? uri}' : '无法打开链接：$uri';
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message)),
    );
  }

  void _showDownloads(BuildContext context) {
    final api = context.read<MusicSource>();
    showAdaptiveSheet<void>(
      context: context,
      useSafeArea: true,
      showDragHandle: true,
      isScrollControlled: true,
      desktopScrollable: false,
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
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
                  child: InkWell(
                    key: const Key('downloads-dir-row'),
                    borderRadius: BorderRadius.circular(12),
                    onTap: TouchFeedback.onTap(
                        () => showDownloadDirSheet(context)),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 12, vertical: 10),
                      decoration: BoxDecoration(
                        color:
                            Theme.of(context).colorScheme.surfaceContainerHigh,
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Row(
                        children: [
                          Icon(Icons.folder_outlined,
                              size: 18,
                              color: Theme.of(context)
                                  .colorScheme
                                  .onSurfaceVariant),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              '保存到 ${dm.dir}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(fontSize: 12.5),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Text(
                            '更改',
                            style: TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w700,
                              color: Theme.of(context).colorScheme.primary,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
                Expanded(
                  child: dm.tasks.isEmpty
                      ? const Center(child: Text('暂无下载任务'))
                      : ListView.builder(
                          // 弹层延伸到屏幕底部：列表尾部留出系统手势条高度，
                          // 最后一条任务不会被底部手势区盖住。
                          padding: EdgeInsets.fromLTRB(12, 0, 12,
                              16 + MediaQuery.paddingOf(context).bottom),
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
                                      style: const TextStyle(fontSize: 12.5)),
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
