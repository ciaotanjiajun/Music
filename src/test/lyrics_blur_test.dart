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

  test('歌词模糊强度公式：上下对称，当前行为 0，逐步模糊且上限 1.6', () {
    expect(lyricsLineBlurSigma(0, 0), 0);
    expect(lyricsLineBlurSigma(1, 0), closeTo(0.6, 1e-9));
    expect(lyricsLineBlurSigma(2, 0), closeTo(0.8, 1e-9));
    expect(lyricsLineBlurSigma(3, 0), closeTo(1.0, 1e-9));
    expect(lyricsLineBlurSigma(4, 0), closeTo(1.2, 1e-9));
    expect(lyricsLineBlurSigma(6, 0), closeTo(1.6, 1e-9));
    expect(lyricsLineBlurSigma(10, 0), 1.6);
    // 当前行上方与下方使用同一公式，距离相同则 sigma 相同。
    for (final d in [1, 2, 3, 4, 6, 10]) {
      expect(lyricsLineBlurSigma(3 - d, 3), lyricsLineBlurSigma(3 + d, 3),
          reason: '距离 $d 的上下行模糊应一致');
    }
    expect(lyricsLineBlurSigma(2, 3), closeTo(0.6, 1e-9));
    expect(lyricsLineBlurSigma(0, 3), closeTo(1.0, 1e-9));
    expect(lyricsLineBlurSigma(3, 3), 0);
    expect(lyricsLineBlurSigma(4, 3), closeTo(0.6, 1e-9));
    // activeIndex < 0：所有行统一轻度模糊 0.8，不随索引越远越重。
    for (final i in [0, 1, 2, 5, 10]) {
      expect(lyricsLineBlurSigma(i, -1), closeTo(0.8, 1e-9),
          reason: 'activeIndex<0 时第 $i 行应统一轻度模糊');
    }
  });

  testWidgets('完整歌词页：当前行清晰，上方与下方行都整行模糊且切换后保持', (tester) async {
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

    // 初始位置 0s：第 0 行当前清晰，第 1/2/3 行随距离模糊。
    expect(find.byKey(const ValueKey('lyric-blur-filter-0')), findsNothing);
    expect(find.byKey(const ValueKey('lyric-blur-filter-1')), findsOneWidget);
    expect(find.byKey(const ValueKey('lyric-blur-filter-2')), findsOneWidget);
    expect(find.text('第二行'), findsOneWidget);
    expect(find.text('译文二'), findsOneWidget);
    // 整行 Column 被 ImageFiltered 包住：主歌词与译文都在滤镜内。
    expect(
      find.ancestor(of: find.text('第二行'), matching: find.byType(ImageFiltered)),
      findsOneWidget,
    );
    expect(
      find.ancestor(of: find.text('译文二'), matching: find.byType(ImageFiltered)),
      findsOneWidget,
    );
    // 当前行没有模糊滤镜。
    expect(
      find.ancestor(of: find.text('第一行'), matching: find.byType(ImageFiltered)),
      findsNothing,
    );

    // 推进到 5s：第 1 行当前清晰；上方第 0 行与下方第 2 行都出现模糊滤镜。
    player.debugEmitPosition(const Duration(seconds: 5));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 320));
    await tester.pump(const Duration(milliseconds: 250));

    expect(find.byKey(const ValueKey('lyric-blur-filter-0')), findsOneWidget,
        reason: '当前行上方已播放歌词也必须出现 lyric-blur-filter');
    expect(find.byKey(const ValueKey('lyric-blur-filter-1')), findsNothing,
        reason: '当前行不能有模糊滤镜');
    expect(find.byKey(const ValueKey('lyric-blur-filter-2')), findsOneWidget,
        reason: '当前行下方歌词应出现 lyric-blur-filter');
    expect(
      find.ancestor(of: find.text('第一行'), matching: find.byType(ImageFiltered)),
      findsOneWidget,
    );
    expect(
      find.ancestor(of: find.text('第二行'), matching: find.byType(ImageFiltered)),
      findsNothing,
    );
    expect(
      find.ancestor(of: find.text('第三行'), matching: find.byType(ImageFiltered)),
      findsOneWidget,
    );

    // 推进到 9s：第 2 行当前清晰；第 0/1 行上方与第 3 行下方均模糊。
    player.debugEmitPosition(const Duration(seconds: 9));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 320));
    await tester.pump(const Duration(milliseconds: 250));

    expect(find.byKey(const ValueKey('lyric-blur-filter-0')), findsOneWidget);
    expect(find.byKey(const ValueKey('lyric-blur-filter-1')), findsOneWidget);
    expect(find.byKey(const ValueKey('lyric-blur-filter-2')), findsNothing);
    expect(find.byKey(const ValueKey('lyric-blur-filter-3')), findsOneWidget);
    expect(
      find.ancestor(of: find.text('第二行'), matching: find.byType(ImageFiltered)),
      findsOneWidget,
    );
    expect(
      find.ancestor(of: find.text('第三行'), matching: find.byType(ImageFiltered)),
      findsNothing,
    );
    expect(
      find.ancestor(of: find.text('第四行'), matching: find.byType(ImageFiltered)),
      findsOneWidget,
    );
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(milliseconds: 50));
  });

  testWidgets('完整歌词页 activeIndex < 0 时所有行统一轻度模糊', (tester) async {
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

  testWidgets('桌面宽屏右侧歌词：上下对称渐进模糊，当前行清晰且切换后同步更新', (tester) async {
    tester.view.physicalSize = const Size(1280, 960);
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
      LyricLine(Duration(seconds: 0), '桌面行0', '桌面译文0'),
      LyricLine(Duration(seconds: 4), '桌面行1', '桌面译文1'),
      LyricLine(Duration(seconds: 8), '桌面行2', '桌面译文2'),
      LyricLine(Duration(seconds: 12), '桌面行3', '桌面译文3'),
      LyricLine(Duration(seconds: 16), '桌面行4', '桌面译文4'),
      LyricLine(Duration(seconds: 20), '桌面行5', '桌面译文5'),
      LyricLine(Duration(seconds: 24), '桌面行6', '桌面译文6'),
      LyricLine(Duration(seconds: 28), '桌面行7', '桌面译文7'),
    ];
    // ignore: invalid_use_of_protected_member
    lyric.notifyListeners();
    player.debugEmitPosition(const Duration(seconds: 5));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));

    // 5s：第 1 行是当前行，必须清晰；上方第 0 行与下方第 2 行都必须模糊。
    expect(
        find.byKey(const ValueKey('desktop-lyric-blur-filter-1')), findsNothing,
        reason: '桌面当前行不能有模糊滤镜');
    expect(find.byKey(const ValueKey('desktop-lyric-blur-filter-0')),
        findsOneWidget,
        reason: '桌面当前行上方歌词也应模糊');
    expect(find.byKey(const ValueKey('desktop-lyric-blur-filter-2')),
        findsOneWidget,
        reason: '桌面当前行下方歌词也应模糊');
    expect(
      find.ancestor(
          of: find.text('桌面行1'), matching: find.byType(ImageFiltered)),
      findsNothing,
    );
    // 整行内容一起模糊：主歌词与译文都位于同一个 ImageFiltered 之下。
    expect(
      find.ancestor(
          of: find.text('桌面行0'), matching: find.byType(ImageFiltered)),
      findsOneWidget,
    );
    expect(
      find.ancestor(
          of: find.text('桌面译文0'), matching: find.byType(ImageFiltered)),
      findsOneWidget,
    );

    final double sigma0 = tester
        .widget<TweenAnimationBuilder<double>>(
            find.byKey(const ValueKey('desktop-lyric-blur-0')))
        .tween
        .end!;
    final double sigma2 = tester
        .widget<TweenAnimationBuilder<double>>(
            find.byKey(const ValueKey('desktop-lyric-blur-2')))
        .tween
        .end!;
    expect(sigma0, closeTo(0.6, 1e-9));
    expect(sigma2, closeTo(0.6, 1e-9), reason: '上下对称，距离相同 sigma 相同');
    expect(sigma0, greaterThan(0));
    expect(sigma0, lessThanOrEqualTo(1.6));
    // 远距离行上限 1.6。
    final distant = tester
        .widget<TweenAnimationBuilder<double>>(
            find.byKey(const ValueKey('desktop-lyric-blur-7')))
        .tween
        .end!;
    expect(distant, lessThanOrEqualTo(1.6));
    expect(distant, closeTo(1.6, 1e-9));

    // 切到 17s：第 4 行清晰；它上方第 0~3 行与下方第 5~7 行都模糊。
    player.debugEmitPosition(const Duration(seconds: 17));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byKey(const ValueKey('desktop-lyric-blur-filter-4')),
        findsNothing);
    for (final li in [0, 1, 2, 3, 5, 6, 7]) {
      expect(
          find.byKey(ValueKey('desktop-lyric-blur-filter-$li')), findsOneWidget,
          reason: '切换当前行后第 $li 行应出现桌面模糊滤镜');
      final double sigma = tester
          .widget<TweenAnimationBuilder<double>>(
              find.byKey(ValueKey('desktop-lyric-blur-$li')))
          .tween
          .end!;
      expect(sigma, greaterThan(0));
      expect(sigma, lessThanOrEqualTo(1.6));
    }
    final double above2 = tester
        .widget<TweenAnimationBuilder<double>>(
            find.byKey(const ValueKey('desktop-lyric-blur-2')))
        .tween
        .end!;
    final double below6 = tester
        .widget<TweenAnimationBuilder<double>>(
            find.byKey(const ValueKey('desktop-lyric-blur-6')))
        .tween
        .end!;
    expect(above2, closeTo(below6, 1e-9), reason: '切换后当前行上下距离相同应同 sigma');

    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(milliseconds: 50));
  });
}
