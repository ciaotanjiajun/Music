import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import '../framework/platform/platform_shell.dart';
import '../services/idle_detector.dart';
import 'player_controller.dart';

enum SleepMode { off, countdown }

/// 定时关闭 + 智能关闭。
///
/// - 手动倒计时：选择时长开启，到点自动暂停；进入最后 5 秒时开始淡出；
/// - 「播完整首歌再停止播放」：手动倒计的附加勾选项，到点后等待当前歌曲
///   自然播完再暂停，不单独构成模式；
/// - 智能关闭：Android 用麦克风监听睡眠声音，桌面端退回系统空闲检测，
///   根据睡眠/活动状态动态调整关闭时间。
class SleepTimerController extends ChangeNotifier {
  final PlayerController player;

  SleepTimerController(this.player) {
    player.interceptTrackEnd = _onTrackEnd;
    player.willInterceptTrackEnd = () => _pendingFinishCurrentTrack;
    player.onUserTransportAction = _onUserTransportAction;
    _idleChecker =
        Timer.periodic(const Duration(seconds: 30), (_) => _checkIdle());
    _ticker = Timer.periodic(const Duration(seconds: 1), (_) => _tick());
  }

  SleepMode mode = SleepMode.off;
  Duration countdownTotal = Duration.zero;
  Duration remaining = Duration.zero;

  /// 手动倒计时底部的「播完整首歌再停止播放」勾选项。
  ///
  /// 只作为手动倒计时的修饰项：定时未开启时可以保持勾选，但不会安排暂停；
  /// 点击它只切换此布尔值，不取消倒计时也不进入独立模式。
  bool finishCurrentTrack = false;

  bool autoSleepEnabled = false;
  Duration idleThreshold = const Duration(minutes: 20);
  String? lastAction;

  Timer? _ticker;
  Timer? _idleChecker;
  bool _idleTriggered = false;

  /// 固定 5 秒淡出：倒计时进入最后 5 秒、智能关闭与空闲自动暂停统一走这里。
  static const Duration fadeDuration = Duration(seconds: 5);

  /// 本轮倒计时是否已经触发过淡出，保证同一轮只触发一次淡出与暂停。
  bool _countdownFadeStarted = false;

  /// 手动倒计时到点后，因勾选「播完整首歌再停止播放」而等待当前曲自然播完。
  bool _pendingFinishCurrentTrack = false;

  /// 是否处于「播完整首歌后暂停」的待暂停状态。
  bool get pendingFinishCurrentTrack => _pendingFinishCurrentTrack;

  /// 当前是否有由本控制器发起的睡眠淡出在进行，以及用于区分轮次的令牌。
  bool _sleepFadeOwned = false;
  int _sleepFadeToken = 0;

  // 智能关闭（睡眠声音）状态。
  static const Duration _smartInitial = Duration(minutes: 30);
  static const Duration _smartMax = Duration(minutes: 60);
  bool _micMonitorActive = false;
  Duration _smartRemaining = _smartInitial;
  int _smartCalmSeconds = 0;
  double _noiseBaseline = 0;

  bool get active =>
      mode == SleepMode.countdown || _pendingFinishCurrentTrack || autoSleepEnabled;

  bool get usesSleepSound => PlatformShell.instance.hasSleepSound;

  /// 智能关闭面板/状态行文案（仅开启时有意义）。
  String get smartStatusText {
    if (!autoSleepEnabled) return '';
    if (!usesSleepSound) return '无操作 ${idleThreshold.inMinutes} 分钟后自动暂停';
    if (!_micMonitorActive) return '正在准备睡眠监测…';
    if (!player.playing) return '播放时自动检测睡眠状态';
    if (_smartCalmSeconds >= 480) return '已进入安稳睡眠，即将暂停播放';
    if (_smartCalmSeconds >= 180) return '检测到已入睡，正在动态缩短定时';
    return '正在监测睡眠声音…';
  }

  /// 顶部状态胶囊统一文案。
  String get statusCapsuleText {
    if (autoSleepEnabled) return smartStatusText;
    if (_pendingFinishCurrentTrack) return '播完整首歌后暂停';
    if (mode == SleepMode.countdown) {
      return '${_formatRemaining(remaining)} 后自动暂停';
    }
    return '';
  }

  String _formatRemaining(Duration d) {
    final total = d.inSeconds < 0 ? 0 : d.inSeconds;
    final h = total ~/ 3600;
    final m = (total % 3600) ~/ 60;
    final s = total % 60;
    final mm = m.toString().padLeft(2, '0');
    final ss = s.toString().padLeft(2, '0');
    return h > 0 ? '$h:$mm:$ss' : '$mm:$ss';
  }

  // ------------------------------------------------------------ 定时关闭

  void startCountdown(Duration total) {
    // 取消或重新设置倒计时：正在淡出时立即取消并恢复音量；待暂停状态一并清除。
    _cancelOwnedSleepFade();
    _pendingFinishCurrentTrack = false;
    _countdownFadeStarted = false;
    countdownTotal = total;
    remaining = total;
    mode = SleepMode.countdown;
    lastAction = null;
    notifyListeners();
  }

  /// 切换「播完整首歌再停止播放」勾选项。
  ///
  /// 只切换布尔值，不取消倒计时、不启动独立模式；取消勾选时若正处于待暂停
  /// 状态，则同步解除等待，恢复正常切歌。
  void setFinishCurrentTrack(bool value) {
    if (finishCurrentTrack == value) return;
    finishCurrentTrack = value;
    if (!value && _pendingFinishCurrentTrack) {
      _pendingFinishCurrentTrack = false;
      if (lastAction == '定时关闭：将播完整首歌后暂停') lastAction = null;
    }
    notifyListeners();
  }

  void toggleFinishCurrentTrack() => setFinishCurrentTrack(!finishCurrentTrack);

  void cancel() {
    _cancelOwnedSleepFade();
    _countdownFadeStarted = false;
    _pendingFinishCurrentTrack = false;
    mode = SleepMode.off;
    remaining = Duration.zero;
    // 智能关闭仍在运行时只关闭定时选项，不显示「已取消定时关闭」，
    // 避免底部状态与仍在工作的睡眠监测相矛盾。
    lastAction = autoSleepEnabled ? null : '已取消定时关闭';
    notifyListeners();
  }

  void _cancelOwnedSleepFade() {
    _sleepFadeToken++;
    _sleepFadeOwned = false;
    player.cancelSleepFade();
  }

  void _beginSleepFade(Duration duration) {
    final token = ++_sleepFadeToken;
    _sleepFadeOwned = true;
    unawaited(player.fadeOutAndPause(duration: duration).then((completed) {
      if (token != _sleepFadeToken) return;
      _sleepFadeOwned = false;
      if (!completed && mode == SleepMode.countdown && _countdownFadeStarted) {
        // 淡出被用户手动播放 / 暂停 / 切歌 / 调音量取消：本轮定时一并结束。
        _countdownFadeStarted = false;
        mode = SleepMode.off;
        remaining = Duration.zero;
        lastAction = '已取消定时关闭';
        notifyListeners();
      }
    }));
  }

  void _tick() {
    if (mode == SleepMode.countdown) {
      if (remaining > Duration.zero) {
        remaining = countdownTotal == Duration.zero
            ? Duration.zero
            : remaining - const Duration(seconds: 1);
      }
      if (finishCurrentTrack) {
        // 勾选「播完整首歌再停止播放」：不提前淡出，到点后按播放状态进入
        // 待暂停或直接结束定时。
        if (remaining <= Duration.zero) {
          _finishCountdownAtExpiry();
        } else {
          notifyListeners();
        }
        return;
      }
      // 剩余时间进入最后 5 秒：开始淡出；不足 5 秒的定时按剩余时长淡出。
      if (!_countdownFadeStarted && remaining <= fadeDuration) {
        _countdownFadeStarted = true;
        final d = remaining <= Duration.zero
            ? Duration.zero
            : (remaining < fadeDuration ? remaining : fadeDuration);
        _beginSleepFade(d);
      }
      if (remaining <= Duration.zero) {
        mode = SleepMode.off;
        remaining = Duration.zero;
        // 淡出已在本轮触发：到点由淡出完成暂停，不再重复调用 hardPause。
        lastAction = '定时关闭：时间到，已暂停播放';
      }
      notifyListeners();
      return;
    }
    if (_pendingFinishCurrentTrack) return;
    if (autoSleepEnabled && _micMonitorActive) _tickSmartSleep();
  }

  void _finishCountdownAtExpiry() {
    mode = SleepMode.off;
    remaining = Duration.zero;
    _countdownFadeStarted = false;
    if (finishCurrentTrack && player.current != null && player.playing) {
      _pendingFinishCurrentTrack = true;
      lastAction = '定时关闭：将播完整首歌后暂停';
    } else {
      // 没有正在播放的歌曲：直接结束定时，不调用暂停和淡出。
      _pendingFinishCurrentTrack = false;
      lastAction = '定时关闭：时间到，已结束定时';
    }
    notifyListeners();
  }

  /// 曲目自然播完时的拦截：仅待暂停状态生效，暂停并回到当前曲开头。
  bool _onTrackEnd() {
    if (!_pendingFinishCurrentTrack) return false;
    _pendingFinishCurrentTrack = false;
    mode = SleepMode.off;
    remaining = Duration.zero;
    lastAction = '定时关闭：已播完当前歌曲，暂停播放';
    notifyListeners();
    unawaited(_pauseAfterCurrentTrack());
    return true;
  }

  Future<void> _pauseAfterCurrentTrack() async {
    try {
      // hardPause：同时停掉交叠/预载残留；随后回到开头位置。
      await player.hardPause();
      await player.seek(Duration.zero);
    } catch (_) {}
  }

  /// 用户在待暂停期间手动播放/暂停、切歌或拖动进度：清除待暂停状态，
  /// 让播放器恢复正常的自动切歌与交叠逻辑。
  void _onUserTransportAction() {
    if (!_pendingFinishCurrentTrack) return;
    _pendingFinishCurrentTrack = false;
    if (lastAction == '定时关闭：将播完整首歌后暂停') lastAction = null;
    notifyListeners();
  }

  // -------------------------------------------------------- 智能关闭（麦克风）

  void _tickSmartSleep() {
    if (!autoSleepEnabled || !_micMonitorActive) return;
    if (!player.playing) {
      _noiseBaseline = 0;
      return;
    }
    final level = PlatformShell.instance.takeSleepSoundLevel();
    if (level == null) return;

    final phaseBefore = _smartPhase;
    if (_noiseBaseline <= 0) {
      _noiseBaseline = math.max(level, 0.012);
    }
    // 用户翻身/说话/床品摩擦会明显高于当前音乐底噪；否则视为安稳入睡。
    final spike = level > _noiseBaseline * 2.4 + 0.035;
    _noiseBaseline = _noiseBaseline * 0.985 + level * 0.015;

    if (spike) {
      _smartCalmSeconds = 0;
      _smartRemaining += const Duration(seconds: 60);
      if (_smartRemaining > _smartMax) _smartRemaining = _smartMax;
    } else {
      _smartCalmSeconds += 1;
      var step = 1;
      if (_smartCalmSeconds >= 180) step += 1;
      if (_smartCalmSeconds >= 480) step += 1;
      _smartRemaining -= Duration(seconds: step);
    }

    if (_smartRemaining <= Duration.zero) {
      autoSleepEnabled = false;
      _micMonitorActive = false;
      _smartRemaining = Duration.zero;
      unawaited(PlatformShell.instance.stopSleepSound());
      _beginSleepFade(fadeDuration);
      lastAction = '智能关闭：检测到已入睡，已暂停播放';
      notifyListeners();
      return;
    }
    if (_smartPhase != phaseBefore) notifyListeners();
  }

  /// 测试使用：直接设定智能关闭剩余时长，避免真实等待数十分钟。
  @visibleForTesting
  void debugSetSmartRemaining(Duration remaining) {
    _smartRemaining = remaining;
    _smartCalmSeconds = 0;
    _noiseBaseline = 0;
  }

  int get _smartPhase {
    if (_smartCalmSeconds >= 480) return 2;
    if (_smartCalmSeconds >= 180) return 1;
    return 0;
  }

  // -------------------------------------------------------- 睡眠自动暂停

  /// 开启/关闭智能关闭。Android 走睡眠声音监测（需要麦克风权限），
  /// 桌面端保留无操作时长判定。返回是否成功进入开启状态。
  Future<bool> setAutoSleep(bool enabled, {Duration? threshold}) async {
    if (threshold != null) idleThreshold = threshold;
    if (!enabled) {
      if (_sleepFadeOwned) _cancelOwnedSleepFade();
      autoSleepEnabled = false;
      _micMonitorActive = false;
      _smartRemaining = Duration.zero;
      _smartCalmSeconds = 0;
      if (usesSleepSound) unawaited(PlatformShell.instance.stopSleepSound());
      lastAction = '智能关闭已关闭';
      notifyListeners();
      return true;
    }

    // 智能关闭接管面板：关闭手动倒计时，清空待暂停状态与勾选项生效状态。
    _cancelOwnedSleepFade();
    _countdownFadeStarted = false;
    _pendingFinishCurrentTrack = false;
    finishCurrentTrack = false;
    mode = SleepMode.off;
    remaining = Duration.zero;

    if (usesSleepSound) {
      final ok = await PlatformShell.instance.startSleepSound();
      if (!ok) {
        autoSleepEnabled = false;
        _micMonitorActive = false;
        lastAction = '需要麦克风权限才能使用智能关闭';
        notifyListeners();
        return false;
      }
      autoSleepEnabled = true;
      _micMonitorActive = true;
      _smartRemaining = _smartInitial;
      _smartCalmSeconds = 0;
      _noiseBaseline = 0;
      _idleTriggered = false;
      lastAction = '智能关闭已开启，请把手机放在枕边';
      notifyListeners();
      return true;
    }

    autoSleepEnabled = true;
    _idleTriggered = false;
    lastAction = '智能关闭已开启：${idleThreshold.inMinutes} 分钟无操作将自动暂停';
    notifyListeners();
    return true;
  }

  void _checkIdle() {
    if (!autoSleepEnabled || usesSleepSound || !player.playing) return;
    final idle = IdleDetector.idle;
    if (idle == null) return;
    if (idle >= idleThreshold) {
      if (_idleTriggered) return; // 空闲期间只触发一次
      _idleTriggered = true;
      _beginSleepFade(fadeDuration);
      lastAction = '智能关闭：检测到已 ${idle.inMinutes} 分钟无操作，已自动暂停播放';
      notifyListeners();
    } else {
      _idleTriggered = false;
    }
  }

  @override
  void dispose() {
    _ticker?.cancel();
    _idleChecker?.cancel();
    if (_micMonitorActive) unawaited(PlatformShell.instance.stopSleepSound());
    player.interceptTrackEnd = null;
    player.willInterceptTrackEnd = null;
    player.onUserTransportAction = null;
    super.dispose();
  }
}
