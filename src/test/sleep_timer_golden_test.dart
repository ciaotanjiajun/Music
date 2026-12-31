import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'font_paths.dart';
import 'package:music/src/framework/platform/noop_shell.dart';
import 'package:music/src/framework/platform/platform_shell.dart';
import 'package:music/src/framework/source/music_source.dart';
import 'package:music/src/services/rust_core.dart';
import 'package:music/src/state/player_controller.dart';
import 'package:music/src/state/sleep_timer_controller.dart';
import 'package:music/src/ui/sleep_timer_sheet.dart';

/// 固定快照桥：用于同一棵组件树并排渲染三种 Rust 快照状态（golden 用），
/// 不复制任何状态机逻辑；快照内容由真实 Rust 核心命令生成。
class _PresetBridge implements SleepTimerBridge {
  _PresetBridge(this.snapshot);
  final Map<String, dynamic> snapshot;

  @override
  Map<String, dynamic> command(Map<String, dynamic> command, int nowMs) =>
      snapshot;
}

const _goldenNowMs = 1700000000000;

Map<String, dynamic> _rustSleepCommand(Map<String, dynamic> command,
        {int? nowMs}) =>
    RustCore.sleepTimerCommand(
      command,
      nowMs ?? _goldenNowMs,
    );

class _FakeSource implements MusicSource {
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _SleepSoundShell extends NoopShell {
  @override
  bool get hasSleepSound => true;

  @override
  Future<bool> startSleepSound() async => true;

  @override
  double? takeSleepSoundLevel() => null;
}

Future<void> _loadFont(String family, String path) async {
  final f = File(path);
  if (!f.existsSync()) throw StateError('字体不存在：$path');
  final bytes = await f.readAsBytes();
  final loader = FontLoader(family)
    ..addFont(Future.value(ByteData.sublistView(bytes)));
  await loader.load();
}

ThemeData _theme() => ThemeData(
      useMaterial3: true,
      fontFamily: 'TestCN',
      colorSchemeSeed: const Color(0xFF6750A4),
    );

Widget _panelHarness(SleepTimerController timer) =>
    ChangeNotifierProvider<SleepTimerController>.value(
      value: timer,
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: _theme(),
        home: Scaffold(
          body: Align(
            alignment: Alignment.bottomCenter,
            child: SizedBox(
              width: 390,
              child: const SleepTimerSheet(),
            ),
          ),
        ),
      ),
    );

Widget _capsuleRow(SleepTimerController timer) => SizedBox(
      height: 60,
      child: ChangeNotifierProvider<SleepTimerController>.value(
        value: timer,
        child: const Stack(
          children: [
            Positioned(
              top: 12,
              left: 0,
              right: 0,
              child: SleepTimerCapsule(),
            ),
          ],
        ),
      ),
    );

void main() {
  setUpAll(() async {
    await _loadFont('TestCN', testChineseFontPath());
    await _loadFont('MaterialIcons', materialIconsFontPath());
  });

  setUp(() {
    PlatformShell.debugOverride(NoopShell());
  });

  testWidgets('golden：睡眠定时面板含倒计时与已勾选播完整首歌', (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 680));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final player = PlayerController(_FakeSource());
    final timer = SleepTimerController(player, nowMs: () => _goldenNowMs);
    addTearDown(() {
      timer.dispose();
      player.dispose();
    });
    timer.startCountdown(const Duration(minutes: 10));
    timer.setFinishCurrentTrack(true);

    await tester.pumpWidget(_panelHarness(timer));
    await tester.pump();
    expect(find.text('播完整首歌再停止播放'), findsOneWidget);
    expect(tester.widget<ChoiceChip>(
            find.byKey(const ValueKey('sleep-after-current')))
        .selected, isTrue);
    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile(testGoldenPath('sleep_timer_panel.png')),
    );
  });

  testWidgets('golden：睡眠定时面板含倒计时与未勾选播完整首歌', (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 680));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final player = PlayerController(_FakeSource());
    final timer = SleepTimerController(player, nowMs: () => _goldenNowMs);
    addTearDown(() {
      timer.dispose();
      player.dispose();
    });
    timer.startCountdown(const Duration(minutes: 10));
    expect(timer.finishCurrentTrack, isFalse);

    await tester.pumpWidget(_panelHarness(timer));
    await tester.pump();
    expect(find.text('播完整首歌再停止播放'), findsOneWidget);
    expect(
      tester
          .widget<ChoiceChip>(find.byKey(const ValueKey('sleep-after-current')))
          .selected,
      isFalse,
    );
    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile(testGoldenPath('sleep_timer_panel_unchecked.png')),
    );
  });

  testWidgets('golden：智能关闭接管面板时隐藏底部勾选项', (tester) async {
    PlatformShell.debugOverride(_SleepSoundShell());
    await tester.binding.setSurfaceSize(const Size(390, 680));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final player = PlayerController(_FakeSource());
    final timer = SleepTimerController(player, nowMs: () => _goldenNowMs);
    addTearDown(() {
      timer.dispose();
      player.dispose();
    });
    await timer.setAutoSleep(true);
    expect(timer.autoSleepEnabled, isTrue);

    await tester.pumpWidget(_panelHarness(timer));
    await tester.pump();
    expect(find.text('把手机放在枕边'), findsOneWidget);
    expect(find.byKey(const ValueKey('sleep-after-current')), findsNothing);
    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile(testGoldenPath('sleep_timer_panel_smart.png')),
    );
  });

  testWidgets('golden：顶部胶囊在倒计时、待暂停、智能关闭下的统一文案', (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 420));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    // 用真实 Rust 命令生成三种状态的快照，再分别注入布局测试，避免 Rust
    // 全局单例在三个并排控制器之间互相覆盖。
    _rustSleepCommand({'type': 'reset'});
    _rustSleepCommand({'type': 'start_countdown', 'totalMs': 600000});
    final countdownSnapshot = _rustSleepCommand({'type': 'tick'}, nowMs: _goldenNowMs + 6000);
    expect(countdownSnapshot['statusCapsuleText'], '09:54 后自动暂停');

    _rustSleepCommand({'type': 'reset'});
    _rustSleepCommand({'type': 'playback_state', 'playing': true, 'hasTrack': true});
    _rustSleepCommand({'type': 'set_finish_current_track', 'value': true});
    _rustSleepCommand({'type': 'start_countdown', 'totalMs': 1000});
    final pendingSnapshot = _rustSleepCommand({'type': 'tick'}, nowMs: _goldenNowMs + 1000);
    expect(pendingSnapshot['pendingFinishCurrentTrack'], isTrue);

    _rustSleepCommand({'type': 'reset'});
    final smartSnapshot = _rustSleepCommand({
      'type': 'set_auto_sleep',
      'enabled': true,
      'thresholdMs': 1200000,
      'useSleepSound': false,
      'micOk': false,
    });
    expect(smartSnapshot['smartStatusText'], '无操作 20 分钟后自动暂停');

    final player1 = PlayerController(_FakeSource());
    final timer1 = SleepTimerController(player1,
        bridge: _PresetBridge(countdownSnapshot), nowMs: () => _goldenNowMs);
    final player2 = PlayerController(_FakeSource());
    final timer2 = SleepTimerController(player2,
        bridge: _PresetBridge(pendingSnapshot), nowMs: () => _goldenNowMs);
    final player3 = PlayerController(_FakeSource());
    final timer3 = SleepTimerController(player3,
        bridge: _PresetBridge(smartSnapshot), nowMs: () => _goldenNowMs);
    addTearDown(() {
      timer1.dispose();
      player1.dispose();
      timer2.dispose();
      player2.dispose();
      timer3.dispose();
      player3.dispose();
    });

    await tester.pumpWidget(
      MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: _theme(),
        home: Scaffold(
          backgroundColor: const Color(0xFFF7F2FA),
          body: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
            child: Column(
              children: [
                _capsuleRow(timer1),
                _capsuleRow(timer2),
                _capsuleRow(timer3),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.text('09:54 后自动暂停'), findsOneWidget);
    expect(find.text('播完整首歌后暂停'), findsOneWidget);
    expect(find.text('无操作 20 分钟后自动暂停'), findsOneWidget);
    expect(find.textContaining('播完当前歌曲后自动暂停'), findsNothing);
    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile(testGoldenPath('sleep_timer_capsules.png')),
    );
  });
}
