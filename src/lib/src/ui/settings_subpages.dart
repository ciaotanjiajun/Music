import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../library/lyric_font_size.dart';
import '../services/app_settings.dart';
import '../services/float_lyric_service.dart';
import '../state/lyric_controller.dart';
import '../state/monet_controller.dart';
import 'lyric_font_size_sheet.dart';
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
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
        children: [
          SettingsSectionCard(
            title: '过渡效果',
            subtitle: '智能过渡与淡入淡出互斥，开启一个会自动关闭另一个',
            child: Column(
              children: [
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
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
                const Divider(height: 1),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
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
                if (api.fadeInOut) ...[
                  const Divider(height: 1),
                  Padding(
                    padding: const EdgeInsets.only(top: 12, bottom: 6),
                    child: Column(
                      children: [
                        Row(
                          children: [
                            const Text('过渡时长',
                                style: TextStyle(
                                    fontSize: 13, fontWeight: FontWeight.w600)),
                            const Spacer(),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 10, vertical: 3),
                              decoration: BoxDecoration(
                                color: scheme.secondaryContainer,
                                borderRadius: BorderRadius.circular(12),
                              ),
                              child: Text('$seconds秒',
                                  style: TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.w700,
                                      color: scheme.onSecondaryContainer)),
                            ),
                          ],
                        ),
                        const SizedBox(height: 2),
                        Row(
                          children: [
                            Text('1秒',
                                style: TextStyle(
                                    fontSize: 11,
                                    color: scheme.onSurfaceVariant)),
                            Expanded(
                              child: Slider(
                                value: seconds.toDouble(),
                                min: 1,
                                max: 12,
                                divisions: 11,
                                label: '$seconds秒',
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
                            ),
                            Text('12秒',
                                style: TextStyle(
                                    fontSize: 11,
                                    color: scheme.onSurfaceVariant)),
                          ],
                        ),
                      ],
                    ),
                  ),
                ],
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
    final scheme = Theme.of(context).colorScheme;
    final android = Theme.of(context).platform == TargetPlatform.android;
    return Scaffold(
      appBar: AppBar(title: const Text('歌词设置')),
      body: ListenableBuilder(
        listenable: FloatLyricService.instance,
        builder: (context, _) {
          final api = context.watch<AppSettings>();
          final floating = FloatLyricService.instance.isOpen;
          return ListView(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
            children: [
              SettingsSectionCard(
                title: '歌词显示',
                child: Column(
                  children: [
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: const SettingsIconBox(Icons.format_size_rounded),
                      title: const Text('歌词字号', style: TextStyle(fontSize: 15)),
                      subtitle: Text(
                          isDefaultLyricFontSize(api.lyricFontSize)
                              ? '标准字号（默认 17 px）'
                              : '当前行约 ${activeLyricFontSize(api.lyricFontSize).toStringAsFixed(1)} px',
                          style: TextStyle(
                              fontSize: 12, color: scheme.onSurfaceVariant)),
                      trailing: TextButton(
                        onPressed: () => showLyricFontSizeSheet(context, api),
                        child: const Text('调整'),
                      ),
                    ),
                    const Divider(height: 1),
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      secondary: const SettingsIconBox(Icons.translate_rounded),
                      value: api.showTranslation,
                      title:
                          const Text('显示歌词翻译', style: TextStyle(fontSize: 15)),
                      subtitle: Text('有译文时在原文下方显示',
                          style: TextStyle(
                              fontSize: 12, color: scheme.onSurfaceVariant)),
                      onChanged: (v) => api.setShowTranslation(v),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 16),
              SettingsSectionCard(
                title: '悬浮歌词',
                subtitle: '系统悬浮窗逐行显示并卡拉 OK 高亮，可拖动位置',
                child: Column(
                  children: [
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      secondary: SettingsIconBox(
                        Icons.picture_in_picture_alt_rounded,
                        color: floating ? null : scheme.onSurfaceVariant,
                      ),
                      value: floating,
                      title:
                          const Text('开启悬浮歌词', style: TextStyle(fontSize: 15)),
                      subtitle: Text(
                          android ? '首次开启需授予「显示在其他应用上层」权限' : '独立悬浮窗，实时跟随播放进度',
                          style: TextStyle(
                              fontSize: 12, color: scheme.onSurfaceVariant)),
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
                    const SizedBox(height: 4),
                    _FloatStylePanel(api: api),
                  ],
                ),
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
      margin: const EdgeInsets.only(bottom: 4),
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHigh,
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
            runSpacing: 4,
            children: [
              for (var i = 0; i < styles.length; i++)
                ChoiceChip(
                  label: Text(styles[i]),
                  selected: api.floatStyle == i,
                  onSelected: (_) async {
                    await api.setFloatStyle(i);
                    await refresh();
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
                    await refresh();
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
                    await refresh();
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
                    await refresh();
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
              await refresh();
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
                await refresh();
              },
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
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(title: const Text('外观设置')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
        children: [
          SettingsSectionCard(
            title: '主题与封面',
            child: Column(
              children: [
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  secondary: const SettingsIconBox(Icons.palette_rounded),
                  value: api.monet,
                  title: const Text('莫奈取色', style: TextStyle(fontSize: 15)),
                  subtitle: Text('主题色随当前歌曲封面动态变化（全局默认开启）',
                      style: TextStyle(
                          fontSize: 12, color: scheme.onSurfaceVariant)),
                  onChanged: (v) async {
                    await api.setMonet(v);
                    if (context.mounted) {
                      context.read<MonetController>().reevaluate();
                    }
                  },
                ),
                const Divider(height: 1),
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 10),
                  child: Row(
                    children: [
                      const SettingsIconBox(Icons.album_rounded),
                      const SizedBox(width: 16),
                      const Expanded(
                        child: Text('专辑封面', style: TextStyle(fontSize: 15)),
                      ),
                      SegmentedButton<String>(
                        segments: const [
                          ButtonSegment(value: 'square', label: Text('方形')),
                          ButtonSegment(value: 'round', label: Text('圆形')),
                        ],
                        selected: {api.coverStyle},
                        onSelectionChanged: (s) {
                          api.setCoverStyle(s.first);
                        },
                      ),
                    ],
                  ),
                ),
                const Divider(height: 1),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  value: api.coverSpin,
                  title: const Text('圆形唱片旋转', style: TextStyle(fontSize: 15)),
                  subtitle: Text('圆形封面播放时是否持续旋转（仅圆形封面生效）',
                      style: TextStyle(
                          fontSize: 12, color: scheme.onSurfaceVariant)),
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
