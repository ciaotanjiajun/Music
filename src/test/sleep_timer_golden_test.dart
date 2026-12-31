import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'font_paths.dart';
import 'package:music/src/framework/platform/noop_shell.dart';
import 'package:music/src/framework/platform/platform_shell.dart';
import 'package:music/src/framework/source/music_source.dart';
import 'package:music/src/models/models.dart';
import 'package:music/src/state/player_controller.dart';
import 'package:music/src/state/sleep_timer_controller.dart';
import 'package:music/src/ui/sleep_timer_sheet.dart';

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

const _song = Song(
  id: 1,
  name: '测试歌曲',
  artists: ['测试歌手'],
  album: '测试专辑',
  coverUrl: '',
  durationMs: 180000,
  sourceId: 'fake',
);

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

  testWidgets('golden：智能关闭接管面板时隐藏底部勾选项', (tester) async {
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
    expect(find.byKey(const ValueKey('sleep-after-current')), findsNothing);
    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile(testGoldenPath('sleep_timer_panel_smart.png')),
    );
  });

  testWidgets('golden：顶部胶囊在倒计时、待暂停、智能关闭下的统一文案', (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 420));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final player1 = PlayerController(_FakeSource());
    final timer1 = SleepTimerController(player1);
    final player2 = PlayerController(_FakeSource());
    final timer2 = SleepTimerController(player2);
    final player3 = PlayerController(_FakeSource());
    final timer3 = SleepTimerController(player3);
    addTearDown(() {
      timer1.dispose();
      player1.dispose();
      timer2.dispose();
      player2.dispose();
      timer3.dispose();
      player3.dispose();
    });

    timer1.startCountdown(const Duration(minutes: 9, seconds: 55));
    player2.queue = const [_song];
    player2.index = 0;
    player2.debugSetPlaybackState(playing: true);
    timer2.setFinishCurrentTrack(true);
    timer2.startCountdown(const Duration(seconds: 1));
    await timer3.setAutoSleep(true);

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
    await tester.pump(const Duration(seconds: 1));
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
