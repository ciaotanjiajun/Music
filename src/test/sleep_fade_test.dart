import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
// ignore: depend_on_referenced_packages
import 'package:just_audio_platform_interface/just_audio_platform_interface.dart';

import 'package:music/src/framework/platform/noop_shell.dart';
import 'package:music/src/framework/platform/platform_shell.dart';
import 'package:music/src/framework/source/music_source.dart';
import 'package:music/src/models/models.dart';
import 'package:music/src/services/app_settings.dart';
import 'package:music/src/state/player_controller.dart';
import 'package:music/src/state/sleep_timer_controller.dart';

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

Map<String, dynamic> _snap({
  String mode = 'off',
  bool pendingFinishCurrentTrack = false,
  bool finishCurrentTrack = false,
  bool autoSleepEnabled = false,
  bool fadeActive = false,
  String statusCapsuleText = '',
  String smartStatusText = '',
  String panelHintText = '选择时长立即开始计时，到点自动暂停',
  List<Map<String, dynamic>> effects = const [],
}) {
  final smart = autoSleepEnabled;
  return {
    'ok': true,
    'mode': mode,
    'panelMode': smart ? 'smart' : 'manual',
    'showTimeCard': !smart,
    'showSmartGuide': smart,
    'showFinishOption': true,
    'panelHintText': panelHintText,
    'countdownTotalMs': mode == 'countdown' ? 5000 : 0,
    'remainingMs': mode == 'countdown' ? 5000 : 0,
    'finishCurrentTrack': smart || finishCurrentTrack,
    'finishCurrentTrackLocked': smart,
    'pendingFinishCurrentTrack': pendingFinishCurrentTrack,
    'autoSleepEnabled': smart,
    'micMonitorActive': false,
    'useSleepSound': false,
    'idleThresholdMs': 1200000,
    'idleTriggered': false,
    'smartRemainingMs': 0,
    'smartCalmSeconds': 0,
    'noiseBaseline': 0.0,
    'smartStatusText': smartStatusText,
    'statusCapsuleText': statusCapsuleText,
    'lastAction': null,
    'fadeActive': fadeActive,
    'fadeGain': 1.0,
    'active': mode == 'countdown' || pendingFinishCurrentTrack || smart,
    'effects': effects,
  };
}

class _ScriptedBridge implements SleepTimerBridge {
  Map<String, dynamic> current = _snap();
  final List<Map<String, dynamic>> commands = [];
  Map<String, dynamic> Function(Map<String, dynamic> command)? handler;

  @override
  Map<String, dynamic> command(Map<String, dynamic> command) {
    commands.add(Map<String, dynamic>.from(command));
    return handler?.call(command) ?? current;
  }

  @override
  Map<String, dynamic> snapshot() => current;

  List<Map<String, dynamic>> ofType(String type) =>
      commands.where((c) => c['type'] == type).toList();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final originalPlatform = JustAudioPlatform.instance;
  late _FakeAudioHost host;

  setUpAll(() {
    host = _FakeAudioHost();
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

  Future<PlayerController> makePlayer() async {
    final p = PlayerController(_FakeSource());
    await p.playQueue(const [_song1, _song2], 0);
    await Future<void>.delayed(const Duration(milliseconds: 40));
    expect(p.current?.id, 1);
    expect(p.playing, isTrue);
    expect(host.activeVolume, greaterThan(0));
    return p;
  }

  test('Rust 淡出增益经桥接应用到播放器音量，取消效果恢复音量，完成效果执行 hardPause 与回到开头', () async {
    final player = await makePlayer();
    final bridge = _ScriptedBridge();
    final timer = SleepTimerController(player, bridge: bridge);
    addTearDown(() {
      timer.dispose();
      player.dispose();
    });
    final baseline = host.activeVolume;

    bridge.current = _snap(
      mode: 'countdown',
      fadeActive: true,
      statusCapsuleText: '00:05 后自动暂停',
      panelHintText: '剩余 00:05 后自动暂停播放',
      effects: [
        {'type': 'sleep_fade_apply', 'gain': 0.5, 'active': true},
      ],
    );
    timer.startCountdown(const Duration(seconds: 5));
    await Future<void>.delayed(const Duration(milliseconds: 30));
    expect(player.sleepFadeActive, isTrue);
    expect(player.sleepFadeGain, closeTo(0.5, 1e-6));
    expect(host.activeVolume, lessThan(baseline));

    // 取消淡出：只应用 Rust 给出的 sleep_fade_cancel，音量恢复正常。
    bridge.current = _snap(effects: [
      {'type': 'sleep_fade_cancel'},
    ]);
    timer.cancel();
    bridge.current = _snap();
    await Future<void>.delayed(const Duration(milliseconds: 30));
    expect(player.sleepFadeActive, isFalse);
    expect(host.activeVolume, closeTo(baseline, 0.001));

    // 到点效果：先加 0 增益，再 hardPause，再回到开头。
    final completion = _snap(effects: [
      {'type': 'sleep_fade_apply', 'gain': 0.0, 'active': true},
      {'type': 'hard_pause'},
      {'type': 'seek_zero'},
    ]);
    bridge.handler = (cmd) {
      if (cmd['type'] == 'start_countdown') return completion;
      return bridge.current;
    };
    final pausesBefore = host.activePauseCalls;
    timer.startCountdown(const Duration(seconds: 5));
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(host.activePauseCalls, greaterThan(pausesBefore));
    expect(player.sleepFadeActive, isFalse);
    expect(player.playing, isFalse);
    expect(host.lastSeekPosition, Duration.zero);
  });

  test('待暂停状态拦截曲目自然播完：不切下一首，应用 hardPause 与回到开头', () async {
    final player = await makePlayer();
    final bridge = _ScriptedBridge();
    bridge.current = _snap(
      pendingFinishCurrentTrack: true,
      finishCurrentTrack: true,
      statusCapsuleText: '播完整首歌后暂停',
      panelHintText: '播完整首歌后暂停',
    );
    bridge.handler = (cmd) {
      if (cmd['type'] == 'track_completed') {
        bridge.current = _snap();
        return _snap(effects: [
          {'type': 'hard_pause'},
          {'type': 'seek_zero'},
        ]);
      }
      if (cmd['type'] == 'user_transport_action') return _snap();
      return bridge.current;
    };
    final timer = SleepTimerController(player, bridge: bridge);
    addTearDown(() {
      timer.dispose();
      player.dispose();
    });
    expect(player.willInterceptTrackEnd?.call(), isTrue);

    // 等待真实播放时间越过 completed 防旧事件门槛后再触发自然播完。
    await Future<void>.delayed(const Duration(milliseconds: 450));
    host.emitCompleted();
    await Future<void>.delayed(const Duration(milliseconds: 80));
    await Future<void>.delayed(const Duration(milliseconds: 80));

    expect(bridge.ofType('track_completed'), hasLength(1));
    expect(player.current?.id, 1, reason: '待暂停时曲目自然播完不能自动切到下一首');
    expect(player.playing, isFalse);
    expect(host.activePauseCalls, greaterThan(0));
    expect(host.lastSeekPosition, Duration.zero);
  });

  test('勾选但未进入待暂停时不拦截：取消勾选/用户手动操作只转发命令并解除拦截', () async {
    final player = await makePlayer();
    final bridge = _ScriptedBridge();
    bridge.current = _snap(finishCurrentTrack: true);
    bridge.handler = (cmd) {
      if (cmd['type'] == 'user_transport_action') {
        bridge.current = _snap(finishCurrentTrack: true);
        return bridge.current;
      }
      return bridge.current;
    };
    final timer = SleepTimerController(player, bridge: bridge);
    addTearDown(() {
      timer.dispose();
      player.dispose();
    });

    // 未开启倒计时仅勾选：Rust 快照不是待暂停，播放器不能拦截自然播完。
    expect(player.willInterceptTrackEnd?.call(), isFalse);
    expect(player.interceptTrackEnd?.call(), isFalse);

    // 待暂停期间用户手动暂停：播放器上报 user_transport_action，Rust 清待暂停。
    bridge.current = _snap(
      pendingFinishCurrentTrack: true,
      finishCurrentTrack: true,
      statusCapsuleText: '播完整首歌后暂停',
    );
    await Future<void>.delayed(const Duration(milliseconds: 220));
    expect(player.willInterceptTrackEnd?.call(), isTrue);
    bridge.commands.clear();
    await player.toggle();
    await Future<void>.delayed(const Duration(milliseconds: 30));
    expect(bridge.ofType('user_transport_action'), isNotEmpty);
    expect(timer.pendingFinishCurrentTrack, isFalse);
    expect(player.willInterceptTrackEnd?.call(), isFalse);
  });

  test('智能关闭触发快照进入待暂停：无淡出效果，播完整首歌后暂停一次且不切下一首', () async {
    final player = await makePlayer();
    final bridge = _ScriptedBridge();
    bridge.current = _snap();
    bridge.handler = (cmd) {
      if (cmd['type'] == 'set_auto_sleep') {
        bridge.current = _snap(
          autoSleepEnabled: true,
          pendingFinishCurrentTrack: true,
          finishCurrentTrack: true,
          statusCapsuleText: '播完整首歌后暂停',
          panelHintText: '播完整首歌后暂停',
          effects: [
            {'type': 'stop_sleep_sound'},
          ],
        );
        return bridge.current;
      }
      if (cmd['type'] == 'track_completed') {
        bridge.current = _snap();
        return _snap(effects: [
          {'type': 'hard_pause'},
          {'type': 'seek_zero'},
        ]);
      }
      if (cmd['type'] == 'user_transport_action') {
        bridge.current = _snap();
        return bridge.current;
      }
      if (cmd['type'] == 'playback_state' || cmd['type'] == 'reset') {
        return bridge.current;
      }
      return bridge.current;
    };
    final timer = SleepTimerController(player, bridge: bridge);
    addTearDown(() {
      timer.dispose();
      player.dispose();
    });
    final ok =
        await timer.setAutoSleep(true, threshold: const Duration(minutes: 20));
    expect(ok, isTrue);
    await Future<void>.delayed(const Duration(milliseconds: 30));
    expect(timer.panelMode, 'smart');
    expect(timer.showFinishOption, isTrue);
    expect(timer.finishCurrentTrackLocked, isTrue);
    expect(timer.finishCurrentTrack, isTrue);
    expect(timer.pendingFinishCurrentTrack, isTrue);
    expect(timer.statusCapsuleText, '播完整首歌后暂停');
    expect(player.sleepFadeActive, isFalse);
    expect(host.activeVolume, greaterThan(0));
    expect(player.willInterceptTrackEnd?.call(), isTrue);

    // 当前曲自然播完：hardPause + seek zero，不切换到下一首。
    await Future<void>.delayed(const Duration(milliseconds: 450));
    host.emitCompleted();
    await Future<void>.delayed(const Duration(milliseconds: 80));
    await Future<void>.delayed(const Duration(milliseconds: 80));
    expect(bridge.ofType('track_completed'), hasLength(1));
    expect(player.current?.id, 1, reason: '智能关闭待暂停不能自动切到下一首');
    expect(player.playing, isFalse);
    expect(host.activePauseCalls, greaterThan(0));
    expect(host.lastSeekPosition, Duration.zero);
  });

  test('智能关闭待暂停期间切换歌曲或手动暂停会取消待暂停', () async {
    final player = await makePlayer();
    final bridge = _ScriptedBridge();
    bridge.current = _snap(
      autoSleepEnabled: true,
      pendingFinishCurrentTrack: true,
      finishCurrentTrack: true,
      statusCapsuleText: '播完整首歌后暂停',
      panelHintText: '播完整首歌后暂停',
    );
    bridge.handler = (cmd) {
      if (cmd['type'] == 'user_transport_action') {
        bridge.current = _snap();
        return bridge.current;
      }
      return bridge.current;
    };
    final timer = SleepTimerController(player, bridge: bridge);
    addTearDown(() {
      timer.dispose();
      player.dispose();
    });
    await Future<void>.delayed(const Duration(milliseconds: 220));
    expect(player.willInterceptTrackEnd?.call(), isTrue);
    bridge.commands.clear();
    await player.toggle();
    await Future<void>.delayed(const Duration(milliseconds: 30));
    expect(bridge.ofType('user_transport_action'), isNotEmpty);
    expect(timer.pendingFinishCurrentTrack, isFalse);
    expect(player.willInterceptTrackEnd?.call(), isFalse);
  });
}
