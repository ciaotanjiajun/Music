import 'dart:io';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../app_version.dart';
import '../framework/source/music_source.dart';
import '../library/lyric_font_size.dart';
import '../library/playback_speed.dart';
import '../library/playback_volume.dart';
import '../services/app_settings.dart';
import '../services/download_manager.dart';
import '../services/float_lyric_service.dart';
import '../services/source_hub.dart';
import '../services/update_service.dart';
import '../state/lyric_controller.dart';
import '../state/monet_controller.dart';
import '../state/player_controller.dart';
import 'brand_mark.dart';
import 'equalizer_sheet.dart';
import 'keyboard_shortcuts_sheet.dart';
import 'lyric_font_size_sheet.dart';
import 'media_diag_page.dart';
import 'playback_speed_sheet.dart';
import 'volume_sheet.dart';
import 'plugins_page.dart';
import '../framework/platform/platform_shell.dart';

/// 设置页：音质、播放过渡、关于。
class SettingsPage extends StatefulWidget {
  const SettingsPage({super.key});

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  static const _qualities = <(int, String, String)>[
    (128000, '标准 128K', '最省流量'),
    (192000, '较高 192K', '日常够用'),
    (320000, '极高 320K', '推荐之选'),
    (999000, '无损 FLAC', '需要会员账号'),
  ];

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
      final asset = Platform.isAndroid
          ? info.androidApk
          : (info.setup ?? info.portable);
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
        final ok =
            await PlatformShell.instance.openExternalUrl(info.pageUrl);
        if (!ok && mounted) {
          ScaffoldMessenger.of(context).showSnackBar(SnackBar(
              content: Text('无法打开浏览器，请手动访问 ${info.pageUrl}')));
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
      // 续68：下载完先切到「正在校验安装包…」，别让进度条停在 100% 下载态。
      if (!mounted) return;
      setState(() => _verifying = true);
      final ok = await UpdateService.instance.verifyChecksum(file, info);
      if (ok == false) {
        if (!mounted) return;
        setState(() {
          _verifying = false;
          _downloading = false;
          _updateError = '安装包校验失败，已中止（请到 Release 页手动下载）';
        });
        return;
      }
      if (isAndroid) {
        if (!mounted) return;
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
        // 没有安装包时只下载便携包并定位到文件，交给用户手动替换。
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
      exit(0); // 交给 Inno 的 /CLOSEAPPLICATIONS 接管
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
    final text = Theme.of(context).textTheme;
    final scheme = Theme.of(context).colorScheme;
    final android = PlatformShell.instance.id == 'android';
    final online = SourceHub.instance.hasOnlineSource;
    final compact = MediaQuery.sizeOf(context).width < 520;
    return ListView(
      padding: EdgeInsets.fromLTRB(
          compact ? 16 : 24, compact ? 8 : 16, compact ? 16 : 24, 32),
      children: [
        Text('设置',
            style: (compact ? text.headlineSmall : text.headlineMedium)
                ?.copyWith(
                    fontWeight: FontWeight.w800,
                    letterSpacing: compact ? -0.6 : null)),
        SizedBox(height: compact ? 12 : 20),
        // 音质切换是流媒体插件能力：本地播放器始终按音频文件本身的音质播放，
        // 没有在线源时整个音质区块不出现，避免误导。
        if (online) ...[
          _sectionCard(
            context,
            title: '流媒体播放音质',
            subtitle: '仅作用于在线流媒体插件；本地播放按歌曲文件本身的音质',
            child: Column(
              children: [
                for (final (br, label, desc) in _qualities)
                  RadioListTile<int>(
                    value: br,
                    groupValue: api.qualityBr,
                    title: Text(label),
                    subtitle: Text(desc,
                        style: TextStyle(
                            fontSize: 12, color: scheme.onSurfaceVariant)),
                    onChanged: (v) {
                      if (v != null) api.setQualityBr(v);
                      setState(() {});
                    },
                  ),
              ],
            ),
          ),
          const SizedBox(height: 16),
        ],
        _sectionCard(
          context,
          title: '音量',
          subtitle: '只控制本机播放输出，音量与静音状态重启后保持',
          child: ListTile(
            contentPadding: EdgeInsets.zero,
            leading: Icon(volumeIconFor(player.volume, muted: player.muted),
                color: player.muted ? scheme.onSurfaceVariant : scheme.primary),
            title: Text(
                '当前音量  ${volumeLabel(player.volume, muted: player.muted)}'),
            subtitle: Text(
                player.muted
                    ? '静音中 · 点「调整」可恢复'
                    : (isDefaultVolume(player.volume)
                        ? '满音量（默认 100%）'
                        : '按 5% 步进调节，拖动滑块自动取消静音'),
                style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant)),
            trailing: TextButton(
              onPressed: () => showVolumeSheet(context, player),
              child: const Text('调整'),
            ),
          ),
        ),
        const SizedBox(height: 16),
        _sectionCard(
          context,
          title: '均衡器',
          subtitle: '10 段音效，仅影响本机播放输出，重启后保持',
          child: ListTile(
            contentPadding: EdgeInsets.zero,
            leading: Icon(
              Icons.graphic_eq_rounded,
              color:
                  player.eqEnabled ? scheme.primary : scheme.onSurfaceVariant,
            ),
            title: Text('均衡器  ${player.eqSummaryText}'),
            subtitle: Text(player.eqEnabled ? '已开启 · 点「调整」切换预设或微调频段' : '已关闭',
                style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant)),
            trailing: TextButton(
              onPressed: () => showEqualizerSheet(context, player),
              child: const Text('调整'),
            ),
          ),
        ),
        const SizedBox(height: 16),
        _sectionCard(
          context,
          title: '播放速度',
          subtitle: '对当前与之后播放的歌曲生效，重启后保持',
          child: ListTile(
            contentPadding: EdgeInsets.zero,
            leading: Icon(Icons.speed_rounded, color: scheme.primary),
            title: Text('当前倍速  ${playbackSpeedLabel(player.playbackSpeed)}'),
            subtitle: Text(
                isDefaultPlaybackSpeed(player.playbackSpeed)
                    ? '原速播放'
                    : '已开启倍速，人声自动保持音高',
                style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant)),
            trailing: TextButton(
              onPressed: () => showPlaybackSpeedSheet(context, player),
              child: const Text('调整'),
            ),
          ),
        ),
        const SizedBox(height: 16),
        _sectionCard(
          context,
          title: '歌词字号',
          subtitle: '影响播放页宽屏歌词、竖屏歌词条与完整歌词页，重启后保持',
          child: ListTile(
            contentPadding: EdgeInsets.zero,
            leading: Icon(Icons.lyrics_outlined, color: scheme.primary),
            title: Text('当前字号  ${lyricFontSizeLabel(api.lyricFontSize)}'),
            subtitle: Text(
                isDefaultLyricFontSize(api.lyricFontSize)
                    ? '标准字号（默认 17 px）'
                    : '当前行约 ${activeLyricFontSize(api.lyricFontSize).toStringAsFixed(1)} px',
                style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant)),
            trailing: TextButton(
              onPressed: () => showLyricFontSizeSheet(context, api),
              child: const Text('调整'),
            ),
          ),
        ),
        const SizedBox(height: 16),
        _sectionCard(
          context,
          title: '播放效果',
          child: Column(
            children: [
              SwitchListTile(
                contentPadding: const EdgeInsets.symmetric(horizontal: 8),
                value: api.smartFade,
                title: const Text('智能过渡'),
                subtitle: Text('智能分析音乐，让歌曲丝滑衔接，让听感更流畅',
                    style: TextStyle(
                        fontSize: 12, color: scheme.onSurfaceVariant)),
                onChanged: (v) {
                  api.setSmartFade(v);
                  setState(() {});
                },
              ),
              SwitchListTile(
                contentPadding: const EdgeInsets.symmetric(horizontal: 8),
                value: api.fadeInOut,
                title: const Text('淡入淡出'),
                subtitle: Text('上一首声音渐弱，下一首声音渐强，交叉过渡',
                    style: TextStyle(
                        fontSize: 12, color: scheme.onSurfaceVariant)),
                onChanged: (v) {
                  api.setFadeInOut(v);
                  setState(() {});
                },
              ),
            ],
          ),
        ),
        if (!android) ...[
          const SizedBox(height: 16),
          _sectionCard(
            context,
            title: '键盘快捷键',
            subtitle: '应用内全局生效，输入文字时自动停用',
            child: ListTile(
              title: const Text('桌面键盘操作'),
              subtitle: Text('空格播放 / 暂停，Ctrl + 方向键切歌，方向键快进快退与音量',
                  style:
                      TextStyle(fontSize: 12, color: scheme.onSurfaceVariant)),
              trailing: TextButton(
                onPressed: () => showKeyboardShortcutsSheet(context),
                child: const Text('查看'),
              ),
            ),
          ),
        ],
        if (online) ...[
          const SizedBox(height: 16),
          _sectionCard(
            context,
            title: '下载',
            subtitle: '歌曲保存到本地，本地曲库自动收录',
            child: ListenableBuilder(
              listenable: DownloadManager.instance,
              builder: (context, _) {
                final dm = DownloadManager.instance;
                final active = dm.activeCount;
                return Column(
                  children: [
                    ListTile(
                      title: const Text('下载目录'),
                      subtitle: Text(dm.dir,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                              fontSize: 12, color: scheme.onSurfaceVariant)),
                      trailing: TextButton(
                        onPressed: () async {
                          final ctrl = TextEditingController(text: dm.dir);
                          final path = await showDialog<String>(
                            context: context,
                            builder: (d) => AlertDialog(
                              title: const Text('下载目录'),
                              content: TextField(
                                controller: ctrl,
                                decoration: const InputDecoration(
                                    border: OutlineInputBorder(),
                                    hintText: '如 D:\\Music\\下载'),
                              ),
                              actions: [
                                TextButton(
                                    onPressed: () => Navigator.of(d).pop(),
                                    child: const Text('取消')),
                                FilledButton(
                                    onPressed: () =>
                                        Navigator.of(d).pop(ctrl.text.trim()),
                                    child: const Text('保存')),
                              ],
                            ),
                          );
                          if (path != null && path.isNotEmpty) {
                            await dm.setDir(path);
                            if (mounted) setState(() {});
                          }
                        },
                        child: const Text('修改'),
                      ),
                    ),
                    ListTile(
                      title: const Text('下载任务'),
                      subtitle: Text(
                          dm.tasks.isEmpty
                              ? '暂无下载任务'
                              : '共 ${dm.tasks.length} 条 · 进行中 $active 条',
                          style: TextStyle(
                              fontSize: 12, color: scheme.onSurfaceVariant)),
                      trailing: TextButton(
                        onPressed: dm.tasks.isEmpty
                            ? null
                            : () => _showDownloads(context),
                        child: const Text('查看'),
                      ),
                    ),
                  ],
                );
              },
            ),
          ),
        ],
        const SizedBox(height: 16),
        _sectionCard(
          context,
          title: '外观',
          child: Column(
            children: [
              SwitchListTile(
                value: api.monet,
                title: const Text('莫奈取色'),
                subtitle: Text('主题色随当前歌曲封面动态变化（全局默认开启）',
                    style: TextStyle(
                        fontSize: 12, color: scheme.onSurfaceVariant)),
                onChanged: (v) async {
                  await api.setMonet(v);
                  if (mounted) context.read<MonetController>().reevaluate();
                  setState(() {});
                },
              ),
              Padding(
                padding:
                    const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                child: Row(
                  children: [
                    const Expanded(
                      child: Text('专辑封面',
                          style: TextStyle(fontWeight: FontWeight.w500)),
                    ),
                    SegmentedButton<String>(
                      segments: const [
                        ButtonSegment(value: 'square', label: Text('方形')),
                        ButtonSegment(value: 'round', label: Text('圆形')),
                      ],
                      selected: {api.coverStyle},
                      onSelectionChanged: (s) {
                        api.setCoverStyle(s.first);
                        setState(() {});
                      },
                    ),
                  ],
                ),
              ),
              SwitchListTile(
                value: api.coverSpin,
                title: const Text('圆形唱片旋转'),
                subtitle: Text('圆形封面播放时是否持续旋转（仅圆形封面生效）',
                    style: TextStyle(
                        fontSize: 12, color: scheme.onSurfaceVariant)),
                onChanged: (v) {
                  api.setCoverSpin(v);
                  setState(() {});
                },
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),
        _sectionCard(
          context,
          title: '歌词',
          child: Column(
            children: [
              SwitchListTile(
                value: api.showTranslation,
                title: const Text('显示歌词翻译'),
                subtitle: Text('有译文时在原文下方显示',
                    style: TextStyle(
                        fontSize: 12, color: scheme.onSurfaceVariant)),
                onChanged: (v) {
                  api.setShowTranslation(v);
                  setState(() {});
                },
              ),
              ListenableBuilder(
                listenable: FloatLyricService.instance,
                builder: (context, _) {
                  final floating = FloatLyricService.instance.isOpen;
                  return Column(
                    children: [
                      SwitchListTile(
                        value: floating,
                        title: const Text('悬浮歌词'),
                        subtitle: Text(
                            android
                                ? '系统悬浮窗逐行显示并卡拉 OK 高亮，可拖动位置；需授予「显示在其他应用上层」权限'
                                : '原生独立窗渲染，与音频彻底隔离，稳定不闪退；可拖动位置',
                            style: TextStyle(
                                fontSize: 12, color: scheme.onSurfaceVariant)),
                        onChanged: (v) async {
                          final ok = await context
                              .read<LyricController>()
                              .setFloating(v);
                          if (!ok && mounted) {
                            ScaffoldMessenger.of(context).showSnackBar(
                              SnackBar(
                                  content: Text(
                                      FloatLyricService.instance.lastError ??
                                          '悬浮歌词创建失败，请重试')),
                            );
                          }
                          setState(() {});
                        },
                      ),
                      // 样式设置常驻显示：随时可改，改完即时生效（悬浮窗未开则下次开启时生效）。
                      _floatStylePanel(context, api),
                    ],
                  );
                },
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),
        if (android)
          _sectionCard(
            context,
            title: '系统集成',
            child: Column(
              children: [
                ListTile(
                  leading: Icon(Icons.notifications_active_rounded,
                      color: scheme.primary),
                  title: const Text('系统媒体控件'),
                  subtitle: Text(
                      '播放时注册 Android MediaSession：通知栏、锁屏、耳机线控与蓝牙按键都能控制播放，音频焦点由系统统一调度',
                      style: TextStyle(
                          fontSize: 12,
                          color: scheme.onSurfaceVariant,
                          height: 1.5)),
                ),
                const Divider(height: 1),
                ListTile(
                  leading: Icon(Icons.picture_in_picture_alt_rounded,
                      color: scheme.primary),
                  title: const Text('悬浮歌词权限'),
                  subtitle: Text('在「歌词 → 悬浮歌词」开启时自动跳转系统授权页，授予「显示在其他应用上层」后即可显示',
                      style: TextStyle(
                          fontSize: 12,
                          color: scheme.onSurfaceVariant,
                          height: 1.5)),
                ),
              ],
            ),
          )
        else
          _sectionCard(
            context,
            title: '系统集成',
            child: Column(
              children: [
                ListTile(
                  leading:
                      Icon(Icons.audio_file_rounded, color: scheme.primary),
                  title: const Text('设为默认音频播放器'),
                  subtitle: Text(
                      'Windows 不允许程序静默抢占默认打开方式。这里直接打开系统「默认应用」页，'
                      '为 mp3 / flac / wav 等选择「音乐」即可双击播放。',
                      style: TextStyle(
                          fontSize: 12,
                          color: scheme.onSurfaceVariant,
                          height: 1.6)),
                  trailing: const Icon(Icons.open_in_new_rounded, size: 18),
                  onTap: _openDefaultApps,
                ),
                const Divider(height: 1),
                ListTile(
                  leading: Icon(Icons.rule_rounded, color: scheme.primary),
                  title: const Text('按文件类型指定默认应用'),
                  subtitle: Text('精确到 .mp3 / .flac / .wav 等单个扩展名',
                      style: TextStyle(
                          fontSize: 12, color: scheme.onSurfaceVariant)),
                  trailing: const Icon(Icons.open_in_new_rounded, size: 18),
                  onTap: _openDefaultAppsByType,
                ),
                const Divider(height: 1),
                SwitchListTile(
                  secondary:
                      Icon(Icons.minimize_rounded, color: scheme.primary),
                  value: api.closeToTray,
                  title: const Text('关闭窗口时最小化到托盘'),
                  subtitle: Text('关闭窗口后音乐继续播放，双击托盘图标恢复；关闭此项则关窗即退出',
                      style: TextStyle(
                          fontSize: 12, color: scheme.onSurfaceVariant)),
                  onChanged: (v) {
                    api.setCloseToTray(v);
                    PlatformShell.instance.setCloseToTray(v);
                    setState(() {});
                  },
                ),
                const Divider(height: 1),
                ListTile(
                  leading:
                      Icon(Icons.monitor_heart_outlined, color: scheme.primary),
                  title: const Text('媒体会话诊断'),
                  subtitle: Text('查看系统媒体卡（SMTC）绑定状态、各字段与最近上报结果',
                      style: TextStyle(
                          fontSize: 12, color: scheme.onSurfaceVariant)),
                  trailing: const Icon(Icons.chevron_right_rounded, size: 20),
                  onTap: () => Navigator.of(context).push(
                      MaterialPageRoute<void>(
                          builder: (_) => const MediaSessionDiagPage())),
                ),
              ],
            ),
          ),
        const SizedBox(height: 16),
        _sectionCard(
          context,
          title: '插件',
          child: ListTile(
            leading: Icon(Icons.extension_rounded, color: scheme.primary),
            title: const Text('插件管理'),
            subtitle: Text('在线能力由插件提供；安装插件后侧边栏才出现在线分组',
                style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant)),
            trailing: const Icon(Icons.chevron_right_rounded, size: 20),
            onTap: () => Navigator.of(context).push(
                MaterialPageRoute<void>(builder: (_) => const PluginsPage())),
          ),
        ),
        const SizedBox(height: 16),
        _sectionCard(
          context,
          title: '关于',
          child: Column(
            children: [
              ListTile(
                leading: const BrandMark(size: 44),
                title: const Text('音乐'),
                subtitle: Text(
                    '版本 ${AppVersion.display}（build ${AppVersion.buildDate}.${AppVersion.buildNo}）\n'
                    '本地优先的音乐管理器 · 可自扩展流媒体源\n'
                    'Flutter 界面 · Material 3 莫奈取色',
                    style: TextStyle(
                        fontSize: 12,
                        color: scheme.onSurfaceVariant,
                        height: 1.6)),
              ),
              const Divider(height: 1),
              ListTile(
                leading: Icon(
                    _latest != null
                        ? Icons.system_update_alt_rounded
                        : Icons.refresh_rounded,
                    color: scheme.primary),
                title: Text(_updateTitle, style: const TextStyle(fontSize: 14)),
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
                    : Icon(Icons.chevron_right_rounded, size: 20),
                onTap: _checking || _downloading || _verifying
                    ? null
                    : (_latest != null ? _startUpdate : () => _checkUpdate()),
              ),
              const Divider(height: 1),
              ListTile(
                leading: Icon(Icons.code_rounded, color: scheme.primary),
                title: const Text('GitHub 仓库', style: TextStyle(fontSize: 14)),
                subtitle: Text(
                    '${UpdateService.owner}/${UpdateService.repo} · 源码与发布记录',
                    style: TextStyle(
                        fontSize: 12, color: scheme.onSurfaceVariant)),
                trailing: const Icon(Icons.open_in_new_rounded, size: 18),
                onTap: () => _launchSettings(UpdateService.repoUrl),
              ),
            ],
          ),
        ),
      ],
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
    // 用 explorer.exe 转发协议，避免依赖 ShellExecute 绑定。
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

  Widget _floatStylePanel(BuildContext context, AppSettings api) {
    final scheme = Theme.of(context).colorScheme;
    final android = PlatformShell.instance.id == 'android';
    const styles = ['简约单行', '双行歌词', '大字醒目'];
    Future<void> refresh() async {
      FloatLyricService.instance.refreshConfig();
      if (mounted) setState(() {});
    }

    return Container(
      margin: const EdgeInsets.fromLTRB(12, 0, 12, 8),
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: scheme.outlineVariant),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('悬浮歌词样式',
              style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  color: scheme.onSurfaceVariant)),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            children: [
              for (var i = 0; i < styles.length; i++)
                ChoiceChip(
                  label: Text(styles[i]),
                  selected: api.floatStyle == i,
                  onSelected: (_) async {
                    await api.setFloatStyle(i);
                    refresh();
                  },
                ),
            ],
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Text('字号',
                  style:
                      TextStyle(fontSize: 12, color: scheme.onSurfaceVariant)),
              Expanded(
                child: Slider(
                  value: api.floatFontSize,
                  min: 12,
                  max: 72,
                  onChanged: (v) async {
                    await api.setFloatFontSize(v);
                    refresh();
                  },
                ),
              ),
              SizedBox(
                width: 28,
                child: Text('${api.floatFontSize.round()}',
                    style: const TextStyle(fontSize: 12)),
              ),
            ],
          ),
          Row(
            children: [
              Text('粗细',
                  style:
                      TextStyle(fontSize: 12, color: scheme.onSurfaceVariant)),
              Expanded(
                child: Slider(
                  value: api.floatWeight.toDouble(),
                  min: 0,
                  max: 4,
                  divisions: 4,
                  onChanged: (v) async {
                    await api.setFloatWeight(v.round());
                    refresh();
                  },
                ),
              ),
              SizedBox(
                width: 28,
                child: Text('${api.floatWeight}',
                    style: const TextStyle(fontSize: 12)),
              ),
            ],
          ),
          Row(
            children: [
              Text('透明度',
                  style:
                      TextStyle(fontSize: 12, color: scheme.onSurfaceVariant)),
              Expanded(
                child: Slider(
                  value: api.floatOpacity,
                  min: 0.10,
                  max: 1.0,
                  onChanged: (v) async {
                    await api.setFloatOpacity(v);
                    refresh();
                  },
                ),
              ),
            ],
          ),
          SwitchListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            value: api.floatShowSub,
            title: const Text('显示副行（译文 / 歌手）', style: TextStyle(fontSize: 13)),
            onChanged: (v) async {
              await api.setFloatShowSub(v);
              refresh();
            },
          ),
          if (!android)
            SwitchListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              value: api.floatOnTop,
              title: const Text('窗口置顶', style: TextStyle(fontSize: 13)),
              onChanged: (v) async {
                await api.setFloatOnTop(v);
                refresh();
              },
            ),
        ],
      ),
    );
  }

  Widget _sectionCard(
    BuildContext context, {
    required String title,
    String? subtitle,
    required Widget child,
  }) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: scheme.outlineVariant),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 18, 20, 4),
            child: Row(
              children: [
                Text(title,
                    style: const TextStyle(
                        fontSize: 15, fontWeight: FontWeight.w700)),
                if (subtitle != null) ...[
                  const SizedBox(width: 10),
                  Text(subtitle,
                      style: TextStyle(fontSize: 11, color: scheme.primary)),
                ],
              ],
            ),
          ),
          child,
          const SizedBox(height: 6),
        ],
      ),
    );
  }
}
