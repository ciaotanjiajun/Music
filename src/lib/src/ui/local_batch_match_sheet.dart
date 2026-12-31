import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../framework/source/music_source.dart';
import '../library/library_service.dart';
import '../library/local_batch_match_service.dart';
import '../library/local_match_service.dart';
import '../library/local_match_sources.dart';
import '../library/local_track.dart';
import '../library/lyric_file.dart';
import '../state/lyric_controller.dart';
import 'adaptive.dart';
import 'touch_feedback.dart';

Future<void> showLocalBatchMatchSheet(
  BuildContext context,
  List<LocalTrack> tracks, {
  List<MusicSource>? sources,
  LocalBatchMatchService service = const LocalBatchMatchService(),
}) {
  final resolved = sources ?? enabledOnlineSearchSources();
  return showAdaptiveSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    showDragHandle: true,
    desktopMaxWidth: 640,
    builder: (_) => LocalBatchMatchSheet(
      tracks: tracks,
      sources: resolved,
      service: service,
    ),
  );
}

/// 本地曲库工具栏入口：先选择若干歌曲，或一键选择「全部未匹配歌曲」。
Future<List<LocalTrack>?> showLocalBatchMatchPicker(
  BuildContext context,
  List<LocalTrack> tracks,
) {
  return showAdaptiveSheet<List<LocalTrack>>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    showDragHandle: true,
    desktopMaxWidth: 560,
    builder: (_) => _BatchMatchPickerSheet(tracks: tracks),
  );
}

class LocalBatchMatchSheet extends StatefulWidget {
  const LocalBatchMatchSheet({
    super.key,
    required this.tracks,
    required this.sources,
    this.service = const LocalBatchMatchService(),
    this.hasLyricOverride,
    this.hasCoverOverride,
    this.onRefreshOverride,
    this.fetchCoverBytes,
  });

  final List<LocalTrack> tracks;
  final List<MusicSource> sources;
  final LocalBatchMatchService service;
  final bool Function(LocalTrack track)? hasLyricOverride;
  final bool Function(LocalTrack track)? hasCoverOverride;
  final Future<void> Function()? onRefreshOverride;
  final Future<List<int>?> Function(String url)? fetchCoverBytes;

  @override
  State<LocalBatchMatchSheet> createState() => _LocalBatchMatchSheetState();
}

class _LocalBatchMatchSheetState extends State<LocalBatchMatchSheet> {
  bool _loading = true;
  bool _overwrite = false;
  bool _running = false;
  bool _cancelling = false;
  List<BatchMatchPlanItem> _plan = const [];
  BatchMatchRunResult? _result;
  BatchMatchCancellationToken? _token;
  int _generation = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _loadPreview());
  }

  bool _hasLyric(LocalTrack track) {
    final override = widget.hasLyricOverride;
    if (override != null) return override(track);
    return context.read<LyricController>().lyricFileFor(track.toSong()).isNotEmpty;
  }

  bool _hasCover(LocalTrack track) {
    final override = widget.hasCoverOverride;
    if (override != null) return override(track);
    return LibraryService.instance.hasCoverBinding(track.path) ||
        track.coverPath.trim().isNotEmpty;
  }

  Future<void> _loadPreview() async {
    final generation = ++_generation;
    if (mounted) {
      setState(() {
        _loading = true;
        _result = null;
      });
    }
    try {
      final plan = await widget.service.preview(
        tracks: widget.tracks,
        sources: widget.sources,
        hasLyric: _hasLyric,
        hasCover: _hasCover,
        overwriteExisting: _overwrite,
      );
      if (!mounted || generation != _generation) return;
      setState(() {
        _loading = false;
        _plan = plan;
      });
    } catch (_) {
      if (!mounted || generation != _generation) return;
      setState(() {
        _loading = false;
        _plan = [
          for (final t in widget.tracks)
            BatchMatchPlanItem(
              track: t,
              status: BatchMatchPlanStatus.skipped,
              needsLyric: false,
              needsCover: false,
              reason: '预览失败，请稍后重试',
            ),
        ];
      });
    }
  }

  void _setOverwrite(bool value) {
    if (_running || _overwrite == value) return;
    setState(() => _overwrite = value);
    unawaited(_loadPreview());
  }

  Future<void> _confirmAndStart() async {
    if (_running || _loading) return;
    final ready = _plan.where((e) => e.isReady).length;
    if (ready == 0) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('确认批量匹配'),
        content: Text(
          _overwrite
              ? '将处理 $ready 首歌曲并覆盖已有歌词与封面，不修改原音频文件。'
              : '将处理 $ready 首歌曲，只补齐缺失的歌词或封面，不修改原音频文件。',
        ),
        actions: [
          TextButton(
            onPressed: TouchFeedback.onTap(() => Navigator.of(ctx).pop(false)),
            child: const Text('取消'),
          ),
          FilledButton(
            key: const ValueKey('local-batch-confirm'),
            onPressed: TouchFeedback.onTap(() => Navigator.of(ctx).pop(true)),
            child: const Text('开始匹配'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    final lyricCtl = context.read<LyricController>();
    final token = BatchMatchCancellationToken();
    setState(() {
      _running = true;
      _cancelling = false;
      _token = token;
      _result = null;
    });
    final result = await widget.service.execute(
      plan: _plan,
      cancel: token,
      fetchCoverBytes: widget.fetchCoverBytes,
      saveLyric: (track, lrc) async {
        final path = await LocalMatchService.saveLyricFile(
          track.path,
          lrc,
          lyricsDir: LibraryService.instance.lyricsDir,
        );
        final issue = await lyricCtl.setLyricFileFor(track.toSong(), path);
        if (issue != LyricFileIssue.none) {
          throw StateError(lyricFileIssueMessage(issue));
        }
        return path;
      },
      saveCover: (track, bytes, mime) => LibraryService.instance
          .setMatchedCover(track.path, bytes, mime),
      onRefresh: widget.onRefreshOverride ??
          LibraryService.instance.refreshAfterBatchMatch,
    );
    if (!mounted) return;
    setState(() {
      _running = false;
      _cancelling = false;
      _result = result;
    });
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
      SnackBar(content: Text(result.summary)),
    );
  }

  void _cancelRun() {
    if (!_running) return;
    _token?.cancel();
    setState(() => _cancelling = true);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final ready = _plan.where((e) => e.isReady).length;
    final maxHeight =
        (MediaQuery.sizeOf(context).height * 0.84).clamp(340.0, 720.0);
    return SafeArea(
      child: SizedBox(
        height: maxHeight,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 4, 12, 8),
              child: Row(
                children: [
                  Icon(Icons.travel_explore_rounded,
                      size: 20, color: scheme.primary),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('批量匹配歌词与封面',
                            style: Theme.of(context).textTheme.titleMedium),
                        const SizedBox(height: 2),
                        Text(
                          '共 ${widget.tracks.length} 首 | 可匹配 $ready 首 | 音源 ${widget.sources.length} 个',
                          style: TextStyle(
                              fontSize: 12, color: scheme.onSurfaceVariant),
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    tooltip: '关闭',
                    icon: const Icon(Icons.close_rounded, size: 20),
                    onPressed: _running
                        ? null
                        : () => Navigator.of(context).maybePop(),
                  ),
                ],
              ),
            ),
            const Divider(height: 1),
            SwitchListTile(
              key: const ValueKey('local-batch-overwrite'),
              dense: true,
              value: _overwrite,
              onChanged: _running || _loading ? null : _setOverwrite,
              title: const Text('覆盖已有歌词与封面'),
              subtitle: const Text('默认关闭，只补齐缺失项'),
            ),
            if (_overwrite)
              Container(
                key: const ValueKey('local-batch-overwrite-warning'),
                margin: const EdgeInsets.fromLTRB(16, 0, 16, 6),
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                decoration: BoxDecoration(
                  color: scheme.errorContainer,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Text(
                  '打开后将覆盖已有歌词与封面，确认前不会写入任何内容。',
                  style: TextStyle(
                      fontSize: 12.5, color: scheme.onErrorContainer),
                ),
              ),
            Expanded(child: _buildBody(scheme)),
            const Divider(height: 1),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
              child: _running
                  ? Row(
                      children: [
                        const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            _cancelling ? '正在取消，等待进行中的请求结束…' : '正在逐首匹配，最多同时处理两首…',
                            style: TextStyle(
                                fontSize: 12.5,
                                color: scheme.onSurfaceVariant),
                          ),
                        ),
                        OutlinedButton(
                          key: const ValueKey('local-batch-cancel'),
                          onPressed: _cancelling ? null : _cancelRun,
                          child: const Text('取消'),
                        ),
                      ],
                    )
                  : Row(
                      children: [
                        if (_result != null)
                          Expanded(
                            child: Text(
                              _result!.summary,
                              key: const ValueKey('local-batch-summary'),
                              style: const TextStyle(
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w600),
                            ),
                          )
                        else
                          Expanded(
                            child: Text(
                              ready == 0
                                  ? '没有可匹配的歌曲'
                                  : '确认后开始批量应用，不修改原音频文件',
                              style: TextStyle(
                                  fontSize: 12.5,
                                  color: scheme.onSurfaceVariant),
                            ),
                          ),
                        const SizedBox(width: 10),
                        if (_result != null)
                          FilledButton(
                            onPressed: () => Navigator.of(context).maybePop(),
                            child: const Text('完成'),
                          )
                        else
                          FilledButton(
                            key: const ValueKey('local-batch-start'),
                            onPressed: _loading || ready == 0
                                ? null
                                : TouchFeedback.onTap(_confirmAndStart),
                            child: const Text('开始匹配'),
                          ),
                      ],
                    ),
            ),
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
            Text('正在查询候选并生成预览…'),
          ],
        ),
      );
    }
    final result = _result;
    if (result != null) {
      return ListView.separated(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
        itemCount: result.outcomes.length,
        separatorBuilder: (_, __) => const Divider(height: 1),
        itemBuilder: (context, i) {
          final o = result.outcomes[i];
          final color = switch (o.status) {
            BatchMatchOutcomeStatus.success => scheme.primary,
            BatchMatchOutcomeStatus.skipped => scheme.onSurfaceVariant,
            BatchMatchOutcomeStatus.failed => scheme.error,
          };
          return ListTile(
            dense: true,
            contentPadding: const EdgeInsets.symmetric(horizontal: 2),
            title: Text('${o.track.title} | ${o.track.artistText}',
                maxLines: 1, overflow: TextOverflow.ellipsis),
            subtitle: Text(
              [
                o.statusLabel,
                if (o.candidateTitle.isNotEmpty)
                  '${o.candidateTitle} | ${o.candidateArtist}',
                if (o.sourceName.isNotEmpty) o.sourceName,
                if (o.reason.isNotEmpty) o.reason,
              ].join(' · '),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
            trailing: Text(o.statusLabel,
                style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w700,
                    color: color)),
          );
        },
      );
    }
    if (_plan.isEmpty) {
      return const Center(child: Text('没有需要处理的歌曲'));
    }
    return ListView.separated(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
      itemCount: _plan.length,
      separatorBuilder: (_, __) => const Divider(height: 1),
      itemBuilder: (context, i) {
        final item = _plan[i];
        final ready = item.isReady;
        return ListTile(
          key: ValueKey('batch-plan-$i'),
          dense: true,
          contentPadding: const EdgeInsets.symmetric(horizontal: 2),
          title: Text('${item.track.title} | ${item.track.artistText}',
              maxLines: 1, overflow: TextOverflow.ellipsis),
          subtitle: Text(
            ready
                ? '${item.statusLabel} · ${item.candidateTitle} | ${item.candidateArtist} · ${item.sourceName}'
                : '${item.statusLabel} · ${item.reason}',
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
          trailing: Text(
            item.statusLabel,
            style: TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w700,
                color: ready ? Theme.of(context).colorScheme.primary : scheme.onSurfaceVariant),
          ),
        );
      },
    );
  }
}

class _BatchMatchPickerSheet extends StatefulWidget {
  const _BatchMatchPickerSheet({required this.tracks});

  final List<LocalTrack> tracks;

  @override
  State<_BatchMatchPickerSheet> createState() => _BatchMatchPickerSheetState();
}

class _BatchMatchPickerSheetState extends State<_BatchMatchPickerSheet> {
  final Set<String> _selected = <String>{};

  bool _hasLyric(LocalTrack t) =>
      context.read<LyricController>().lyricFileFor(t.toSong()).isNotEmpty;

  bool _hasCover(LocalTrack t) =>
      LibraryService.instance.hasCoverBinding(t.path) ||
      t.coverPath.trim().isNotEmpty;

  void _selectAllUnmatched() {
    setState(() {
      _selected
        ..clear()
        ..addAll([
          for (final t in widget.tracks)
            if (!_hasLyric(t) || !_hasCover(t)) t.key,
        ]);
    });
  }

  List<LocalTrack> _resolved() => [
        for (final t in widget.tracks)
          if (_selected.contains(t.key)) t,
      ];

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final maxHeight =
        (MediaQuery.sizeOf(context).height * 0.84).clamp(320.0, 700.0);
    return SafeArea(
      child: SizedBox(
        height: maxHeight,
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 4, 12, 8),
              child: Row(
                children: [
                  Expanded(
                    child: Text('选择要批量匹配的歌曲',
                        style: Theme.of(context).textTheme.titleMedium),
                  ),
                  TextButton(
                    key: const ValueKey('local-batch-pick-unmatched'),
                    onPressed: TouchFeedback.onTap(_selectAllUnmatched),
                    child: const Text('全部未匹配歌曲'),
                  ),
                ],
              ),
            ),
            const Divider(height: 1),
            Expanded(
              child: ListView.builder(
                itemCount: widget.tracks.length,
                itemBuilder: (context, i) {
                  final t = widget.tracks[i];
                  final checked = _selected.contains(t.key);
                  return CheckboxListTile(
                    key: ValueKey('local-batch-pick-${t.key}'),
                    dense: true,
                    value: checked,
                    title: Text(t.title,
                        maxLines: 1, overflow: TextOverflow.ellipsis),
                    subtitle: Text(t.artistText,
                        maxLines: 1, overflow: TextOverflow.ellipsis),
                    onChanged: (_) => setState(() {
                      if (!_selected.remove(t.key)) _selected.add(t.key);
                    }),
                  );
                },
              ),
            ),
            const Divider(height: 1),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
              child: Row(
                children: [
                  Expanded(
                    child: Text('已选 ${_selected.length} 首',
                        style: TextStyle(
                            fontSize: 12.5, color: scheme.onSurfaceVariant)),
                  ),
                  FilledButton(
                    key: const ValueKey('local-batch-pick-next'),
                    onPressed: _selected.isEmpty
                        ? null
                        : TouchFeedback.onTap(() =>
                            Navigator.of(context).pop(_resolved())),
                    child: const Text('下一步'),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
