import 'dart:async';

import 'package:flutter/material.dart';

import '../framework/source/music_source.dart';
import '../models/models.dart';
import '../state/mv_availability.dart';
import 'mv_player.dart';
import 'song_source_route.dart';

/// 曲目标签（原曲 / VIP / SQ / Hi-Res）——参考网易云在歌名旁挂的小标。
///
/// 协议侧只传机器可读的 key（`original` / `vip` / `sq` / `hires` / `exclusive`），
/// 文案与配色都在这一层决定，插件不需要关心中文与主题色。
class SongTags extends StatelessWidget {
  const SongTags({super.key, required this.song, this.max = 3});

  final Song song;
  final int max;

  static const Map<String, String> _labels = <String, String>{
    'original': '原曲',
    'vip': 'VIP',
    'sq': 'SQ',
    'hires': 'Hi-Res',
    'exclusive': '独家',
    'paid': '付费',
    'cover': '翻唱',
  };

  /// 标签 → 语义色（都走 MD3 tonal 容器，跟莫奈取色联动）。
  Color _bg(ColorScheme scheme, String key) => switch (key) {
        'vip' || 'paid' => scheme.secondaryContainer,
        'original' => scheme.tertiaryContainer,
        'exclusive' => scheme.primaryContainer,
        _ => scheme.surfaceContainerHighest,
      };

  Color _fg(ColorScheme scheme, String key) => switch (key) {
        'vip' || 'paid' => scheme.onSecondaryContainer,
        'original' => scheme.onTertiaryContainer,
        'exclusive' => scheme.onPrimaryContainer,
        _ => scheme.onSurfaceVariant,
      };

  bool get isEmpty => song.tags.isEmpty;

  @override
  Widget build(BuildContext context) {
    if (song.tags.isEmpty) return const SizedBox.shrink();
    final scheme = Theme.of(context).colorScheme;
    final items = song.tags.take(max).toList(growable: false);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final key in items)
          if (_labels[key] != null)
            Padding(
              padding: const EdgeInsets.only(left: 6),
              child: _CompactTagChip(
                label: _labels[key]!,
                backgroundColor: _bg(scheme, key),
                foregroundColor: _fg(scheme, key),
                fontWeight: FontWeight.w700,
              ),
            ),
      ],
    );
  }
}

/// 歌名旁的小「MV」徽标：只在 `mv.detail` 确认能取到 mp4 直链后展示，
/// 点击直接打开该曲 MV。仅带 `mvid` 但无播放源的歌曲不会出现徽标。
class MvBadge extends StatefulWidget {
  const MvBadge({super.key, required this.song});

  final Song song;

  @override
  State<MvBadge> createState() => _MvBadgeState();
}

class _MvBadgeState extends State<MvBadge> {
  MusicSource? _source;
  String? _probeKey;

  MusicSource? _readSource() {
    return resolveSongSourceOrNull(context, widget.song, action: 'MV');
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _source = _readSource();
    _ensureProbe();
  }

  @override
  void didUpdateWidget(covariant MvBadge oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.song.mvId != widget.song.mvId ||
        oldWidget.song.sourceId != widget.song.sourceId ||
        oldWidget.song.id != widget.song.id) {
      _probeKey = null;
      _source = _readSource();
      _ensureProbe();
    }
  }

  void _ensureProbe() {
    final source = _source;
    final mvId = widget.song.mvId;
    if (source == null || source.id.isEmpty || mvId <= 0) return;
    final key = '${source.id}#$mvId';
    if (_probeKey == key) return;
    _probeKey = key;
    unawaited(MvAvailability.instance.ensure(source, mvId));
  }

  @override
  Widget build(BuildContext context) {
    final source = _source;
    final mvId = widget.song.mvId;
    if (source == null || mvId <= 0) return const SizedBox.shrink();
    return AnimatedBuilder(
      animation: MvAvailability.instance,
      builder: (context, _) {
        if (!MvAvailability.instance.isPlayable(source.id, mvId)) {
          return const SizedBox.shrink();
        }
        final scheme = Theme.of(context).colorScheme;
        return Padding(
          key: ValueKey('mv-badge-$mvId'),
          padding: const EdgeInsets.only(left: 6),
          child: Tooltip(
            message: '观看 MV',
            child: _CompactTagChip(
              label: 'MV',
              backgroundColor: scheme.primaryContainer,
              foregroundColor: scheme.onPrimaryContainer,
              fontWeight: FontWeight.w800,
              onPressed: () => playSongMv(context, widget.song),
            ),
          ),
        );
      },
    );
  }
}

/// 行内 16dp 薄标签：官方 [Chip] / [ActionChip] + [ChipTheme]。
///
/// RawChip 始终按基准高度 32dp 计算内容区，`VisualDensity(vertical: -4)` 只把
/// 内容再上移 8dp，因此 16dp 高的标签内容在 32dp 内容区里会落在中心偏下 4dp
/// 的位置。这里保留官方 Chip 的绘制、水波纹与 Semantics，把 label 容器底部
/// 预留 8dp：同一次 layout 中 RawChip 会把 24dp 高的 label 容器顶端对齐到内容区
/// 顶部，底部 8dp 只负责抵消上述排版偏移，真正的 16dp 行内文字仍在胶囊正中。类
/// 似补偿跟随 RawChip 的 density 公式计算，不使用固定视觉偏移的
/// [Transform.translate]，也不裁剪或放大文字。
class _CompactTagChip extends StatelessWidget {
  const _CompactTagChip({
    required this.label,
    required this.backgroundColor,
    required this.foregroundColor,
    required this.fontWeight,
    this.onPressed,
  });

  final String label;
  final Color backgroundColor;
  final Color foregroundColor;
  final FontWeight fontWeight;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final labelWidget = Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: SizedBox(
        height: 16,
        child: Center(
          widthFactor: 1,
          child: Text(
            label,
            maxLines: 1,
            textAlign: TextAlign.center,
            textHeightBehavior: const TextHeightBehavior(
              leadingDistribution: TextLeadingDistribution.even,
            ),
          ),
        ),
      ),
    );
    final theme = ChipTheme.of(context).copyWith(
      backgroundColor: backgroundColor,
      selectedColor: backgroundColor,
      disabledColor: backgroundColor,
      surfaceTintColor: Colors.transparent,
      side: BorderSide.none,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(4)),
      padding: EdgeInsets.zero,
      labelPadding: const EdgeInsets.symmetric(horizontal: 5),
      labelStyle: TextStyle(
        fontSize: 9.5,
        height: 1.0,
        fontWeight: fontWeight,
        letterSpacing: 0.2,
        color: foregroundColor,
      ),
    );
    return ChipTheme(
      data: theme,
      child: SizedBox(
        height: 16,
        child: onPressed == null
            ? Chip(
                label: labelWidget,
                backgroundColor: backgroundColor,
                side: BorderSide.none,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(4),
                ),
                padding: EdgeInsets.zero,
                labelPadding: const EdgeInsets.symmetric(horizontal: 5),
                visualDensity:
                    const VisualDensity(horizontal: -4, vertical: -4),
                materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
              )
            : ActionChip(
                label: labelWidget,
                onPressed: onPressed,
                backgroundColor: backgroundColor,
                side: BorderSide.none,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(4),
                ),
                padding: EdgeInsets.zero,
                labelPadding: const EdgeInsets.symmetric(horizontal: 5),
                visualDensity:
                    const VisualDensity(horizontal: -4, vertical: -4),
                materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                clipBehavior: Clip.antiAlias,
              ),
      ),
    );
  }
}

/// 歌名 + 标签的一行式标题：列表、播放页共用，避免每处再拼一遍。
///
/// 标签排在歌名**后面**并与歌名垂直居中对齐；歌名过长时先省略歌名，标签始终可读。
class SongTitle extends StatelessWidget {
  const SongTitle({
    super.key,
    required this.song,
    this.style,
    this.maxLines = 1,
    this.textAlign = TextAlign.start,
  });

  final Song song;
  final TextStyle? style;
  final int maxLines;
  final TextAlign textAlign;

  @override
  Widget build(BuildContext context) {
    final name = Text(
      song.name,
      maxLines: maxLines,
      overflow: TextOverflow.ellipsis,
      textAlign: textAlign,
      style: style,
    );
    if (song.tags.isEmpty && song.mvId <= 0) return name;
    return Row(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        Flexible(child: name),
        SongTags(song: song),
        if (song.mvId > 0) MvBadge(song: song),
      ],
    );
  }
}
