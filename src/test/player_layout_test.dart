import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:music/src/framework/platform/noop_shell.dart';
import 'package:music/src/framework/platform/platform_shell.dart';
import 'package:music/src/framework/source/music_source.dart';
import 'package:music/src/models/models.dart';
import 'package:music/src/services/app_settings.dart';
import 'package:music/src/state/auth_controller.dart';
import 'package:music/src/state/liked_controller.dart';
import 'package:music/src/state/lyric_controller.dart';
import 'package:music/src/state/player_controller.dart';
import 'package:music/src/state/sleep_timer_controller.dart';
import 'package:music/src/ui/player_page.dart';

class _FakeSource implements MusicSource {
  @override
  bool get hasSession => false;

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

void main() {
  setUp(() {
    PlatformShell.debugOverride(NoopShell());
  });

  testWidgets('PlayerPage 无溢出：竖屏/矮竖屏/横屏/宽屏（本地+在线）', (tester) async {
    final api = _FakeSource();
    final player = PlayerController(api);
    final lyric = LyricController(api, player);
    final timer = SleepTimerController(player);
    final auth = AuthController(api);
    final liked = LikedController(api);

    Widget app() => MultiProvider(
          providers: [
            ChangeNotifierProvider<PlayerController>.value(value: player),
            ChangeNotifierProvider<LyricController>.value(value: lyric),
            ChangeNotifierProvider<SleepTimerController>.value(value: timer),
            ChangeNotifierProvider<AuthController>.value(value: auth),
            ChangeNotifierProvider<LikedController>.value(value: liked),
            ChangeNotifierProvider<AppSettings>.value(
                value: AppSettings.instance),
          ],
          child: const MaterialApp(home: PlayerPage()),
        );

    final songs = <Song>[
      const Song(
        id: 1,
        name: 'カタチのないもの（测试长歌名）',
        artists: ['涼海ネモ'],
        album: 'NEMO SUZUMI 2nd Original Music',
        coverUrl: '',
        durationMs: 180000,
        filePath: r'C:\Music\test.mp3',
      ),
      const Song(
        id: 2,
        name: '在线测试歌曲（长歌名用于测试省略号与工具行宽度）',
        artists: ['测试歌手'],
        album: '测试专辑',
        coverUrl: '',
        durationMs: 240000,
      ),
    ];

    for (final song in songs) {
      player.queue = [song];
      player.index = 0;
      player.cyclePlayMode();
      for (final size in const [
        Size(390, 844),
        Size(360, 640),
        Size(360, 600),
        Size(800, 360),
        Size(800, 240),
        Size(1200, 800),
      ]) {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1.0;
        await tester.pumpWidget(app());
        await tester.pump(const Duration(milliseconds: 300));
        expect(tester.takeException(), isNull,
            reason: '歌曲 ${song.id} 尺寸 $size 不应溢出');
      }
    }
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 3));
    player.dispose();
    lyric.dispose();
    timer.dispose();
    auth.dispose();
    liked.dispose();
  });
}