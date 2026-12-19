/// 桌面键盘快捷键纯规则自检（`dart run tool/verify_keyboard_shortcuts.dart`）。
///
/// 覆盖：键名归一化、11 个动作映射、精确修饰键组合、文本输入让位、
/// 长按连发策略、快进快退夹取、音量步进、反馈文案与帮助清单口径。
library;

import 'dart:io';

import 'package:music/src/library/keyboard_shortcuts.dart';

int _pass = 0;
int _fail = 0;

void check(String name, bool ok, [String extra = '']) {
  if (ok) {
    _pass++;
    stdout.writeln('PASS  $name${extra.isEmpty ? '' : '  ($extra)'}');
  } else {
    _fail++;
    stdout.writeln('FAIL  $name${extra.isEmpty ? '' : '  ($extra)'}');
  }
}

bool near(double a, double b) => (a - b).abs() < 1e-9;

void main() {
  // ------------------------------------------------ 常量与键名归一化
  check('const.seekShort', kSeekShortMs == 5000);
  check('const.seekLong', kSeekLongMs == 30000);
  check('key.spaceWord', normalizeShortcutKey('Space') == 'space');
  check('key.spaceBlank', normalizeShortcutKey('  ') == 'space');
  check('key.spacebar', normalizeShortcutKey('Spacebar') == 'space');
  check('key.upper', normalizeShortcutKey(' ArrowLeft ') == 'arrowleft');
  check('key.letter', normalizeShortcutKey('M') == 'm');

  // ------------------------------------------------ 11 个动作的精确映射
  final space = resolveShortcut(const ShortcutChord(key: 'space'));
  check('map.space', space == ShortcutAction.playPause);
  check('map.ctrlLeft',
      resolveShortcut(const ShortcutChord(key: 'arrowleft', control: true)) ==
          ShortcutAction.previousTrack);
  check('map.ctrlRight',
      resolveShortcut(const ShortcutChord(key: 'arrowright', control: true)) ==
          ShortcutAction.nextTrack);
  check('map.metaLeft',
      resolveShortcut(const ShortcutChord(key: 'arrowleft', meta: true)) ==
          ShortcutAction.previousTrack);
  check('map.metaRight',
      resolveShortcut(const ShortcutChord(key: 'arrowright', meta: true)) ==
          ShortcutAction.nextTrack);
  check('map.left',
      resolveShortcut(const ShortcutChord(key: 'arrowleft')) ==
          ShortcutAction.seekBackward);
  check('map.right',
      resolveShortcut(const ShortcutChord(key: 'arrowright')) ==
          ShortcutAction.seekForward);
  check('map.shiftLeft',
      resolveShortcut(const ShortcutChord(key: 'arrowleft', shift: true)) ==
          ShortcutAction.seekBackwardLong);
  check('map.shiftRight',
      resolveShortcut(const ShortcutChord(key: 'arrowright', shift: true)) ==
          ShortcutAction.seekForwardLong);
  check('map.up',
      resolveShortcut(const ShortcutChord(key: 'arrowup')) ==
          ShortcutAction.volumeUp);
  check('map.down',
      resolveShortcut(const ShortcutChord(key: 'arrowdown')) ==
          ShortcutAction.volumeDown);
  check('map.m',
      resolveShortcut(const ShortcutChord(key: 'm')) == ShortcutAction.toggleMute);
  check('map.s',
      resolveShortcut(const ShortcutChord(key: 's')) == ShortcutAction.cyclePlayMode);
  check('map.mUpper',
      resolveShortcut(const ShortcutChord(key: 'M')) == ShortcutAction.toggleMute);

  // ------------------------------------------------ 不认识的组合一律 null
  check('neg.ctrlSpace',
      resolveShortcut(const ShortcutChord(key: 'space', control: true)) == null);
  check('neg.shiftSpace',
      resolveShortcut(const ShortcutChord(key: 'space', shift: true)) == null);
  check('neg.ctrlShiftRight',
      resolveShortcut(
              const ShortcutChord(key: 'arrowright', control: true, shift: true)) ==
          null);
  check('neg.ctrlMetaLeft',
      resolveShortcut(
              const ShortcutChord(key: 'arrowleft', control: true, meta: true)) ==
          null);
  check('neg.altLeft',
      resolveShortcut(const ShortcutChord(key: 'arrowleft', alt: true)) == null);
  check('neg.shiftM',
      resolveShortcut(const ShortcutChord(key: 'm', shift: true)) == null);
  check('neg.ctrlS',
      resolveShortcut(const ShortcutChord(key: 's', control: true)) == null);
  check('neg.ctrlUp',
      resolveShortcut(const ShortcutChord(key: 'arrowup', control: true)) == null);
  check('neg.shiftDown',
      resolveShortcut(const ShortcutChord(key: 'arrowdown', shift: true)) == null);
  check('neg.unknownKey',
      resolveShortcut(const ShortcutChord(key: 'enter')) == null);
  check('neg.altSpace',
      resolveShortcut(const ShortcutChord(key: 'space', alt: true)) == null);

  // ------------------------------------------------ 输入文字时全部让位
  final editingKeys = <ShortcutChord>[
    const ShortcutChord(key: 'space'),
    const ShortcutChord(key: 'arrowleft', control: true),
    const ShortcutChord(key: 'arrowup'),
    const ShortcutChord(key: 'm'),
    const ShortcutChord(key: 's'),
  ];
  check('edit.allSuppressed',
      editingKeys.every((c) => resolveShortcut(c, editingText: true) == null));
  check('edit.nonEditingStillWorks',
      resolveShortcut(editingKeys.first) == ShortcutAction.playPause);

  // ------------------------------------------------ 长按连发策略
  final repeatable = [
    ShortcutAction.seekBackward,
    ShortcutAction.seekForward,
    ShortcutAction.seekBackwardLong,
    ShortcutAction.seekForwardLong,
    ShortcutAction.volumeDown,
    ShortcutAction.volumeUp,
  ];
  final oneShot = [
    ShortcutAction.playPause,
    ShortcutAction.nextTrack,
    ShortcutAction.previousTrack,
    ShortcutAction.toggleMute,
    ShortcutAction.cyclePlayMode,
  ];
  check('repeat.allowed', repeatable.every(allowsShortcutRepeat));
  check('repeat.blocked', oneShot.every((a) => !allowsShortcutRepeat(a)));
  check('repeat.totalActions',
      repeatable.length + oneShot.length == ShortcutAction.values.length);

  // ------------------------------------------------ 快进快退增量
  check('delta.short',
      seekDeltaMsFor(ShortcutAction.seekBackward) == -5000 &&
          seekDeltaMsFor(ShortcutAction.seekForward) == 5000);
  check('delta.long',
      seekDeltaMsFor(ShortcutAction.seekBackwardLong) == -30000 &&
          seekDeltaMsFor(ShortcutAction.seekForwardLong) == 30000);
  check('delta.nonSeek',
      seekDeltaMsFor(ShortcutAction.playPause) == 0 &&
          seekDeltaMsFor(ShortcutAction.volumeUp) == 0);

  // ------------------------------------------------ 目标进度夹取
  check('seek.mid', seekTargetMs(60000, 200000, 5000) == 65000);
  check('seek.backToZero', seekTargetMs(2000, 200000, -5000) == 0);
  check('seek.clampEnd', seekTargetMs(198000, 200000, 5000) == 200000);
  check('seek.clampEndLong', seekTargetMs(190000, 200000, 30000) == 200000);
  check('seek.exactEnd', seekTargetMs(200000, 200000, 5000) == 200000);
  check('seek.unknownDuration', seekTargetMs(8000, 0, 5000) == 13000);
  check('seek.unknownClampZero', seekTargetMs(1000, 0, -5000) == 0);
  check('seek.negativePosition', seekTargetMs(-50, 200000, 5000) == 5000);

  // ------------------------------------------------ 音量步进
  check('vol.up', near(volumeTargetFor(ShortcutAction.volumeUp, 0.60), 0.65));
  check('vol.down', near(volumeTargetFor(ShortcutAction.volumeDown, 0.60), 0.55));
  check('vol.topClamp', near(volumeTargetFor(ShortcutAction.volumeUp, 1.0), 1.0));
  check('vol.bottomClamp', near(volumeTargetFor(ShortcutAction.volumeDown, 0.0), 0.0));
  check('vol.normalizeInput',
      near(volumeTargetFor(ShortcutAction.volumeUp, 0.37), 0.40));
  check('vol.nonVolumeNoChange',
      near(volumeTargetFor(ShortcutAction.playPause, 0.42), 0.40));

  // ------------------------------------------------ 时间标签
  check('clock.zero', shortcutClockLabel(0) == '00:00');
  check('clock.seconds', shortcutClockLabel(83000) == '01:23');
  check('clock.hour', shortcutClockLabel(3723000) == '1:02:03');
  check('clock.floorMs', shortcutClockLabel(12999) == '00:12');
  check('clock.negative', shortcutClockLabel(-500) == '00:00');

  // ------------------------------------------------ 瞬时反馈文案
  String toast(ShortcutAction a,
          {double volume = 0.6,
          bool mutedAfter = false,
          int pos = 60000,
          int dur = 200000,
          String mode = ''}) =>
      shortcutFeedbackText(a,
          volume: volume,
          mutedAfter: mutedAfter,
          positionMs: pos,
          durationMs: dur,
          playModeLabel: mode);
  check('toast.forward5', toast(ShortcutAction.seekForward) == '快进 5 秒 | 01:05');
  check('toast.backward5', toast(ShortcutAction.seekBackward) == '快退 5 秒 | 00:55');
  check('toast.forward30', toast(ShortcutAction.seekForwardLong) == '快进 30 秒 | 01:30');
  check('toast.back30Clamp', toast(ShortcutAction.seekBackwardLong, pos: 2000) == '快退 30 秒 | 00:00');
  check('toast.volUp', toast(ShortcutAction.volumeUp, volume: 0.65) == '音量 65%');
  check('toast.muteOn', toast(ShortcutAction.toggleMute, mutedAfter: true) == '已静音');
  check('toast.muteOff', toast(ShortcutAction.toggleMute, mutedAfter: false) == '已取消静音');
  check('toast.mode', toast(ShortcutAction.cyclePlayMode, mode: '单曲循环') == '播放模式：单曲循环');
  check('toast.modeEmpty', toast(ShortcutAction.cyclePlayMode) == '已切换播放模式');
  check('toast.silentTransport',
      toast(ShortcutAction.playPause).isEmpty &&
          toast(ShortcutAction.nextTrack).isEmpty &&
          toast(ShortcutAction.previousTrack).isEmpty);

  // ------------------------------------------------ 帮助面板口径
  final entries = kShortcutHelpGroups.expand((g) => g.entries).toList();
  check('help.groups', kShortcutHelpGroups.length == 3);
  check('help.entries', entries.length == 11);
  check('help.uniqueKeys', entries.map((e) => e.keys).toSet().length == 11);
  check('help.space', entries.any((e) => e.keys == '空格' && e.action.contains('播放')));
  check('help.ctrlNext', entries.any((e) => e.keys == 'Ctrl + →' && e.action == '下一首'));
  check('help.shiftBack', entries.any((e) => e.keys == 'Shift + ←' && e.action == '快退 30 秒'));
  check('help.mute', entries.any((e) => e.keys == 'M' && e.action.contains('静音')));

  stdout.writeln('PASS_COUNT=$_pass FAIL_COUNT=$_fail');
  if (_fail > 0) exitCode = 1;
}