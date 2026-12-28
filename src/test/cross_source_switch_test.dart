import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:music/src/framework/source/music_source.dart';
import 'package:music/src/models/models.dart';
import 'package:music/src/services/cross_source_service.dart';
import 'package:music/src/state/player_controller.dart';
import 'package:music/src/ui/cross_source_sheet.dart';

class _FakeSearchSource implements MusicSource {
  _FakeSearchSource(
    this.id,
    this.displayName, {
    required this.onSearch,
  });

  @override
  final String id;

  @override
  final String displayName;

  final Future<SourcePage<Song>> Function(String keyword) onSearch;
  final List<String> keywords = [];
  int mutationCalls = 0;

  @override
  String get version => '1.0.0';

  @override
  Set<String> get capabilities => const {'search', 'stream'};

  @override
  bool get hasSession => false;

  @override
  bool supports(String capability) =>
      capability == 'search' || capability == 'search.tracks';

  @override
  Future<SourcePage<Song>> searchTracks(String keyword,
      {int limit = 30, int offset = 0}) {
    keywords.add(keyword);
    return onSearch(keyword);
  }

  @override
  Future<Map<int, SourceStream>> songUrls(List<int> ids,
      {int br = 320000}) async {
    return const {};
  }

  @override
  Future<SourceAccount> account() async => SourceAccount.anonymous;

  @override
  Future<void> likeSong(int id, {bool like = true}) async {
    mutationCalls++;
  }

  @override
  Future<void> playlistTracks(int pid, List<int> trackIds,
      {required bool add}) async {
    mutationCalls++;
  }

  @override
  Future<int> playlistCreate(String name) async {
    mutationCalls++;
    return 0;
  }

  @override
  Future<void> playlistSubscribe(int id, {required int t}) async {
    mutationCalls++;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

Song _song(
  int id,
  String name,
  List<String> artists, {
  String sourceId = 'qq',
  int durationMs = 225000,
  String album = '测试专辑',
}) {
  return Song(
    id: id,
    name: name,
    artists: artists,
    album: album,
    coverUrl: '',
    durationMs: durationMs,
    sourceId: sourceId,
  );
}

void main() {
  const original = Song(
    id: 1,
    name: '夜曲',
    artists: ['周杰伦'],
    album: '十一月的萧邦',
    coverUrl: '',
    durationMs: 225000,
    sourceId: 'netease',
  );

  group('CrossSourceSearchService', () {
    test('并行搜索其他音源并按歌名歌手时长排序，过滤明显不匹配', () async {
      final slowA = Completer<SourcePage<Song>>();
      final slowB = Completer<SourcePage<Song>>();
      final a = _FakeSearchSource('qq', 'QQ 音乐', onSearch: (_) => slowA.future);
      final b =
          _FakeSearchSource('kugou', '酷狗音乐', onSearch: (_) => slowB.future);
      final service =
          const CrossSourceSearchService(timeout: Duration(seconds: 1));
      final future = service.search(original: original, sources: [a, b]);

      // 两个源都已经发起请求而任何一个都没完成：证明是并行发起。
      await Future<void>.delayed(Duration.zero);
      expect(a.keywords, isNotEmpty);
      expect(b.keywords, isNotEmpty);
      expect(a.keywords.single, contains('夜曲'));
      expect(a.keywords.single, contains('周杰伦'));

      slowB.complete(SourcePage(items: [
        _song(1, '夜曲', ['周杰伦'], sourceId: 'qq', durationMs: 225000),
        _song(2, '稻香', ['周杰伦'], sourceId: 'qq'),
        _song(3, '夜曲', ['林俊杰'], sourceId: 'qq'),
      ]));
      slowA.complete(SourcePage(items: [
        _song(4, '夜曲 (Live)', ['周杰伦'], sourceId: 'kugou', durationMs: 240000),
      ]));
      final result = await future;

      expect(result.queriedSources, 2);
      expect(result.succeededSources, 2);
      expect(result.failedSources, 0);
      expect(result.candidates.map((c) => c.sourceId), ['kugou', 'qq']);
      expect(result.candidates.map((c) => c.song.name), ['夜曲', '夜曲 (Live)']);
      expect(result.candidates.first.titleScore,
          greaterThanOrEqualTo(result.candidates.last.titleScore));
      // 候选始终携带自己所属插件 id，而不是搜索结果里可能残留的字段。
      expect(result.candidates.last.song.sourceId, 'qq');
      expect(result.candidates.last.tags, contains('现场版'));
    });

    test('单源超时不阻塞其他源结果', () async {
      final hang = Completer<SourcePage<Song>>();
      final slow =
          _FakeSearchSource('slow', '慢源', onSearch: (_) => hang.future);
      final fast = _FakeSearchSource('fast', '快源',
          onSearch: (_) async => SourcePage(items: [
                _song(9, '夜曲', ['周杰伦'], sourceId: 'fast')
              ]));
      final result = await const CrossSourceSearchService(
              timeout: Duration(milliseconds: 40))
          .search(original: original, sources: [slow, fast]);

      expect(result.succeededSources, 1);
      expect(result.failedSources, 1);
      expect(result.failures['slow'], 'timeout');
      expect(result.candidates.single.sourceId, 'fast');
    });

    test('没有匹配候选时明确为空且不冒充全部失败', () async {
      final source = _FakeSearchSource('qq', 'QQ 音乐',
          onSearch: (_) async => SourcePage(items: [
                _song(1, '完全无关的歌', ['别人'])
              ]));
      final result = await const CrossSourceSearchService()
          .search(original: original, sources: [source]);
      expect(result.empty, isTrue);
      expect(result.allFailed, isFalse);
      expect(result.failedSources, 0);
      expect(result.candidates, isEmpty);
    });

    test('所有源失败时标记 allFailed 并记录网络原因而非版权限制', () async {
      final a = _FakeSearchSource('qq', 'QQ 音乐',
          onSearch: (_) async => throw Exception('网络断开'));
      final b = _FakeSearchSource('kugou', '酷狗音乐',
          onSearch: (_) => Completer<SourcePage<Song>>().future);
      final result = await const CrossSourceSearchService(
              timeout: Duration(milliseconds: 30))
          .search(original: original, sources: [a, b]);
      expect(result.allFailed, isTrue);
      expect(result.succeededSources, 0);
      expect(result.failedSources, 2);
      expect(result.failures['qq'], contains('网络断开'));
    });
  });

  group('跨音源候选交互', () {
    testWidgets('打开候选面板和展示结果不会自动切换到候选', (tester) async {
      final api = _FakeSearchSource('netease', '网易云音乐',
          onSearch: (_) async => const SourcePage(items: []));
      final qq = _FakeSearchSource('qq', 'QQ 音乐',
          onSearch: (_) async => SourcePage(items: [
                _song(11, '夜曲', ['周杰伦'], sourceId: 'qq'),
              ]));
      final player = PlayerController(api);
      addTearDown(player.dispose);
      const nextSong = Song(
        id: 2,
        name: '下一首',
        artists: ['周杰伦'],
        album: '',
        coverUrl: '',
        durationMs: 200000,
        sourceId: 'netease',
      );
      player.queue = [original, nextSong];
      player.index = 0;

      await tester.pumpWidget(
        MultiProvider(
          providers: [
            Provider<MusicSource>.value(value: api),
            ChangeNotifierProvider<PlayerController>.value(value: player),
          ],
          child: MaterialApp(
            home: Scaffold(
              body: CrossSourceSheet(original: original, sources: [qq]),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('夜曲'), findsWidgets);
      expect(find.text('QQ 音乐'), findsOneWidget);
      expect(find.text('测试专辑 | 3:45'), findsOneWidget);
      // 仅展示候选，不自动改 current、不改队列、不调用写接口。
      expect(player.current?.id, original.id);
      expect(player.current?.sourceId, 'netease');
      expect(player.queue.map((s) => s.id), [1, 2]);
      expect(player.canReturnToOriginalSong, isFalse);
      expect(qq.mutationCalls, 0);
      expect(api.mutationCalls, 0);
    });

    testWidgets('无结果时显示「其他音源没有找到可播放版本」', (tester) async {
      final api = _FakeSearchSource('netease', '网易云音乐',
          onSearch: (_) async => const SourcePage(items: []));
      final qq = _FakeSearchSource('qq', 'QQ 音乐',
          onSearch: (_) async => const SourcePage(items: []));
      final player = PlayerController(api);
      addTearDown(player.dispose);
      await tester.pumpWidget(
        MultiProvider(
          providers: [
            Provider<MusicSource>.value(value: api),
            ChangeNotifierProvider<PlayerController>.value(value: player),
          ],
          child: MaterialApp(
            home: Scaffold(
              body: CrossSourceSheet(original: original, sources: [qq]),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('其他音源没有找到可播放版本'), findsOneWidget);
    });

    testWidgets('全部网络失败时提示检查网络而不是版权限制', (tester) async {
      final api = _FakeSearchSource('netease', '网易云音乐',
          onSearch: (_) async => const SourcePage(items: []));
      final qq = _FakeSearchSource('qq', 'QQ 音乐',
          onSearch: (_) async => throw Exception('timeout'));
      final player = PlayerController(api);
      addTearDown(player.dispose);
      await tester.pumpWidget(
        MultiProvider(
          providers: [
            Provider<MusicSource>.value(value: api),
            ChangeNotifierProvider<PlayerController>.value(value: player),
          ],
          child: MaterialApp(
            home: Scaffold(
              body: CrossSourceSheet(original: original, sources: [qq]),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('其他音源搜索失败，请检查网络后重试'), findsOneWidget);
      expect(find.textContaining('版权'), findsNothing);
    });

    test('选择候选保留原队列快照并可返回，不改写歌单与喜欢', () async {
      final api = _FakeSearchSource('netease', '网易云音乐',
          onSearch: (_) async => const SourcePage(items: []));
      final qq = _FakeSearchSource('qq', 'QQ 音乐',
          onSearch: (_) async => SourcePage(items: [
                _song(11, '夜曲', ['周杰伦'], sourceId: 'qq'),
              ]));
      final player = PlayerController(api);
      addTearDown(player.dispose);
      const nextSong = Song(
        id: 2,
        name: '下一首',
        artists: ['周杰伦'],
        album: '',
        coverUrl: '',
        durationMs: 200000,
        sourceId: 'netease',
      );
      player.queue = [original, nextSong];
      player.index = 0;

      final result = await const CrossSourceSearchService()
          .search(original: original, sources: [qq]);
      final candidate = result.candidates.single;
      await player.playCrossSourceCandidate(candidate.song);

      expect(player.current?.sourceId, 'qq');
      expect(player.current?.id, 11);
      expect(player.canReturnToOriginalSong, isTrue);
      expect(player.crossSourceOriginalSong?.id, original.id);
      expect(player.crossSourceReturn?.queue.map((s) => s.id), [1, 2]);
      expect(qq.mutationCalls, 0);
      expect(api.mutationCalls, 0);

      final returning = player.returnFromCrossSource();
      expect(player.current?.id, original.id);
      expect(player.current?.sourceId, 'netease');
      expect(player.queue.map((s) => s.id), [1, 2]);
      expect(player.canReturnToOriginalSong, isFalse);
      await returning;
      expect(player.queue.map((s) => s.id), [1, 2]);
    });
  });
}
