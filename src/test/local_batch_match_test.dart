import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:music/src/framework/source/music_source.dart';
import 'package:music/src/library/local_batch_match_service.dart';
import 'package:music/src/library/local_match_service.dart';
import 'package:music/src/library/local_track.dart';
import 'package:music/src/models/models.dart';
import 'package:music/src/ui/local_batch_match_sheet.dart';

class _BatchSource extends Fake implements MusicSource {
  _BatchSource({
    required this.id,
    required this.displayName,
    required this.onSearch,
    this.onLyric,
  });

  @override
  final String id;
  @override
  final String displayName;

  final Future<SourcePage<Song>> Function(String keyword, int limit) onSearch;
  final Future<SourceLyric> Function(int id)? onLyric;

  int searchCalls = 0;
  int lyricCalls = 0;

  @override
  bool supports(String cap) =>
      cap == 'search' || cap == 'search.tracks' || cap == 'lyric';

  @override
  Future<SourcePage<Song>> searchTracks(String keyword,
      {int limit = 30, int offset = 0}) {
    searchCalls++;
    return onSearch(keyword, limit);
  }

  @override
  Future<SourceLyric> lyric(int id, {bool withRomaji = false}) {
    lyricCalls++;
    final handler = onLyric;
    if (handler == null) {
      return Future.value(const SourceLyric(lrc: '[00:01.00]默认歌词'));
    }
    return handler(id);
  }
}

class _ApplyRecord {
  _ApplyRecord({
    required this.track,
    required this.sourceId,
    required this.candidateId,
    required this.applyLyric,
    required this.applyCover,
  });
  final LocalTrack track;
  final String sourceId;
  final int candidateId;
  final bool applyLyric;
  final bool applyCover;
}

/// 测试用匹配服务：复用真实 LocalMatchService.searchAll 的评分/排序逻辑，
/// 只把 apply 的歌词与封面获取替换成本地可控实现，避免测试访问网络。
class _TestMatchService extends LocalMatchService {
  _TestMatchService({
    this.covers = const {},
    this.applyDelay = Duration.zero,
  });

  final Map<String, List<int>> covers;
  final Duration applyDelay;
  final List<_ApplyRecord> applyRecords = [];
  final List<String> coverRequests = [];
  int active = 0;
  int maxActive = 0;

  @override
  Future<LocalMatchApplyResult> apply({
    required LocalTrack track,
    required MusicSource source,
    required Song candidate,
    required Future<String> Function(String lrc) saveLyric,
    required Future<String> Function(List<int> bytes, String mimeOrUrl)
        saveCover,
    Future<List<int>?> Function(String url)? fetchCoverBytes,
    bool applyLyric = true,
    bool applyCover = true,
    bool Function()? isCancelled,
  }) async {
    applyRecords.add(_ApplyRecord(
      track: track,
      sourceId: source.id,
      candidateId: candidate.id,
      applyLyric: applyLyric,
      applyCover: applyCover,
    ));
    active++;
    if (active > maxActive) maxActive = active;
    try {
      if (applyDelay > Duration.zero) await Future<void>.delayed(applyDelay);
      bool cancelled() => isCancelled?.call() ?? false;
      var lyricSaved = false;
      var lyricPath = '';
      var lyricError = '';
      if (applyLyric && !cancelled()) {
        try {
          final lyric = await source.lyric(candidate.id);
          if (cancelled()) {
            lyricError = '';
          } else {
            final text = lyric.lrc.trim().isNotEmpty
                ? lyric.lrc.trim()
                : lyric.yrc.trim();
            if (text.isNotEmpty) {
              lyricPath = await saveLyric(text);
              lyricSaved = lyricPath.trim().isNotEmpty;
              if (!lyricSaved) lyricError = '保存匹配歌词失败，已保留原歌词';
            } else {
              lyricError = '该候选没有可用歌词，已保留原歌词';
            }
          }
        } catch (_) {
          lyricError = '获取匹配歌词失败，已保留原歌词';
        }
      }
      var coverSaved = false;
      var coverPath = '';
      var coverError = '';
      final coverUrl = candidate.coverUrl.trim();
      if (!applyCover || cancelled()) {
        // skip
      } else if (coverUrl.isEmpty) {
        coverError = '候选没有封面，已保留原封面';
      } else {
        try {
          coverRequests.add(coverUrl);
          final bytes = await (fetchCoverBytes != null
              ? fetchCoverBytes(coverUrl)
              : Future<List<int>?>.value(covers[coverUrl]));
          if (cancelled()) {
            coverError = '';
          } else if (bytes != null && bytes.isNotEmpty) {
            coverPath = await saveCover(bytes, coverUrl);
            coverSaved = coverPath.trim().isNotEmpty;
            if (!coverSaved) coverError = '保存匹配封面失败，已回退原封面';
          } else {
            coverError = '封面下载失败，已回退原封面';
          }
        } catch (_) {
          coverError = '封面下载失败，已回退原封面';
        }
      }
      return LocalMatchApplyResult(
        lyricSaved: lyricSaved,
        lyricPath: lyricPath,
        lyricError: lyricError,
        coverSaved: coverSaved,
        coverPath: coverPath,
        coverError: coverError,
      );
    } finally {
      active--;
    }
  }
}

class _FakePreviewService extends LocalBatchMatchService {
  _FakePreviewService(this._result);
  final List<BatchMatchPlanItem> _result;
  bool lastOverwrite = false;
  @override
  Future<List<BatchMatchPlanItem>> preview({
    required List<LocalTrack> tracks,
    required List<MusicSource> sources,
    required bool Function(LocalTrack track) hasLyric,
    required bool Function(LocalTrack track) hasCover,
    bool overwriteExisting = false,
    BatchMatchCancellationToken? cancel,
  }) async {
    lastOverwrite = overwriteExisting;
    return _result;
  }
}

const _tA = LocalTrack(
  path: '/music/a_qingtian.mp3',
  title: '晴天',
  artists: ['周杰伦'],
  album: '叶惠美',
  durationMs: 269000,
);
const _tB = LocalTrack(
  path: '/music/b_daoxiang.mp3',
  title: '稻香',
  artists: ['周杰伦'],
  album: '魔杰座',
  durationMs: 223000,
);
const _tC = LocalTrack(
  path: '/music/c_yequ.mp3',
  title: '夜曲',
  artists: ['周杰伦'],
  album: '十一月的萧邦',
  durationMs: 227000,
);
const _tD = LocalTrack(
  path: '/music/d_anjing.mp3',
  title: '安静',
  artists: ['周杰伦'],
  album: '范特西',
  durationMs: 275000,
);
const _tE = LocalTrack(
  path: '/music/e_qilixiang.mp3',
  title: '七里香',
  artists: ['周杰伦'],
  album: '七里香',
  durationMs: 299000,
);

Song _cand(String sourceId, int id, String name, int durationMs, String cover) =>
    Song(
      id: id,
      name: name,
      artists: const ['周杰伦'],
      album: '在线专辑',
      coverUrl: cover,
      durationMs: durationMs,
      sourceId: sourceId,
    );

List<_BatchSource> _buildSources() {
  final alpha = _BatchSource(
    id: 'alpha',
    displayName: 'Alpha 音乐',
    onSearch: (keyword, limit) async {
      if (keyword.contains('安静')) throw StateError('alpha down');
      if (keyword.contains('晴天')) {
        return SourcePage(items: [
          _cand('alpha', 11, '晴天', 270000, 'https://cover.test/a11.jpg'),
        ]);
      }
      if (keyword.contains('稻香')) {
        return SourcePage(items: [
          _cand('alpha', 21, '稻香', 223500, 'https://cover.test/a21.jpg'),
        ]);
      }
      if (keyword.contains('夜曲')) {
        // 歌手完全不匹配，应被 CrossSourceSearchService 阈值过滤。
        return SourcePage(items: [
          const Song(
            id: 31,
            name: '夜曲',
            artists: ['不相干歌手'],
            album: 'x',
            coverUrl: '',
            durationMs: 227000,
            sourceId: 'alpha',
          ),
        ]);
      }
      if (keyword.contains('七里香')) {
        return SourcePage(items: [
          _cand('alpha', 41, '七里香', 299000, 'https://cover.test/a41.jpg'),
        ]);
      }
      return const SourcePage(items: []);
    },
    onLyric: (id) async => SourceLyric(lrc: '[00:01.00]Alpha 歌词 $id'),
  );
  final beta = _BatchSource(
    id: 'beta',
    displayName: 'Beta 音乐',
    onSearch: (keyword, limit) async {
      if (keyword.contains('安静')) throw StateError('beta down');
      if (keyword.contains('晴天')) {
        return SourcePage(items: [
          _cand('beta', 12, '晴天', 269000, 'https://cover.test/b12.jpg'),
        ]);
      }
      if (keyword.contains('稻香')) {
        return SourcePage(items: [
          _cand('beta', 22, '稻香', 223000, 'https://cover.test/b22.jpg'),
        ]);
      }
      if (keyword.contains('夜曲')) {
        return const SourcePage(items: []);
      }
      if (keyword.contains('七里香')) {
        return SourcePage(items: [
          _cand('beta', 42, '七里香', 299000, 'https://cover.test/b42.jpg'),
        ]);
      }
      return const SourcePage(items: []);
    },
    onLyric: (id) async => SourceLyric(lrc: '[00:01.00]Beta 歌词 $id'),
  );
  return [alpha, beta];
}

BatchMatchPlanItem _readyItem(
  LocalTrack track,
  MusicSource source, {
  bool needsLyric = true,
  bool needsCover = false,
  int candidateId = 12,
}) {
  return BatchMatchPlanItem(
    track: track,
    status: BatchMatchPlanStatus.ready,
    needsLyric: needsLyric,
    needsCover: needsCover,
    source: source,
    candidate: Song(
      id: candidateId,
      name: track.title,
      artists: track.artists,
      album: track.album,
      coverUrl: 'https://cover.test/b$candidateId.jpg',
      durationMs: track.durationMs,
      sourceId: source.id,
    ),
    sourceName: source.displayName,
  );
}

void main() {
  test('预览：查询全部音源并按统一阈值评分排序，只补缺失项，无候选/搜索失败跳过', () async {
    final sources = _buildSources();
    final batch = LocalBatchMatchService();
    final plan = await batch.preview(
      tracks: const [_tA, _tB, _tC, _tD, _tE],
      sources: sources,
      hasLyric: (t) => t.key == _tB.key,
      hasCover: (t) => t.key == _tB.key || t.key == _tE.key,
      overwriteExisting: false,
    );
    expect(plan, hasLength(5));
    // 已有歌词与封面的稻香不发起搜索；其余 4 首查询两个音源。
    expect(sources[0].searchCalls, 4);
    expect(sources[1].searchCalls, 4);

    // 晴天：两音源均返回同歌名/歌手，Beta 时长差 0 排在 Alpha 差 1000ms 前。
    final a = plan[0];
    expect(a.status, BatchMatchPlanStatus.ready);
    expect(a.needsLyric, isTrue);
    expect(a.needsCover, isTrue);
    expect(a.source!.id, 'beta');
    expect(a.sourceName, 'Beta 音乐');
    expect(a.candidate!.id, 12);
    expect(a.candidateTitle, '晴天');
    expect(a.candidateArtist, '周杰伦');
    expect(a.titleScore, closeTo(1.0, 1e-9));
    expect(a.artistScore, closeTo(1.0, 1e-9));
    expect(a.durationDiffMs, 0);

    // 稻香：已有歌词和封面，默认跳过。
    expect(plan[1].status, BatchMatchPlanStatus.skipped);
    expect(plan[1].reason, contains('已有歌词与封面'));

    // 夜曲：候选歌手不匹配被阈值过滤，标记无候选跳过。
    expect(plan[2].status, BatchMatchPlanStatus.skipped);
    expect(plan[2].reason, '无匹配候选');

    // 安静：全部音源搜索失败。
    expect(plan[3].status, BatchMatchPlanStatus.skipped);
    expect(plan[3].reason, '搜索失败');

    // 七里香：已有封面只缺歌词 -> 只补歌词。
    final e = plan[4];
    expect(e.status, BatchMatchPlanStatus.ready);
    expect(e.needsLyric, isTrue);
    expect(e.needsCover, isFalse);
    // 七里香两音源评分/时差完全相同，按 sourceName 稳定排序取 Alpha。
    expect(e.source!.id, 'alpha');
    expect(e.sourceName, 'Alpha 音乐');
    expect(e.candidate!.id, 41);

    // 覆盖开关打开后，已有歌词与封面的稻香也进入待处理。
    final overwritePlan = await batch.preview(
      tracks: const [_tB],
      sources: sources,
      hasLyric: (_) => true,
      hasCover: (_) => true,
      overwriteExisting: true,
    );
    expect(overwritePlan.single.status, BatchMatchPlanStatus.ready);
    expect(overwritePlan.single.needsLyric, isTrue);
    expect(overwritePlan.single.needsCover, isTrue);
    expect(overwritePlan.single.source!.id, 'beta');
    expect(overwritePlan.single.candidate!.id, 22);

    // 没有可用音源直接跳过。
    final noSource = await batch.preview(
      tracks: const [_tA],
      sources: const [],
      hasLyric: (_) => false,
      hasCover: (_) => false,
    );
    expect(noSource.single.status, BatchMatchPlanStatus.skipped);
    expect(noSource.single.reason, '没有已启用的在线音源');
  });

  test('默认只补齐缺失项，执行成功汇总并触发一次刷新；已有项不覆盖', () async {
    final sources = _buildSources();
    final beta = sources[1];
    final service = _TestMatchService(covers: {
      'https://cover.test/b12.jpg': [1, 2, 3, 4],
    });
    final batch = LocalBatchMatchService(matchService: service);
    final plan = await batch.preview(
      tracks: const [_tB, _tA, _tC, _tE],
      sources: sources,
      hasLyric: (t) => t.key == _tB.key,
      hasCover: (t) => t.key == _tB.key || t.key == _tE.key,
    );
    final savedLyrics = <String, String>{};
    final savedCovers = <String, List<int>>{};
    var refreshes = 0;
    final result = await batch.execute(
      plan: plan,
      saveLyric: (track, lrc) async {
        savedLyrics[track.path] = lrc;
        return '/lyrics/${track.numericId}.lrc';
      },
      saveCover: (track, bytes, mime) async {
        savedCovers[track.path] = bytes;
        return '/covers/${track.numericId}.jpg';
      },
      fetchCoverBytes: (url) async {
        // 只有晴天的 Beta 封面可下载；七里香只补歌词不应请求封面。
        if (url == 'https://cover.test/b12.jpg') return [1, 2, 3, 4];
        return null;
      },
      onRefresh: () async => refreshes++,
    );
    expect(result.cancelled, isFalse);
    // 结果按原计划顺序：稻香跳过、晴天成功、夜曲跳过、七里香成功。
    expect(result.outcomes, hasLength(4));
    expect(result.outcomes.map((e) => e.status).toList(), [
      BatchMatchOutcomeStatus.skipped,
      BatchMatchOutcomeStatus.success,
      BatchMatchOutcomeStatus.skipped,
      BatchMatchOutcomeStatus.success,
    ]);
    expect(result.successCount, 2);
    expect(result.skippedCount, 2);
    expect(result.failedCount, 0);
    expect(result.summary, contains('批量匹配完成'));
    expect(result.summary, contains('成功 2'));
    expect(result.summary, contains('跳过 2'));
    expect(result.summary, contains('失败 0'));
    expect(refreshes, 1);

    // 晴天补歌词+封面；七里香只补歌词；稻香已有内容没被调用保存。
    expect(savedLyrics.keys, unorderedEquals([_tA.path, _tE.path]));
    expect(savedLyrics[_tA.path], contains('Beta 歌词 12'));
    expect(savedLyrics[_tE.path], contains('Alpha 歌词 41'));
    expect(savedCovers.keys, unorderedEquals([_tA.path]));
    expect(savedCovers[_tA.path], [1, 2, 3, 4]);
    expect(savedLyrics.containsKey(_tB.path), isFalse);
    expect(savedCovers.containsKey(_tB.path), isFalse);

    final recordA =
        service.applyRecords.firstWhere((r) => r.track.key == _tA.key);
    expect(recordA.sourceId, 'beta');
    expect(recordA.applyLyric, isTrue);
    expect(recordA.applyCover, isTrue);
    final recordE =
        service.applyRecords.firstWhere((r) => r.track.key == _tE.key);
    expect(recordE.applyLyric, isTrue);
    expect(recordE.applyCover, isFalse);
    expect(service.coverRequests,
        isNot(contains('https://cover.test/b42.jpg')));
    expect(beta.lyricCalls, 1);
  });

  test('打开覆盖开关后已有歌词与封面被覆盖，且两项都应用', () async {
    final sources = _buildSources();
    final service = _TestMatchService(covers: {
      'https://cover.test/b22.jpg': [9, 8, 7],
    });
    final batch = LocalBatchMatchService(matchService: service);
    final plan = await batch.preview(
      tracks: const [_tB],
      sources: sources,
      hasLyric: (_) => true,
      hasCover: (_) => true,
      overwriteExisting: false,
    );
    expect(plan.single.status, BatchMatchPlanStatus.skipped);
    final planOverwrite = await batch.preview(
      tracks: const [_tB],
      sources: sources,
      hasLyric: (_) => true,
      hasCover: (_) => true,
      overwriteExisting: true,
    );
    expect(planOverwrite.single.status, BatchMatchPlanStatus.ready);
    expect(planOverwrite.single.needsLyric, isTrue);
    expect(planOverwrite.single.needsCover, isTrue);
    final existingLyrics = <String, String>{_tB.path: '用户自定义旧歌词'};
    final existingCovers = <String, List<int>>{_tB.path: [0]};
    var refreshes = 0;
    final result = await batch.execute(
      plan: planOverwrite,
      saveLyric: (track, lrc) async {
        existingLyrics[track.path] = lrc;
        return '/lyrics/new.lrc';
      },
      saveCover: (track, bytes, mime) async {
        existingCovers[track.path] = bytes;
        return '/covers/new.jpg';
      },
      fetchCoverBytes: (url) async => [9, 8, 7],
      onRefresh: () async => refreshes++,
    );
    expect(result.outcomes.single.status, BatchMatchOutcomeStatus.success);
    expect(existingLyrics[_tB.path], contains('Beta 歌词 22'));
    expect(existingCovers[_tB.path], [9, 8, 7]);
    expect(service.applyRecords.single.applyLyric, isTrue);
    expect(service.applyRecords.single.applyCover, isTrue);
    expect(refreshes, 1);
  });

  test('单首歌词或封面失败不中断批次，其他歌曲继续成功并记录原因', () async {
    // 自定义 Beta：晴天歌词正常但封面下载失败；七里香歌词抛错；稻香正常。
    final beta = _BatchSource(
      id: 'beta',
      displayName: 'Beta 音乐',
      onSearch: (keyword, limit) async {
        if (keyword.contains('晴天')) {
          return SourcePage(items: [
            _cand('beta', 12, '晴天', 269000, 'https://cover.test/fail12.jpg'),
          ]);
        }
        if (keyword.contains('七里香')) {
          return SourcePage(items: [
            _cand('beta', 42, '七里香', 299000, 'https://cover.test/b42.jpg'),
          ]);
        }
        if (keyword.contains('稻香')) {
          return SourcePage(items: [
            _cand('beta', 22, '稻香', 223000, 'https://cover.test/ok22.jpg'),
          ]);
        }
        return const SourcePage(items: []);
      },
      onLyric: (id) async {
        if (id == 42) throw StateError('歌词接口失败');
        return SourceLyric(lrc: '[00:01.00]Beta 歌词 $id');
      },
    );
    final service = _TestMatchService(covers: {
      'https://cover.test/ok22.jpg': [5, 6],
    });
    final batch = LocalBatchMatchService(matchService: service);
    final plan = await batch.preview(
      tracks: const [_tA, _tE, _tB],
      sources: [beta],
      hasLyric: (t) => t.key == _tB.key,
      hasCover: (t) => t.key == _tB.key,
      overwriteExisting: true,
    );
    final savedLyrics = <String>[];
    final savedCovers = <String>[];
    var refreshes = 0;
    final result = await batch.execute(
      plan: plan,
      saveLyric: (track, lrc) async {
        savedLyrics.add(track.path);
        return '/lyrics/${track.numericId}.lrc';
      },
      saveCover: (track, bytes, mime) async {
        savedCovers.add(track.path);
        return '/covers/${track.numericId}.jpg';
      },
      fetchCoverBytes: (url) async =>
          url == 'https://cover.test/ok22.jpg' ? [5, 6] : null,
      onRefresh: () async => refreshes++,
    );
    expect(result.outcomes, hasLength(3));
    final byPath = {for (final o in result.outcomes) o.track.path: o};
    // 晴天：歌词成功、封面失败 -> 失败但保留已成功的歌词，不中断其他歌曲。
    expect(byPath[_tA.path]!.status, BatchMatchOutcomeStatus.failed);
    expect(byPath[_tA.path]!.lyricSaved, isTrue);
    expect(byPath[_tA.path]!.coverSaved, isFalse);
    expect(byPath[_tA.path]!.reason, contains('封面'));
    // 七里香：歌词接口异常 -> 失败并保留原因。
    expect(byPath[_tE.path]!.status, BatchMatchOutcomeStatus.failed);
    expect(byPath[_tE.path]!.lyricSaved, isFalse);
    expect(byPath[_tE.path]!.reason, contains('歌词'));
    // 稻香：未被前面失败影响，正常成功。
    expect(byPath[_tB.path]!.status, BatchMatchOutcomeStatus.success);
    expect(byPath[_tB.path]!.lyricSaved, isTrue);
    expect(byPath[_tB.path]!.coverSaved, isTrue);
    expect(result.successCount, 1);
    expect(result.failedCount, 2);
    expect(savedLyrics, containsAll([_tA.path, _tB.path]));
    expect(savedCovers, [_tB.path]);
    expect(refreshes, 1);
  });

  test('执行最多两路并发', () async {
    final beta = _buildSources()[1];
    final service = _TestMatchService(
      covers: {
        'https://cover.test/ok1.jpg': [1],
        'https://cover.test/ok2.jpg': [2],
      },
      applyDelay: const Duration(milliseconds: 30),
    );
    final batch = LocalBatchMatchService(matchService: service, maxConcurrent: 2);
    final plan = [
      _readyItem(_tA, beta, candidateId: 1),
      _readyItem(_tE, beta, candidateId: 2),
      _readyItem(_tB, beta, candidateId: 3),
      _readyItem(_tC, beta, candidateId: 4),
    ];
    var refreshes = 0;
    final result = await batch.execute(
      plan: plan,
      saveLyric: (track, lrc) async => '/l/${track.numericId}.lrc',
      saveCover: (track, bytes, mime) async => '/c/${track.numericId}.jpg',
      fetchCoverBytes: (url) async => const [1],
      onRefresh: () async => refreshes++,
    );
    expect(service.maxActive, 2);
    expect(result.outcomes, hasLength(4));
    expect(result.successCount, 4);
    expect(result.failedCount, 0);
    expect(refreshes, 1);
  });

  test('取消停止派发新任务并清理进行中的请求状态', () async {
    final pending = <Completer<SourceLyric>>[];
    final lyricSource = _BatchSource(
      id: 'beta',
      displayName: 'Beta 音乐',
      onSearch: (keyword, limit) async => const SourcePage(items: []),
      onLyric: (id) {
        final c = Completer<SourceLyric>();
        pending.add(c);
        return c.future;
      },
    );
    final service = _TestMatchService();
    final batch = LocalBatchMatchService(matchService: service, maxConcurrent: 2);
    final plan = [
      _readyItem(_tA, lyricSource, candidateId: 12),
      _readyItem(_tE, lyricSource, candidateId: 42),
      _readyItem(_tB, lyricSource, candidateId: 22),
      _readyItem(_tC, lyricSource, candidateId: 32),
    ];
    final token = BatchMatchCancellationToken();
    var refreshes = 0;
    final saved = <String>[];
    final future = batch.execute(
      plan: plan,
      saveLyric: (track, lrc) async {
        saved.add(track.path);
        return '/l/${track.numericId}.lrc';
      },
      saveCover: (track, bytes, mime) async => '/c/${track.numericId}.jpg',
      cancel: token,
      fetchCoverBytes: (url) async => const [1],
      onRefresh: () async => refreshes++,
    );
    // 等到两个并发任务都进入歌词请求（在途）状态。
    var waited = 0;
    while (pending.length < 2 && waited < 200) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
      waited++;
    }
    expect(pending, hasLength(2));
    expect(service.active, 2);
    token.cancel();
    for (final c in pending) {
      c.complete(const SourceLyric(lrc: '[00:01.00]取消后才返回'));
    }
    final result = await future;
    expect(result.cancelled, isTrue);
    // 取消后不再派发后两首，只保留两个在途结果的取消记录。
    expect(lyricSource.lyricCalls, 2);
    expect(pending, hasLength(2));
    expect(service.applyRecords, hasLength(2));
    expect(saved, isEmpty);
    expect(result.outcomes, hasLength(2));
    expect(
      result.outcomes.every((o) =>
          o.status == BatchMatchOutcomeStatus.skipped && o.reason == '已取消'),
      isTrue,
    );
    expect(service.active, 0);
    expect(refreshes, 1);
  });

  testWidgets('批量面板先预览，覆盖开关默认关闭且无解释性小字', (tester) async {
    final beta = _buildSources()[1];
    final ready = BatchMatchPlanItem(
      track: _tA,
      status: BatchMatchPlanStatus.ready,
      needsLyric: true,
      needsCover: true,
      source: beta,
      candidate: _cand(
          'beta', 12, '晴天', 269000, 'https://cover.test/b12.jpg'),
      sourceName: 'Beta 音乐',
    );
    final skipped = BatchMatchPlanItem(
      track: _tB,
      status: BatchMatchPlanStatus.skipped,
      needsLyric: false,
      needsCover: false,
      reason: '已有歌词与封面，已跳过',
    );
    final service = _FakePreviewService([ready, skipped]);
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: LocalBatchMatchSheet(
          tracks: const [_tA, _tB],
          sources: [beta],
          service: service,
          hasLyricOverride: (_) => false,
          hasCoverOverride: (_) => false,
          onRefreshOverride: () async {},
        ),
      ),
    ));
    await tester.pump();
    await tester.pumpAndSettle();
    expect(find.textContaining('晴天 | 周杰伦'), findsWidgets);
    expect(find.textContaining('Beta 音乐'), findsWidgets);
    expect(find.textContaining('待补 歌词与封面'), findsWidgets);
    expect(find.textContaining('跳过'), findsWidgets);
    expect(service.lastOverwrite, isFalse);
    expect(find.byKey(const ValueKey('local-batch-overwrite-warning')),
        findsNothing);
    final toggle = find.byKey(const ValueKey('local-batch-overwrite'));
    expect(toggle, findsOneWidget);
    await tester.ensureVisible(toggle);
    await tester.tap(toggle);
    await tester.pumpAndSettle();
    expect(service.lastOverwrite, isTrue);
    expect(find.byKey(const ValueKey('local-batch-overwrite-warning')),
        findsNothing);
    expect(find.textContaining('将覆盖已有歌词与封面'), findsNothing);
    expect(tester.widget<SwitchListTile>(toggle).value, isTrue);
    expect(tester.takeException(), isNull);
  });
}
