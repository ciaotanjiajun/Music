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
  _PresetBridge(this.data);
  final Map<String, dynamic> data;

  @override
  Map<String, dynamic> command(Map<String, dynamic> command) => data;

  @override
  Map<String, dynamic> snapshot() => data;
}

Map<String, dynamic> _rustSleepCommand(Map<String, dynamic> command) =>
    RustCore.sleepTimerCommand(command);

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
    final timer = SleepTimerController(player);
    addTearDown(() {
      timer.dispose();
      player.dispose();
    });
    // 真实 Rust 内部时钟推进 1ms 也会从 10:00 跳到 09:59；这里给 900ms 余量，
    // 让「开始倒计时 + 勾选」两步命令后的面板仍稳定显示 10:00。
    timer.startCountdown(const Duration(milliseconds: 600900));
    timer.setFinishCurrentTrack(true);

    await tester.pumpWidget(_panelHarness(timer));
    await tester.pump();
    expect(find.text('播完整首歌再停止播放'), findsOneWidget);
    expect(
        tester
            .widget<ChoiceChip>(
                find.byKey(const ValueKey('sleep-after-current')))
            .selected,
        isTrue);
    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile(testGoldenPath('sleep_timer_panel.png')),
    );
  });

  testWidgets('golden：睡眠定时面板含倒计时与未勾选播完整首歌', (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 680));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final player = PlayerController(_FakeSource());
    final timer = SleepTimerController(player);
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

  testWidgets('golden：智能关闭接管面板时底部勾选项仍显示且固定选中', (tester) async {
    PlatformShell.debugOverride(_SleepSoundShell());
    await tester.binding.setSurfaceSize(const Size(390, 680));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final player = PlayerController(_FakeSource());
    final timer = SleepTimerController(player);
    addTearDown(() {
      timer.dispose();
      player.dispose();
    });
    await timer.setAutoSleep(true);
    expect(timer.autoSleepEnabled, isTrue);

    await tester.pumpWidget(_panelHarness(timer));
    await tester.pump();
    expect(find.text('把手机放在枕边'), findsOneWidget);
    final chipFinder = find.byKey(const ValueKey('sleep-after-current'));
    expect(chipFinder, findsOneWidget);
    expect(find.text('播完整首歌再停止播放'), findsOneWidget);
    final chip = tester.widget<ChoiceChip>(chipFinder);
    expect(chip.selected, isTrue);
    expect(chip.onSelected, isNull);
    await tester.tap(chipFinder, warnIfMissed: false);
    await tester.pump();
    expect(
      tester.widget<ChoiceChip>(chipFinder).selected,
      isTrue,
    );
    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile(testGoldenPath('sleep_timer_panel_smart.png')),
    );
  });

  testWidgets('几何断言：五种定时关闭状态下标题、卡片、胶囊与面板矩形完全一致', (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 680));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    PlatformShell.debugOverride(NoopShell());

    Map<String, dynamic> realSnapshot(List<Map<String, dynamic>> commands) {
      _rustSleepCommand({'type': 'reset'});
      Map<String, dynamic> last = {'ok': true};
      for (final command in commands) {
        last = _rustSleepCommand(command);
      }
      return last;
    }

    final states = <String, Map<String, dynamic>>{
      '智能关闭关闭': realSnapshot(const []),
      '智能关闭开启': realSnapshot([
        {
          'type': 'set_auto_sleep',
          'enabled': true,
          'thresholdMs': 1200000,
          'useSleepSound': false,
          'micOk': false,
        },
      ]),
      '倒计时中': realSnapshot([
        {'type': 'start_countdown', 'totalMs': 600000},
      ]),
      '手动待暂停': realSnapshot([
        {'type': 'playback_state', 'playing': true, 'hasTrack': true},
        {'type': 'set_finish_current_track', 'value': true},
        {'type': 'start_countdown', 'totalMs': 0},
      ]),
      '智能关闭已触发待暂停': realSnapshot([
        {'type': 'playback_state', 'playing': true, 'hasTrack': true},
        {
          'type': 'set_auto_sleep',
          'enabled': true,
          'thresholdMs': 0,
          'useSleepSound': false,
          'micOk': false,
        },
        {'type': 'idle_ms', 'idleMs': 0},
      ]),
      'Android 睡眠声音模式': realSnapshot([
        {
          'type': 'set_auto_sleep',
          'enabled': true,
          'thresholdMs': 1200000,
          'useSleepSound': true,
          'micOk': true,
        },
      ]),
    };

    Map<String, Rect>? baseline;
    Rect? baselinePanel;
    for (final entry in states.entries) {
      PlatformShell.debugOverride(entry.key == 'Android 睡眠声音模式'
          ? _SleepSoundShell()
          : NoopShell());
      final player = PlayerController(_FakeSource());
      final timer = SleepTimerController(
        player,
        bridge: _PresetBridge(entry.value),
      );
      await tester.pumpWidget(_panelHarness(timer));
      await tester.pump();
      expect(tester.takeException(), isNull, reason: entry.key);
      final rects = <String, Rect>{
        '标题': tester.getRect(find.text('定时关闭')),
        '主卡片': tester.getRect(find.byKey(const ValueKey('sleep-main-card'))),
        '智能关闭卡片':
            tester.getRect(find.byKey(const ValueKey('sleep-smart-card'))),
        '底部胶囊':
            tester.getRect(find.byKey(const ValueKey('sleep-after-current'))),
      };
      final panelRect = tester.getRect(find.byType(SleepTimerSheet));
      if (baseline == null) {
        baseline = rects;
        baselinePanel = panelRect;
      } else {
        for (final key in baseline.keys) {
          expect(
            rects[key],
            baseline[key],
            reason: '${entry.key} 的 $key 矩形发生跳动',
          );
        }
        expect(panelRect, baselinePanel, reason: '${entry.key} 面板整体高度发生跳动');
      }
      if (entry.key == '智能关闭开启' || entry.key == '智能关闭已触发待暂停') {
        expect(
          tester
              .widget<ChoiceChip>(
                  find.byKey(const ValueKey('sleep-after-current')))
              .selected,
          isTrue,
          reason: '${entry.key} 底部勾选项应固定选中',
        );
        expect(timer.finishCurrentTrackLocked, isTrue);
      }
      if (entry.key == 'Android 睡眠声音模式') {
        final slider = find.byType(Slider);
        expect(slider, findsOneWidget);
        final visibility = tester.widget<Visibility>(
          find.ancestor(of: slider, matching: find.byType(Visibility)).first,
        );
        expect(visibility.visible, isFalse);
        expect(visibility.maintainSize, isTrue);
      }
      await tester.pumpWidget(const SizedBox());
      timer.dispose();
      player.dispose();
    }
  });

  testWidgets('golden：顶部胶囊在倒计时、待暂停、智能关闭下的统一文案', (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 420));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    // 用真实 Rust 命令生成三种状态的快照，再分别注入布局测试，避免 Rust
    // 全局单例在三个并排控制器之间互相覆盖。时间完全由 Rust 内部时钟决定。
    _rustSleepCommand({'type': 'reset'});
    final countdownSnapshot = _rustSleepCommand({
      'type': 'start_countdown',
      'totalMs': 594000,
    });
    expect(countdownSnapshot['statusCapsuleText'], '09:54 后自动暂停');

    _rustSleepCommand({'type': 'reset'});
    _rustSleepCommand(
        {'type': 'playback_state', 'playing': true, 'hasTrack': true});
    _rustSleepCommand({'type': 'set_finish_current_track', 'value': true});
    final pendingSnapshot = _rustSleepCommand({
      'type': 'start_countdown',
      'totalMs': 0,
    });
    expect(pendingSnapshot['pendingFinishCurrentTrack'], isTrue);
    expect(pendingSnapshot['statusCapsuleText'], '播完整首歌后暂停');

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
    final timer1 =
        SleepTimerController(player1, bridge: _PresetBridge(countdownSnapshot));
    final player2 = PlayerController(_FakeSource());
    final timer2 =
        SleepTimerController(player2, bridge: _PresetBridge(pendingSnapshot));
    final player3 = PlayerController(_FakeSource());
    final timer3 =
        SleepTimerController(player3, bridge: _PresetBridge(smartSnapshot));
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
