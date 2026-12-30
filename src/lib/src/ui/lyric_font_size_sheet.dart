import 'adaptive.dart';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../library/lyric_font_size.dart';
import '../services/app_settings.dart';
import 'lyric_text.dart';

/// 歌词字号调整面板：Material 3 纯色底部面板，无渐变。
///
/// 拖动滑杆或点档位即时生效（AppSettings 写 ProfileStore），预览区同步用生产
/// `LyricText` 渲染当前行/未唱行；影响播放页宽屏歌词、竖屏歌词条与完整歌词页。
Future<void> showLyricFontSizeSheet(
    BuildContext context, AppSettings settings) {
  final scheme = Theme.of(context).colorScheme;
  return showAdaptiveSheet<void>(
    context: context,
    backgroundColor: scheme.surfaceContainerHigh,
    builder: (ctx) => SafeArea(
      child: ListenableBuilder(
        listenable: settings,
        builder: (ctx, _) {
          final size = normalizeLyricFontSize(settings.lyricFontSize);
          final active = activeLyricFontSize(size);
          final extent = lyricLineExtent(size);
          return Padding(
            padding: const EdgeInsets.fromLTRB(20, 12, 20, 16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text('歌词字号',
                    style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w700,
                        color: scheme.onSurface)),
                const SizedBox(height: 4),
                Text('影响播放页歌词、竖屏歌词条与完整歌词页',
                    style: TextStyle(
                        fontSize: 12, color: scheme.onSurfaceVariant)),
                const SizedBox(height: 12),
                // 预览区：用生产 LyricText，所见即所得；固定最小高度避免拖滑杆时面板跳动。
                Container(
                  width: double.infinity,
                  constraints: BoxConstraints(
                      minHeight: math.max(112, extent + 28).toDouble()),
                  padding:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                  decoration: BoxDecoration(
                    color: scheme.surfaceContainerHighest,
                    borderRadius: BorderRadius.circular(16),
                  ),
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      LyricText(
                        text: '当旋律响起，歌词刚好落在心里',
                        active: true,
                        progress: 0,
                        hasWordTiming: false,
                        baseSize: size,
                        activeSize: active,
                      ),
                      const SizedBox(height: 6),
                      LyricText(
                        text: '下一句歌词会安静地等在这里',
                        active: false,
                        progress: 0,
                        hasWordTiming: false,
                        baseSize: size,
                      ),
                      const SizedBox(height: 4),
                      Text(
                          '当前行 ${active.toStringAsFixed(1)} px | 行高 ${extent.round()} px',
                          style: TextStyle(
                              fontSize: 11, color: scheme.onSurfaceVariant)),
                    ],
                  ),
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    Text('字号 ${lyricFontSizeLabel(size)}',
                        style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                            color: scheme.onSurface)),
                    Expanded(
                      child: Slider(
                        value: size,
                        min: kLyricFontSizeMin,
                        max: kLyricFontSizeMax,
                        divisions:
                            (kLyricFontSizeMax - kLyricFontSizeMin).round(),
                        label: lyricFontSizeLabel(size),
                        onChanged: (v) =>
                            settings.setLyricFontSize(v.roundToDouble()),
                      ),
                    ),
                  ],
                ),
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  alignment: WrapAlignment.center,
                  children: [
                    for (final p in kLyricFontSizePresets)
                      ChoiceChip(
                        label: Text(lyricFontSizeLabel(p)),
                        selected: size == p,
                        onSelected: (_) => settings.setLyricFontSize(p),
                      ),
                  ],
                ),
                const SizedBox(height: 6),
                TextButton(
                  onPressed: isDefaultLyricFontSize(size)
                      ? null
                      : () => settings.setLyricFontSize(kLyricFontSizeDefault),
                  child: const Text('恢复默认 17 px'),
                ),
                Text('字号范围 14–30 px，重启后保持\n悬浮歌词字号在悬浮歌词设置里单独调整',
                    textAlign: TextAlign.center,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                        fontSize: 11,
                        height: 1.4,
                        color: scheme.onSurfaceVariant)),
              ],
            ),
          );
        },
      ),
    ),
  );
}
