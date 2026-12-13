import 'dart:async';

import 'package:flutter/foundation.dart';

import '../services/idle_detector.dart';
import 'player_controller.dart';

enum SleepMode { off, countdown, afterCurrent }

/// 定时关闭 + 睡眠自动暂停。
///
/// - 倒计时关闭：到点自动暂停（参考网易云“定时关闭”）；
/// - 播完当前歌曲：曲目结束后暂停，不再切歌；
/// - 睡眠自动暂停：长时间无鼠标/键盘操作（判断已入睡）自动暂停。
class SleepTimerController extends ChangeNotifier {
  final PlayerController player;

  SleepTimerController(this.player) {
    player.interceptTrackEnd = _onTrackEnd;
    player.willInterceptTrackEnd = () => mode == SleepMode.afterCurrent;
    _idleChecker = Timer.periodic(const Duration(seconds: 30), (_) => _checkIdle());
    _ticker = Timer.periodic(const Duration(seconds: 1), (_) => _tick());
  }

  SleepMode mode = SleepMode.off;
  Duration countdownTotal = Duration.zero;
  Duration remaining = Duration.zero;

  bool autoSleepEnabled = false;
  Duration idleThreshold = const Duration(minutes: 20);
  String? lastAction;

  Timer? _ticker;
  Timer? _idleChecker;
  bool _idleTriggered = false;

  bool get active => mode != SleepMode.off;

  // ------------------------------------------------------------ 定时关闭

  void startCountdown(Duration total) {
    countdownTotal = total;
    remaining = total;
    mode = SleepMode.countdown;
    lastAction = null;
    notifyListeners();
  }

  void startAfterCurrent() {
    countdownTotal = Duration.zero;
    remaining = Duration.zero;
    mode = SleepMode.afterCurrent;
    lastAction = null;
    notifyListeners();
  }

  void cancel() {
    mode = SleepMode.off;
    remaining = Duration.zero;
    lastAction = '已取消定时关闭';
    notifyListeners();
  }

  void _tick() {
    if (mode != SleepMode.countdown) return;
    remaining = countdownTotal == Duration.zero
        ? Duration.zero
        : remaining - const Duration(seconds: 1);
    if (remaining <= Duration.zero) {
      mode = SleepMode.off;
      remaining = Duration.zero;
      player.hardPause();
      lastAction = '定时关闭：时间到，已暂停播放';
    }
    notifyListeners();
  }

  /// 曲目播完时：若开启“播完当前歌曲后停止”，则暂停播放。
  bool _onTrackEnd() {
    if (mode != SleepMode.afterCurrent) return false;
    mode = SleepMode.off;
    // hardPause：同时停掉交叠/预载残留，否则“播完这首停”会变成
    // “下一首在背后继续放”，界面和实际出声的歌完全对不上。
    player.hardPause();
    player.seek(Duration.zero);
    lastAction = '定时关闭：已播完当前歌曲，暂停播放';
    notifyListeners();
    return true;
  }

  // -------------------------------------------------------- 睡眠自动暂停

  void setAutoSleep(bool enabled, {Duration? threshold}) {
    autoSleepEnabled = enabled;
    if (threshold != null) idleThreshold = threshold;
    _idleTriggered = false;
    lastAction = enabled
        ? '睡眠自动暂停已开启：${idleThreshold.inMinutes} 分钟无操作将自动暂停'
        : '睡眠自动暂停已关闭';
    notifyListeners();
  }

  void _checkIdle() {
    if (!autoSleepEnabled || !player.playing) return;
    final idle = IdleDetector.idle;
    if (idle == null) return;
    if (idle >= idleThreshold) {
      if (_idleTriggered) return; // 空闲期间只触发一次
      _idleTriggered = true;
      player.hardPause();
      lastAction =
          '睡眠自动暂停：检测到已 ${idle.inMinutes} 分钟无操作，已自动暂停播放';
      notifyListeners();
    } else {
      _idleTriggered = false;
    }
  }

  @override
  void dispose() {
    _ticker?.cancel();
    _idleChecker?.cancel();
    player.interceptTrackEnd = null;
    player.willInterceptTrackEnd = null;
    super.dispose();
  }
}
