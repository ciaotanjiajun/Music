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

class _SleepSoundShell extends NoopShell {
  int stopCalls = 0;
  double? level = 0.42;

  @override
  bool get hasSleepSound => true;

  @override
  Future<bool> startSleepSound() async => true;

  @override
  double? takeSleepSoundLevel() => level;

  @override
  Future<void> stopSleepSound() async {
    stopCalls++;
  }
}

/// 记录型桥：验证 Dart 只转发命令/轮询快照并原样渲染 Rust 结果，不持有状态机。
class _RecordingBridge implements SleepTimerBridge {
  final List<Map<String, dynamic>> commands = [];
  int snapshotCalls = 0;
  Map<String, dynamic> current = _snapshot();
  Map<String, dynamic> Function(Map<String, dynamic> command)? handler;

  @override
  Map<String, dynamic> command(Map<String, dynamic> command) {
    commands.add(Map<String, dynamic>.from(command));
    return handler?.call(command) ?? current;
  }

  @override
  Map<String, dynamic> snapshot() {
    snapshotCalls++;
    return current;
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
  bool micMonitorActive = false,
  bool useSleepSound = false,
  int idleThresholdMs = 1200000,
  String smartStatusText = '',
  String statusCapsuleText = '',
  String? panelHintText,
  String? lastAction,
  bool fadeActive = false,
  double fadeGain = 1.0,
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
    'panelHintText': panelHintText ??
        (pendingFinishCurrentTrack
            ? '播完整首歌后暂停'
            : mode == 'countdown'
                ? '剩余 05:00 后自动暂停播放'
                : '选择时长立即开始计时，到点自动暂停'),
    'countdownTotalMs': countdownTotalMs,
    'remainingMs': remainingMs,
    'finishCurrentTrack': smart || finishCurrentTrack,
    'finishCurrentTrackLocked': smart,
    'pendingFinishCurrentTrack': pendingFinishCurrentTrack,
    'autoSleepEnabled': smart,
    'micMonitorActive': micMonitorActive,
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
    'active': mode == 'countdown' || pendingFinishCurrentTrack || smart,
    'effects': effects,
  };
}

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

  test('真实 FFI：三符号可用、快照完整、Rust 内部定时线程自行推进到点淡出暂停', () async {
    RustCore.ensureSleepTimerAvailable();
    expect(RustCore.sleepTimerAvailable, isTrue);
    expect(
      RustCore.sleepTimerSymbols,
      containsAll([
        'sleep_timer_command',
        'sleep_timer_snapshot',
        'sleep_timer_free_string',
      ]),
    );
    final reset = RustCore.sleepTimerCommand({'type': 'reset'});
    expect(reset['ok'], isTrue);
    expect(reset['mode'], 'off');
    expect(reset['panelMode'], 'manual');
    expect(reset['finishCurrentTrack'], isFalse);
    expect(reset['pendingFinishCurrentTrack'], isFalse);
    expect(reset.containsKey('effects'), isTrue);

    final started = RustCore.sleepTimerCommand(
      {'type': 'start_countdown', 'totalMs': 600000},
    );
    expect(started['mode'], 'countdown');
    expect(started['countdownTotalMs'], 600000);
    expect(started['remainingMs'], 600000);
    expect(started['statusCapsuleText'], '10:00 后自动暂停');

    // 等待真实时间流逝后直接读 snapshot，不发送任何 tick 命令。
    await Future<void>.delayed(const Duration(milliseconds: 130));
    final polled = RustCore.sleepTimerSnapshot();
    expect(polled['mode'], 'countdown');
    expect(polled['remainingMs'] as int, lessThan(600000));
    expect(
      RustCore.sleepTimerCommand({'type': 'tick'}),
      isA<Map<String, dynamic>>(),
    );

    // 350ms 倒计时：Rust 内部定时线程必须在无人调用 tick 的情况下自行结束并 hard_pause。
    final short = RustCore.sleepTimerCommand(
      {'type': 'start_countdown', 'totalMs': 350},
    );
    expect(short['fadeActive'], isTrue);
    await Future<void>.delayed(const Duration(milliseconds: 560));
    final done = RustCore.sleepTimerSnapshot();
    expect(done['mode'], 'off');
    expect(done['fadeActive'], isFalse);
    final effects = (done['effects'] as List)
        .map((e) => Map<String, dynamic>.from(e as Map))
        .toList();
    expect(effects.any((e) => e['type'] == 'hard_pause'), isTrue);
    expect(done.toString(), isNot(contains('播完当前歌曲后自动暂停')));
    RustCore.sleepTimerCommand({'type': 'reset'});
  });

  testWidgets('薄桥接：UI 操作只转发命令，剩余时间只随轮询 Rust 快照更新', (tester) async {
    final bridge = _RecordingBridge();
    var current = _snapshot(
      mode: 'countdown',
      countdownTotalMs: 300000,
      remainingMs: 300000,
      statusCapsuleText: '05:00 后自动暂停',
      panelHintText: '剩余 05:00 后自动暂停播放',
    );
    bridge.current = current;
    final player = PlayerController(_FakeSource());
    final timer = SleepTimerController(player, bridge: bridge);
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
    expect(timer.remaining, const Duration(minutes: 5));

    // 勾选只转发 toggle 命令，不能附带 cancel 或独立模式命令，也不能取消倒计时。
    current = _snapshot(
      mode: 'countdown',
      countdownTotalMs: 300000,
      remainingMs: 295000,
      finishCurrentTrack: true,
      statusCapsuleText: '04:55 后自动暂停',
      panelHintText: '剩余 04:55 后自动暂停播放',
    );
    bridge.current = current;
    bridge.commands.clear();
    timer.toggleFinishCurrentTrack();
    expect(bridge.commands.single['type'], 'toggle_finish_current_track');
    expect(bridge.ofType('cancel'), isEmpty);
    expect(timer.finishCurrentTrack, isTrue);
    expect(timer.countdownActive, isTrue);
    expect(timer.remaining, const Duration(seconds: 295));

    // Dart 时钟流逝 2 秒但 Rust 快照未变：剩余时间绝不由 Dart 自行递减。
    await tester.pump(const Duration(seconds: 2));
    expect(timer.remaining, const Duration(seconds: 295));
    expect(bridge.ofType('tick'), isEmpty);
    expect(bridge.snapshotCalls, greaterThan(0));

    // Rust 侧给出新快照（例如 04:50）后，轮询直接刷新缓存与 UI。
    current = _snapshot(
      mode: 'countdown',
      countdownTotalMs: 300000,
      remainingMs: 290000,
      finishCurrentTrack: true,
      statusCapsuleText: '04:50 后自动暂停',
      panelHintText: '剩余 04:50 后自动暂停播放',
    );
    bridge.current = current;
    timer.debugPollSnapshot();
    await tester.pump();
    expect(timer.remaining, const Duration(seconds: 290));
    expect(timer.statusCapsuleText, '04:50 后自动暂停');
    expect(bridge.ofType('tick'), isEmpty);

    // 取消只转发 cancel。
    bridge.commands.clear();
    timer.cancel();
    expect(bridge.commands.single['type'], 'cancel');
  });

  testWidgets('薄桥接：勾选未进入待暂停时不拦截曲目结束，待暂停才拦截上报', (tester) async {
    final bridge = _RecordingBridge();
    bridge.handler = (_) => bridge.current;
    final player = PlayerController(_FakeSource());
    final timer = SleepTimerController(player, bridge: bridge);
    addTearDown(() {
      timer.dispose();
      player.dispose();
    });

    // 定时未开启但勾选项为 true：不是待暂停，绝不能拦截自然播完。
    bridge.current = _snapshot(finishCurrentTrack: true);
    timer.debugPollSnapshot();
    await tester.pump();
    expect(timer.finishCurrentTrack, isTrue);
    expect(timer.pendingFinishCurrentTrack, isFalse);
    expect(player.willInterceptTrackEnd?.call(), isFalse);
    expect(player.interceptTrackEnd?.call(), isFalse);
    expect(bridge.ofType('track_completed'), isEmpty);

    // 倒计时到点后 Rust 快照进入待暂停状态。
    bridge.current = _snapshot(
      pendingFinishCurrentTrack: true,
      finishCurrentTrack: true,
      statusCapsuleText: '播完整首歌后暂停',
      panelHintText: '播完整首歌后暂停',
    );
    timer.debugPollSnapshot();
    await tester.pump();
    expect(timer.pendingFinishCurrentTrack, isTrue);
    expect(player.willInterceptTrackEnd?.call(), isTrue);

    final completedSnapshot = _snapshot(effects: [
      {'type': 'hard_pause'},
      {'type': 'seek_zero'},
    ]);
    bridge.handler = (cmd) {
      if (cmd['type'] == 'track_completed') return completedSnapshot;
      if (cmd['type'] == 'user_transport_action') {
        bridge.current = _snapshot(finishCurrentTrack: true);
        return bridge.current;
      }
      return bridge.current;
    };
    expect(player.interceptTrackEnd?.call(), isTrue);
    expect(bridge.ofType('track_completed'), hasLength(1));
    await tester.pump();
    await tester.pump();
    expect(timer.pendingFinishCurrentTrack, isFalse);
    expect(bridge.ofType('user_transport_action'), isNotEmpty);
  });

  testWidgets('薄桥接：效果列表原样应用到播放器与平台壳', (tester) async {
    final shell = _SleepSoundShell();
    PlatformShell.debugOverride(shell);
    final bridge = _RecordingBridge();
    final player = PlayerController(_FakeSource());
    final timer = SleepTimerController(player, bridge: bridge);
    addTearDown(() {
      timer.dispose();
      player.dispose();
    });
    await tester.pump();

    bridge.current = _snapshot(
      mode: 'countdown',
      countdownTotalMs: 5000,
      remainingMs: 5000,
      fadeActive: true,
      fadeGain: 0.5,
      statusCapsuleText: '00:05 后自动暂停',
      panelHintText: '剩余 00:05 后自动暂停播放',
      effects: [
        {'type': 'sleep_fade_apply', 'gain': 0.5, 'active': true},
      ],
    );
    timer.startCountdown(const Duration(seconds: 5));
    await tester.pump();
    expect(player.sleepFadeActive, isTrue);
    expect(player.sleepFadeGain, closeTo(0.5, 1e-6));

    bridge.current = _snapshot(effects: [
      {'type': 'sleep_fade_cancel'},
    ]);
    timer.cancel();
    await tester.pump();
    expect(player.sleepFadeActive, isFalse);

    bridge.current = _snapshot(
      mode: 'countdown',
      countdownTotalMs: 5000,
      remainingMs: 5000,
      effects: [
        {'type': 'sleep_fade_apply', 'gain': 0.25, 'active': true},
        {'type': 'hard_pause'},
        {'type': 'seek_zero'},
        {'type': 'stop_sleep_sound'},
      ],
    );
    timer.startCountdown(const Duration(seconds: 5));
    // 真实 Rust 快照中的 effects 是一次性的：命令返回后下一个快照不再重复携带。
    bridge.current = _snapshot();
    await tester.pump();
    await tester.pump();
    expect(player.sleepFadeActive, isFalse);
    expect(player.sleepFadeGain, closeTo(1.0, 1e-6));
    expect(shell.stopCalls, greaterThan(0));
    expect(timer.snapshot.effects, isEmpty);
  });

  testWidgets('薄桥接：智能关闭命令携带平台能力与阈值，快照面板状态原样透传', (tester) async {
    final bridge = _RecordingBridge();
    bridge.handler = (command) {
      if (command['type'] == 'set_auto_sleep') {
        bridge.current = _snapshot(
          autoSleepEnabled: true,
          idleThresholdMs: 1800000,
          smartStatusText: '无操作 30 分钟后自动暂停',
          statusCapsuleText: '无操作 30 分钟后自动暂停',
          panelHintText: '',
        );
      }
      return bridge.current;
    };
    final player = PlayerController(_FakeSource());
    final timer = SleepTimerController(player, bridge: bridge);
    addTearDown(() {
      timer.dispose();
      player.dispose();
    });

    bridge.commands.clear();
    final ok =
        await timer.setAutoSleep(true, threshold: const Duration(minutes: 30));
    expect(ok, isTrue);
    final cmd = bridge.ofType('set_auto_sleep').single;
    expect(cmd['enabled'], isTrue);
    expect(cmd['useSleepSound'], isFalse);
    expect(cmd['thresholdMs'], 1800000);
    expect(timer.autoSleepEnabled, isTrue);
    expect(timer.panelMode, 'smart');
    expect(timer.showTimeCard, isFalse);
    expect(timer.showSmartGuide, isTrue);
    expect(timer.showFinishOption, isTrue);
    expect(timer.finishCurrentTrackLocked, isTrue);
    expect(timer.finishCurrentTrack, isTrue);
    expect(timer.smartStatusText, '无操作 30 分钟后自动暂停');
    expect(timer.statusCapsuleText, '无操作 30 分钟后自动暂停');
    expect(timer.statusCapsuleText, isNot(contains('播完当前歌曲后自动暂停')));
  });

  testWidgets('薄桥接：输入活动与声音强度仅作为系统桥接上报 Rust，不发送 tick', (tester) async {
    final shell = _SleepSoundShell();
    PlatformShell.debugOverride(shell);
    final bridge = _RecordingBridge();
    bridge.current = _snapshot(
      autoSleepEnabled: true,
      micMonitorActive: true,
      useSleepSound: true,
      smartStatusText: '播放时自动检测睡眠状态',
      statusCapsuleText: '播放时自动检测睡眠状态',
      panelHintText: '',
    );
    final player = PlayerController(_FakeSource());
    final timer = SleepTimerController(player, bridge: bridge);
    addTearDown(() {
      timer.dispose();
      player.dispose();
    });

    bridge.commands.clear();
    timer.noteUserActivity();
    expect(bridge.ofType('user_activity'), hasLength(1));

    await tester.pump(const Duration(seconds: 1));
    final levels = bridge.ofType('sound_level');
    expect(levels, isNotEmpty);
    expect(levels.last['level'], 0.42);
    expect(bridge.ofType('tick'), isEmpty);
  });
}
