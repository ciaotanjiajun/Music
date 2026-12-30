import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
// ignore: depend_on_referenced_packages
import 'package:just_audio_platform_interface/just_audio_platform_interface.dart';
import 'package:provider/provider.dart';

import 'package:music/src/framework/platform/noop_shell.dart';
import 'package:music/src/framework/platform/platform_shell.dart';
import 'package:music/src/framework/source/music_source.dart';
import 'package:music/src/framework/source/source_exception.dart';
import 'package:music/src/models/models.dart';
import 'package:music/src/services/app_settings.dart';
import 'package:music/src/services/cross_source_service.dart';
import 'package:music/src/services/source_hub.dart';
import 'package:music/src/state/player_controller.dart';
import 'package:music/src/ui/settings_page.dart';

/// 记录所有 fake 播放器共享的可观测状态。
class _FakeAudioHost {
  final Set<String> failUris = <String>{};
  Duration? lastSeek;
}

class _FakeJustAudioPlatform extends JustAudioPlatform {
  _FakeJustAudioPlatform(this.host);

  final _FakeAudioHost host;
  final Map<String, _FakeAudioPlayerPlatform> players = {};

  @override
  Future<AudioPlayerPlatform> init(InitRequest request) async {
    final player = _FakeAudioPlayerPlatform(request.id, host);
    players[request.id] = player;
    return player;
  }

  @override
  Future<DisposePlayerResponse> disposePlayer(
      DisposePlayerRequest request) async {
    final player = players.remove(request.id);
    await player?.close();
    return DisposePlayerResponse();
  }

  @override
  Future<DisposeAllPlayersResponse> disposeAllPlayers(
      DisposeAllPlayersRequest request) async {
    for (final player in players.values) {
      await player.close();
    }
    players.clear();
    return DisposeAllPlayersResponse();
  }
}

class _FakeAudioPlayerPlatform extends AudioPlayerPlatform {
  _FakeAudioPlayerPlatform(super.id, this.host);

  final _FakeAudioHost host;
  final _events = StreamController<PlaybackEventMessage>.broadcast();
  final _data = StreamController<PlayerDataMessage>.broadcast();

  @override
  Stream<PlaybackEventMessage> get playbackEventMessageStream => _events.stream;

  @override
  Stream<PlayerDataMessage> get playerDataMessageStream => _data.stream;

  Future<void> close() async {
    await _events.close();
    await _data.close();
  }

  @override
  Future<LoadResponse> load(LoadRequest request) async {
    final source = request.audioSourceMessage;
    final uri = source is UriAudioSourceMessage ? source.uri : '';
    for (final bad in host.failUris) {
      if (uri.contains(bad)) {
        throw Exception('load failed: $uri');
      }
    }
    const duration = Duration(minutes: 3);
    _events.add(PlaybackEventMessage(
      processingState: ProcessingStateMessage.ready,
      updateTime: DateTime.now(),
      updatePosition: Duration.zero,
      bufferedPosition: Duration.zero,
      duration: duration,
      icyMetadata: null,
      currentIndex: 0,
      androidAudioSessionId: 7,
    ));
    return LoadResponse(duration: duration);
  }

  @override
  Future<PlayResponse> play(PlayRequest request) async => PlayResponse();

  @override
  Future<PauseResponse> pause(PauseRequest request) async => PauseResponse();

  @override
  Future<SetVolumeResponse> setVolume(SetVolumeRequest request) async =>
      SetVolumeResponse();

  @override
  Future<SetSpeedResponse> setSpeed(SetSpeedRequest request) async =>
      SetSpeedResponse();

  @override
  Future<SetPitchResponse> setPitch(SetPitchRequest request) async =>
      SetPitchResponse();

  @override
  Future<SetSkipSilenceResponse> setSkipSilence(
          SetSkipSilenceRequest request) async =>
      SetSkipSilenceResponse();

  @override
  Future<SetLoopModeResponse> setLoopMode(SetLoopModeRequest request) async =>
      SetLoopModeResponse();

  @override
  Future<SetShuffleModeResponse> setShuffleMode(
          SetShuffleModeRequest request) async =>
      SetShuffleModeResponse();

  @override
  Future<SeekResponse> seek(SeekRequest request) async {
    host.lastSeek = request.position;
    return SeekResponse();
  }

  @override
  Future<SetAndroidAudioAttributesResponse> setAndroidAudioAttributes(
          SetAndroidAudioAttributesRequest request) async =>
      SetAndroidAudioAttributesResponse();

  @override
  Future<SetAutomaticallyWaitsToMinimizeStallingResponse>
      setAutomaticallyWaitsToMinimizeStalling(
              SetAutomaticallyWaitsToMinimizeStallingRequest request) async =>
          SetAutomaticallyWaitsToMinimizeStallingResponse();
}

class _FakeSource implements MusicSource {
  _FakeSource(
    this.id,
    this.displayName, {
    this.onSearch,
    this.streams = const {},
    this.urlsError,
  });

  @override
  final String id;

  @override
  final String displayName;

  final Future<SourcePage<Song>> Function(String keyword)? onSearch;
  final Map<int, SourceStream> streams;
  final Object? urlsError;

  final List<String> keywords = [];
  final List<int> requestedIds = [];
  int mutationCalls = 0;

  int get searchCount => keywords.length;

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
    final handler = onSearch;
    if (handler == null) return Future.value(const SourcePage(items: []));
    return handler(keyword);
  }

  @override
  Future<Map<int, SourceStream>> songUrls(List<int> ids,
      {int br = 320000}) async {
    requestedIds.addAll(ids);
    if (urlsError != null) throw urlsError!;
    return {
      for (final id in ids)
        if (streams[id] != null) id: streams[id]!,
    };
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
  String sourceId = 'netease',
  int durationMs = 225000,
  String? filePath,
}) {
  return Song(
    id: id,
    name: name,
    artists: artists,
    album: '十一月的萧邦',
    coverUrl: '',
    durationMs: durationMs,
    sourceId: sourceId,
    filePath: filePath,
  );
}

const _original = Song(
  id: 1,
  name: '夜曲',
  artists: ['周杰伦'],
  album: '十一月的萧邦',
  coverUrl: '',
  durationMs: 225000,
  sourceId: 'netease',
);

const _nextSong = Song(
  id: 2,
  name: '稻香',
  artists: ['周杰伦'],
  album: '魔杰座',
  coverUrl: '',
  durationMs: 223000,
  sourceId: 'netease',
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final audioHost = _FakeAudioHost();
  final originalPlatform = JustAudioPlatform.instance;

  setUpAll(() {
    JustAudioPlatform.instance = _FakeJustAudioPlatform(audioHost);
  });

  tearDownAll(() {
    JustAudioPlatform.instance = originalPlatform;
  });

  setUp(() {
    PlatformShell.debugOverride(NoopShell());
    audioHost.failUris.clear();
    audioHost.lastSeek = null;
  });

  tearDown(() {
    PlatformShell.debugOverride(null);
  });

  test('无可用地址触发自动换源，成功后只提示一次并可返回原歌曲原队列', () async {
    final api = _FakeSource('netease', '网易云音乐');
    final qq = _FakeSource(
      'qq',
      'QQ 音乐',
      onSearch: (_) async => SourcePage(items: [
        _song(11, '夜曲', ['周杰伦'], sourceId: 'qq'),
        _song(12, '完全无关', ['别人'], sourceId: 'qq'),
      ]),
      streams: {
        11: const SourceStream(url: 'https://cdn.example/qq/11.mp3'),
      },
    );
    final player = PlayerController(
      api,
      sourceFor: (id) => id == 'qq' ? qq : api,
      crossSourceSources: (_) => [qq],
    );
    addTearDown(player.dispose);

    await player.playQueue(const [_original, _nextSong], 0);

    expect(qq.searchCount, 1);
    expect(qq.keywords.single, contains('夜曲'));
    expect(player.current?.id, 11);
    expect(player.current?.sourceId, 'qq');
    // 跨音源播放期间只保留成功候选；原队列与索引保存在返回快照中。
    expect(player.queue.map((s) => s.id), [11]);
    expect(player.index, 0);
    expect(player.canReturnToOriginalSong, isTrue);
    expect(player.crossSourceOriginalSong?.id, _original.id);
    expect(player.crossSourceReturn?.queue.map((s) => s.id), [1, 2]);
    expect(player.crossSourceReturn?.index, 0);
    expect(player.error, isNull);
    // 自动换源期间不改写歌单、喜欢、下载记录。
    expect(api.mutationCalls, 0);
    expect(qq.mutationCalls, 0);

    final notice = player.takeAutoSourceNotice();
    expect(notice, isNotNull);
    expect(notice!.message, '已自动换到 QQ 音乐：夜曲 - 周杰伦');
    expect(notice.sourceId, 'qq');
    expect(player.takeAutoSourceNotice(), isNull);

    await player.returnFromCrossSource();
    expect(player.queue.map((s) => s.id), [1, 2]);
    expect(player.index, 0);
    expect(player.current?.id, 1);
    expect(player.current?.sourceId, 'netease');
    expect(player.canReturnToOriginalSong, isFalse);
    // 返回原歌曲后不能立刻又被自动换源带走，也不因无地址跳到下一首。
    expect(qq.searchCount, 1);
    expect(player.error, isNotNull);
  });

  test('候选失败时依次尝试前两个候选，全部失败后完整回滚原队列、索引和错误', () async {
    final api = _FakeSource('netease', '网易云音乐');
    final qq = _FakeSource(
      'qq',
      'QQ 音乐',
      onSearch: (_) async => SourcePage(items: [
        _song(11, '夜曲', ['周杰伦'], sourceId: 'qq', durationMs: 225000),
        _song(12, '夜曲 (Live)', ['周杰伦'], sourceId: 'qq', durationMs: 230000),
      ]),
    );
    final player = PlayerController(
      api,
      sourceFor: (id) => id == 'qq' ? qq : api,
      crossSourceSources: (_) => [qq],
    );
    addTearDown(player.dispose);

    await player.playQueue(const [_original, _nextSong], 0);

    expect(qq.searchCount, 1);
    // 两个候选都被真实请求过，且顺序按匹配分从高到低（先 11 再 12）。
    final first11 = qq.requestedIds.indexOf(11);
    final first12 = qq.requestedIds.indexOf(12);
    expect(first11, greaterThanOrEqualTo(0));
    expect(first12, greaterThan(first11));
    // 全部失败回滚：原队列、原索引保留，错误恢复为原歌曲的无地址提示。
    expect(player.queue.map((s) => s.id), [1, 2]);
    expect(player.index, 0);
    expect(player.current?.id, 1);
    expect(player.error, isNotNull);
    expect(player.canReturnToOriginalSong, isFalse);
    expect(player.takeAutoSourceNotice(), isNull);
    // 候选自身失败不会再次搜索换源。
    expect(qq.searchCount, 1);
  });

  test('第一个候选装载失败时继续尝试第二个候选并成功换源', () async {
    audioHost.failUris.add('/qq/11.mp3');
    final api = _FakeSource('netease', '网易云音乐');
    final qq = _FakeSource(
      'qq',
      'QQ 音乐',
      onSearch: (_) async => SourcePage(items: [
        _song(11, '夜曲', ['周杰伦'], sourceId: 'qq', durationMs: 225000),
        _song(12, '夜曲 (Live)', ['周杰伦'], sourceId: 'qq', durationMs: 230000),
      ]),
      streams: {
        11: const SourceStream(url: 'https://cdn.example/qq/11.mp3'),
        12: const SourceStream(url: 'https://cdn.example/qq/12.mp3'),
      },
    );
    final player = PlayerController(
      api,
      sourceFor: (id) => id == 'qq' ? qq : api,
      crossSourceSources: (_) => [qq],
    );
    addTearDown(player.dispose);

    await player.playQueue(const [_original, _nextSong], 0);

    expect(qq.searchCount, 1);
    expect(qq.requestedIds, contains(11));
    expect(qq.requestedIds, contains(12));
    expect(player.current?.id, 12);
    expect(player.current?.sourceId, 'qq');
    expect(player.queue.map((s) => s.id), [12]);
    final notice = player.takeAutoSourceNotice();
    expect(notice?.message, '已自动换到 QQ 音乐：夜曲 (Live) - 周杰伦');
    expect(player.takeAutoSourceNotice(), isNull);
    expect(player.crossSourceReturn?.queue.map((s) => s.id), [1, 2]);
  });

  test('网络超时等非业务错误不触发自动换源，保持同源错误提示', () async {
    final api = _FakeSource('netease', '网易云音乐',
        urlsError: const SourceException('请求超时'));
    final qq = _FakeSource('qq', 'QQ 音乐');
    final player = PlayerController(
      api,
      sourceFor: (id) => id == 'qq' ? qq : api,
      crossSourceSources: (_) => [qq],
    );
    addTearDown(player.dispose);

    await player.playQueue(const [_original], 0);

    expect(qq.searchCount, 0);
    expect(player.queue.map((s) => s.id), [1]);
    expect(player.index, 0);
    expect(player.error, '请求超时');
    expect(player.takeAutoSourceNotice(), isNull);
  });

  test('插件业务拒绝触发自动换源；无候选时保持原错误提示', () async {
    final api = _FakeSource('netease', '网易云音乐',
        urlsError: const SourceException('没有版权，需要会员'));
    final qq = _FakeSource('qq', 'QQ 音乐',
        onSearch: (_) async => const SourcePage(items: []));
    final player = PlayerController(
      api,
      sourceFor: (id) => id == 'qq' ? qq : api,
      crossSourceSources: (_) => [qq],
    );
    addTearDown(player.dispose);

    await player.playQueue(const [_original], 0);

    expect(qq.searchCount, 1);
    expect(player.queue.map((s) => s.id), [1]);
    expect(player.index, 0);
    expect(player.error, '没有版权，需要会员');
    expect(player.takeAutoSourceNotice(), isNull);
  });

  test('本地歌曲不触发自动换源', () async {
    final api = _FakeSource('netease', '网易云音乐');
    final qq = _FakeSource('qq', 'QQ 音乐');
    final player = PlayerController(
      api,
      sourceFor: (id) => id == 'qq' ? qq : api,
      crossSourceSources: (_) => [qq],
    );
    addTearDown(player.dispose);
    final local = _song(99, '本地歌曲', ['本地歌手'], filePath: 'C:\\Music\\local.mp3');

    await player.playQueue([local], 0);

    expect(qq.searchCount, 0);
    expect(player.current?.id, 99);
    expect(player.queue.map((s) => s.id), [99]);
    expect(player.takeAutoSourceNotice(), isNull);
  });

  test('关闭自动换源开关后不触发，完全保持原有行为', () async {
    final original = AppSettings.instance.autoSourceEnabled;
    addTearDown(() => AppSettings.instance.setAutoSourceEnabled(original));
    await AppSettings.instance.setAutoSourceEnabled(false);
    final api = _FakeSource('netease', '网易云音乐');
    final qq = _FakeSource(
      'qq',
      'QQ 音乐',
      onSearch: (_) async => SourcePage(items: [
        _song(11, '夜曲', ['周杰伦'], sourceId: 'qq'),
      ]),
      streams: {
        11: const SourceStream(url: 'https://cdn.example/qq/11.mp3'),
      },
    );
    final player = PlayerController(
      api,
      sourceFor: (id) => id == 'qq' ? qq : api,
      crossSourceSources: (_) => [qq],
    );
    addTearDown(player.dispose);

    await player.playQueue(const [_original], 0);

    expect(qq.searchCount, 0);
    expect(player.current?.id, 1);
    expect(player.queue.map((s) => s.id), [1]);
    expect(player.error, isNotNull);
    expect(player.takeAutoSourceNotice(), isNull);
  });

  test('已处于跨音源状态时不递归触发自动换源', () async {
    final api = _FakeSource('netease', '网易云音乐');
    final qq = _FakeSource('qq', 'QQ 音乐');
    final player = PlayerController(
      api,
      sourceFor: (id) => id == 'qq' ? qq : api,
      crossSourceSources: (_) => [qq],
    );
    addTearDown(player.dispose);
    player.queue = const [_original, _nextSong];
    player.index = 0;

    await player
        .playCrossSourceCandidate(_song(21, '夜曲', ['周杰伦'], sourceId: 'qq'));

    // 候选在 qq 上无地址失败，但因为处于手动跨音源状态，不再自动搜索其他源。
    expect(qq.searchCount, 0);
    expect(player.canReturnToOriginalSong, isTrue);
    expect(player.crossSourceReturn?.queue.map((s) => s.id), [1, 2]);
  });

  test('自动换源搜索超时按无候选处理，不阻塞状态机并继续原提示', () async {
    final api = _FakeSource('netease', '网易云音乐');
    final hanging = Completer<SourcePage<Song>>();
    final qq = _FakeSource('qq', 'QQ 音乐', onSearch: (_) => hanging.future);
    final player = PlayerController(
      api,
      sourceFor: (id) => id == 'qq' ? qq : api,
      crossSourceSources: (_) => [qq],
      crossSourceService:
          const CrossSourceSearchService(timeout: Duration(milliseconds: 40)),
    );
    addTearDown(player.dispose);

    await player.playQueue(const [_original], 0).timeout(
      const Duration(seconds: 3),
    );

    expect(qq.searchCount, 1);
    expect(player.queue.map((s) => s.id), [1]);
    expect(player.index, 0);
    expect(player.error, isNotNull);
    expect(player.takeAutoSourceNotice(), isNull);
  });

  test('自动换源开关默认开启，关闭后可持久化恢复', () async {
    final original = AppSettings.instance.autoSourceEnabled;
    addTearDown(() async {
      await AppSettings.instance.setAutoSourceEnabled(original);
    });
    expect(original, isTrue);
    await AppSettings.instance.setAutoSourceEnabled(false);
    expect(AppSettings.instance.autoSourceEnabled, isFalse);
    await AppSettings.instance.load();
    expect(AppSettings.instance.autoSourceEnabled, isFalse);
    await AppSettings.instance.setAutoSourceEnabled(true);
    await AppSettings.instance.load();
    expect(AppSettings.instance.autoSourceEnabled, isTrue);
  });

  testWidgets('设置页展示自动换源开关并可切换', (tester) async {
    final original = AppSettings.instance.autoSourceEnabled;
    addTearDown(() => AppSettings.instance.setAutoSourceEnabled(original));
    await AppSettings.instance.setAutoSourceEnabled(true);
    SourceHub.instance.setOnline(true);
    addTearDown(() => SourceHub.instance.setOnline(false));
    final api = _FakeSource('netease', '网易云音乐');
    final player = PlayerController(api);
    addTearDown(player.dispose);

    await tester.binding.setSurfaceSize(const Size(900, 1600));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(MultiProvider(
      providers: [
        ChangeNotifierProvider<AppSettings>.value(value: AppSettings.instance),
        ChangeNotifierProvider<PlayerController>.value(value: player),
      ],
      child: const MaterialApp(home: Scaffold(body: SettingsPage())),
    ));
    await tester.pump();

    final row = find.byKey(const Key('settings-auto-source'));
    expect(row, findsOneWidget);
    expect(find.text('自动换源'), findsOneWidget);
    await tester.tap(row);
    await tester.pump();
    expect(AppSettings.instance.autoSourceEnabled, isFalse);
    await tester.tap(row);
    await tester.pump();
    expect(AppSettings.instance.autoSourceEnabled, isTrue);
    // 让 ProfileStore 的防抖保存定时器在测试结束前触发，避免 pending timer。
    await tester.pump(const Duration(milliseconds: 600));
  });

  test('网络异常对象也不会被误判为业务拒绝', () async {
    // 覆盖真实网络异常类型，防止被字符串匹配误触发自动换源。
    final api = _FakeSource('netease', '网易云音乐',
        urlsError: const SocketException('网络连接失败'));
    final qq = _FakeSource('qq', 'QQ 音乐');
    final player = PlayerController(
      api,
      sourceFor: (id) => id == 'qq' ? qq : api,
      crossSourceSources: (_) => [qq],
    );
    addTearDown(player.dispose);

    await player.playQueue(const [_original], 0);

    expect(qq.searchCount, 0);
    expect(player.error, contains('播放失败'));
  });
}
