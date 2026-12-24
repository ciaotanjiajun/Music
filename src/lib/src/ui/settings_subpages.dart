import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../library/lyric_font_size.dart';
import '../services/app_settings.dart';
import '../services/float_lyric_service.dart';
import '../state/lyric_controller.dart';
import '../state/monet_controller.dart';
import 'lyric_font_size_sheet.dart';
import 'page_chrome.dart';
import 'settings_widgets.dart';

/// 二级页：播放效果（智能过渡 / 淡入淡出 + 时长）。
class PlaybackEffectsPage extends StatefulWidget {
  const PlaybackEffectsPage({super.key});

  @override
  State<PlaybackEffectsPage> createState() => _PlaybackEffectsPageState();
}

class _PlaybackEffectsPageState extends State<PlaybackEffectsPage> {
  int? _dragSeconds;

  @override
  Widget build(BuildContext context) {
    final api = context.watch<AppSettings>();
    final scheme = Theme.of(context).colorScheme;
    final seconds = _dragSeconds ?? api.fadeDurationSeconds;
    return Scaffold(
      appBar: AppBar(title: const Text('播放效果')),
      body: ListView(
        padding: EdgeInsets.fromLTRB(16, 8, 16, pageBottomInset(context, 32)),
        children: [
          SettingsSectionCard(
            title: '过渡效果',
            child: Column(
              children: [
                SettingsSwitchRow(
                  icon: Icons.auto_awesome_rounded,
                  title: '智能过渡',
                  value: api.smartFade,
                  onChanged: (v) {
                    api.setSmartFade(v);
                    setState(() {});
                  },
                ),
                SettingsSwitchRow(
                  icon: Icons.swap_horiz_rounded,
                  title: '淡入淡出',
                  value: api.fadeInOut,
                  onChanged: (v) {
                    api.setFadeInOut(v);
                    setState(() {});
                  },
                ),
                if (api.fadeInOut)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(8, 8, 8, 6),
                    child: Column(
                      children: [
                        Row(
                          children: [
                            const Text('过渡时长',
                                style: TextStyle(
                                    fontSize: 14, fontWeight: FontWeight.w600)),
                            const Spacer(),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 10, vertical: 4),
                              decoration: BoxDecoration(
                                color: scheme.secondaryContainer,
                                borderRadius: BorderRadius.circular(12),
                              ),
                              child: Text('$seconds 秒',
                                  style: TextStyle(
                                      fontSize: 13,
                                      fontWeight: FontWeight.w700,
                                      color: scheme.onSecondaryContainer)),
                            ),
                          ],
                        ),
                        Slider(
                          value: seconds.toDouble(),
                          min: 1,
                          max: 12,
                          divisions: 11,
                          label: '$seconds 秒',
                          onChanged: (v) {
                            final next = v.round();
                            setState(() => _dragSeconds = next);
                          },
                          onChangeEnd: (v) {
                            final next = v.round();
                            api.setFadeDurationSeconds(next);
                            setState(() => _dragSeconds = null);
                          },
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// 二级页：歌词设置（字号、翻译、悬浮歌词与样式）。
class LyricsSettingsPage extends StatelessWidget {
  const LyricsSettingsPage({super.key});

  @override
  Widget build(BuildContext context) {
    final android = Theme.of(context).platform == TargetPlatform.android;
    return Scaffold(
      appBar: AppBar(title: const Text('歌词设置')),
      body: ListenableBuilder(
        listenable: FloatLyricService.instance,
        builder: (context, _) {
          final api = context.watch<AppSettings>();
          final floating = FloatLyricService.instance.isOpen;
          return ListView(
            padding:
                EdgeInsets.fromLTRB(16, 8, 16, pageBottomInset(context, 32)),
            children: [
              SettingsSectionCard(
                title: '歌词显示',
                child: Column(
                  children: [
                    SettingsNavRow(
                      icon: Icons.format_size_rounded,
                      title: '歌词字号',
                      value: isDefaultLyricFontSize(api.lyricFontSize)
                          ? '标准'
                          : '${activeLyricFontSize(api.lyricFontSize).toStringAsFixed(1)} px',
                      trailing: TextButton(
                        onPressed: () => showLyricFontSizeSheet(context, api),
                        child: const Text('调整'),
                      ),
                      onTap: () => showLyricFontSizeSheet(context, api),
                    ),
                    SettingsSwitchRow(
                      icon: Icons.translate_rounded,
                      title: '显示歌词翻译',
                      value: api.showTranslation,
                      onChanged: (v) => api.setShowTranslation(v),
                    ),
                    SettingsSwitchRow(
                      icon: Icons.notes_rounded,
                      title: '显示读音歌词',
                      value: api.showRomaji,
                      onChanged: (v) => api.setShowRomaji(v),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 12),
              SettingsSectionCard(
                title: '悬浮歌词',
                child: Column(
                  children: [
                    SettingsSwitchRow(
                      icon: Icons.picture_in_picture_alt_rounded,
                      title: '开启悬浮歌词',
                      value: floating,
                      onChanged: (v) async {
                        final ok = await context
                            .read<LyricController>()
                            .setFloating(v);
                        if (!ok && context.mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(
                                content: Text(
                                    FloatLyricService.instance.lastError ??
                                        '悬浮歌词创建失败，请重试')),
                          );
                        }
                      },
                    ),
                    const SizedBox(height: 6),
                    _FloatStylePanel(api: api),
                  ],
                ),
              ),
              if (android)
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 10, 12, 0),
                  child: Text('首次开启悬浮歌词需授予「显示在其他应用上层」权限',
                      style: TextStyle(
                          fontSize: 13,
                          color:
                              Theme.of(context).colorScheme.onSurfaceVariant)),
                ),
            ],
          );
        },
      ),
    );
  }
}

class _FloatStylePanel extends StatelessWidget {
  const _FloatStylePanel({required this.api});

  final AppSettings api;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final android = Theme.of(context).platform == TargetPlatform.android;
    const styles = ['简约单行', '双行歌词', '大字醒目'];
    Future<void> refresh() async {
      FloatLyricService.instance.refreshConfig();
    }

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(14, 14, 14, 8),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(20),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text('悬浮歌词样式',
              style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
          const SizedBox(height: 2),
          Text('悬浮字号独立于上方「歌词字号」\n仅作用于悬浮歌词',
              style: TextStyle(
                  fontSize: 11.5,
                  height: 1.35,
                  color: scheme.onSurfaceVariant)),
          const SizedBox(height: 10),
          PageSubTabs(
            labels: styles,
            selected: api.floatStyle,
            onSelected: (i) async {
              await api.setFloatStyle(i);
              await refresh();
            },
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Text('悬浮字号',
                  style:
                      TextStyle(fontSize: 13, color: scheme.onSurfaceVariant)),
              Expanded(
                child: Slider(
                  value: api.floatFontSize,
                  min: 12,
                  max: 72,
                  onChanged: (v) async {
                    await api.setFloatFontSize(v);
                    await refresh();
                  },
                ),
              ),
              SizedBox(
                width: 42,
                child: Text('${api.floatFontSize.round()} px',
                    style: const TextStyle(fontSize: 13)),
              ),
            ],
          ),
          Row(
            children: [
              Text('粗细',
                  style:
                      TextStyle(fontSize: 13, color: scheme.onSurfaceVariant)),
              Expanded(
                child: Slider(
                  value: api.floatWeight.toDouble(),
                  min: 0,
                  max: 4,
                  divisions: 4,
                  onChanged: (v) async {
                    await api.setFloatWeight(v.round());
                    await refresh();
                  },
                ),
              ),
              SizedBox(
                width: 30,
                child: Text('${api.floatWeight}',
                    style: const TextStyle(fontSize: 13)),
              ),
            ],
          ),
          Row(
            children: [
              Text('透明度',
                  style:
                      TextStyle(fontSize: 13, color: scheme.onSurfaceVariant)),
              Expanded(
                child: Slider(
                  value: api.floatOpacity,
                  min: 0.10,
                  max: 1.0,
                  onChanged: (v) async {
                    await api.setFloatOpacity(v);
                    await refresh();
                  },
                ),
              ),
            ],
          ),
          SettingsSwitchRow(
            icon: Icons.subtitles_rounded,
            title: '显示副行 | 译文 / 歌手',
            value: api.floatShowSub,
            onChanged: (v) async {
              await api.setFloatShowSub(v);
              await refresh();
            },
          ),
          if (!android)
            SettingsSwitchRow(
              icon: Icons.push_pin_rounded,
              title: '窗口置顶',
              value: api.floatOnTop,
              onChanged: (v) async {
                await api.setFloatOnTop(v);
                await refresh();
              },
            ),
          SettingsSwitchRow(
            icon: Icons.lock_outline_rounded,
            title: android ? '锁定位置 | 触摸穿透' : '锁定位置 | 鼠标穿透',
            value: api.floatLocked,
            onChanged: (v) async {
              await api.setFloatLocked(v);
              await refresh();
            },
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 4, 4, 8),
            child: Text(
                android
                    ? '透明无底框，拖动松手自动吸附边缘与中线\n锁定后不拦截触摸，可穿透操作下方界面'
                    : '透明无底框，拖动松手自动吸附边缘与中线\n锁定后鼠标穿透，可在悬停工具条「解锁」或在此关闭',
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                    fontSize: 12.0,
                    height: 1.4,
                    color: scheme.onSurfaceVariant)),
          ),
        ],
      ),
    );
  }
}

/// 二级页：外观设置（莫奈取色、封面样式与旋转）。
class AppearanceSettingsPage extends StatelessWidget {
  const AppearanceSettingsPage({super.key});

  @override
  Widget build(BuildContext context) {
    final api = context.watch<AppSettings>();
    return Scaffold(
      appBar: AppBar(title: const Text('外观设置')),
      body: ListView(
        padding: EdgeInsets.fromLTRB(16, 8, 16, pageBottomInset(context, 32)),
        children: [
          SettingsSectionCard(
            title: '主题与封面',
            child: Column(
              children: [
                SettingsSwitchRow(
                  icon: Icons.palette_rounded,
                  title: '莫奈取色',
                  value: api.monet,
                  onChanged: (v) async {
                    await api.setMonet(v);
                    if (context.mounted) {
                      context.read<MonetController>().reevaluate();
                    }
                  },
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(8, 6, 8, 4),
                  child: Row(
                    children: [
                      const SettingsIconBox(Icons.album_rounded),
                      const SizedBox(width: 14),
                      const Expanded(
                        child: Text('专辑封面', style: TextStyle(fontSize: 15)),
                      ),
                      PageSubTabs(
                        labels: const ['方形', '圆形'],
                        selected: api.coverStyle == 'round' ? 1 : 0,
                        onSelected: (i) =>
                            api.setCoverStyle(i == 1 ? 'round' : 'square'),
                      ),
                    ],
                  ),
                ),
                SettingsSwitchRow(
                  icon: Icons.rotate_right_rounded,
                  title: '圆形唱片旋转',
                  value: api.coverSpin,
                  onChanged: (v) => api.setCoverSpin(v),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
