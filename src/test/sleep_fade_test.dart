import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
// ignore: depend_on_referenced_packages
import 'package:fake_async/fake_async.dart';
// ignore: depend_on_referenced_packages
import 'package:just_audio_platform_interface/just_audio_platform_interface.dart';

import 'package:music/src/framework/platform/noop_shell.dart';
import 'package:music/src/framework/platform/platform_shell.dart';
import 'package:music/src/framework/source/music_source.dart';
import 'package:music/src/models/models.dart';
import 'package:music/src/services/app_settings.dart';
import 'package:music/src/services/idle_detector.dart';
import 'package:music/src/state/player_controller.dart';
import 'package:music/src/state/sleep_timer_controller.dart';

class _FakeStopwatch implements Stopwatch {
  _FakeStopwatch(this.fake);
  final FakeAsync fake;
  Duration _accum = Duration.zero;
  Duration? _start;

  @override
  void start() {
    _start ??= fake.elapsed;
  }

  @override
  void stop() {
    final s = _start;
    if (s != null) {
      _accum += fake.elapsed - s;
      _start = null;
    }
  }

  @override
  void reset() {
    _accum = Duration.zero;
    if (_start != null) _start = fake.elapsed;
  }

  @override
  bool get isRunning => _start != null;

  @override
  Duration get elapsed {
    final s = _start;
    return _accum + (s == null ? Duration.zero : fake.elapsed - s);
  }

  @override
  int get elapsedMicroseconds => elapsed.inMicroseconds;

  @override
  int get elapsedTicks => elapsedMicroseconds;

  @override
  int get elapsedMilliseconds => elapsed.inMilliseconds;

  @override
  int get frequency => 1000000;
}

class _FakeAudioHost {
  final Map<String, _FakeAudioPlayerPlatform> players = {};
  _FakeAudioPlayerPlatform? lastActive;

  double get activeVolume => lastActive?.currentVolume ?? 0;
  int get activePauseCalls => lastActive?.pauseCalls ?? 0;
  Duration? get lastSeekPosition => lastActive?.lastSeekPosition;

  void emitCompleted() => lastActive?.emitCompleted();
}

class _FakeJustAudioPlatform extends JustAudioPlatform {
  _FakeJustAudioPlatform(this.host);
  final _FakeAudioHost host;
  final Map<String, _FakeAudioPlayerPlatform> players = {};

  @override
  Future<AudioPlayerPlatform> init(InitRequest request) async {
    final player = _FakeAudioPlayerPlatform(request.id, host);
    players[request.id] = player;
    host.players[request.id] = player;
    return player;
  }

  @override
  Future<DisposePlayerResponse> disposePlayer(
      DisposePlayerRequest request) async {
    final p = players.remove(request.id);
    await p?.close();
    return DisposePlayerResponse();
  }

  @override
  Future<DisposeAllPlayersResponse> disposeAllPlayers(
      DisposeAllPlayersRequest request) async {
    for (final p in players.values) {
      await p.close();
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

  double currentVolume = 1.0;
  int playCalls = 0;
  int pauseCalls = 0;
  Duration? lastSeekPosition;

  @override
  Stream<PlaybackEventMessage> get playbackEventMessageStream => _events.stream;

  @override
  Stream<PlayerDataMessage> get playerDataMessageStream => _data.stream;

  Future<void> close() async {
    await _events.close();
    await _data.close();
  }

  void _emit(ProcessingStateMessage state, Duration pos) {
    _events.add(PlaybackEventMessage(
      processingState: state,
      updateTime: DateTime.now(),
      updatePosition: pos,
      bufferedPosition: pos,
      duration: const Duration(minutes: 3),
      icyMetadata: null,
      currentIndex: 0,
      androidAudioSessionId: 7,
    ));
  }

  void emitCompleted() =>
      _emit(ProcessingStateMessage.completed, const Duration(minutes: 3));

  @override
  Future<LoadResponse> load(LoadRequest request) async {
    const duration = Duration(minutes: 3);
    // 稍后发出 ready，确保 just_audio 先登记 processingStateStream 的等待者。
    Timer.run(() => _emit(ProcessingStateMessage.ready, Duration.zero));
    return LoadResponse(duration: duration);
  }

  @override
  Future<PlayResponse> play(PlayRequest request) async {
    playCalls++;
    host.lastActive = this;
    return PlayResponse();
  }

  @override
  Future<PauseResponse> pause(PauseRequest request) async {
    pauseCalls++;
    return PauseResponse();
  }

  @override
  Future<SetVolumeResponse> setVolume(SetVolumeRequest request) async {
    currentVolume = request.volume;
    return SetVolumeResponse();
  }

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
    lastSeekPosition = request.position;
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

class _FakeSource extends Fake implements MusicSource {
  @override
  String get id => 'fake';
  @override
  String get displayName => '测试音源';

  @override
  Future<Map<int, SourceStream>> songUrls(List<int> ids,
          {int br = 320000}) async =>
      {
        for (final id in ids)
          id: SourceStream(url: 'https://cdn.example.test/$id.mp3'),
      };
}

class _SleepSoundShell extends NoopShell {
  double level = 0.01;
  int stopCalls = 0;

  @override
  bool get hasSleepSound => true;

  @override
  Future<bool> startSleepSound() async => true;

  @override
  Future<void> stopSleepSound() async {
    stopCalls++;
  }

  @override
  double? takeSleepSoundLevel() => level;
}

const _song1 = Song(
  id: 1,
  name: '第一首',
  artists: ['歌手甲'],
  album: '专辑',
  coverUrl: '',
  durationMs: 180000,
  sourceId: 'fake',
);
const _song2 = Song(
  id: 2,
  name: '第二首',
  artists: ['歌手乙'],
  album: '专辑',
  coverUrl: '',
  durationMs: 180000,
  sourceId: 'fake',
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final host = _FakeAudioHost();
  final originalPlatform = JustAudioPlatform.instance;

  setUpAll(() {
    JustAudioPlatform.instance = _FakeJustAudioPlatform(host);
  });

  tearDownAll(() {
    JustAudioPlatform.instance = originalPlatform;
  });

  setUp(() async {
    PlatformShell.debugOverride(NoopShell());
    await AppSettings.instance.setFadeInOut(false);
    await AppSettings.instance.setSmartFade(false);
  });

  tearDown(() {
    PlatformShell.debugOverride(null);
  });

  FakeAsync? activeFake;

  Future<PlayerController> makePlayer() async {
    final p = PlayerController(_FakeSource(),
        stopwatchFactory: () => _FakeStopwatch(activeFake!));
    await p.playQueue(const [_song1, _song2], 0);
    // 等 play() 经过 AudioSession 平台异步后真正落到 fake 平台并写入音量。
    await Future<void>.delayed(const Duration(milliseconds: 40));
    expect(p.current?.id, 1);
    expect(p.playing, isTrue);
    expect(host.activeVolume, greaterThan(0));
    return p;
  }

  Future<void> settle(FakeAsync async) async {
    for (var i = 0; i < 5; i++) {
      async.flushMicrotasks();
      await Future<void>.delayed(Duration.zero);
    }
    async.flushMicrotasks();
  }

  test('倒计时最后 5 秒开始淡出，到点暂停且只暂停一次；暂停后再播放音量正常', () async {
    final player = await makePlayer();
    addTearDown(player.dispose);
    final baseline = host.activeVolume;
    expect(baseline, greaterThan(0));
    final async = FakeAsync();
    activeFake = async;
    late SleepTimerController timer;
    async.run((_) {
      timer = SleepTimerController(player, nowMs: () => 1700000000000 + async.elapsed.inMilliseconds);
      timer.startCountdown(const Duration(seconds: 11));
    });
    async.elapse(const Duration(seconds: 5));
    await settle(async);
    expect(player.sleepFadeActive, isFalse, reason: '剩余 6 秒不应提前淡出');
    expect(host.activeVolume, closeTo(baseline, 0.001));

    async.elapse(const Duration(seconds: 1)); // 剩余 5 秒，开始淡出
    await settle(async);
    expect(player.sleepFadeActive, isTrue);
    async.elapse(const Duration(seconds: 2));
    await settle(async);
    final mid = host.activeVolume;
    expect(mid, lessThan(baseline));
    expect(mid, greaterThan(0));

    async.elapse(const Duration(seconds: 3));
    await settle(async);
    expect(player.sleepFadeActive, isFalse);
    expect(timer.countdownActive, isFalse);
    expect(host.activePauseCalls, 1);
    // 暂停后逻辑电平已恢复到正常值，不会停在 0。
    expect(host.activeVolume, closeTo(baseline, 0.001));

    // 手动恢复播放，音量保持正常。
    async.run((_) {
      unawaited(player.toggle());
    });
    await settle(async);
    expect(player.playing, isTrue);
    expect(host.activeVolume, closeTo(baseline, 0.001));
    async.elapse(const Duration(seconds: 10));
    await settle(async);
    expect(host.activePauseCalls, 1, reason: '同一轮倒计时不能再次暂停');
    timer.dispose();
  });

  test('取消定时立即取消淡出并恢复音量，不再到点暂停', () async {
    final player = await makePlayer();
    addTearDown(player.dispose);
    final baseline = host.activeVolume;
    final async = FakeAsync();
    activeFake = async;
    late SleepTimerController timer;
    async.run((_) {
      timer = SleepTimerController(player, nowMs: () => 1700000000000 + async.elapsed.inMilliseconds);
      timer.startCountdown(const Duration(seconds: 7));
    });
    async.elapse(const Duration(seconds: 2)); // 剩余 5 秒，开始淡出
    await settle(async);
    expect(player.sleepFadeActive, isTrue);
    async.elapse(const Duration(seconds: 1));
    await settle(async);
    expect(host.activeVolume, lessThan(baseline));
    final pauseBefore = host.activePauseCalls;

    async.run((_) => timer.cancel());
    await settle(async);
    expect(player.sleepFadeActive, isFalse);
    expect(timer.countdownActive, isFalse);
    expect(host.activeVolume, closeTo(baseline, 0.001));

    async.elapse(const Duration(seconds: 10));
    await settle(async);
    expect(host.activePauseCalls, pauseBefore);
    timer.dispose();
  });

  test('淡出期间用户手动暂停取消淡出，随后再播放音量正常', () async {
    final player = await makePlayer();
    addTearDown(player.dispose);
    final baseline = host.activeVolume;
    final async = FakeAsync();
    activeFake = async;
    late SleepTimerController timer;
    async.run((_) {
      timer = SleepTimerController(player,
          nowMs: () => 1700000000000 + async.elapsed.inMilliseconds);
      timer.startCountdown(const Duration(seconds: 7));
    });
    async.elapse(const Duration(seconds: 2)); // 剩余 5 秒，Rust 核心开始淡出
    await settle(async);
    async.elapse(const Duration(seconds: 2));
    await settle(async);
    final mid = host.activeVolume;
    expect(mid, lessThan(baseline));
    expect(player.sleepFadeActive, isTrue);

    async.run((_) {
      unawaited(player.toggle()); // 用户手动暂停
    });
    await settle(async);
    expect(player.sleepFadeActive, isFalse);
    expect(player.playing, isFalse);
    expect(host.activePauseCalls, 1);
    expect(host.activeVolume, closeTo(baseline, 0.001));

    async.run((_) {
      unawaited(player.toggle()); // 再次播放
    });
    await settle(async);
    expect(player.playing, isTrue);
    expect(host.activeVolume, closeTo(baseline, 0.001));
    async.elapse(const Duration(seconds: 8));
    await settle(async);
    expect(host.activePauseCalls, 1);
    timer.dispose();
  });

  test('淡出期间调整音量取消淡出并应用新音量', () async {
    final player = await makePlayer();
    addTearDown(player.dispose);
    final async = FakeAsync();
    activeFake = async;
    late SleepTimerController timer;
    async.run((_) {
      timer = SleepTimerController(player,
          nowMs: () => 1700000000000 + async.elapsed.inMilliseconds);
      timer.startCountdown(const Duration(seconds: 7));
    });
    async.elapse(const Duration(seconds: 2));
    await settle(async);
    expect(player.sleepFadeActive, isTrue);

    async.run((_) {
      unawaited(player.setVolume(0.35));
    });
    await settle(async);
    expect(player.sleepFadeActive, isFalse);
    expect(host.activeVolume, closeTo(0.35, 0.001));
    expect(host.activePauseCalls, 0);
    async.elapse(const Duration(seconds: 5));
    await settle(async);
    expect(host.activePauseCalls, 0);
    timer.dispose();
  });

  test('淡出期间收到曲末完成事件也不会自动切下一首', () async {
    final player = await makePlayer();
    addTearDown(player.dispose);
    expect(player.current?.id, 1);
    final async = FakeAsync();
    activeFake = async;
    late SleepTimerController timer;
    async.run((_) {
      timer = SleepTimerController(player,
          nowMs: () => 1700000000000 + async.elapsed.inMilliseconds);
      timer.startCountdown(const Duration(seconds: 7));
    });
    async.elapse(const Duration(seconds: 2));
    await settle(async);
    expect(player.sleepFadeActive, isTrue);
    async.elapse(const Duration(seconds: 1));
    host.emitCompleted();
    await settle(async);
    expect(player.sleepFadeActive, isTrue);
    expect(player.current?.id, 1);
    expect(player.index, 0);
    async.elapse(const Duration(seconds: 4));
    await settle(async);
    expect(player.sleepFadeActive, isFalse);
    expect(player.current?.id, 1);
    expect(player.index, 0);
    expect(host.activePauseCalls, 1);
    timer.dispose();
  });

  test('智能关闭触发时走 5 秒淡出后暂停，不再直接 hardPause', () async {
    final player = await makePlayer();
    addTearDown(player.dispose);
    final baseline = host.activeVolume;
    final async = FakeAsync();
    activeFake = async;
    final shell = _SleepSoundShell();
    late SleepTimerController timer;
    async.run((_) {
      PlatformShell.debugOverride(shell);
      timer = SleepTimerController(player, nowMs: () => 1700000000000 + async.elapsed.inMilliseconds);
      unawaited(timer.setAutoSleep(true));
    });
    await settle(async);
    expect(timer.usesSleepSound, isTrue);
    expect(timer.autoSleepEnabled, isTrue);

    async.run((_) {
      timer.debugSetSmartRemaining(const Duration(seconds: 1));
    });
    async.elapse(const Duration(seconds: 1));
    await settle(async);
    expect(player.sleepFadeActive, isTrue);
    expect(host.activePauseCalls, 0, reason: '触发瞬间不能直接硬停');
    expect(shell.stopCalls, 1);
    async.elapse(const Duration(seconds: 2));
    await settle(async);
    final mid = host.activeVolume;
    expect(mid, lessThan(baseline));
    expect(mid, greaterThan(0));
    async.elapse(const Duration(seconds: 3));
    await settle(async);
    expect(player.sleepFadeActive, isFalse);
    expect(host.activePauseCalls, 1);
    expect(host.activeVolume, closeTo(baseline, 0.001));
    timer.dispose();
  });

  test('空闲自动暂停触发时走 5 秒淡出后暂停', () async {
    final player = await makePlayer();
    addTearDown(player.dispose);
    final baseline = host.activeVolume;
    final async = FakeAsync();
    activeFake = async;
    late SleepTimerController timer;
    async.run((_) {
      IdleDetector.noteAppActivity();
      timer = SleepTimerController(player, nowMs: () => 1700000000000 + async.elapsed.inMilliseconds);
      unawaited(timer.setAutoSleep(true, threshold: Duration.zero));
    });
    await settle(async);
    expect(timer.autoSleepEnabled, isTrue);
    async.elapse(const Duration(seconds: 30)); // 空闲检查周期到点
    await settle(async);
    expect(player.sleepFadeActive, isTrue);
    expect(host.activePauseCalls, 0, reason: '触发瞬间不能直接硬停');
    async.elapse(const Duration(seconds: 2));
    await settle(async);
    expect(host.activeVolume, lessThan(baseline));
    expect(host.activeVolume, greaterThan(0));
    async.elapse(const Duration(seconds: 3));
    await settle(async);
    expect(player.sleepFadeActive, isFalse);
    expect(host.activePauseCalls, 1);
    expect(host.activeVolume, closeTo(baseline, 0.001));
    timer.dispose();
  });

  test('勾选播完整首歌：倒计时到点不淡出不暂停，曲末自然播完后暂停并停在原曲', () async {
    final player = await makePlayer();
    addTearDown(player.dispose);
    final baseline = host.activeVolume;
    final async = FakeAsync();
    activeFake = async;
    late SleepTimerController timer;
    async.run((_) {
      timer = SleepTimerController(player, nowMs: () => 1700000000000 + async.elapsed.inMilliseconds);
      timer.setFinishCurrentTrack(true);
      timer.startCountdown(const Duration(seconds: 5));
    });

    async.elapse(const Duration(seconds: 4));
    await settle(async);
    expect(timer.countdownActive, isTrue);
    expect(timer.pendingFinishCurrentTrack, isFalse);
    expect(player.sleepFadeActive, isFalse);
    expect(host.activePauseCalls, 0);
    expect(timer.statusCapsuleText, '00:01 后自动暂停');

    async.elapse(const Duration(seconds: 1));
    await settle(async);
    expect(timer.countdownActive, isFalse);
    expect(timer.pendingFinishCurrentTrack, isTrue);
    expect(timer.active, isTrue);
    expect(timer.statusCapsuleText, '播完整首歌后暂停');
    expect(player.sleepFadeActive, isFalse, reason: '勾选后到点不能提前淡出');
    expect(player.playing, isTrue);
    expect(host.activePauseCalls, 0);
    expect(player.current?.id, 1);
    expect(player.willInterceptTrackEnd?.call(), isTrue);

    // 当前曲自然播完：不切下一首，暂停并回到开头，结束定时与待暂停。
    await Future<void>.delayed(const Duration(milliseconds: 500));
    host.emitCompleted();
    await settle(async);
    expect(player.current?.id, 1);
    expect(player.index, 0);
    expect(player.playing, isFalse);
    expect(host.activePauseCalls, 1);
    expect(host.lastSeekPosition, Duration.zero);
    expect(player.sleepFadeActive, isFalse);
    expect(timer.pendingFinishCurrentTrack, isFalse);
    expect(timer.active, isFalse);
    expect(timer.countdownActive, isFalse);
    expect(host.activeVolume, closeTo(baseline, 0.001));
    timer.dispose();
  });

  test('未开启倒计时时勾选播完整首歌，曲目自然播完不会暂停', () async {
    final player = await makePlayer();
    addTearDown(player.dispose);
    final timer = SleepTimerController(player);
    timer.setFinishCurrentTrack(true);
    expect(timer.finishCurrentTrack, isTrue);
    expect(timer.countdownActive, isFalse);
    expect(timer.pendingFinishCurrentTrack, isFalse);
    expect(timer.active, isFalse);
    expect(player.willInterceptTrackEnd?.call(), isFalse);

    await Future<void>.delayed(const Duration(milliseconds: 500));
    host.emitCompleted();
    await Future<void>.delayed(const Duration(milliseconds: 80));
    expect(player.current?.id, 2);
    expect(timer.pendingFinishCurrentTrack, isFalse);
    expect(timer.active, isFalse);
    expect(host.activePauseCalls, 0);
    timer.dispose();
  });

  test('勾选但倒计时到点时未在播放：直接结束定时，不暂停也不淡出', () async {
    final player = await makePlayer();
    addTearDown(player.dispose);
    await player.toggle(); // 手动暂停
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(player.playing, isFalse);
    final pauseBefore = host.activePauseCalls;

    final async = FakeAsync();
    activeFake = async;
    late SleepTimerController timer;
    async.run((_) {
      timer = SleepTimerController(player, nowMs: () => 1700000000000 + async.elapsed.inMilliseconds);
      timer.setFinishCurrentTrack(true);
      timer.startCountdown(const Duration(seconds: 5));
    });
    async.elapse(const Duration(seconds: 5));
    await settle(async);
    expect(timer.countdownActive, isFalse);
    expect(timer.pendingFinishCurrentTrack, isFalse);
    expect(timer.active, isFalse);
    expect(timer.lastAction, '定时关闭：时间到，已结束定时');
    expect(player.sleepFadeActive, isFalse);
    expect(host.activePauseCalls, pauseBefore);
    timer.dispose();
  });

  test('待暂停期间取消定时：清除待暂停并恢复正常播放', () async {
    final player = await makePlayer();
    addTearDown(player.dispose);
    final async = FakeAsync();
    activeFake = async;
    late SleepTimerController timer;
    async.run((_) {
      timer = SleepTimerController(player, nowMs: () => 1700000000000 + async.elapsed.inMilliseconds);
      timer.setFinishCurrentTrack(true);
      timer.startCountdown(const Duration(seconds: 5));
    });
    async.elapse(const Duration(seconds: 5));
    await settle(async);
    expect(timer.pendingFinishCurrentTrack, isTrue);

    async.run((_) => timer.cancel());
    await settle(async);
    expect(timer.countdownActive, isFalse);
    expect(timer.pendingFinishCurrentTrack, isFalse);
    expect(timer.active, isFalse);
    expect(timer.lastAction, '已取消定时关闭');
    expect(player.willInterceptTrackEnd?.call(), isFalse);
    expect(player.interceptTrackEnd?.call(), isFalse);
    expect(player.playing, isTrue);
    expect(host.activePauseCalls, 0);
    timer.dispose();
  });

  test('待暂停期间重新设置倒计时：清除待暂停并开始新一轮倒计时', () async {
    final player = await makePlayer();
    addTearDown(player.dispose);
    final async = FakeAsync();
    activeFake = async;
    late SleepTimerController timer;
    async.run((_) {
      timer = SleepTimerController(player, nowMs: () => 1700000000000 + async.elapsed.inMilliseconds);
      timer.setFinishCurrentTrack(true);
      timer.startCountdown(const Duration(seconds: 5));
    });
    async.elapse(const Duration(seconds: 5));
    await settle(async);
    expect(timer.pendingFinishCurrentTrack, isTrue);

    async.run((_) => timer.startCountdown(const Duration(minutes: 10)));
    await settle(async);
    expect(timer.countdownActive, isTrue);
    expect(timer.pendingFinishCurrentTrack, isFalse);
    expect(timer.active, isTrue);
    expect(timer.statusCapsuleText, '10:00 后自动暂停');
    expect(player.willInterceptTrackEnd?.call(), isFalse);
    timer.dispose();
  });

  test('待暂停期间开启智能关闭：清除待暂停与勾选项，智能关闭仍走淡出暂停', () async {
    final player = await makePlayer();
    addTearDown(player.dispose);
    final async = FakeAsync();
    activeFake = async;
    final shell = _SleepSoundShell();
    late SleepTimerController timer;
    async.run((_) {
      PlatformShell.debugOverride(shell);
      timer = SleepTimerController(player, nowMs: () => 1700000000000 + async.elapsed.inMilliseconds);
      timer.setFinishCurrentTrack(true);
      timer.startCountdown(const Duration(seconds: 5));
    });
    async.elapse(const Duration(seconds: 5));
    await settle(async);
    expect(timer.pendingFinishCurrentTrack, isTrue);

    async.run((_) {
      unawaited(timer.setAutoSleep(true));
    });
    await settle(async);
    expect(timer.autoSleepEnabled, isTrue);
    expect(timer.countdownActive, isFalse);
    expect(timer.pendingFinishCurrentTrack, isFalse);
    expect(timer.finishCurrentTrack, isFalse);
    expect(timer.active, isTrue);
    expect(player.willInterceptTrackEnd?.call(), isFalse);
    expect(timer.statusCapsuleText, isNot(contains('播完整首歌')));

    // 智能关闭触发仍然走自身的 5 秒淡出暂停。
    async.run((_) => timer.debugSetSmartRemaining(const Duration(seconds: 1)));
    async.elapse(const Duration(seconds: 1));
    await settle(async);
    expect(player.sleepFadeActive, isTrue);
    expect(timer.pendingFinishCurrentTrack, isFalse);
    expect(host.activePauseCalls, 0);
    async.elapse(const Duration(seconds: 5));
    await settle(async);
    expect(player.sleepFadeActive, isFalse);
    expect(host.activePauseCalls, 1);
    timer.dispose();
  });

  test('待暂停期间手动切歌：清除待暂停，下一首正常播放', () async {
    final player = await makePlayer();
    addTearDown(player.dispose);
    final async = FakeAsync();
    activeFake = async;
    late SleepTimerController timer;
    async.run((_) {
      timer = SleepTimerController(player, nowMs: () => 1700000000000 + async.elapsed.inMilliseconds);
      timer.setFinishCurrentTrack(true);
      timer.startCountdown(const Duration(seconds: 5));
    });
    async.elapse(const Duration(seconds: 5));
    await settle(async);
    expect(timer.pendingFinishCurrentTrack, isTrue);

    async.run((_) {
      unawaited(player.next());
    });
    await settle(async);
    expect(player.current?.id, 2);
    expect(timer.pendingFinishCurrentTrack, isFalse);
    expect(timer.active, isFalse);
    expect(player.willInterceptTrackEnd?.call(), isFalse);
    expect(player.interceptTrackEnd?.call(), isFalse);
    expect(player.playing, isTrue);
    expect(host.activePauseCalls, 0);
    timer.dispose();
  });

  test('待暂停期间手动暂停：清除待暂停，恢复播放后正常', () async {
    final player = await makePlayer();
    addTearDown(player.dispose);
    final async = FakeAsync();
    activeFake = async;
    late SleepTimerController timer;
    async.run((_) {
      timer = SleepTimerController(player, nowMs: () => 1700000000000 + async.elapsed.inMilliseconds);
      timer.setFinishCurrentTrack(true);
      timer.startCountdown(const Duration(seconds: 5));
    });
    async.elapse(const Duration(seconds: 5));
    await settle(async);
    expect(timer.pendingFinishCurrentTrack, isTrue);

    async.run((_) {
      unawaited(player.toggle());
    });
    await settle(async);
    expect(player.playing, isFalse);
    expect(player.current?.id, 1);
    expect(timer.pendingFinishCurrentTrack, isFalse);
    expect(timer.active, isFalse);
    expect(player.willInterceptTrackEnd?.call(), isFalse);
    expect(host.activePauseCalls, 1);

    async.run((_) {
      unawaited(player.toggle());
    });
    await settle(async);
    expect(player.playing, isTrue);
    expect(player.current?.id, 1);
    expect(player.willInterceptTrackEnd?.call(), isFalse);
    timer.dispose();
  });

  test('待暂停期间拖动进度：清除待暂停，正常继续播放', () async {
    final player = await makePlayer();
    addTearDown(player.dispose);
    final async = FakeAsync();
    activeFake = async;
    late SleepTimerController timer;
    async.run((_) {
      timer = SleepTimerController(player, nowMs: () => 1700000000000 + async.elapsed.inMilliseconds);
      timer.setFinishCurrentTrack(true);
      timer.startCountdown(const Duration(seconds: 5));
    });
    async.elapse(const Duration(seconds: 5));
    await settle(async);
    expect(timer.pendingFinishCurrentTrack, isTrue);

    async.run((_) {
      unawaited(player.seek(const Duration(seconds: 30)));
    });
    await settle(async);
    expect(timer.pendingFinishCurrentTrack, isFalse);
    expect(timer.active, isFalse);
    expect(player.willInterceptTrackEnd?.call(), isFalse);
    expect(player.playing, isTrue);
    expect(host.lastSeekPosition, const Duration(seconds: 30));
    expect(host.activePauseCalls, 0);
    timer.dispose();
  });

  test('待暂停期间取消勾选：清除待暂停并恢复正常切歌', () async {
    final player = await makePlayer();
    addTearDown(player.dispose);
    final async = FakeAsync();
    activeFake = async;
    late SleepTimerController timer;
    async.run((_) {
      timer = SleepTimerController(player, nowMs: () => 1700000000000 + async.elapsed.inMilliseconds);
      timer.setFinishCurrentTrack(true);
      timer.startCountdown(const Duration(seconds: 5));
    });
    async.elapse(const Duration(seconds: 5));
    await settle(async);
    expect(timer.pendingFinishCurrentTrack, isTrue);

    async.run((_) => timer.setFinishCurrentTrack(false));
    await settle(async);
    expect(timer.finishCurrentTrack, isFalse);
    expect(timer.pendingFinishCurrentTrack, isFalse);
    expect(timer.active, isFalse);
    expect(player.willInterceptTrackEnd?.call(), isFalse);
    expect(player.playing, isTrue);
    expect(host.activePauseCalls, 0);
    timer.dispose();
  });
}
