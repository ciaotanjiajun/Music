import 'dart:async';

import 'package:flutter/foundation.dart';

import '../framework/platform/platform_shell.dart';
import '../services/idle_detector.dart';
import '../services/rust_core.dart';
import 'player_controller.dart';

/// 睡眠定时 FFI 传输桥：生产实现调用 Rust 核心统一命令入口；测试可注入记录/桩实现。
abstract class SleepTimerBridge {
  Map<String, dynamic> command(Map<String, dynamic> command, int nowMs);
}

/// 生产桥接：只经由 `sleep_timer_command` C ABI 转发命令，绝不回退 Dart 状态机。
class RustSleepTimerBridge implements SleepTimerBridge {
  const RustSleepTimerBridge();

  @override
  Map<String, dynamic> command(Map<String, dynamic> command, int nowMs) =>
      RustCore.sleepTimerCommand(command, nowMs);
}

/// Rust 返回的效果列表项：由薄桥接层转成播放器/平台动作。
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
    required this.countdownTotalMs,
    required this.remainingMs,
    required this.finishCurrentTrack,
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
  final int countdownTotalMs;
  final int remainingMs;
  final bool finishCurrentTrack;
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
          effects.add(
              SleepTimerEffect.fromMap(Map<String, dynamic>.from(item)));
        }
      }
    }
    final rawLast = map['lastAction'];
    return SleepTimerSnapshot(
      mode: _string(map['mode']),
      countdownTotalMs: _int(map['countdownTotalMs']),
      remainingMs: _int(map['remainingMs']),
      finishCurrentTrack: _bool(map['finishCurrentTrack']),
      pendingFinishCurrentTrack: _bool(map['pendingFinishCurrentTrack']),
      autoSleepEnabled: _bool(map['autoSleepEnabled']),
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

/// 睡眠定时的薄桥接层：所有状态、时间判断、文案与效果都在 Rust
/// `music_core::sleep_timer`；Dart 仅把命令转发给 Rust，并把 Rust 返回的
/// 快照缓存交给 UI、把快照里的效果应用到现有播放器/平台壳。
class SleepTimerController extends ChangeNotifier {
  final PlayerController player;
  final SleepTimerBridge bridge;
  final int Function() _nowMs;

  late SleepTimerSnapshot _snapshot;
  Timer? _ticker;
  Timer? _idleChecker;
  Timer? _fadeTicker;
  bool _disposed = false;
  bool _lastReportedPlaying = false;
  bool _lastReportedHasTrack = false;
  bool _hasReportedPlayback = false;
  Future<void> _effectChain = Future<void>.value();

  SleepTimerController(
    this.player, {
    SleepTimerBridge? bridge,
    int Function()? nowMs,
  })  : bridge = bridge ?? const RustSleepTimerBridge(),
        _nowMs = nowMs ?? (() => DateTime.now().millisecondsSinceEpoch) {
    _snapshot = _encodeSnapshot(this.bridge.command({'type': 'reset'}, _nowMs()));
    _reportPlayback(notify: false);
    _syncFadeTicker();
    player.interceptTrackEnd = _onTrackEnd;
    player.willInterceptTrackEnd = () => _snapshot.pendingFinishCurrentTrack;
    player.onUserTransportAction = _onUserTransportAction;
    player.onSleepFadeInterrupted = _onSleepFadeInterrupted;
    player.addListener(_onPlayerChanged);
    _idleChecker =
        Timer.periodic(const Duration(seconds: 30), (_) => _checkIdle());
    _ticker = Timer.periodic(const Duration(seconds: 1), (_) => _tick());
  }

  SleepTimerSnapshot get snapshot => _snapshot;

  /// 只读镜像字段；任何计算都由 Rust 结果直接给出。
  String get mode => _snapshot.mode;
  bool get countdownActive => _snapshot.countdownActive;
  Duration get countdownTotal => Duration(milliseconds: _snapshot.countdownTotalMs);
  Duration get remaining => Duration(milliseconds: _snapshot.remainingMs);
  bool get finishCurrentTrack => _snapshot.finishCurrentTrack;
  bool get pendingFinishCurrentTrack => _snapshot.pendingFinishCurrentTrack;
  bool get autoSleepEnabled => _snapshot.autoSleepEnabled;
  Duration get idleThreshold => Duration(milliseconds: _snapshot.idleThresholdMs);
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
    final next = _encodeSnapshot(bridge.command(command, _nowMs()));
    _snapshot = next;
    _applyEffects(next.effects);
    _syncFadeTicker();
    if (notify && !_disposed) notifyListeners();
    return next;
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

  void _syncFadeTicker() {
    if (_disposed) return;
    if (_snapshot.fadeActive) {
      _fadeTicker ??= Timer.periodic(
        const Duration(milliseconds: 16),
        (_) => _tickFade(),
      );
    } else {
      _fadeTicker?.cancel();
      _fadeTicker = null;
    }
  }

  void _tickFade() {
    if (_disposed || !_snapshot.fadeActive) {
      _syncFadeTicker();
      return;
    }
    final previous = _snapshot;
    final next = _dispatch({'type': 'tick'}, notify: false);
    if (!_disposed && _displayChanged(previous, next)) {
      notifyListeners();
    }
  }

  bool _displayChanged(SleepTimerSnapshot a, SleepTimerSnapshot b) =>
      a.mode != b.mode ||
      a.countdownTotalMs != b.countdownTotalMs ||
      a.finishCurrentTrack != b.finishCurrentTrack ||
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

  void _tick() {
    if (_disposed) return;
    _reportPlayback(notify: false);
    if (_snapshot.autoSleepEnabled &&
        _snapshot.micMonitorActive &&
        _snapshot.useSleepSound) {
      final level = PlatformShell.instance.takeSleepSoundLevel();
      if (level != null) {
        _dispatch({'type': 'sound_level', 'level': level}, notify: false);
      }
    }
    _dispatch({'type': 'tick'});
  }

  void _checkIdle() {
    if (_disposed) return;
    if (!_snapshot.autoSleepEnabled ||
        _snapshot.useSleepSound ||
        !player.playing) {
      return;
    }
    final idle = IdleDetector.idle;
    if (idle == null) return;
    _dispatch({'type': 'idle_ms', 'idleMs': idle.inMilliseconds});
  }

  // ------------------------------------------------------------ 命令转发

  void startCountdown(Duration total) {
    _dispatch({
      'type': 'start_countdown',
      'totalMs': total.inMilliseconds,
    });
  }

  void setFinishCurrentTrack(bool value) {
    if (_snapshot.finishCurrentTrack == value) return;
    _dispatch({'type': 'set_finish_current_track', 'value': value});
  }

  void toggleFinishCurrentTrack() {
    _dispatch({'type': 'toggle_finish_current_track'});
  }

  void cancel() {
    _dispatch({'type': 'cancel'});
  }

  /// 曲目自然播完时的拦截：只有 Rust 快照的待暂停状态才拦截并转发报告。
  bool _onTrackEnd() {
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
  void debugSetSmartRemaining(Duration remaining) {
    _dispatch({
      'type': 'debug_set_smart_remaining',
      'remainingMs': remaining.inMilliseconds,
    });
  }

  @override
  void dispose() {
    _disposed = true;
    _ticker?.cancel();
    _idleChecker?.cancel();
    _fadeTicker?.cancel();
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
