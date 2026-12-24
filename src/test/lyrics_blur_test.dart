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
import 'package:music/src/utils/lrc_parser.dart';

class _BlurSource implements MusicSource {
  @override
  String get id => 'netease';
  @override
  String get displayName => '网易云音乐';
  @override
  String get version => '1.0.0';
  @override
  Set<String> get capabilities => const {'lyric'};
  @override
  bool get hasSession => false;
  @override
  bool supports(String capability) => capability == 'lyric';

  @override
  Future<SourceLyric> lyric(int id, {bool withRomaji = false}) async =>
      const SourceLyric(lrc: '[00:00.00] 占位');

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

const _song = Song(
  id: 901,
  name: '歌词模糊测试',
  artists: ['测试歌手'],
  album: '测试专辑',
  coverUrl: '',
  durationMs: 180000,
  sourceId: 'netease',
);

Future<void> _pumpPlayer(
  WidgetTester tester, {
  required _BlurSource api,
  required PlayerController player,
  required LyricController lyric,
}) async {
  final timer = SleepTimerController(player);
  final auth = AuthController(api);
  final liked = LikedController(api);
  addTearDown(player.dispose);
  addTearDown(lyric.dispose);
  addTearDown(timer.dispose);
  addTearDown(auth.dispose);
  addTearDown(liked.dispose);
  await tester.pumpWidget(MultiProvider(
    providers: [
      Provider<MusicSource>.value(value: api),
      ChangeNotifierProvider<PlayerController>.value(value: player),
      ChangeNotifierProvider<LyricController>.value(value: lyric),
      ChangeNotifierProvider<SleepTimerController>.value(value: timer),
      ChangeNotifierProvider<AuthController>.value(value: auth),
      ChangeNotifierProvider<LikedController>.value(value: liked),
      ChangeNotifierProvider<AppSettings>.value(value: AppSettings.instance),
    ],
    child: const MaterialApp(home: PlayerPage()),
  ));
  await tester.pump(const Duration(milliseconds: 300));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() async {
    PlatformShell.debugOverride(NoopShell());
    await AppSettings.instance.setShowTranslation(false);
    await AppSettings.instance.setShowRomaji(false);
  });
  tearDown(() async {
    await AppSettings.instance.setShowTranslation(false);
    await AppSettings.instance.setShowRomaji(false);
  });

  test('歌词模糊强度公式：当前与已播放为 0，未来行渐进且上限 3.2', () {
    expect(lyricsLineBlurSigma(0, 0), 0);
    expect(lyricsLineBlurSigma(1, 0), closeTo(1.95, 1e-9));
    expect(lyricsLineBlurSigma(2, 0), closeTo(2.3, 1e-9));
    expect(lyricsLineBlurSigma(4, 0), closeTo(3.0, 1e-9));
    expect(lyricsLineBlurSigma(10, 0), 3.2);
    expect(lyricsLineBlurSigma(0, 2), 0);
    expect(lyricsLineBlurSigma(2, 2), 0);
    expect(lyricsLineBlurSigma(3, 2), closeTo(1.95, 1e-9));
    // activeIndex < 0：全部视为未播放，按距离计算模糊。
    expect(lyricsLineBlurSigma(0, -1), closeTo(1.95, 1e-9));
    expect(lyricsLineBlurSigma(1, -1), closeTo(2.3, 1e-9));
  });

  testWidgets('完整歌词页：未来行整行模糊，当前与已播放行清晰，推进后切换',
      (tester) async {
    tester.view.physicalSize = const Size(392, 873);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await AppSettings.instance.setShowTranslation(true);

    final api = _BlurSource();
    final player = PlayerController(api);
    final lyric = LyricController(api, player);
    player.queue = const [_song];
    player.index = 0;
    await _pumpPlayer(tester, api: api, player: player, lyric: lyric);

    lyric.lines = const [
      LyricLine(Duration.zero, '第一行', '译文一'),
      LyricLine(Duration(seconds: 4), '第二行', '译文二'),
      LyricLine(Duration(seconds: 8), '第三行', '译文三'),
      LyricLine(Duration(seconds: 12), '第四行', '译文四'),
    ];
    // ignore: invalid_use_of_protected_member
    lyric.notifyListeners();
    await tester.pump(const Duration(milliseconds: 80));
    await tester.tapAt(const Offset(20, 300));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 420));

    // 初始位置 0s：第 0 行当前，第 1/2/3 行未播放。
    expect(find.byKey(const ValueKey('lyric-blur-filter-0')), findsNothing);
    expect(find.byKey(const ValueKey('lyric-blur-filter-1')), findsOneWidget);
    expect(find.byKey(const ValueKey('lyric-blur-filter-2')), findsOneWidget);
    expect(find.text('第二行'), findsOneWidget);
    expect(find.text('译文二'), findsOneWidget);
    // 整行 Column 被 ImageFiltered 包住：主歌词与译文都在滤镜内。
    expect(
      find.ancestor(
          of: find.text('第二行'), matching: find.byType(ImageFiltered)),
      findsOneWidget,
    );
    expect(
      find.ancestor(
          of: find.text('译文二'), matching: find.byType(ImageFiltered)),
      findsOneWidget,
    );
    // 当前行没有模糊滤镜。
    expect(
      find.ancestor(
          of: find.text('第一行'), matching: find.byType(ImageFiltered)),
      findsNothing,
    );

    // 推进到 9s：第 0/1 行已播放、第 2 行当前，均清晰；第 3 行未来仍模糊。
    player.debugEmitPosition(const Duration(seconds: 9));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 320));
    await tester.pump(const Duration(milliseconds: 250));

    expect(find.byKey(const ValueKey('lyric-blur-filter-0')), findsNothing);
    expect(find.byKey(const ValueKey('lyric-blur-filter-1')), findsNothing);
    expect(find.byKey(const ValueKey('lyric-blur-filter-2')), findsNothing);
    expect(find.byKey(const ValueKey('lyric-blur-filter-3')), findsOneWidget);
    expect(
      find.ancestor(
          of: find.text('第四行'), matching: find.byType(ImageFiltered)),
      findsOneWidget,
    );
    expect(
      find.ancestor(
          of: find.text('第三行'), matching: find.byType(ImageFiltered)),
      findsNothing,
    );
    expect(
      find.ancestor(
          of: find.text('第二行'), matching: find.byType(ImageFiltered)),
      findsNothing,
    );
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(milliseconds: 50));
  });

  testWidgets('完整歌词页 activeIndex < 0 时所有行都按未播放模糊', (tester) async {
    tester.view.physicalSize = const Size(392, 873);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final api = _BlurSource();
    final player = PlayerController(api);
    final lyric = LyricController(api, player);
    player.queue = const [_song];
    player.index = 0;
    await _pumpPlayer(tester, api: api, player: player, lyric: lyric);

    lyric.lines = const [
      LyricLine(Duration(seconds: 5), '稍后第一行'),
      LyricLine(Duration(seconds: 9), '稍后第二行'),
    ];
    // ignore: invalid_use_of_protected_member
    lyric.notifyListeners();
    await tester.pump(const Duration(milliseconds: 80));
    await tester.tapAt(const Offset(20, 300));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 420));

    expect(find.byKey(const ValueKey('lyric-blur-filter-0')), findsOneWidget);
    expect(find.byKey(const ValueKey('lyric-blur-filter-1')), findsOneWidget);
    expect(
      find.ancestor(
          of: find.text('稍后第一行'), matching: find.byType(ImageFiltered)),
      findsOneWidget,
    );
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(milliseconds: 50));
  });
}