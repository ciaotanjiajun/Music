import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:music/src/framework/platform/noop_shell.dart';
import 'package:music/src/framework/platform/platform_shell.dart';
import 'package:music/src/framework/source/music_source.dart';
import 'package:music/src/models/models.dart';
import 'package:music/src/state/auth_controller.dart';
import 'package:music/src/state/player_controller.dart';
import 'package:music/src/state/sleep_timer_controller.dart';
import 'package:music/src/ui/discovery_page.dart';
import 'package:music/src/ui/sleep_timer_sheet.dart';

class _FakeSource implements MusicSource {
  _FakeSource({this.playlists = const []});

  final List<Playlist> playlists;

  @override
  bool get hasSession => false;

  @override
  Future<List<Playlist>> hotPlaylists({int limit = 30, int offset = 0}) async =>
      playlists;

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

void main() {
  setUp(() {
    PlatformShell.debugOverride(NoopShell());
  });

  testWidgets('定时关闭六档圆钮等大且圆心等距（360dp/390dp）', (tester) async {
    final api = _FakeSource();
    final player = PlayerController(api);
    final timer = SleepTimerController(player);
    addTearDown(timer.dispose);
    addTearDown(player.dispose);

    for (final size in const [Size(360, 640), Size(390, 844)]) {
      await tester.binding.setSurfaceSize(size);
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(
        ChangeNotifierProvider<SleepTimerController>.value(
          value: timer,
          child: const MaterialApp(
            home: Scaffold(body: SleepTimerSheet()),
          ),
        ),
      );
      await tester.pump();
      expect(tester.takeException(), isNull);

      final sizes = <Size>[];
      final centers = <Offset>[];
      for (final m in const [10, 20, 30, 45, 60, 90]) {
        final box = find.ancestor(
          of: find.text('$m'),
          matching: find.byType(AnimatedContainer),
        );
        expect(box, findsOneWidget);
        sizes.add(tester.getSize(box));
        centers.add(tester.getCenter(box));
      }
      for (final s in sizes) {
        expect((s.width - sizes.first.width).abs(), lessThan(0.01));
        expect((s.height - sizes.first.height).abs(), lessThan(0.01));
      }
      final gaps = <double>[
        for (var i = 1; i < centers.length; i++)
          centers[i].dx - centers[i - 1].dx,
      ];
      for (final g in gaps) {
        expect((g - gaps.first).abs(), lessThan(0.01));
      }
    }
  });

  testWidgets('热门歌单网格左右留白严格一致', (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final api = _FakeSource(playlists: [
      for (var i = 1; i <= 4; i++)
        Playlist(
          id: i,
          name: '热门歌单 $i',
          coverUrl: '',
          trackCount: 10,
          creatorName: '测试',
          subscribed: false,
        ),
    ]);
    final auth = AuthController(api);
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          Provider<MusicSource>.value(value: api),
          ChangeNotifierProvider<AuthController>.value(value: auth),
          ChangeNotifierProvider<PlayerController>(
            create: (_) => PlayerController(api),
          ),
        ],
        child: const MaterialApp(home: Scaffold(body: DiscoveryPage())),
      ),
    );
    await tester.pumpAndSettle();

    final leftCard =
        tester.getRect(find.byKey(const ValueKey('playlist-card-1')));
    final rightCard =
        tester.getRect(find.byKey(const ValueKey('playlist-card-2')));
    final secondRowLeft =
        tester.getRect(find.byKey(const ValueKey('playlist-card-3')));

    expect(leftCard.left, closeTo(16, 0.01));
    expect(390 - rightCard.right, closeTo(16, 0.01));
    expect(leftCard.width, closeTo(rightCard.width, 0.01));
    expect(rightCard.left - leftCard.right, closeTo(16, 0.01));
    expect(secondRowLeft.left, closeTo(leftCard.left, 0.01));
    expect(secondRowLeft.top - leftCard.bottom, closeTo(16, 0.01));
    expect(tester.takeException(), isNull);
  });
}
