import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../framework/plugin/plugin_host.dart';
import '../framework/plugin/plugin_manifest.dart';
import '../framework/source/music_source.dart';
import '../models/models.dart';
import '../services/cross_source_service.dart';
import '../state/player_controller.dart';
import 'adaptive.dart';
import 'source_image.dart';
import 'touch_feedback.dart';

/// 当前已启用且运行正常、支持曲目搜索的其他插件（排除原歌曲 sourceId）。
List<MusicSource> crossSourceSourcesForSong(Song song) {
  final excluded = song.sourceId.trim();
  final out = <MusicSource>[];
  final seen = <String>{};
  for (final entry in PluginHost.instance.entries) {
    if (!entry.enabled || entry.state != PluginState.ready) continue;
    final source = entry.source;
    if (source == null || !source.supports('search.tracks')) continue;
    if (source.id == excluded) continue;
    if (!seen.add(source.id)) continue;
    out.add(source);
  }
  return out;
}

/// 打开「在其他音源查找」候选面板。
///
/// 搜索本身不会切换或播放任何歌曲；只有用户点击候选后才调用
/// [PlayerController.playCrossSourceCandidate]。
Future<void> showCrossSourceSheet(
  BuildContext context,
  Song song, {
  List<MusicSource>? sources,
  CrossSourceSearchService service = const CrossSourceSearchService(),
}) {
  final resolved = sources ?? crossSourceSourcesForSong(song);
  return showAdaptiveSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    showDragHandle: true,
    desktopMaxWidth: 540,
    builder: (_) => CrossSourceSheet(
      original: song,
      sources: resolved,
      service: service,
    ),
  );
}

class CrossSourceSheet extends StatefulWidget {
  const CrossSourceSheet({
    super.key,
    required this.original,
    required this.sources,
    this.service = const CrossSourceSearchService(),
  });

  final Song original;
  final List<MusicSource> sources;
  final CrossSourceSearchService service;

  @override
  State<CrossSourceSheet> createState() => _CrossSourceSheetState();
}

class _CrossSourceSheetState extends State<CrossSourceSheet> {
  CrossSourceSearchResult? _result;
  bool _loading = true;
  int _generation = 0;

  @override
  void initState() {
    super.initState();
    _runSearch();
  }

  @override
  void dispose() {
    _generation++;
    super.dispose();
  }

  Future<void> _runSearch() async {
    final generation = ++_generation;
    setState(() {
      _loading = true;
      _result = null;
    });
    final result = await widget.service.search(
      original: widget.original,
      sources: widget.sources,
    );
    if (!mounted || generation != _generation) return;
    setState(() {
      _loading = false;
      _result = result;
    });
  }

  void _choose(CrossSourceCandidate candidate) {
    final player = context.read<PlayerController>();
    final messenger = ScaffoldMessenger.maybeOf(context);
    Navigator.of(context).pop();
    messenger?.showSnackBar(
      SnackBar(
        content:
            Text('正在播放其他音源候选：${candidate.sourceName} | ${candidate.song.name}'),
        action: SnackBarAction(
          label: '返回原歌曲',
          onPressed: () {
            player.returnFromCrossSource();
          },
        ),
      ),
    );
    player.playCrossSourceCandidate(candidate.song);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final maxHeight =
        (MediaQuery.sizeOf(context).height * 0.72).clamp(300.0, 620.0);
    final original = widget.original;
    return SafeArea(
      child: SizedBox(
        height: maxHeight,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 4, 20, 10),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(Icons.travel_explore_rounded,
                          size: 20, color: scheme.primary),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text('在其他音源查找', style: text.titleMedium),
                      ),
                      IconButton(
                        tooltip: '关闭',
                        icon: const Icon(Icons.close_rounded, size: 20),
                        onPressed: () => Navigator.of(context).maybePop(),
                      ),
                    ],
                  ),
                  Text(
                    '原歌曲：${original.name} | ${original.artistText}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                        fontSize: 12.5, color: scheme.onSurfaceVariant),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    '选择一个候选后换源播放；原队列顺序保持不变，可随时返回原歌曲。',
                    style:
                        TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
                  ),
                ],
              ),
            ),
            const Divider(height: 1),
            Expanded(child: _buildBody(scheme)),
          ],
        ),
      ),
    );
  }

  Widget _buildBody(ColorScheme scheme) {
    if (_loading) {
      return const Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            CircularProgressIndicator(strokeWidth: 2.4),
            SizedBox(height: 12),
            Text('正在其他音源查找…'),
          ],
        ),
      );
    }
    final result = _result!;
    if (result.noOtherSource) {
      return const _CrossSourceMessage(
        icon: Icons.inbox_outlined,
        text: '没有可用的其他音源',
      );
    }
    if (result.allFailed) {
      return _CrossSourceMessage(
        icon: Icons.cloud_off_rounded,
        text: '其他音源搜索失败，请检查网络后重试',
        action: TextButton.icon(
          onPressed: _runSearch,
          icon: const Icon(Icons.refresh_rounded, size: 18),
          label: const Text('重试'),
        ),
      );
    }
    if (result.empty) {
      return _CrossSourceMessage(
        icon: Icons.search_off_rounded,
        text: '其他音源没有找到可播放版本',
        extra: result.failedSources > 0 ? '部分音源搜索失败，可稍后重试' : null,
        action: TextButton.icon(
          onPressed: _runSearch,
          icon: const Icon(Icons.refresh_rounded, size: 18),
          label: const Text('重试'),
        ),
      );
    }
    return ListView.separated(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 16),
      itemCount: result.candidates.length + (result.failedSources > 0 ? 1 : 0),
      separatorBuilder: (_, __) => const Divider(height: 1, indent: 12),
      itemBuilder: (context, i) {
        if (i == result.candidates.length) {
          return Padding(
            padding: const EdgeInsets.fromLTRB(8, 10, 8, 0),
            child: Text(
              '部分音源搜索失败，以上为已成功返回的候选',
              style: TextStyle(fontSize: 11.5, color: scheme.onSurfaceVariant),
            ),
          );
        }
        final c = result.candidates[i];
        return _CandidateTile(candidate: c, onTap: () => _choose(c));
      },
    );
  }
}

class _CrossSourceMessage extends StatelessWidget {
  const _CrossSourceMessage({
    required this.icon,
    required this.text,
    this.extra,
    this.action,
  });

  final IconData icon;
  final String text;
  final String? extra;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 40, color: scheme.onSurfaceVariant),
            const SizedBox(height: 12),
            Text(text, textAlign: TextAlign.center),
            if (extra != null) ...[
              const SizedBox(height: 6),
              Text(
                extra!,
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
              ),
            ],
            if (action != null) ...[
              const SizedBox(height: 8),
              action!,
            ],
          ],
        ),
      ),
    );
  }
}

class _CandidateTile extends StatelessWidget {
  const _CandidateTile({required this.candidate, required this.onTap});

  final CrossSourceCandidate candidate;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final song = candidate.song;
    final duration = _fmtDuration(song.durationMs);
    final meta = [
      if (song.album.trim().isNotEmpty) song.album.trim(),
      if (duration.isNotEmpty) duration,
    ].join(' | ');
    return ListTile(
      key: ValueKey('cross-source-candidate-${candidate.sourceId}-${song.id}'),
      contentPadding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      leading: ClipRRect(
        borderRadius: BorderRadius.circular(10),
        child: sourceImage(
          song.coverUrl,
          width: 48,
          height: 48,
          fit: BoxFit.cover,
          errorBuilder: (_, __, ___) => Container(
            width: 48,
            height: 48,
            color: scheme.surfaceContainerHighest,
            child: Icon(Icons.album_rounded,
                size: 22, color: scheme.onSurfaceVariant),
          ),
        ),
      ),
      title: Text(
        song.name,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 14),
      ),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const SizedBox(height: 2),
          Text(
            song.artistText,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 12.5, color: scheme.onSurfaceVariant),
          ),
          if (meta.isNotEmpty) ...[
            const SizedBox(height: 2),
            Text(
              meta,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 11.5, color: scheme.onSurfaceVariant),
            ),
          ],
          const SizedBox(height: 5),
          Wrap(
            spacing: 6,
            runSpacing: 4,
            children: [
              _TagChip(
                label: candidate.sourceName,
                foreground: scheme.onPrimaryContainer,
                background: scheme.primaryContainer,
                bold: true,
              ),
              for (final tag in candidate.tags)
                _TagChip(
                  label: tag,
                  foreground: scheme.onSecondaryContainer,
                  background: scheme.secondaryContainer,
                ),
            ],
          ),
        ],
      ),
      trailing: Icon(Icons.play_arrow_rounded, color: scheme.primary),
      onTap: TouchFeedback.onTap(onTap),
    );
  }
}

class _TagChip extends StatelessWidget {
  const _TagChip({
    required this.label,
    required this.foreground,
    required this.background,
    this.bold = false,
  });

  final String label;
  final Color foreground;
  final Color background;
  final bool bold;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(999),
      ),
      child: Text(
        label,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          fontSize: 10.5,
          fontWeight: bold ? FontWeight.w700 : FontWeight.w500,
          color: foreground,
        ),
      ),
    );
  }
}

String _fmtDuration(int ms) {
  if (ms <= 0) return '';
  final total = (ms / 1000).round();
  final m = total ~/ 60;
  final s = (total % 60).toString().padLeft(2, '0');
  return '$m:$s';
}
