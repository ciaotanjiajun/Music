import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../framework/plugin/plugin_host.dart';
import '../framework/plugin/plugin_manifest.dart';
import '../framework/source/music_source.dart';
import '../library/library_service.dart';
import '../library/local_match_service.dart';
import '../library/local_track.dart';
import '../library/lyric_file.dart';
import '../services/cross_source_service.dart';
import '../state/lyric_controller.dart';
import 'adaptive.dart';
import 'source_image.dart';
import 'touch_feedback.dart';

List<MusicSource> _enabledOnlineSources() {
  final out = <MusicSource>[];
  final seen = <String>{};
  for (final e in PluginHost.instance.entries) {
    if (!e.enabled || e.state != PluginState.ready) continue;
    final s = e.source;
    if (s == null || !s.supports('search.tracks')) continue;
    if (seen.add(s.id)) out.add(s);
  }
  return out;
}

/// 打开本地歌曲「匹配歌词与封面」面板。
Future<void> showLocalMatchSheet(
  BuildContext context,
  LocalTrack track, {
  List<MusicSource>? sources,
  LocalMatchService service = const LocalMatchService(),
}) {
  final resolved = sources ?? _enabledOnlineSources();
  return showAdaptiveSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    showDragHandle: true,
    desktopMaxWidth: 560,
    builder: (_) => LocalMatchSheet(
      track: track,
      sources: resolved,
      service: service,
    ),
  );
}

class LocalMatchSheet extends StatefulWidget {
  const LocalMatchSheet({
    super.key,
    required this.track,
    required this.sources,
    this.service = const LocalMatchService(),
  });

  final LocalTrack track;
  final List<MusicSource> sources;
  final LocalMatchService service;

  @override
  State<LocalMatchSheet> createState() => _LocalMatchSheetState();
}

class _LocalMatchSheetState extends State<LocalMatchSheet> {
  MusicSource? _source;
  List<CrossSourceCandidate> _candidates = const [];
  bool _loading = false;
  bool _busy = false;
  String? _error;
  String? _appliedSummary;
  int _generation = 0;

  @override
  void dispose() {
    _generation++;
    super.dispose();
  }

  Future<void> _selectSource(MusicSource source) async {
    if (_busy) return;
    setState(() {
      _source = source;
      _candidates = const [];
      _error = null;
      _appliedSummary = null;
    });
    await _search();
  }

  Future<void> _search() async {
    final source = _source;
    if (source == null) return;
    final generation = ++_generation;
    setState(() {
      _loading = true;
      _error = null;
      _candidates = const [];
    });
    try {
      final result = await widget.service.search(source, widget.track);
      if (!mounted || generation != _generation) return;
      setState(() {
        _loading = false;
        _candidates = result;
      });
    } catch (_) {
      if (!mounted || generation != _generation) return;
      setState(() {
        _loading = false;
        _error = '搜索失败，请检查网络后重试';
      });
    }
  }

  Future<void> _confirmApply(CrossSourceCandidate candidate) async {
    if (_busy) return;
    final lyricCtl = context.read<LyricController>();
    final song = widget.track.toSong();
    final hasLyric = lyricCtl.lyricFileFor(song).isNotEmpty;
    final hasCover = LibraryService.instance.hasCoverBinding(widget.track.path);
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('确认应用匹配结果'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '将应用：${candidate.song.name} | ${candidate.song.artistText}\n来自：${candidate.sourceName}',
            ),
            const SizedBox(height: 8),
            const Text('歌词通过 lyric.get 保存到应用数据并绑定；封面下载到宿主封面缓存；不修改原音频文件。'),
            if (hasLyric) ...[
              const SizedBox(height: 8),
              const Text('已有自定义歌词绑定，确认后将被覆盖。'),
            ],
            if (hasCover) ...[
              const SizedBox(height: 8),
              const Text('已有封面绑定，确认后将被覆盖。'),
            ],
          ],
        ),
        actions: [
          TextButton(
            onPressed: TouchFeedback.onTap(() => Navigator.of(ctx).pop(false)),
            child: const Text('取消'),
          ),
          FilledButton(
            key: const ValueKey('local-match-confirm'),
            onPressed: TouchFeedback.onTap(() => Navigator.of(ctx).pop(true)),
            child: const Text('确认应用'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    final source = _source;
    if (source == null) return;
    setState(() => _busy = true);
    try {
      final result = await widget.service.apply(
        track: widget.track,
        source: source,
        candidate: candidate.song,
        saveLyric: (lrc) async {
          final path = await LocalMatchService.saveLyricFile(
            widget.track.path,
            lrc,
            lyricsDir: LibraryService.instance.lyricsDir,
          );
          final issue = await lyricCtl.setLyricFileFor(song, path);
          if (issue != LyricFileIssue.none) {
            throw StateError(lyricFileIssueMessage(issue));
          }
          return path;
        },
        saveCover: (bytes, mime) => LibraryService.instance.setMatchedCover(
          widget.track.path,
          bytes,
          mime,
        ),
      );
      if (!mounted) return;
      setState(() {
        _busy = false;
        _appliedSummary = result.summary;
      });
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        SnackBar(content: Text(result.summary)),
      );
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _appliedSummary = '应用匹配失败，已保留原有歌词与封面';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final maxHeight =
        (MediaQuery.sizeOf(context).height * 0.78).clamp(320.0, 660.0);
    return SafeArea(
      child: SizedBox(
        height: maxHeight,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 4, 20, 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(Icons.travel_explore_rounded,
                          size: 20, color: scheme.primary),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text('匹配歌词与封面',
                            style: Theme.of(context).textTheme.titleMedium),
                      ),
                      IconButton(
                        tooltip: '关闭',
                        icon: const Icon(Icons.close_rounded, size: 20),
                        onPressed: () => Navigator.of(context).maybePop(),
                      ),
                    ],
                  ),
                  Text(
                    '${widget.track.title} | ${widget.track.artistText}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                        fontSize: 12.5, color: scheme.onSurfaceVariant),
                  ),
                  const SizedBox(height: 8),
                  if (widget.sources.isEmpty)
                    Text('没有已启用的在线音源',
                        style: TextStyle(
                            fontSize: 12.5, color: scheme.onSurfaceVariant))
                  else
                    Wrap(
                      spacing: 8,
                      runSpacing: 4,
                      children: [
                        for (final s in widget.sources)
                          ChoiceChip(
                            key: ValueKey('local-match-source-${s.id}'),
                            label: Text(s.displayName),
                            selected: _source?.id == s.id,
                            onSelected: _busy || _loading
                                ? null
                                : (_) => _selectSource(s),
                          ),
                      ],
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
    if (_source == null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(
            '先选择一个已启用的在线音源，再搜索候选；不会自动选中第一条结果。',
            textAlign: TextAlign.center,
            style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 12.5),
          ),
        ),
      );
    }
    if (_loading) {
      return const Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            CircularProgressIndicator(strokeWidth: 2.4),
            SizedBox(height: 12),
            Text('正在搜索匹配候选…'),
          ],
        ),
      );
    }
    if (_error != null) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(_error!),
            TextButton.icon(
              onPressed: _search,
              icon: const Icon(Icons.refresh_rounded, size: 18),
              label: const Text('重试'),
            ),
          ],
        ),
      );
    }
    if (_candidates.isEmpty) {
      return const Center(
        child: Padding(
          padding: EdgeInsets.all(24),
          child: Text('这个音源没有找到匹配候选'),
        ),
      );
    }
    return Column(
      children: [
        if (_appliedSummary != null)
          Container(
            width: double.infinity,
            margin: const EdgeInsets.fromLTRB(16, 8, 16, 0),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            decoration: BoxDecoration(
              color: scheme.secondaryContainer,
              borderRadius: BorderRadius.circular(12),
            ),
            child: Text(
              _appliedSummary!,
              style:
                  TextStyle(fontSize: 12, color: scheme.onSecondaryContainer),
            ),
          ),
        Expanded(
          child: ListView.separated(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 16),
            itemCount: _candidates.length,
            separatorBuilder: (_, __) => const Divider(height: 1, indent: 12),
            itemBuilder: (_, i) {
              final c = _candidates[i];
              final song = c.song;
              final duration = _fmt(song.durationMs);
              final meta = [
                if (song.album.trim().isNotEmpty) song.album.trim(),
                if (duration.isNotEmpty) duration,
              ].join(' | ');
              return ListTile(
                key: ValueKey('local-match-candidate-${c.sourceId}-${song.id}'),
                contentPadding:
                    const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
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
                title: Text(song.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                        fontWeight: FontWeight.w600, fontSize: 14)),
                subtitle: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const SizedBox(height: 2),
                    Text(song.artistText,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                            fontSize: 12.5, color: scheme.onSurfaceVariant)),
                    if (meta.isNotEmpty) ...[
                      const SizedBox(height: 2),
                      Text(meta,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                              fontSize: 11.5, color: scheme.onSurfaceVariant)),
                    ],
                  ],
                ),
                trailing: _busy
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2))
                    : Icon(Icons.chevron_right_rounded,
                        color: scheme.onSurfaceVariant),
                onTap:
                    _busy ? null : TouchFeedback.onTap(() => _confirmApply(c)),
              );
            },
          ),
        ),
      ],
    );
  }
}

String _fmt(int ms) {
  if (ms <= 0) return '';
  final total = (ms / 1000).round();
  return '${total ~/ 60}:${(total % 60).toString().padLeft(2, '0')}';
}
