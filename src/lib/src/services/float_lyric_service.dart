import 'dart:async';

import 'package:flutter/foundation.dart';

import 'app_settings.dart';
import '../framework/platform/platform_shell.dart';

/// 桌面悬浮歌词（原生独立渲染窗，SPlayer 式）。
///
/// 渲染完全由 Rust 核心的 Win32 窗口承担：独立线程 + 独立消息循环，与
/// Flutter 引擎、音频引擎（libmpv）彻底隔离——开悬浮窗、播放、拖动都不会
/// 互相抢资源，从根本上消除了“开悬浮窗/播放就闪退”。
///
/// 本类是 Rust FFI 的薄封装 + 一份样式配置（字号/粗细/透明度/译文/置顶/
/// 三档样式 + 逐字进度），并作为 [ChangeNotifier] 供播放页/设置页监听开关状态。
///
/// 持久化闭环：原生悬停工具条改的设置只进 Rust 内存配置，这里每秒回读
/// （[PlatformShell.floatGetConfig]）差异并写进 SharedPreferences，窗口位置
/// 同理——否则重启后工具条上调的字号/粗细/样式/译文/透明度/置顶/位置全丢。
class FloatLyricService extends ChangeNotifier {
  FloatLyricService._();

  static final FloatLyricService instance = FloatLyricService._();

  bool _open = false;
  String? _lastError;
  Timer? _persistTimer;

  /// 原生悬浮歌词窗是否可用（Windows 新版核心库 / Android 系统悬浮窗）。
  bool get isApiAvailable => PlatformShell.instance.hasFloatLyric;

  /// 最近一次打开失败的原因（给 UI 提示；成功打开后清空）。
  String? get lastError => _lastError;

  /// 当前是否已打开（且进程内窗口存活）。
  bool get isOpen => _open && PlatformShell.instance.floatAlive();

  /// 绑定设置来源（AppSettings），并把当前配置推给原生窗。
  void attach() {
    refreshConfig();
    _persistTimer ??= Timer.periodic(
      const Duration(seconds: 1),
      (_) => _syncFromNative(),
    );
  }

  /// 从设置读取样式并即时生效。
  void refreshConfig() {
    final s = AppSettings.instance;
    PlatformShell.instance.floatSetConfig(
      fontSize: s.floatFontSize.round(),
      opacity: (s.floatOpacity * 100).round().clamp(10, 100),
      showSub: s.floatShowSub,
      onTop: s.floatOnTop,
      style: s.floatStyle,
      weight: s.floatWeight,
      locked: s.floatLocked,
    );
    notifyListeners();
  }

  /// 把原生侧（悬停工具条）的改动读回来落盘。
  /// 只从 Rust 读、往 SharedPreferences 写，**不回推 Rust**——
  /// 差异本身就来自原生侧，回推会和用户的操作打架。
  void _syncFromNative() {
    final s = AppSettings.instance;
    final c = PlatformShell.instance.floatGetConfig(); // 窗口未开时为 null
    if (c == null) return;
    if (c['fontSize'] != s.floatFontSize.round()) {
      s.setFloatFontSize(c['fontSize']!.toDouble());
    }
    if (c['opacity'] != (s.floatOpacity * 100).round().clamp(10, 100)) {
      s.setFloatOpacity(c['opacity']! / 100);
    }
    if ((c['showSub'] == 1) != s.floatShowSub) {
      s.setFloatShowSub(c['showSub'] == 1);
    }
    if ((c['onTop'] == 1) != s.floatOnTop) {
      s.setFloatOnTop(c['onTop'] == 1);
    }
    if (c['style'] != s.floatStyle) s.setFloatStyle(c['style']!);
    if (c['weight'] != s.floatWeight) s.setFloatWeight(c['weight']!);
    if ((c['locked'] == 1) != s.floatLocked) {
      s.setFloatLocked(c['locked'] == 1);
      notifyListeners();
    }
    if (c['x'] != s.floatPosX || c['y'] != s.floatPosY) {
      s.setFloatPos(c['x']!, c['y']!);
    }
  }

  /// 打开悬浮歌词窗（幂等）。返回是否成功。
  /// 位置优先恢复上次保存的坐标（null = 没保存过，居中开）。
  Future<bool> open() async {
    if (!isApiAvailable) {
      _lastError = '当前平台不支持悬浮歌词';
      return false;
    }
    // Android 需要用户在系统设置里授予「显示在其他应用上层」；桌面端默认 true。
    if (!await PlatformShell.instance.floatEnsurePermission()) {
      _lastError = '需要开启「显示在其他应用上层」权限';
      return false;
    }
    _lastError = null;
    if (!PlatformShell.instance.floatAlive()) {
      final px = AppSettings.instance.floatPosX ?? -1;
      final py = AppSettings.instance.floatPosY ?? -1;
      final ok =
          PlatformShell.instance.floatStart(x: px, y: py, w: 880, h: 116);
      if (!ok) {
        _lastError = '悬浮歌词创建失败';
        return false;
      }
    }
    _open = true;
    refreshConfig();
    return true;
  }

  /// 更新歌词。main=当前行，sub=译文/歌手，progress=当前行逐词进度(0..1)。
  /// [wordTiming] 为 false 表示当前行没有逐词时间，原生应整句高亮，
  /// 不允许按 progress 做从左到右的局部渐变。
  void updateLyric(
    String main,
    String sub, {
    double progress = 0,
    bool wordTiming = true,
  }) {
    if (!isApiAvailable) return;
    PlatformShell.instance.floatUpdateEx(
      main,
      sub,
      progress,
      wordTiming: wordTiming,
    );
  }

  /// 移动窗口（屏幕坐标）。
  void moveTo(int x, int y) {
    if (!isApiAvailable) return;
    PlatformShell.instance.floatSetPos(x, y);
  }

  /// 关闭悬浮歌词窗。
  Future<void> close() async {
    _open = false;
    PlatformShell.instance.floatStop();
    notifyListeners();
  }

  /// 原生悬浮窗被用户直接关闭（例如 Linux 右键菜单「关闭悬浮歌词」）：
  /// 同步开关状态并落盘，避免 ticker 继续空转、重启后又自己冒出来。
  void handleNativeClosed() {
    if (!_open) return;
    _open = false;
    notifyListeners();
    unawaited(AppSettings.instance.setFloatLyric(false));
  }
}
