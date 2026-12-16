/// 桌面键盘快捷键纯规则（续80）：不 import Flutter，`dart run` 自检直接可用。
///
/// 键位约定（应用内全局，输入文字时不拦截）：
/// - 空格：播放 / 暂停
/// - Ctrl/⌘ + ←/→：上一首 / 下一首
/// - ←/→：快退 / 快进 5 秒；Shift + ←/→：快退 / 快进 30 秒
/// - ↑/↓：音量 ±5%；M：静音 / 取消静音；S：切换播放模式
///
/// 规则层只回答「哪个键位对应哪个动作、该跳到哪里」，不碰 Flutter 的
/// HardwareKeyboard / PlayerController。
library;

import 'playback_volume.dart';

/// 快捷键动作（与具体按键解耦，后续换键位只改 [resolveShortcut]）。
enum ShortcutAction {
  playPause,
  nextTrack,
  previousTrack,
  seekBackward,
  seekForward,
  seekBackwardLong,
  seekForwardLong,
  volumeDown,
  volumeUp,
  toggleMute,
  cyclePlayMode,
}

/// 快进 / 快退 5 秒。
const int kSeekShortMs = 5000;

/// 快进 / 快退 30 秒（Shift 加速）。
const int kSeekLongMs = 30000;

/// 一次按键的修饰键与键名（键名使用小写规范名：space/arrowleft/arrowright/arrowup/arrowdown/m/s）。
class ShortcutChord {
  final String key;
  final bool control;
  final bool shift;
  final bool alt;
  final bool meta;

  const ShortcutChord({
    required this.key,
    this.control = false,
    this.shift = false,
    this.alt = false,
    this.meta = false,
  });

  @override
  String toString() =>
      'ShortcutChord($key, ctrl=$control, shift=$shift, alt=$alt, meta=$meta)';
}

/// 键名归一化：大小写、空格别名与常见写法统一成小写规范名。
String normalizeShortcutKey(String raw) {
  final k = raw.trim().toLowerCase();
  if (k.isEmpty && raw.isNotEmpty) return 'space'; // 裸空格键常见写法 " " / "  "
  if (k == ' ' || k == 'space' || k == 'spacebar') return 'space';
  return k;
}

/// 把一次按键解析成动作；返回 null 表示不处理（交给其它组件 / 输入框）。
///
/// - [editingText] 为 true 时一律返回 null：输入歌名、搜索词时不能抢空格 / 方向键。
/// - 只认精确的修饰键组合：Ctrl+Shift+→、Alt+← 等不猜、不误触。
/// - 主修饰键同时接受 Control（Windows/Linux）与 Meta（macOS ⌘），但两者同时按下不认。
ShortcutAction? resolveShortcut(ShortcutChord chord, {bool editingText = false}) {
  if (editingText) return null;
  if (chord.alt || (chord.control && chord.meta)) return null;
  final primary = chord.control || chord.meta;
  final k = normalizeShortcutKey(chord.key);
  switch (k) {
    case 'space':
      return (!primary && !chord.shift) ? ShortcutAction.playPause : null;
    case 'arrowleft':
      if (primary && !chord.shift) return ShortcutAction.previousTrack;
      if (!primary && chord.shift) return ShortcutAction.seekBackwardLong;
      if (!primary && !chord.shift) return ShortcutAction.seekBackward;
      return null;
    case 'arrowright':
      if (primary && !chord.shift) return ShortcutAction.nextTrack;
      if (!primary && chord.shift) return ShortcutAction.seekForwardLong;
      if (!primary && !chord.shift) return ShortcutAction.seekForward;
      return null;
    case 'arrowup':
      return (!primary && !chord.shift) ? ShortcutAction.volumeUp : null;
    case 'arrowdown':
      return (!primary && !chord.shift) ? ShortcutAction.volumeDown : null;
    case 'm':
      return (!primary && !chord.shift) ? ShortcutAction.toggleMute : null;
    case 's':
      return (!primary && !chord.shift) ? ShortcutAction.cyclePlayMode : null;
    default:
      return null;
  }
}

/// 长按连发是否允许重复触发：只允许连续快进快退 / 调音量；切换类动作按住不连点。
bool allowsShortcutRepeat(ShortcutAction action) {
  switch (action) {
    case ShortcutAction.seekBackward:
    case ShortcutAction.seekForward:
    case ShortcutAction.seekBackwardLong:
    case ShortcutAction.seekForwardLong:
    case ShortcutAction.volumeDown:
    case ShortcutAction.volumeUp:
      return true;
    case ShortcutAction.playPause:
    case ShortcutAction.nextTrack:
    case ShortcutAction.previousTrack:
    case ShortcutAction.toggleMute:
    case ShortcutAction.cyclePlayMode:
      return false;
  }
}

/// 动作对应的进度增量（毫秒）；非进度动作返回 0。
int seekDeltaMsFor(ShortcutAction action) {
  switch (action) {
    case ShortcutAction.seekBackward:
      return -kSeekShortMs;
    case ShortcutAction.seekForward:
      return kSeekShortMs;
    case ShortcutAction.seekBackwardLong:
      return -kSeekLongMs;
    case ShortcutAction.seekForwardLong:
      return kSeekLongMs;
    default:
      return 0;
  }
}

/// 时长未知时取 [positionMs]+[deltaMs] 的下界 0；已知时长时夹到 [0, durationMs]。
int seekTargetMs(int positionMs, int durationMs, int deltaMs) {
  final pos = positionMs < 0 ? 0 : positionMs;
  final raw = pos + deltaMs;
  if (raw < 0) return 0;
  if (durationMs > 0 && raw > durationMs) return durationMs;
  return raw;
}

/// 音量快捷键的目标音量（按 5% 步进归一化，夹在 0%–100%）。
double volumeTargetFor(ShortcutAction action, double current) {
  final base = normalizeVolume(current);
  if (action == ShortcutAction.volumeUp) return normalizeVolume(base + kVolumeStep);
  if (action == ShortcutAction.volumeDown) return normalizeVolume(base - kVolumeStep);
  return base;
}

/// mm:ss（超过一小时用 h:mm:ss），用于快进 / 快退后的瞬时反馈。
String shortcutClockLabel(int ms) {
  final total = ms < 0 ? 0 : ms ~/ 1000;
  final h = total ~/ 3600;
  final m = (total % 3600) ~/ 60;
  final s = total % 60;
  String two(int v) => v.toString().padLeft(2, '0');
  return h > 0 ? '$h:${two(m)}:${two(s)}' : '${two(m)}:${two(s)}';
}

/// 快捷键操作的瞬时反馈文案；空串表示不弹提示（上一首 / 下一首由界面自身反馈）。
String shortcutFeedbackText(
  ShortcutAction action, {
  required double volume,
  required bool mutedAfter,
  required int positionMs,
  required int durationMs,
  String playModeLabel = '',
}) {
  switch (action) {
    case ShortcutAction.seekBackward:
    case ShortcutAction.seekForward:
    case ShortcutAction.seekBackwardLong:
    case ShortcutAction.seekForwardLong:
      final delta = seekDeltaMsFor(action);
      final target = seekTargetMs(positionMs, durationMs, delta);
      final verb = delta < 0 ? '快退' : '快进';
      final secs = delta.abs() ~/ 1000;
      return '$verb $secs 秒 · ${shortcutClockLabel(target)}';
    case ShortcutAction.volumeDown:
    case ShortcutAction.volumeUp:
      return '音量 ${volumePercent(volume)}%';
    case ShortcutAction.toggleMute:
      return mutedAfter ? '已静音' : '已取消静音';
    case ShortcutAction.cyclePlayMode:
      return playModeLabel.isEmpty ? '已切换播放模式' : '播放模式：$playModeLabel';
    case ShortcutAction.playPause:
    case ShortcutAction.nextTrack:
    case ShortcutAction.previousTrack:
      return '';
  }
}

/// 快捷键帮助面板用的只读条目（也是测试断言与文档的唯一口径）。
class ShortcutHelpEntry {
  final String action;
  final String keys;
  const ShortcutHelpEntry(this.action, this.keys);
}

class ShortcutHelpGroup {
  final String title;
  final List<ShortcutHelpEntry> entries;
  const ShortcutHelpGroup(this.title, this.entries);
}

const List<ShortcutHelpGroup> kShortcutHelpGroups = [
  ShortcutHelpGroup('播放', [
    ShortcutHelpEntry('播放 / 暂停', '空格'),
    ShortcutHelpEntry('上一首', 'Ctrl + ←'),
    ShortcutHelpEntry('下一首', 'Ctrl + →'),
    ShortcutHelpEntry('切换播放模式', 'S'),
  ]),
  ShortcutHelpGroup('播放进度', [
    ShortcutHelpEntry('快退 5 秒', '←'),
    ShortcutHelpEntry('快进 5 秒', '→'),
    ShortcutHelpEntry('快退 30 秒', 'Shift + ←'),
    ShortcutHelpEntry('快进 30 秒', 'Shift + →'),
  ]),
  ShortcutHelpGroup('音量与静音', [
    ShortcutHelpEntry('音量加 5%', '↑'),
    ShortcutHelpEntry('音量减 5%', '↓'),
    ShortcutHelpEntry('静音 / 取消静音', 'M'),
  ]),
];