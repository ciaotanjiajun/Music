import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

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

const _song = Song(
  id: 1,
  name: '测试歌曲',
  artists: ['测试歌手'],
  album: '测试专辑',
  coverUrl: '',
  durationMs: 180000,
  sourceId: 'fake',
);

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
    final player = PlayerController(_FakeSource());
    final timer = SleepTimerController(
      player,
      nowMs: () => tester.binding.clock.now().millisecondsSinceEpoch,
    );
    addTearDown(() {
      timer.dispose();
      player.dispose();
    });

    await tester.pumpWidget(_capsuleHarness(timer));
    expect(find.byKey(const ValueKey('sleep-timer-capsule')), findsNothing);

    // 手动倒计时进行中：显示剩余时间。
    timer.startCountdown(const Duration(minutes: 10));
    await tester.pump();
    expect(find.text('10:00 后自动暂停'), findsOneWidget);
    await tester.pump(const Duration(seconds: 6));
    expect(find.text('09:54 后自动暂停'), findsOneWidget);
    expect(find.textContaining('播完当前歌曲后自动暂停'), findsNothing);

    // 倒数到点且勾选播完整首歌：当前有歌曲在播放，进入待暂停。
    player.queue = const [_song];
    player.index = 0;
    player.debugSetPlaybackState(playing: true);
    timer.setFinishCurrentTrack(true);
    timer.startCountdown(const Duration(seconds: 1));
    await tester.pump(const Duration(seconds: 1));
    expect(timer.pendingFinishCurrentTrack, isTrue);
    expect(find.text('播完整首歌后暂停'), findsOneWidget);
    expect(find.textContaining('播完当前歌曲后自动暂停'), findsNothing);
    expect(find.textContaining('后自动暂停'), findsNothing);

    // 开启智能关闭：显示现有 smartStatusText，不再显示待暂停文案。
    await timer.setAutoSleep(true);
    await tester.pump();
    expect(timer.autoSleepEnabled, isTrue);
    expect(timer.pendingFinishCurrentTrack, isFalse);
    expect(timer.finishCurrentTrack, isFalse);
    expect(find.text(timer.smartStatusText), findsOneWidget);
    expect(find.text('播完整首歌后暂停'), findsNothing);
    expect(find.textContaining('播完当前歌曲后自动暂停'), findsNothing);
  });
}
