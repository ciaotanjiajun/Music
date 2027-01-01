import 'dart:async';

import '../framework/source/music_source.dart';
import '../models/models.dart';
import '../services/business_core.dart';

Map<String, dynamic> _matchingCall(String action, Map<String, dynamic> payload) {
  final env = BusinessCore.instance.command('matching', action, payload);
  if (env['ok'] != true) {
    throw StateError('matching.$action 失败：${env['error']}');
  }
  return Map<String, dynamic>.from(env['result'] as Map);
}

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

/// 跨音源换源搜索：并行查询其他已启用且运行正常的插件；
/// 匹配阈值、评分、排序与标签全部由 Rust `matching` 模块唯一实现。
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
    final keyword = keywordFor(original);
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
    return CrossSourceSearchResult(
      candidates: _sortCandidates(candidates, maxCandidates),
      queriedSources: sources.length,
      succeededSources: succeeded,
      failedSources: failures.length,
      failures: Map.unmodifiable(failures),
    );
  }

  List<CrossSourceCandidate> _sortCandidates(
      List<CrossSourceCandidate> candidates, int limit) {
    final r = _matchingCall('sortCandidates', {
      'limit': limit,
      'candidates': [
        for (final c in candidates)
          {
            'sourceId': c.sourceId,
            'sourceName': c.sourceName,
            'song': {
              ...c.song.toSourceJson(),
              'tags': c.song.tags,
            },
            'titleScore': c.titleScore,
            'artistScore': c.artistScore,
            'durationDiffMs': c.durationDiffMs,
            'tags': c.tags,
          },
      ],
    });
    return List.unmodifiable(_mapCandidates(r['candidates']));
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
    final r = _matchingCall('rankCandidates', {
      'original': original.toSourceJson(),
      'source': {
        'id': source.id,
        'displayName': source.displayName,
      },
      'items': [
        for (final raw in items)
          {
            ...raw.toSourceJson(),
            'tags': raw.tags,
          },
      ],
    });
    return List.unmodifiable(_mapCandidates(r['candidates']));
  }

  List<CrossSourceCandidate> _mapCandidates(Object? raw) {
    if (raw is! List) return const [];
    final out = <CrossSourceCandidate>[];
    for (final item in raw.whereType<Map>()) {
      final songMap = item['song'];
      if (songMap is! Map) continue;
      out.add(CrossSourceCandidate(
        sourceId: item['sourceId'].toString(),
        sourceName: item['sourceName'].toString(),
        song: Song.fromJson(Map<String, dynamic>.from(songMap)),
        titleScore: (item['titleScore'] as num?)?.toDouble() ?? 0,
        artistScore: (item['artistScore'] as num?)?.toDouble() ?? 0,
        durationDiffMs: (item['durationDiffMs'] as num?)?.toInt() ?? 0,
        tags: (item['tags'] as List? ?? const [])
            .map((e) => e.toString())
            .toList(growable: false),
      ));
    }
    return out;
  }

  String keywordFor(Song song) => _matchingCall('crossKeyword', {
        'song': {
          'name': song.name,
          'artists': song.artists,
        },
      })['keyword'].toString();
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
