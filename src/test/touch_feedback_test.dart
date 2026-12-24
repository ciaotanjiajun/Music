import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:music/src/library/local_track.dart';
import 'package:music/src/ui/home_page.dart';
import 'package:music/src/ui/local_widgets.dart';
import 'package:music/src/ui/settings_widgets.dart';
import 'package:music/src/ui/touch_feedback.dart';

void main() {
  final List<Object?> haptics = <Object?>[];
  TestDefaultBinaryMessenger? messenger;

  setUp(() {
    haptics.clear();
    messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger!.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'HapticFeedback.vibrate') {
        haptics.add(call.arguments);
      }
      return null;
    });
  });

  tearDown(() {
    messenger?.setMockMethodCallHandler(SystemChannels.platform, null);
  });

  Widget buildSubject({
    required VoidCallback onPlayToggle,
    required VoidCallback onTrackTap,
    required VoidCallback onTrackLongPress,
    required VoidCallback onNavTap,
    required ValueChanged<bool> onSwitch,
  }) {
    return MaterialApp(
      theme: ThemeData(useMaterial3: true),
      home: Scaffold(
        body: Column(
          children: [
            AppPressable(
              key: const ValueKey('test-play-toggle'),
              shape: const CircleBorder(),
              haptic: TouchHaptic.medium,
              onTap: onPlayToggle,
              child: const SizedBox(width: 48, height: 48),
            ),
            LocalTrackTile(
              key: const ValueKey('test-song-row'),
              track: const LocalTrack(
                path: r'C:\Music\demo.mp3',
                title: '测试歌曲',
                artists: ['测试歌手'],
                durationMs: 180000,
              ),
              playing: false,
              onTap: onTrackTap,
              onLongPress: onTrackLongPress,
            ),
            SettingsSwitchRow(
              key: const ValueKey('test-settings-switch'),
              icon: Icons.notifications_active_rounded,
              title: '接收更新通知',
              value: false,
              onChanged: onSwitch,
            ),
          ],
        ),
        bottomNavigationBar: HomeBottomNav(
          selectedKey: 'local',
          hasPlugins: true,
          onLocalTap: onNavTap,
          onSourceTap: () {},
          onSettingsTap: () {},
        ),
      ),
    );
  }

  testWidgets('Android 点击播放暂停、歌曲行、底部导航、设置开关会发送 HapticFeedback.vibrate',
      (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    var playTaps = 0;
    var rowTaps = 0;
    var longPresses = 0;
    var navTaps = 0;
    var switchChanges = 0;
    await tester.pumpWidget(buildSubject(
      onPlayToggle: () => playTaps++,
      onTrackTap: () => rowTaps++,
      onTrackLongPress: () => longPresses++,
      onNavTap: () => navTaps++,
      onSwitch: (_) => switchChanges++,
    ));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('test-play-toggle')));
    await tester.pump();
    expect(playTaps, 1);
    expect(haptics, ['HapticFeedbackType.mediumImpact']);
    haptics.clear();

    await tester.tap(find.byKey(const ValueKey('test-song-row')));
    await tester.pump();
    expect(rowTaps, 1);
    expect(haptics, ['HapticFeedbackType.selectionClick']);
    haptics.clear();

    await tester.longPress(find.byKey(const ValueKey('test-song-row')));
    await tester.pump();
    expect(longPresses, 1);
    expect(haptics, ['HapticFeedbackType.heavyImpact']);
    haptics.clear();

    await tester.tap(find.text('本地'));
    await tester.pump();
    expect(navTaps, 1);
    expect(haptics, ['HapticFeedbackType.selectionClick']);
    haptics.clear();

    final switchFinder = find.byKey(const ValueKey('test-settings-switch'));
    await tester.tap(find.descendant(of: switchFinder, matching: find.byType(Switch)));
    await tester.pump();
    expect(switchChanges, 1);
    expect(haptics, ['HapticFeedbackType.selectionClick']);
  });

  testWidgets('桌面端点击同一批控件不发送 HapticFeedback 平台调用', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    var taps = 0;
    await tester.pumpWidget(buildSubject(
      onPlayToggle: () => taps++,
      onTrackTap: () => taps++,
      onTrackLongPress: () => taps++,
      onNavTap: () => taps++,
      onSwitch: (_) => taps++,
    ));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('test-play-toggle')));
    await tester.tap(find.byKey(const ValueKey('test-song-row')));
    await tester.longPress(find.byKey(const ValueKey('test-song-row')));
    await tester.tap(find.text('本地'));
    final switchFinder = find.byKey(const ValueKey('test-settings-switch'));
    await tester.tap(find.descendant(of: switchFinder, matching: find.byType(Switch)));
    await tester.pump();
    expect(taps, 5);
    expect(haptics, isEmpty);
  });
}