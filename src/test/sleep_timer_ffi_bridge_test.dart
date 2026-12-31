import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
// ignore: depend_on_referenced_packages
import 'package:just_audio_platform_interface/just_audio_platform_interface.dart';

import 'package:music/src/framework/platform/noop_shell.dart';
import 'package:music/src/framework/platform/platform_shell.dart';
import 'package:music/src/framework/source/music_source.dart';
import 'package:music/src/services/rust_core.dart';
import 'package:music/src/state/player_controller.dart';
import 'package:music/src/state/sleep_timer_controller.dart';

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

class _FakeAudioHost {
  _FakeAudioPlayerPlatform? lastActive;
  final List<_FakeAudioPlayerPlatform> all = [];
  double get activeVolume => lastActive?.currentVolume ?? 0;
  int get activePauseCalls => lastActive?.pauseCalls ?? 0;
  Duration? get lastSeekPosition => lastActive?.lastSeekPosition;
}

class _FakeJustAudioPlatform extends JustAudioPlatform {
  _FakeJustAudioPlatform(this.host);
  final _FakeAudioHost host;
  final Map<String, _FakeAudioPlayerPlatform> players = {};

  @override
  Future<AudioPlayerPlatform> init(InitRequest request) async {
    final player = _FakeAudioPlayerPlatform(request.id, host);
    players[request.id] = player;
    host.all.add(player);
    return player;
  }

  @override
  Future<DisposePlayerResponse> disposePlayer(DisposePlayerRequest request) async {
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

  @override
  Future<LoadResponse> load(LoadRequest request) async {
    Timer.run(() => _emit(ProcessingStateMessage.ready, Duration.zero));
    return LoadResponse(duration: const Duration(minutes: 3));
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
    host.lastActive ??= this;
    return SetVolumeResponse();
  }

  @override
  Future<SetSpeedResponse> setSpeed(SetSpeedRequest request) async => SetSpeedResponse();
  @override
  Future<SetPitchResponse> setPitch(SetPitchRequest request) async => SetPitchResponse();
  @override
  Future<SetSkipSilenceResponse> setSkipSilence(SetSkipSilenceRequest request) async =>
      SetSkipSilenceResponse();
  @override
  Future<SetLoopModeResponse> setLoopMode(SetLoopModeRequest request) async =>
      SetLoopModeResponse();
  @override
  Future<SetShuffleModeResponse> setShuffleMode(SetShuffleModeRequest request) async =>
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

/// 记录型桥：验证 Dart 只转发命令并原样渲染 Rust 快照。
class _RecordingBridge implements SleepTimerBridge {
  final List<Map<String, dynamic>> commands = [];
  final List<int> nowMsValues = [];
  Map<String, dynamic> Function(Map<String, dynamic> command)? handler;

  @override
  Map<String, dynamic> command(Map<String, dynamic> command, int nowMs) {
    commands.add(Map<String, dynamic>.from(command));
    nowMsValues.add(nowMs);
    return handler?.call(command) ?? _snapshot();
  }

  List<Map<String, dynamic>> ofType(String type) =>
      commands.where((c) => c['type'] == type).toList();
}

Map<String, dynamic> _snapshot({
  String mode = 'off',
  int countdownTotalMs = 0,
  int remainingMs = 0,
  bool finishCurrentTrack = false,
  bool pendingFinishCurrentTrack = false,
  bool autoSleepEnabled = false,
  bool useSleepSound = false,
  int idleThresholdMs = 1200000,
  String smartStatusText = '',
  String statusCapsuleText = '',
  String? lastAction,
  bool fadeActive = false,
  double fadeGain = 1.0,
  List<Map<String, dynamic>> effects = const [],
}) =>
    {
      'ok': true,
      'mode': mode,
      'countdownTotalMs': countdownTotalMs,
      'remainingMs': remainingMs,
      'finishCurrentTrack': finishCurrentTrack,
      'pendingFinishCurrentTrack': pendingFinishCurrentTrack,
      'autoSleepEnabled': autoSleepEnabled,
      'micMonitorActive': false,
      'useSleepSound': useSleepSound,
      'idleThresholdMs': idleThresholdMs,
      'idleTriggered': false,
      'smartRemainingMs': 0,
      'smartCalmSeconds': 0,
      'noiseBaseline': 0.0,
      'smartStatusText': smartStatusText,
      'statusCapsuleText': statusCapsuleText,
      'lastAction': lastAction,
      'fadeActive': fadeActive,
      'fadeGain': fadeGain,
      'active': mode == 'countdown' || pendingFinishCurrentTrack || autoSleepEnabled,
      'effects': effects,
    };

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _FakeAudioHost host;
  final originalPlatform = JustAudioPlatform.instance;

  setUpAll(() {
    host = _FakeAudioHost();
    JustAudioPlatform.instance = _FakeJustAudioPlatform(host);
  });

  tearDownAll(() {
    JustAudioPlatform.instance = originalPlatform;
  });

  setUp(() {
    PlatformShell.debugOverride(NoopShell());
  });

  tearDown(() {
    PlatformShell.debugOverride(null);
  });

  test('真实 FFI：Rust 核心导出睡眠定时符号并返回完整快照', () {
    RustCore.ensureSleepTimerAvailable();
    expect(RustCore.sleepTimerAvailable, isTrue);
    final reset = RustCore.sleepTimerCommand({'type': 'reset'}, 1000000);
    expect(reset['ok'], isTrue);
    expect(reset['mode'], 'off');
    expect(reset['finishCurrentTrack'], isFalse);
    expect(reset['pendingFinishCurrentTrack'], isFalse);
    expect(reset.containsKey('effects'), isTrue);

    final started = RustCore.sleepTimerCommand(
      {'type': 'start_countdown', 'totalMs': 600000},
      1000000,
    );
    expect(started['mode'], 'countdown');
    expect(started['countdownTotalMs'], 600000);
    expect(started['remainingMs'], 600000);
    expect(started['statusCapsuleText'], '10:00 后自动暂停');

    final ticked = RustCore.sleepTimerCommand({'type': 'tick'}, 1006000);
    expect(ticked['remainingMs'], 594000);
    expect(ticked['statusCapsuleText'], '09:54 后自动暂停');
    RustCore.sleepTimerCommand({'type': 'reset'}, 0);
  });

  testWidgets('薄桥接：UI 操作只转发命令，快照字段原样渲染且不做 Dart 倒计时递减', (tester) async {
    final bridge = _RecordingBridge();
    var now = 5000000;
    var current = _snapshot(
      mode: 'countdown',
      countdownTotalMs: 300000,
      remainingMs: 300000,
      statusCapsuleText: '05:00 后自动暂停',
    );
    bridge.handler = (_) => current;
    final player = PlayerController(_FakeSource());
    final timer = SleepTimerController(player,
        bridge: bridge, nowMs: () => now);
    addTearDown(() {
      timer.dispose();
      player.dispose();
    });

    // 启动：reset 后上报播放状态，没有 Dart 内部状态机初始化。
    expect(bridge.commands.first['type'], 'reset');
    expect(bridge.ofType('playback_state'), isNotEmpty);

    bridge.commands.clear();
    timer.startCountdown(const Duration(minutes: 5));
    expect(bridge.ofType('start_countdown').single['totalMs'], 300000);
    expect(bridge.nowMsValues.last, now);
    expect(timer.remaining, const Duration(minutes: 5));

    // 勾选只转发 toggle 命令，不能附带 cancel 或独立模式命令。
    current = _snapshot(
      mode: 'countdown',
      countdownTotalMs: 300000,
      remainingMs: 295000,
      finishCurrentTrack: true,
      statusCapsuleText: '04:55 后自动暂停',
    );
    bridge.commands.clear();
    timer.toggleFinishCurrentTrack();
    expect(bridge.commands.single['type'], 'toggle_finish_current_track');
    expect(bridge.ofType('cancel'), isEmpty);
    expect(timer.finishCurrentTrack, isTrue);
    expect(timer.countdownActive, isTrue);
    expect(timer.remaining, const Duration(seconds: 295));

    // 时间推进 10 秒：Dart 只发 tick 命令，剩余时间仍完全来自 Rust 快照。
    now += 10000;
    bridge.commands.clear();
    await tester.pump(const Duration(seconds: 1));
    expect(bridge.ofType('tick'), isNotEmpty);
    expect(bridge.nowMsValues.where((v) => v == now), isNotEmpty);
    expect(timer.remaining, const Duration(seconds: 295));

    // 新快照由 Rust 计算返回（例如 04:50），桥接层直接渲染。
    current = _snapshot(
      mode: 'countdown',
      countdownTotalMs: 300000,
      remainingMs: 290000,
      finishCurrentTrack: true,
      statusCapsuleText: '04:50 后自动暂停',
    );
    now += 5000;
    await tester.pump(const Duration(seconds: 1));
    expect(timer.remaining, const Duration(seconds: 290));
    expect(timer.statusCapsuleText, '04:50 后自动暂停');

    // 取消只转发 cancel。
    bridge.commands.clear();
    timer.cancel();
    expect(bridge.commands.single['type'], 'cancel');
  });

  testWidgets('薄桥接：曲目结束仅在 Rust 快照处于待暂停时拦截并上报', (tester) async {
    final bridge = _RecordingBridge();
    var current = _snapshot();
    bridge.handler = (_) => current;
    final player = PlayerController(_FakeSource());
    final timer = SleepTimerController(player, bridge: bridge, nowMs: () => 1);
    addTearDown(() {
      timer.dispose();
      player.dispose();
    });

    expect(player.interceptTrackEnd?.call(), isFalse);
    expect(bridge.ofType('track_completed'), isEmpty);

    current = _snapshot(
      pendingFinishCurrentTrack: true,
      finishCurrentTrack: true,
      statusCapsuleText: '播完整首歌后暂停',
    );
    await tester.pump(const Duration(seconds: 1));
    expect(timer.pendingFinishCurrentTrack, isTrue);
    expect(player.willInterceptTrackEnd?.call(), isTrue);
    final completedSnapshot = _snapshot(effects: [
      {'type': 'hard_pause'},
      {'type': 'seek_zero'},
    ]);
    bridge.handler = (cmd) {
      if (cmd['type'] == 'track_completed') return completedSnapshot;
      if (cmd['type'] == 'user_transport_action') return _snapshot();
      return current;
    };
    expect(player.interceptTrackEnd?.call(), isTrue);
    expect(bridge.ofType('track_completed'), hasLength(1));
    await tester.pump();
    await tester.pump();
    expect(bridge.ofType('user_transport_action'), isNotEmpty);
  });

  testWidgets('薄桥接：效果列表应用到播放器（睡眠淡出增益、取消淡出、hardPause/seek0）', (tester) async {
    final bridge = _RecordingBridge();
    var current = _snapshot();
    bridge.handler = (_) => current;
    final player = PlayerController(_FakeSource());
    final timer = SleepTimerController(player, bridge: bridge, nowMs: () => 1000);
    addTearDown(() {
      timer.dispose();
      player.dispose();
    });
    await tester.pump();

    current = _snapshot(
      mode: 'countdown',
      countdownTotalMs: 5000,
      remainingMs: 5000,
      fadeActive: true,
      fadeGain: 0.5,
      statusCapsuleText: '00:05 后自动暂停',
      effects: [
        {'type': 'sleep_fade_apply', 'gain': 0.5, 'active': true},
      ],
    );
    timer.startCountdown(const Duration(seconds: 5));
    await tester.pump();
    expect(player.sleepFadeActive, isTrue);

    current = _snapshot(effects: [
      {'type': 'sleep_fade_cancel'},
    ]);
    timer.cancel();
    await tester.pump();
    expect(player.sleepFadeActive, isFalse);

    current = _snapshot(
      pendingFinishCurrentTrack: true,
      finishCurrentTrack: true,
      statusCapsuleText: '播完整首歌后暂停',
    );
    timer.startCountdown(const Duration(seconds: 1));
    await tester.pump();
    await tester.pump();
    expect(timer.pendingFinishCurrentTrack, isTrue);
    bridge.handler = (cmd) {
      if (cmd['type'] == 'track_completed') {
        return _snapshot(effects: [
          {'type': 'hard_pause'},
          {'type': 'seek_zero'},
        ]);
      }
      if (cmd['type'] == 'user_transport_action') return _snapshot();
      return current;
    };
    expect(player.interceptTrackEnd?.call(), isTrue);
    await tester.pump();
    await tester.pump();
    expect(bridge.ofType('user_transport_action'), isNotEmpty);
  });

  testWidgets('薄桥接：智能关闭命令携带平台能力与阈值，快照文案原样透传', (tester) async {
    final bridge = _RecordingBridge();
    var current = _snapshot();
    bridge.handler = (command) {
      if (command['type'] == 'set_auto_sleep') {
        current = _snapshot(
          autoSleepEnabled: true,
          idleThresholdMs: 1800000,
          smartStatusText: '无操作 30 分钟后自动暂停',
          statusCapsuleText: '无操作 30 分钟后自动暂停',
        );
      }
      return current;
    };
    final player = PlayerController(_FakeSource());
    final timer = SleepTimerController(player, bridge: bridge, nowMs: () => 42);
    addTearDown(() {
      timer.dispose();
      player.dispose();
    });

    bridge.commands.clear();
    final ok = await timer.setAutoSleep(true, threshold: const Duration(minutes: 30));
    expect(ok, isTrue);
    final cmd = bridge.ofType('set_auto_sleep').single;
    expect(cmd['enabled'], isTrue);
    expect(cmd['useSleepSound'], isFalse);
    expect(cmd['thresholdMs'], 1800000);
    expect(timer.autoSleepEnabled, isTrue);
    expect(timer.smartStatusText, '无操作 30 分钟后自动暂停');
    expect(timer.statusCapsuleText, '无操作 30 分钟后自动暂停');
    expect(timer.statusCapsuleText, isNot(contains('播完当前歌曲后自动暂停')));
  });
}
