import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:music/src/framework/platform/noop_shell.dart';
import 'package:music/src/framework/platform/platform_shell.dart';
import 'package:music/src/framework/source/music_source.dart';
import 'package:music/src/state/player_controller.dart';
import 'package:music/src/state/sleep_timer_controller.dart';
import 'package:music/src/ui/sleep_timer_sheet.dart';

class _FakeSource implements MusicSource {
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

Map<String, dynamic> _snap({
  String mode = 'off',
  bool pendingFinishCurrentTrack = false,
  bool finishCurrentTrack = false,
  bool autoSleepEnabled = false,
  String smartStatusText = '',
  String statusCapsuleText = '',
  String panelHintText = '选择时长立即开始计时，到点自动暂停',
  int countdownTotalMs = 0,
  int remainingMs = 0,
  bool active = false,
}) {
  final smart = autoSleepEnabled;
  return {
    'ok': true,
    'mode': mode,
    'panelMode': smart ? 'smart' : 'manual',
    'showTimeCard': !smart,
    'showSmartGuide': smart,
    'showFinishOption': true,
    'panelHintText': panelHintText,
    'countdownTotalMs': countdownTotalMs,
    'remainingMs': remainingMs,
    'finishCurrentTrack': smart || finishCurrentTrack,
    'finishCurrentTrackLocked': smart,
    'pendingFinishCurrentTrack': pendingFinishCurrentTrack,
    'autoSleepEnabled': smart,
    'micMonitorActive': false,
    'useSleepSound': false,
    'idleThresholdMs': 1200000,
    'idleTriggered': false,
    'smartRemainingMs': 0,
    'smartCalmSeconds': 0,
    'noiseBaseline': 0.0,
    'smartStatusText': smartStatusText,
    'statusCapsuleText': statusCapsuleText,
    'lastAction': null,
    'fadeActive': false,
    'fadeGain': 1.0,
    'active':
        active || mode == 'countdown' || pendingFinishCurrentTrack || smart,
    'effects': <Map<String, dynamic>>[],
  };
}

/// 可脚本化快照桥：模拟 Rust 内部定时线程在后台更新快照，控制器只能轮询渲染。
class _ScriptedBridge implements SleepTimerBridge {
  Map<String, dynamic> current = _snap();
  final List<Map<String, dynamic>> commands = [];

  @override
  Map<String, dynamic> command(Map<String, dynamic> command) {
    commands.add(Map<String, dynamic>.from(command));
    return current;
  }

  @override
  Map<String, dynamic> snapshot() => current;
}

Widget _capsuleHarness(SleepTimerController timer) =>
    ChangeNotifierProvider<SleepTimerController>.value(
      value: timer,
      child: MaterialApp(
        home: Scaffold(
          body: Stack(
            children: const [
              Positioned(
                top: 20,
                left: 0,
                right: 0,
                child: SleepTimerCapsule(),
              ),
            ],
          ),
        ),
      ),
    );

void main() {
  setUp(() {
    PlatformShell.debugOverride(NoopShell());
  });

  testWidgets('顶部胶囊：倒计时、待暂停、智能关闭三种状态文案正确且无旧文案', (tester) async {
    final bridge = _ScriptedBridge();
    final player = PlayerController(_FakeSource());
    final timer = SleepTimerController(player, bridge: bridge);
    addTearDown(() {
      timer.dispose();
      player.dispose();
    });

    await tester.pumpWidget(_capsuleHarness(timer));
    expect(find.byKey(const ValueKey('sleep-timer-capsule')), findsNothing);

    // 手动倒计时进行中：快照文案由 Rust 给出。
    bridge.current = _snap(
      mode: 'countdown',
      countdownTotalMs: 600000,
      remainingMs: 600000,
      finishCurrentTrack: true,
      statusCapsuleText: '10:00 后自动暂停',
      panelHintText: '剩余 10:00 后自动暂停播放',
    );
    timer.startCountdown(const Duration(minutes: 10));
    await tester.pump();
    expect(bridge.commands.last['type'], 'start_countdown');
    expect(find.text('10:00 后自动暂停'), findsOneWidget);

    // Dart 时间流逝不会自行递减：快照仍是 10:00 时文案保持不变。
    timer.startCountdown(const Duration(minutes: 10));
    await tester.pump(const Duration(seconds: 6));
    expect(find.text('10:00 后自动暂停'), findsOneWidget);

    // Rust 内部定时线程推进后，轮询快照直接渲染 09:54，Dart 未发送任何 tick。
    bridge.current = _snap(
      mode: 'countdown',
      countdownTotalMs: 600000,
      remainingMs: 594000,
      finishCurrentTrack: true,
      statusCapsuleText: '09:54 后自动暂停',
      panelHintText: '剩余 09:54 后自动暂停播放',
    );
    timer.debugPollSnapshot();
    await tester.pump();
    expect(find.text('09:54 后自动暂停'), findsOneWidget);
    expect(bridge.commands.where((c) => c['type'] == 'tick'), isEmpty);
    expect(find.textContaining('播完当前歌曲后自动暂停'), findsNothing);

    // 倒计时到点且勾选播完整首歌：Rust 进入待暂停状态。
    bridge.current = _snap(
      pendingFinishCurrentTrack: true,
      finishCurrentTrack: true,
      statusCapsuleText: '播完整首歌后暂停',
      panelHintText: '播完整首歌后暂停',
    );
    timer.debugPollSnapshot();
    await tester.pump();
    expect(find.text('播完整首歌后暂停'), findsOneWidget);
    expect(find.textContaining('播完当前歌曲后自动暂停'), findsNothing);
    expect(find.textContaining('后自动暂停'), findsNothing);

    // 开启智能关闭：显示现有 smartStatusText，不再显示待暂停文案。
    bridge.current = _snap(
      autoSleepEnabled: true,
      smartStatusText: '无操作 20 分钟后自动暂停',
      statusCapsuleText: '无操作 20 分钟后自动暂停',
      panelHintText: '',
    );
    timer.debugPollSnapshot();
    await tester.pump();
    expect(timer.autoSleepEnabled, isTrue);
    expect(timer.pendingFinishCurrentTrack, isFalse);
    expect(timer.finishCurrentTrack, isTrue);
    expect(timer.finishCurrentTrackLocked, isTrue);
    expect(timer.showFinishOption, isTrue);
    expect(find.text('无操作 20 分钟后自动暂停'), findsOneWidget);
    expect(find.text('播完整首歌后暂停'), findsNothing);
    expect(find.textContaining('播完当前歌曲后自动暂停'), findsNothing);
  });
}
