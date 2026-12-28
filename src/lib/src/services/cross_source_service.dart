import 'dart:async';

import '../framework/source/music_source.dart';
import '../models/models.dart';

/// 跨音源换源候选：候选歌曲始终携带自己的 sourceId。
class CrossSourceCandidate {
  const CrossSourceCandidate({
    required this.sourceId,
    required this.sourceName,
    required this.song,
    required this.titleScore,
    required this.artistScore,
    required this.durationDiffMs,
    this.tags = const [],
  });

  final String sourceId;
  final String sourceName;
  final Song song;
  final double titleScore;
  final double artistScore;
  final int durationDiffMs;
  final List<String> tags;
}

/// 一次跨音源搜索结果。
class CrossSourceSearchResult {
  const CrossSourceSearchResult({
    required this.candidates,
    required this.queriedSources,
    required this.succeededSources,
    required this.failedSources,
    this.failures = const {},
  });

  final List<CrossSourceCandidate> candidates;
  final int queriedSources;
  final int succeededSources;
  final int failedSources;

  /// sourceId -> 失败原因（仅用于诊断与界面区分，不冒充版权限制）。
  final Map<String, String> failures;

  bool get noOtherSource => queriedSources == 0;
  bool get allFailed => queriedSources > 0 && succeededSources == 0;
  bool get empty => candidates.isEmpty;
}

/// 跨音源换源搜索：并行查询其他已启用且运行正常的插件。
///
/// 纯 Dart 服务，不依赖 Flutter / PluginHost，便于单元测试。
class CrossSourceSearchService {
  const CrossSourceSearchService({
    this.timeout = const Duration(seconds: 6),
    this.perSourceLimit = 10,
    this.maxCandidates = 40,
  });

  final Duration timeout;
  final int perSourceLimit;
  final int maxCandidates;

  Future<CrossSourceSearchResult> search({
    required Song original,
    required List<MusicSource> sources,
  }) async {
    final title = original.name.trim();
    if (title.isEmpty || sources.isEmpty) {
      return CrossSourceSearchResult(
        candidates: const [],
        queriedSources: sources.length,
        succeededSources: 0,
        failedSources: 0,
      );
    }
    final keyword = _keywordFor(original);
    final outcomes = await Future.wait([
      for (final source in sources) _searchOne(source, keyword, original),
    ]);
    final candidates = <CrossSourceCandidate>[];
    final failures = <String, String>{};
    var succeeded = 0;
    for (final outcome in outcomes) {
      if (outcome.error != null) {
        failures[outcome.sourceId] = outcome.error!;
        continue;
      }
      succeeded++;
      candidates.addAll(outcome.candidates);
    }
    candidates.sort(_compareCandidates);
    return CrossSourceSearchResult(
      candidates: List.unmodifiable(
        candidates.length > maxCandidates
            ? candidates.sublist(0, maxCandidates)
            : candidates,
      ),
      queriedSources: sources.length,
      succeededSources: succeeded,
      failedSources: failures.length,
      failures: Map.unmodifiable(failures),
    );
  }

  Future<_SourceOutcome> _searchOne(
    MusicSource source,
    String keyword,
    Song original,
  ) async {
    final sourceId = source.id;
    try {
      final page = await source
          .searchTracks(keyword, limit: perSourceLimit)
          .timeout(timeout);
      final candidates = rankCandidates(
        original: original,
        source: source,
        items: page.items,
      );
      return _SourceOutcome(sourceId: sourceId, candidates: candidates);
    } on TimeoutException {
      return _SourceOutcome(sourceId: sourceId, error: 'timeout');
    } catch (e) {
      return _SourceOutcome(sourceId: sourceId, error: e.toString());
    }
  }

  /// 对单个音源返回的候选做匹配过滤与统一排序（供本地匹配复用）。
  List<CrossSourceCandidate> rankCandidates({
    required Song original,
    required MusicSource source,
    required List<Song> items,
  }) {
    final out = <CrossSourceCandidate>[];
    for (final raw in items) {
      final candidate = _buildCandidate(source, raw, original);
      if (candidate != null) out.add(candidate);
    }
    out.sort(_compareCandidates);
    return List.unmodifiable(out);
  }

  String _keywordFor(Song song) {
    final artists = song.artists.where((a) => a.trim().isNotEmpty).join(' ');
    return artists.isEmpty ? song.name.trim() : '${song.name.trim()} $artists';
  }

  CrossSourceCandidate? _buildCandidate(
    MusicSource source,
    Song raw,
    Song original,
  ) {
    if (raw.id <= 0 || raw.name.trim().isEmpty) return null;
    final titleScore = _titleSimilarity(original.name, raw.name);
    if (titleScore < 0.56) return null;
    final artistScore = _artistSimilarity(original.artists, raw.artists);
    if (original.artists.isNotEmpty && artistScore < 0.34) return null;
    final durationDiff = _durationDiffMs(original.durationMs, raw.durationMs);
    if (original.durationMs > 0 && raw.durationMs > 0) {
      final maxDiff = original.durationMs * 0.35 > 60000
          ? original.durationMs * 0.35
          : 60000;
      if (durationDiff > maxDiff) return null;
    }
    final candidateSong =
        raw.sourceId.trim() == source.id ? raw : raw.withSource(source.id);
    return CrossSourceCandidate(
      sourceId: source.id,
      sourceName: source.displayName,
      song: candidateSong,
      titleScore: titleScore,
      artistScore: artistScore,
      durationDiffMs: durationDiff,
      tags: _tagsFor(original, raw),
    );
  }

  static int _compareCandidates(
      CrossSourceCandidate a, CrossSourceCandidate b) {
    final t = b.titleScore.compareTo(a.titleScore);
    if (t != 0) return t;
    final ar = b.artistScore.compareTo(a.artistScore);
    if (ar != 0) return ar;
    final d = a.durationDiffMs.compareTo(b.durationDiffMs);
    if (d != 0) return d;
    final s = a.sourceName.compareTo(b.sourceName);
    if (s != 0) return s;
    final sid = a.sourceId.compareTo(b.sourceId);
    if (sid != 0) return sid;
    return a.song.id.compareTo(b.song.id);
  }

  static double _titleSimilarity(String original, String candidate) {
    final a = _normalize(original);
    final b = _normalize(candidate);
    if (a.isEmpty || b.isEmpty) return 0;
    if (a == b) return 1.0;
    final shorter = a.length <= b.length ? a : b;
    final longer = a.length <= b.length ? b : a;
    if (shorter.length >= 2 && longer.contains(shorter)) {
      return 0.78 + 0.17 * (shorter.length / longer.length);
    }
    return _dice(a, b);
  }

  static double _artistSimilarity(
      List<String> original, List<String> candidate) {
    if (original.isEmpty) return candidate.isEmpty ? 0 : 0.5;
    if (candidate.isEmpty) return 0;
    final candNorm = candidate.map(_normalize).where((s) => s.isNotEmpty);
    var best = 0.0;
    for (final raw in original) {
      final a = _normalize(raw);
      if (a.isEmpty) continue;
      for (final b in candNorm) {
        if (a == b) return 1.0;
        if (a.length >= 2 && (a.contains(b) || b.contains(a))) {
          best = best < 0.9 ? 0.9 : best;
          continue;
        }
        final d = _dice(a, b);
        if (d > best) best = d;
      }
    }
    return best;
  }

  static int _durationDiffMs(int originalMs, int candidateMs) {
    if (originalMs <= 0 || candidateMs <= 0) return 0;
    return (originalMs - candidateMs).abs();
  }

  static List<String> _tagsFor(Song original, Song candidate) {
    final tags = <String>[];
    final sourceTags = candidate.tags
        .map((t) => t.trim())
        .where((t) => t.isNotEmpty)
        .take(2)
        .toList();
    if (sourceTags.isNotEmpty) tags.addAll(sourceTags);
    final name = candidate.name.toLowerCase();
    if (name.contains('live') ||
        candidate.name.contains('现场') ||
        candidate.name.contains('演唱会')) {
      tags.add('现场版');
    }
    if (name.contains('instrumental') || candidate.name.contains('伴奏')) {
      tags.add('伴奏');
    }
    if (name.contains('cover') || candidate.name.contains('翻唱')) {
      tags.add('翻唱');
    }
    if (original.durationMs > 0 &&
        candidate.durationMs > 0 &&
        (original.durationMs - candidate.durationMs).abs() > 15000) {
      tags.add('时长不同');
    }
    return List.unmodifiable(tags.toSet());
  }

  static double _dice(String a, String b) {
    if (a == b) return 1;
    if (a.length < 2 || b.length < 2) {
      return a.contains(b) || b.contains(a) ? 0.8 : 0;
    }
    final aGrams = <String>{};
    for (var i = 0; i < a.length - 1; i++) {
      aGrams.add(a.substring(i, i + 2));
    }
    final bGrams = <String>{};
    for (var i = 0; i < b.length - 1; i++) {
      bGrams.add(b.substring(i, i + 2));
    }
    if (aGrams.isEmpty || bGrams.isEmpty) return 0;
    var overlap = 0;
    for (final g in aGrams) {
      if (bGrams.contains(g)) overlap++;
    }
    return 2 * overlap / (aGrams.length + bGrams.length);
  }

  static String _normalize(String input) {
    var s = input.toLowerCase().trim();
    s = s.replaceAll(RegExp(r'[\(（\[【].*?[\)）\]】]'), ' ');
    s = s.replaceAll(RegExp(r'[\s\-_/\\.,，。!！?？·~～&+、:：;；]+'), '');
    return s;
  }
}

class _SourceOutcome {
  const _SourceOutcome({
    required this.sourceId,
    this.candidates = const [],
    this.error,
  });

  final String sourceId;
  final List<CrossSourceCandidate> candidates;
  final String? error;
}
