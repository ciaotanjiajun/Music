import 'dart:async';
import 'dart:isolate';

import 'package:flutter/foundation.dart';

import '../framework/platform/platform_shell.dart';
import '../services/rust_core.dart';
import 'player_controller.dart';

/// 睡眠定时 FFI 桥：生产实现只调用 Rust 核心命令入口与快照入口；
/// 测试可注入记录/桩实现。桥不持有任何计时或状态机逻辑。
abstract class SleepTimerBridge {
  Map<String, dynamic> command(Map<String, dynamic> command);
  Map<String, dynamic> snapshot();
}

/// 生产桥接：只经由 `sleep_timer_command` / `sleep_timer_snapshot` C ABI，
/// 绝不回退 Dart 状态机。
class RustSleepTimerBridge implements SleepTimerBridge {
  const RustSleepTimerBridge();

  @override
  Map<String, dynamic> command(Map<String, dynamic> command) =>
      RustCore.sleepTimerCommand(command);

  @override
  Map<String, dynamic> snapshot() => RustCore.sleepTimerSnapshot();
}

/// Rust 返回的效果列表项：由薄桥接层原样转成播放器/平台动作。
class SleepTimerEffect {
  const SleepTimerEffect({
    required this.type,
    this.gain = 1.0,
    this.active = true,
  });

  final String type;
  final double gain;
  final bool active;

  static SleepTimerEffect fromMap(Map<String, dynamic> map) {
    final rawGain = map['gain'];
    return SleepTimerEffect(
      type: (map['type'] ?? '').toString(),
      gain: rawGain is num ? rawGain.toDouble() : 1.0,
      active: map['active'] is bool ? map['active'] as bool : true,
    );
  }
}

/// Rust 睡眠定时快照（Dart 只读镜像，不在这里做任何计时/状态推导）。
class SleepTimerSnapshot {
  const SleepTimerSnapshot({
    required this.mode,
    required this.panelMode,
    required this.showTimeCard,
    required this.showSmartGuide,
    required this.showFinishOption,
    required this.panelHintText,
    required this.countdownTotalMs,
    required this.remainingMs,
    required this.finishCurrentTrack,
    required this.finishCurrentTrackLocked,
    required this.pendingFinishCurrentTrack,
    required this.autoSleepEnabled,
    required this.micMonitorActive,
    required this.useSleepSound,
    required this.idleThresholdMs,
    required this.idleTriggered,
    required this.smartRemainingMs,
    required this.smartCalmSeconds,
    required this.noiseBaseline,
    required this.smartStatusText,
    required this.statusCapsuleText,
    required this.lastAction,
    required this.fadeActive,
    required this.fadeGain,
    required this.active,
    required this.effects,
  });

  final String mode;
  final String panelMode;
  final bool showTimeCard;
  final bool showSmartGuide;
  final bool showFinishOption;
  final String panelHintText;
  final int countdownTotalMs;
  final int remainingMs;
  final bool finishCurrentTrack;
  final bool finishCurrentTrackLocked;
  final bool pendingFinishCurrentTrack;
  final bool autoSleepEnabled;
  final bool micMonitorActive;
  final bool useSleepSound;
  final int idleThresholdMs;
  final bool idleTriggered;
  final int smartRemainingMs;
  final int smartCalmSeconds;
  final double noiseBaseline;
  final String smartStatusText;
  final String statusCapsuleText;
  final String? lastAction;
  final bool fadeActive;
  final double fadeGain;
  final bool active;
  final List<SleepTimerEffect> effects;

  bool get countdownActive => mode == 'countdown';
  bool get ok => true;

  static int _int(dynamic v, [int fallback = 0]) =>
      v is num ? v.toInt() : fallback;
  static double _double(dynamic v, [double fallback = 0.0]) =>
      v is num ? v.toDouble() : fallback;
  static bool _bool(dynamic v, [bool fallback = false]) =>
      v is bool ? v : fallback;
  static String _string(dynamic v) => v == null ? '' : v.toString();

  factory SleepTimerSnapshot.fromMap(Map<String, dynamic> map) {
    if (map['ok'] == false) {
      final error = map['error'] ?? 'unknown error';
      throw StateError('[sleep_timer] Rust 核心返回失败：$error');
    }
    final rawEffects = map['effects'];
    final effects = <SleepTimerEffect>[];
    if (rawEffects is List) {
      for (final item in rawEffects) {
        if (item is Map) {
          effects
              .add(SleepTimerEffect.fromMap(Map<String, dynamic>.from(item)));
        }
      }
    }
    final rawLast = map['lastAction'];
    final autoSleep = _bool(map['autoSleepEnabled']);
    final finishLocked = map.containsKey('finishCurrentTrackLocked')
        ? _bool(map['finishCurrentTrackLocked'])
        : autoSleep;
    final panelModeRaw = _string(map['panelMode']);
    return SleepTimerSnapshot(
      mode: _string(map['mode']),
      panelMode: panelModeRaw.isEmpty
          ? (autoSleep ? 'smart' : 'manual')
          : panelModeRaw,
      showTimeCard: map.containsKey('showTimeCard')
          ? _bool(map['showTimeCard'])
          : !autoSleep,
      showSmartGuide: map.containsKey('showSmartGuide')
          ? _bool(map['showSmartGuide'])
          : autoSleep,
      // 底部「播完整首歌再停止播放」在手动与智能关闭模式下始终显示。
      showFinishOption: true,
      panelHintText: _string(map['panelHintText']),
      countdownTotalMs: _int(map['countdownTotalMs']),
      remainingMs: _int(map['remainingMs']),
      finishCurrentTrack:
          _bool(map['finishCurrentTrack']) || autoSleep || finishLocked,
      finishCurrentTrackLocked: finishLocked,
      pendingFinishCurrentTrack: _bool(map['pendingFinishCurrentTrack']),
      autoSleepEnabled: autoSleep,
      micMonitorActive: _bool(map['micMonitorActive']),
      useSleepSound: _bool(map['useSleepSound']),
      idleThresholdMs: _int(map['idleThresholdMs'], 20 * 60 * 1000),
      idleTriggered: _bool(map['idleTriggered']),
      smartRemainingMs: _int(map['smartRemainingMs']),
      smartCalmSeconds: _int(map['smartCalmSeconds']),
      noiseBaseline: _double(map['noiseBaseline']),
      smartStatusText: _string(map['smartStatusText']),
      statusCapsuleText: _string(map['statusCapsuleText']),
      lastAction: rawLast?.toString(),
      fadeActive: _bool(map['fadeActive']),
      fadeGain: _double(map['fadeGain'], 1.0),
      active: _bool(map['active']),
      effects: effects,
    );
  }
}

/// 后台睡眠定时观察 isolate：只在需要时按 50ms（淡出）/1s（活跃文案）读 Rust
/// 快照并通过 SendPort 通知主 isolate；无定时且无淡出时计时器停止、完全不轮询。
Future<void> _sleepTimerWatchMain(SendPort eventsPort) async {
  final control = ReceivePort();
  eventsPort.send(<String, dynamic>{
    'ready': true,
    'port': control.sendPort,
  });
  Timer? timer;
  int? intervalMs;

  void schedule() {
    timer?.cancel();
    timer = null;
    final ms = intervalMs;
    if (ms == null || ms <= 0) return;
    timer = Timer(Duration(milliseconds: ms), () {
      timer = null;
      try {
        final raw = RustCore.sleepTimerSnapshot();
        eventsPort.send(raw);
        intervalMs = _sleepTimerWatchIntervalMs(raw);
      } catch (_) {
        intervalMs = 1000;
      }
      schedule();
    });
  }

  await for (final msg in control) {
    if (msg is Map && msg['cmd'] == 'configure') {
      final next = (msg['intervalMs'] as num?)?.toInt();
      final changed = next != intervalMs;
      intervalMs = next;
      if (changed || (intervalMs != null && timer == null)) schedule();
    } else if (msg == 'stop') {
      break;
    }
  }
  timer?.cancel();
  control.close();
}

/// 计算后台读取 Rust 快照的间隔：淡出 50ms，活跃倒计时最多 1s；接近 5 秒淡出
/// 起点与到点时由后台自动加密，保证效果及时应用且主 isolate 不做高频 FFI。
int? _sleepTimerWatchIntervalMs(Map raw) {
  final fadeActive = raw['fadeActive'] == true;
  if (fadeActive) return 50;
  final active = raw['active'] == true;
  if (!active) return null;
  if (raw['mode']?.toString() == 'countdown') {
    final remaining = (raw['remainingMs'] as num?)?.toInt() ?? 0;
    if (remaining <= 0) return 100;
    if (remaining <= 1500) return 100;
    if (remaining <= 6500) {
      final ms = remaining - 5000;
      return ms.clamp(30, 500);
    }
  }
  return 1000;
}

int? _sleepTimerWatchIntervalForSnapshot(SleepTimerSnapshot s) {
  if (s.fadeActive) return 50;
  if (!s.active) return null;
  if (s.mode == 'countdown') {
    final remaining = s.remainingMs;
    if (remaining <= 0) return 100;
    if (remaining <= 1500) return 100;
    if (remaining <= 6500) {
      final ms = remaining - 5000;
      return ms.clamp(30, 500);
    }
  }
  return 1000;
}

/// 睡眠定时的薄桥接层：所有状态、时间判断、文案、淡出时机与效果都在 Rust
/// `music_core::sleep_timer`，Rust 内部定时线程自行驱动 tick。Dart 只做四件事：
/// 1. 轮询 Rust 快照并缓存；2. 把 UI 操作作为命令转发给 Rust；
/// 3. 把 Rust 快照里的效果原样交给播放器/平台壳；4. 通知 UI 重绘。
class SleepTimerController extends ChangeNotifier {
  final PlayerController player;
  final SleepTimerBridge bridge;

  late SleepTimerSnapshot _snapshot;
  Timer? _testPoller;
  Duration? _testPollerPeriod;
  Timer? _soundPoller;
  bool _disposed = false;
  Isolate? _watcher;
  ReceivePort? _watchReceive;
  SendPort? _watcherControl;
  bool _watcherStarting = false;
  int? _watcherDesiredMs;
  bool _lastReportedPlaying = false;
  bool _lastReportedHasTrack = false;
  bool _hasReportedPlayback = false;
  Future<void> _effectChain = Future<void>.value();

  SleepTimerController(
    this.player, {
    SleepTimerBridge? bridge,
  }) : bridge = bridge ?? const RustSleepTimerBridge() {
    _snapshot = _encodeSnapshot(this.bridge.command({'type': 'reset'}));
    _applyEffects(_snapshot.effects);
    _reportPlayback(notify: false);
    _syncWatcher();
    _syncSoundPoller();
    player.interceptTrackEnd = _onTrackEnd;
    player.willInterceptTrackEnd = _willInterceptTrackEnd;
    player.onUserTransportAction = _onUserTransportAction;
    player.onSleepFadeInterrupted = _onSleepFadeInterrupted;
    player.addListener(_onPlayerChanged);
  }

  SleepTimerSnapshot get snapshot => _snapshot;

  /// 只读镜像字段；任何计算都由 Rust 结果直接给出。
  String get mode => _snapshot.mode;
  String get panelMode => _snapshot.panelMode;
  bool get showTimeCard => _snapshot.showTimeCard;
  bool get showSmartGuide => _snapshot.showSmartGuide;
  bool get showFinishOption => _snapshot.showFinishOption;
  String get panelHintText => _snapshot.panelHintText;
  bool get countdownActive => _snapshot.countdownActive;
  Duration get countdownTotal =>
      Duration(milliseconds: _snapshot.countdownTotalMs);
  Duration get remaining => Duration(milliseconds: _snapshot.remainingMs);
  bool get finishCurrentTrack => _snapshot.finishCurrentTrack;
  bool get finishCurrentTrackLocked => _snapshot.finishCurrentTrackLocked;
  bool get pendingFinishCurrentTrack => _snapshot.pendingFinishCurrentTrack;
  bool get autoSleepEnabled => _snapshot.autoSleepEnabled;
  Duration get idleThreshold =>
      Duration(milliseconds: _snapshot.idleThresholdMs);
  String? get lastAction => _snapshot.lastAction;
  bool get active => _snapshot.active;
  String get smartStatusText => _snapshot.smartStatusText;
  String get statusCapsuleText => _snapshot.statusCapsuleText;
  bool get fadeActive => _snapshot.fadeActive;
  double get fadeGain => _snapshot.fadeGain;

  /// 平台能力（是否使用 Android 睡眠声音监听）；属于允许的系统桥接事实。
  bool get usesSleepSound => PlatformShell.instance.hasSleepSound;

  SleepTimerSnapshot _encodeSnapshot(Map<String, dynamic> raw) =>
      SleepTimerSnapshot.fromMap(raw);

  SleepTimerSnapshot _dispatch(
    Map<String, dynamic> command, {
    bool notify = true,
  }) {
    final next = _encodeSnapshot(bridge.command(command));
    _snapshot = next;
    _applyEffects(next.effects);
    _syncWatcher();
    _syncSoundPoller();
    if (notify && !_disposed) notifyListeners();
    return next;
  }

  /// 轮询 Rust 快照：只取回 Rust 内部定时线程推进后的最新状态与效果。
  void _pollOnce({bool notify = true}) {
    if (_disposed) return;
    final previous = _snapshot;
    final next = _encodeSnapshot(bridge.snapshot());
    _snapshot = next;
    _applyEffects(next.effects);
    _syncWatcher();
    _syncSoundPoller();
    if (notify && !_disposed && _displayChanged(previous, next)) {
      notifyListeners();
    }
  }

  /// 后台观察 isolate 送来新的 Rust 快照：主 isolate 只应用效果与刷新界面。
  void _onWatchSnapshot(dynamic raw) {
    if (_disposed || raw is! Map) return;
    final previous = _snapshot;
    final SleepTimerSnapshot next;
    try {
      next = _encodeSnapshot(Map<String, dynamic>.from(raw));
    } catch (_) {
      return;
    }
    _snapshot = next;
    _applyEffects(next.effects);
    // 后台 isolate 已按同一规则自行决定下一次读取间隔，这里只同步本地期望值，
    // 避免每帧向后台重复发送 configure。
    _watcherDesiredMs = _sleepTimerWatchIntervalForSnapshot(next);
    _syncSoundPoller();
    if (next.fadeGain != previous.fadeGain ||
        next.fadeActive != previous.fadeActive) {
      // fadeGain 变化已通过 Rust 效果应用到播放器；不触发 UI 树重建。
    }
    if (_displayChanged(previous, next)) notifyListeners();
  }

  /// 生产桥由后台 isolate 驱动；测试注入桥没有 Rust 线程，仅使用低频计时器
  /// 模拟快照推进（淡出 50ms / 活跃 1s，空闲与无淡出时完全停止）。
  void _syncWatcher() {
    if (_disposed) return;
    final intervalMs = _sleepTimerWatchIntervalForSnapshot(_snapshot);
    if (bridge is! RustSleepTimerBridge) {
      final period =
          intervalMs == null ? null : Duration(milliseconds: intervalMs);
      _syncTestPoller(period);
      return;
    }
    if (_watcherDesiredMs == intervalMs) return;
    _watcherDesiredMs = intervalMs;
    if (intervalMs == null) {
      _watcherControl?.send(<String, dynamic>{
        'cmd': 'configure',
        'intervalMs': null,
      });
      return;
    }
    _ensureWatcher();
    _sendWatcherConfigure();
  }

  void _ensureWatcher() {
    if (_watcher != null || _watcherStarting) return;
    _watcherStarting = true;
    final receivePort = ReceivePort();
    _watchReceive = receivePort;
    receivePort.listen((message) {
      if (_disposed) return;
      if (message is Map &&
          message['ready'] == true &&
          message['port'] is SendPort) {
        _watcherControl = message['port'] as SendPort;
        _watcherStarting = false;
        _sendWatcherConfigure();
        return;
      }
      _onWatchSnapshot(message);
    });
    Isolate.spawn(_sleepTimerWatchMain, receivePort.sendPort).then((isolate) {
      if (_disposed) {
        isolate.kill(priority: Isolate.immediate);
      } else {
        _watcher = isolate;
        _watcherStarting = false;
      }
    }).catchError((Object _) {
      _watcherStarting = false;
    });
  }

  void _sendWatcherConfigure() {
    final control = _watcherControl;
    final intervalMs = _watcherDesiredMs;
    if (control == null || intervalMs == null) return;
    control.send(<String, dynamic>{
      'cmd': 'configure',
      'intervalMs': intervalMs,
    });
  }

  void _syncTestPoller(Duration? period) {
    if (period == null) {
      _testPoller?.cancel();
      _testPoller = null;
      _testPollerPeriod = null;
      return;
    }
    if (_testPoller != null && _testPollerPeriod == period) return;
    _testPoller?.cancel();
    _testPollerPeriod = period;
    _testPoller = Timer.periodic(period, (_) => _pollOnce());
  }

  void _syncSoundPoller() {
    final shouldRun = !_disposed &&
        _snapshot.autoSleepEnabled &&
        _snapshot.micMonitorActive &&
        _snapshot.useSleepSound;
    if (shouldRun) {
      _soundPoller ??= Timer.periodic(
        const Duration(seconds: 1),
        (_) => _reportSoundLevel(),
      );
    } else {
      _soundPoller?.cancel();
      _soundPoller = null;
    }
  }

  void _applyEffects(List<SleepTimerEffect> effects) {
    for (final effect in effects) {
      switch (effect.type) {
        case 'sleep_fade_apply':
          player.setSleepFadeGain(effect.gain, active: effect.active);
          break;
        case 'sleep_fade_cancel':
          player.cancelSleepFade();
          break;
        case 'hard_pause':
          _effectChain = _effectChain.then((_) => player.hardPause());
          break;
        case 'seek_zero':
          _effectChain = _effectChain
              .then((_) => player.seek(Duration.zero))
              .catchError((Object _) {});
          break;
        case 'stop_sleep_sound':
          unawaited(PlatformShell.instance.stopSleepSound());
          break;
      }
    }
  }

  bool _displayChanged(SleepTimerSnapshot a, SleepTimerSnapshot b) =>
      a.mode != b.mode ||
      a.panelMode != b.panelMode ||
      a.showTimeCard != b.showTimeCard ||
      a.showSmartGuide != b.showSmartGuide ||
      a.showFinishOption != b.showFinishOption ||
      a.panelHintText != b.panelHintText ||
      a.countdownTotalMs != b.countdownTotalMs ||
      a.finishCurrentTrack != b.finishCurrentTrack ||
      a.finishCurrentTrackLocked != b.finishCurrentTrackLocked ||
      a.pendingFinishCurrentTrack != b.pendingFinishCurrentTrack ||
      a.autoSleepEnabled != b.autoSleepEnabled ||
      a.statusCapsuleText != b.statusCapsuleText ||
      a.smartStatusText != b.smartStatusText ||
      a.lastAction != b.lastAction ||
      a.active != b.active ||
      a.fadeActive != b.fadeActive;

  void _reportPlayback({bool notify = false}) {
    final playing = player.playing;
    final hasTrack = player.current != null;
    if (_hasReportedPlayback &&
        playing == _lastReportedPlaying &&
        hasTrack == _lastReportedHasTrack) {
      return;
    }
    _hasReportedPlayback = true;
    _lastReportedPlaying = playing;
    _lastReportedHasTrack = hasTrack;
    _dispatch(
      {
        'type': 'playback_state',
        'playing': playing,
        'hasTrack': hasTrack,
      },
      notify: notify,
    );
  }

  void _onPlayerChanged() {
    if (_disposed) return;
    _reportPlayback(notify: true);
  }

  /// 允许的系统桥接：每秒从平台壳读取声音强度并上报 Rust；倒计时与判断仍由
  /// Rust 内部定时线程推进，Dart 不发送 tick。
  void _reportSoundLevel() {
    if (_disposed) return;
    if (_snapshot.autoSleepEnabled &&
        _snapshot.micMonitorActive &&
        _snapshot.useSleepSound) {
      final level = PlatformShell.instance.takeSleepSoundLevel();
      if (level != null) {
        _dispatch({'type': 'sound_level', 'level': level}, notify: false);
      }
    }
  }

  /// Android / Linux 的应用内输入事件：由 Flutter 上报给 Rust 计算空闲时长。
  /// 时间基准与阈值判断完全在 Rust 内完成。
  void noteUserActivity() {
    if (_disposed) return;
    _dispatch({'type': 'user_activity'}, notify: false);
  }

  // ------------------------------------------------------------ 命令转发

  void startCountdown(Duration total) {
    _dispatch({
      'type': 'start_countdown',
      'totalMs': total.inMilliseconds,
    });
  }

  void setFinishCurrentTrack(bool value) {
    _dispatch({'type': 'set_finish_current_track', 'value': value});
  }

  void toggleFinishCurrentTrack() {
    _dispatch({'type': 'toggle_finish_current_track'});
  }

  void cancel() {
    _dispatch({'type': 'cancel'});
  }

  /// 曲目自然播完前先同步一次 Rust 快照；只有 Rust 的待暂停状态才拦截。
  bool _willInterceptTrackEnd() {
    if (_disposed) return false;
    _pollOnce(notify: false);
    return _snapshot.pendingFinishCurrentTrack;
  }

  /// 曲目自然播完时的拦截：只有 Rust 快照的待暂停状态才拦截并转发报告。
  bool _onTrackEnd() {
    if (_disposed) return false;
    _pollOnce(notify: false);
    if (!_snapshot.pendingFinishCurrentTrack) return false;
    _dispatch({'type': 'track_completed'});
    return true;
  }

  void _onUserTransportAction() {
    if (_disposed) return;
    _dispatch({'type': 'user_transport_action'});
  }

  void _onSleepFadeInterrupted() {
    if (_disposed) return;
    _dispatch({'type': 'fade_interrupted'});
  }

  /// 开启/关闭智能关闭。Android 麦克风权限与录音启停是允许的系统桥接，
  /// 是否进入智能关闭、状态文案和淡出逻辑仍由 Rust 命令结果决定。
  Future<bool> setAutoSleep(bool enabled, {Duration? threshold}) async {
    final useSleepSound = usesSleepSound;
    var micOk = false;
    if (enabled && useSleepSound) {
      micOk = await PlatformShell.instance.startSleepSound();
    }
    final command = <String, dynamic>{
      'type': 'set_auto_sleep',
      'enabled': enabled,
      'useSleepSound': useSleepSound,
      'micOk': micOk,
    };
    if (threshold != null) {
      command['thresholdMs'] = threshold.inMilliseconds;
    }
    final snap = _dispatch(command);
    return enabled ? snap.autoSleepEnabled : true;
  }

  @visibleForTesting
  void debugPollSnapshot() => _pollOnce();

  @visibleForTesting
  void debugSetSmartRemaining(Duration remaining) {
    _dispatch({
      'type': 'debug_set_smart_remaining',
      'remainingMs': remaining.inMilliseconds,
    });
  }

  @override
  void dispose() {
    _disposed = true;
    _testPoller?.cancel();
    _testPoller = null;
    _testPollerPeriod = null;
    _soundPoller?.cancel();
    _soundPoller = null;
    _watcherControl?.send('stop');
    _watcherControl = null;
    _watcher?.kill(priority: Isolate.immediate);
    _watcher = null;
    _watchReceive?.close();
    _watchReceive = null;
    if (_snapshot.micMonitorActive) {
      unawaited(PlatformShell.instance.stopSleepSound());
    }
    player.removeListener(_onPlayerChanged);
    player.interceptTrackEnd = null;
    player.willInterceptTrackEnd = null;
    player.onUserTransportAction = null;
    player.onSleepFadeInterrupted = null;
    super.dispose();
  }
}
