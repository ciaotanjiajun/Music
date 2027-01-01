/// 本地曲库批量匹配歌词与封面服务。
///
/// 预览阶段复用 [LocalMatchService] 与 [CrossSourceSearchService] 的匹配阈值、
/// 评分和排序规则；执行阶段逐首复用 [LocalMatchService.apply]，最多两路并发，
/// 支持取消、单首失败隔离，并在结束时统一触发一次曲库刷新。
library;

import '../framework/source/music_source.dart';
import '../models/models.dart';
import '../services/business_core.dart';
import 'local_match_service.dart';
import 'local_track.dart';

enum BatchMatchPlanStatus { ready, skipped }

class BatchMatchPlanItem {
  const BatchMatchPlanItem({
    required this.track,
    required this.status,
    required this.needsLyric,
    required this.needsCover,
    this.source,
    this.candidate,
    this.sourceName = '',
    this.reason = '',
    this.titleScore = 0,
    this.artistScore = 0,
    this.durationDiffMs = 0,
  });

  final LocalTrack track;
  final BatchMatchPlanStatus status;
  final bool needsLyric;
  final bool needsCover;
  final MusicSource? source;
  final Song? candidate;
  final String sourceName;
  final String reason;
  final double titleScore;
  final double artistScore;
  final int durationDiffMs;

  bool get isReady => status == BatchMatchPlanStatus.ready && source != null;

  String get candidateTitle => candidate?.name.trim() ?? '';

  String get candidateArtist => candidate == null
      ? ''
      : candidate!.artists.map((a) => a.trim()).where((a) => a.isNotEmpty).join(' / ');

  String get statusLabel {
    if (status == BatchMatchPlanStatus.skipped) return '跳过';
    final parts = <String>[
      if (needsLyric) '歌词',
      if (needsCover) '封面',
    ];
    return '待补 ${parts.join('与')}';
  }
}

enum BatchMatchOutcomeStatus { success, skipped, failed }

class BatchMatchOutcome {
  const BatchMatchOutcome({
    required this.track,
    required this.status,
    required this.reason,
    this.sourceName = '',
    this.candidateTitle = '',
    this.candidateArtist = '',
    this.lyricSaved = false,
    this.coverSaved = false,
  });

  final LocalTrack track;
  final BatchMatchOutcomeStatus status;
  final String reason;
  final String sourceName;
  final String candidateTitle;
  final String candidateArtist;
  final bool lyricSaved;
  final bool coverSaved;

  String get statusLabel => switch (status) {
        BatchMatchOutcomeStatus.success => '成功',
        BatchMatchOutcomeStatus.skipped => '跳过',
        BatchMatchOutcomeStatus.failed => '失败',
      };
}

class BatchMatchRunResult {
  const BatchMatchRunResult({
    required this.cancelled,
    required this.outcomes,
    required this.totalReady,
  });

  final bool cancelled;
  final List<BatchMatchOutcome> outcomes;
  final int totalReady;

  int get successCount =>
      outcomes.where((e) => e.status == BatchMatchOutcomeStatus.success).length;
  int get skippedCount =>
      outcomes.where((e) => e.status == BatchMatchOutcomeStatus.skipped).length;
  int get failedCount =>
      outcomes.where((e) => e.status == BatchMatchOutcomeStatus.failed).length;

  String get summary {
    final env = BusinessCore.instance.command('matching', 'summaryParts', {
      'cancelled': cancelled,
      'totalReady': totalReady,
      'processed': outcomes.length,
      'success': successCount,
      'skipped': skippedCount,
      'failed': failedCount,
    });
    final result = env['result'];
    if (result is Map && result['summary'] is String) {
      return result['summary'] as String;
    }
    throw StateError('matching.summaryParts 失败：${env['error']}');
  }
}

class BatchMatchCancellationToken {
  bool _cancelled = false;
  bool get isCancelled => _cancelled;
  void cancel() {
    _cancelled = true;
  }
}

class LocalBatchMatchService {
  const LocalBatchMatchService({
    this.matchService = const LocalMatchService(),
    this.maxConcurrent = 2,
  });

  final LocalMatchService matchService;
  final int maxConcurrent;

  /// 生成预览计划：每首本地歌曲选出全局最靠前候选；无候选、搜索失败或
  /// 没有需要补齐的项目标记为跳过，不强行绑定。
  Future<List<BatchMatchPlanItem>> preview({
    required List<LocalTrack> tracks,
    required List<MusicSource> sources,
    required bool Function(LocalTrack track) hasLyric,
    required bool Function(LocalTrack track) hasCover,
    bool overwriteExisting = false,
    BatchMatchCancellationToken? cancel,
  }) async {
    final result = List<BatchMatchPlanItem?>.filled(tracks.length, null);
    var next = 0;
    final workers = maxConcurrent < 1 ? 1 : maxConcurrent;
    Future<void> worker() async {
      while (true) {
        if (cancel?.isCancelled ?? false) return;
        final i = next++;
        if (i >= tracks.length) return;
        final track = tracks[i];
        final needsLyric = overwriteExisting || !hasLyric(track);
        final needsCover = overwriteExisting || !hasCover(track);
        if (!needsLyric && !needsCover) {
          result[i] = BatchMatchPlanItem(
            track: track,
            status: BatchMatchPlanStatus.skipped,
            needsLyric: false,
            needsCover: false,
            reason: '已有歌词与封面，已跳过',
          );
          continue;
        }
        if (sources.isEmpty) {
          result[i] = BatchMatchPlanItem(
            track: track,
            status: BatchMatchPlanStatus.skipped,
            needsLyric: needsLyric,
            needsCover: needsCover,
            reason: '没有已启用的在线音源',
          );
          continue;
        }
        try {
          final search = await matchService.searchAll(track, sources);
          if (search.candidates.isEmpty) {
            result[i] = BatchMatchPlanItem(
              track: track,
              status: BatchMatchPlanStatus.skipped,
              needsLyric: needsLyric,
              needsCover: needsCover,
              reason: search.allFailed ? '搜索失败' : '无匹配候选',
            );
            continue;
          }
          final top = search.candidates.first;
          MusicSource? source;
          for (final s in sources) {
            if (s.id == top.sourceId) {
              source = s;
              break;
            }
          }
          if (source == null) {
            result[i] = BatchMatchPlanItem(
              track: track,
              status: BatchMatchPlanStatus.skipped,
              needsLyric: needsLyric,
              needsCover: needsCover,
              reason: '候选来源不可用',
            );
            continue;
          }
          result[i] = BatchMatchPlanItem(
            track: track,
            status: BatchMatchPlanStatus.ready,
            needsLyric: needsLyric,
            needsCover: needsCover,
            source: source,
            candidate: top.song,
            sourceName: top.sourceName,
            titleScore: top.titleScore,
            artistScore: top.artistScore,
            durationDiffMs: top.durationDiffMs,
          );
        } catch (_) {
          result[i] = BatchMatchPlanItem(
            track: track,
            status: BatchMatchPlanStatus.skipped,
            needsLyric: needsLyric,
            needsCover: needsCover,
            reason: '搜索失败',
          );
        }
      }
    }

    await Future.wait([for (var i = 0; i < workers; i++) worker()]);
    return [
      for (var i = 0; i < tracks.length; i++)
        result[i] ??
            BatchMatchPlanItem(
              track: tracks[i],
              status: BatchMatchPlanStatus.skipped,
              needsLyric: false,
              needsCover: false,
              reason: cancel?.isCancelled == true ? '已取消' : '未处理',
            ),
    ];
  }

  /// 执行已确认的批量计划。跳过项直接转为跳过结果；就绪项最多两路并发，
  /// 单首失败不影响其他歌曲；结束时无论成功或取消都只调用一次 [onRefresh]。
  Future<BatchMatchRunResult> execute({
    required List<BatchMatchPlanItem> plan,
    required Future<String> Function(LocalTrack track, String lrc) saveLyric,
    required Future<String> Function(
            LocalTrack track, List<int> bytes, String mimeOrUrl)
        saveCover,
    Future<List<int>?> Function(String url)? fetchCoverBytes,
    BatchMatchCancellationToken? cancel,
    Future<void> Function()? onRefresh,
  }) async {
    final outcomes = <int, BatchMatchOutcome>{};
    final readyIndices = <int>[];
    for (var i = 0; i < plan.length; i++) {
      final item = plan[i];
      if (!item.isReady) {
        outcomes[i] = BatchMatchOutcome(
          track: item.track,
          status: BatchMatchOutcomeStatus.skipped,
          reason: item.reason.isEmpty ? '无匹配候选' : item.reason,
          sourceName: item.sourceName,
        );
      } else {
        readyIndices.add(i);
      }
    }
    var nextReady = 0;
    final workers = maxConcurrent < 1 ? 1 : maxConcurrent;
    Future<void> worker() async {
      while (true) {
        final token = cancel;
        if (token?.isCancelled ?? false) return;
        int? slot;
        if (nextReady < readyIndices.length) slot = nextReady++;
        if (slot == null) return;
        final index = readyIndices[slot];
        final item = plan[index];
        outcomes[index] = await _applyOne(
          item: item,
          saveLyric: saveLyric,
          saveCover: saveCover,
          fetchCoverBytes: fetchCoverBytes,
          cancel: cancel,
        );
      }
    }

    try {
      await Future.wait([for (var i = 0; i < workers; i++) worker()]);
    } finally {
      try {
        await onRefresh?.call();
      } catch (_) {}
    }
    final keys = outcomes.keys.toList()..sort();
    return BatchMatchRunResult(
      cancelled: cancel?.isCancelled ?? false,
      outcomes: [for (final k in keys) outcomes[k]!],
      totalReady: readyIndices.length,
    );
  }

  Future<BatchMatchOutcome> _applyOne({
    required BatchMatchPlanItem item,
    required Future<String> Function(LocalTrack track, String lrc) saveLyric,
    required Future<String> Function(
            LocalTrack track, List<int> bytes, String mimeOrUrl)
        saveCover,
    Future<List<int>?> Function(String url)? fetchCoverBytes,
    BatchMatchCancellationToken? cancel,
  }) async {
    final track = item.track;
    final source = item.source!;
    final candidate = item.candidate!;
    if (cancel?.isCancelled ?? false) {
      return BatchMatchOutcome(
        track: track,
        status: BatchMatchOutcomeStatus.skipped,
        reason: '已取消',
        sourceName: item.sourceName,
        candidateTitle: item.candidateTitle,
        candidateArtist: item.candidateArtist,
      );
    }
    try {
      final result = await matchService.apply(
        track: track,
        source: source,
        candidate: candidate,
        saveLyric: (lrc) => saveLyric(track, lrc),
        saveCover: (bytes, mime) => saveCover(track, bytes, mime),
        fetchCoverBytes: fetchCoverBytes,
        applyLyric: item.needsLyric,
        applyCover: item.needsCover,
        isCancelled: () => cancel?.isCancelled ?? false,
      );
      if (cancel?.isCancelled ?? false) {
        if (!result.anySaved) {
          return BatchMatchOutcome(
            track: track,
            status: BatchMatchOutcomeStatus.skipped,
            reason: '已取消',
            sourceName: item.sourceName,
            candidateTitle: item.candidateTitle,
            candidateArtist: item.candidateArtist,
          );
        }
      }
      final requested =
          (item.needsLyric ? 1 : 0) + (item.needsCover ? 1 : 0);
      final saved =
          (result.lyricSaved ? 1 : 0) + (result.coverSaved ? 1 : 0);
      final ok = requested > 0 && saved == requested;
      return BatchMatchOutcome(
        track: track,
        status: ok ? BatchMatchOutcomeStatus.success : BatchMatchOutcomeStatus.failed,
        reason: ok ? result.summary : result.summary,
        sourceName: item.sourceName,
        candidateTitle: item.candidateTitle,
        candidateArtist: item.candidateArtist,
        lyricSaved: result.lyricSaved,
        coverSaved: result.coverSaved,
      );
    } catch (_) {
      return BatchMatchOutcome(
        track: track,
        status: BatchMatchOutcomeStatus.failed,
        reason: '应用匹配失败，已保留原有歌词与封面',
        sourceName: item.sourceName,
        candidateTitle: item.candidateTitle,
        candidateArtist: item.candidateArtist,
      );
    }
  }
}
