import 'package:flutter/foundation.dart';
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
import 'package:music/src/ui/adaptive.dart';
import 'package:music/src/ui/player_page.dart';
import 'package:music/src/utils/lrc_parser.dart';

class _FakeSource implements MusicSource {
  @override
  bool get hasSession => false;

  @override
  bool supports(String capability) => capability != 'playlist.readOnly';

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _Harness {
  _Harness() {
    api = _FakeSource();
    player = PlayerController(api);
    lyric = LyricController(api, player);
    timer = SleepTimerController(player);
    auth = AuthController(api);
    liked = LikedController(api);
  }

  late final _FakeSource api;
  late final PlayerController player;
  late final LyricController lyric;
  late final SleepTimerController timer;
  late final AuthController auth;
  late final LikedController liked;

  static const song = Song(
    id: 501,
    name: 'カタチのないもの（非常に長い日本語タイトルの横屏省略テスト曲名）',
    artists: ['涼海ネモ', 'テストアーティスト'],
    album: 'NEMO SUZUMI 2nd Original Music',
    coverUrl: '',
    durationMs: 180000,
  );

  Widget app() => MultiProvider(
        providers: [
          Provider<MusicSource>.value(value: api),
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

  void prepareSong() {
    player.queue = const [song];
    player.index = 0;
  }

  void setLyrics() {
    lyric.lines = const [
      LyricLine(Duration.zero, '初めてのルーブルは', '第一次去卢浮宫时',
          'ha ji me te no ruu bu ru wa'),
      LyricLine(Duration(seconds: 3), 'なんてことはなかったわ', '', ''),
    ];
    // ignore: invalid_use_of_protected_member
    lyric.notifyListeners();
  }

  void dispose() {
    player.dispose();
    lyric.dispose();
    timer.dispose();
    auth.dispose();
    liked.dispose();
  }
}

void main() {
  setUp(() {
    PlatformShell.debugOverride(NoopShell());
  });

  test('PlayerLayout 统一分类：手机横屏 / 平板横屏与竖屏 / 桌面宽屏', () {
    for (final size in const [Size(873, 393), Size(740, 360)]) {
      final app = resolveAppLayout(size, platform: TargetPlatform.android);
      expect(app.phoneLandscape, isTrue, reason: '$size 是手机横屏');
      expect(app.wide, isFalse, reason: '$size 不是桌面/平板宽屏');
      expect(app.desktopDensity, isFalse, reason: '$size 保持移动密度');
      final pl = resolvePlayerLayout(size, platform: TargetPlatform.android);
      expect(pl.phoneLandscape, isTrue, reason: '$size phoneLandscape');
      expect(pl.wide, isFalse, reason: '$size 不能走 PC 双栏');
      expect(pl.compact, isTrue, reason: '$size compact');
      expect(pl.landscapeCompact, isTrue, reason: '$size landscapeCompact');
      expect(pl.portrait, isFalse, reason: '$size 不是竖屏');
    }

    final phonePortrait = resolvePlayerLayout(const Size(392, 873),
        platform: TargetPlatform.android);
    expect(phonePortrait.portrait, isTrue);
    expect(phonePortrait.compact, isTrue);
    expect(phonePortrait.wide, isFalse);
    expect(phonePortrait.phoneLandscape, isFalse);
    expect(phonePortrait.landscapeCompact, isFalse);

    final tabletPortrait = resolvePlayerLayout(const Size(800, 1280),
        platform: TargetPlatform.android);
    expect(tabletPortrait.portrait, isTrue);
    expect(tabletPortrait.compact, isTrue);
    expect(tabletPortrait.wide, isFalse);
    expect(tabletPortrait.phoneLandscape, isFalse);

    final tabletWide = resolvePlayerLayout(const Size(1024, 768),
        platform: TargetPlatform.android);
    expect(tabletWide.wide, isTrue);
    expect(tabletWide.compact, isFalse);
    expect(tabletWide.portrait, isFalse);
    expect(tabletWide.phoneLandscape, isFalse);

    final androidTabletWide = resolvePlayerLayout(const Size(1280, 800),
        platform: TargetPlatform.android);
    expect(androidTabletWide.wide, isTrue);
    expect(androidTabletWide.landscapeCompact, isFalse);

    final desktopMin = resolvePlayerLayout(const Size(960, 640),
        platform: TargetPlatform.windows);
    expect(desktopMin.wide, isTrue);
    expect(desktopMin.compact, isFalse);
    expect(desktopMin.portrait, isFalse);
    expect(desktopMin.phoneLandscape, isFalse);

    final desktopNarrow = resolvePlayerLayout(const Size(740, 360),
        platform: TargetPlatform.windows);
    expect(desktopNarrow.wide, isFalse);
    expect(desktopNarrow.phoneLandscape, isFalse);
    expect(desktopNarrow.landscapeCompact, isTrue);
    expect(desktopNarrow.portrait, isFalse);
  });

  for (final size in const [Size(873, 393), Size(740, 360)]) {
    testWidgets(
        '播放页手机横屏 ${size.width.toInt()}×${size.height.toInt()} '
        '走横屏紧凑布局且无溢出 / 封面与播控可达', (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final h = _Harness();
      addTearDown(h.dispose);
      h.prepareSong();
      await tester.pumpWidget(h.app());
      await tester.pump(const Duration(milliseconds: 300));
      h.setLyrics();
      await tester.pump(const Duration(milliseconds: 100));

      expect(find.byKey(const ValueKey('player-layout-phone-landscape')),
          findsOneWidget);
      expect(find.byKey(const ValueKey('player-phone-landscape-body')),
          findsOneWidget);
      expect(find.byKey(const ValueKey('player-wide-body')), findsNothing);
      expect(find.byKey(const ValueKey('player-wide-appbar')), findsNothing);
      expect(
          find.byKey(const ValueKey('player-compact-appbar')), findsOneWidget);
      expect(
          find.byKey(const ValueKey('player-layout-portrait')), findsNothing);
      expect(find.text('正在播放'), findsNothing);
      expect(find.byTooltip('音量'), findsNothing);

      // 封面：左侧可见，按高度等比缩放且不被挤没。
      final coverFinder =
          find.byKey(const ValueKey('player-phone-landscape-cover'));
      expect(coverFinder, findsOneWidget);
      final coverRect = tester.getRect(coverFinder);
      expect(coverRect.width, greaterThan(120));
      expect(coverRect.height, closeTo(coverRect.width, 0.5));
      expect(coverRect.left, greaterThanOrEqualTo(0));
      expect(coverRect.right, lessThanOrEqualTo(size.width));
      expect(coverRect.top, greaterThanOrEqualTo(0));
      expect(coverRect.bottom, lessThanOrEqualTo(size.height));

      // 右栏：单行省略歌名、歌手、当前歌词条、进度条、紧凑播控。
      final titleFinder =
          find.byKey(const ValueKey('player-phone-landscape-title'));
      expect(titleFinder, findsOneWidget);
      final titleWidget = tester.widget<Text>(titleFinder);
      expect(titleWidget.maxLines, 1);
      expect(titleWidget.overflow, TextOverflow.ellipsis);
      final titleRect = tester.getRect(titleFinder);
      expect(titleRect.left, greaterThan(coverRect.right));
      expect(titleRect.right, lessThanOrEqualTo(size.width));

      final lyricStrip =
          find.byKey(const ValueKey('player-phone-landscape-lyric-strip'));
      expect(lyricStrip, findsOneWidget);
      final lyricRect = tester.getRect(lyricStrip);
      expect(lyricRect.width, greaterThan(100));
      expect(lyricRect.height, greaterThan(0));
      expect(lyricRect.right, lessThanOrEqualTo(size.width));

      final progress =
          find.byKey(const ValueKey('player-phone-landscape-progress'));
      expect(progress, findsOneWidget);
      final slider =
          find.descendant(of: progress, matching: find.byType(Slider));
      expect(slider, findsOneWidget);
      expect(slider.hitTestable(), findsOneWidget);
      final sliderRect = tester.getRect(slider);
      expect(sliderRect.right, lessThanOrEqualTo(size.width));
      expect(sliderRect.bottom, lessThanOrEqualTo(size.height));

      final prev = find.byTooltip('上一首');
      final next = find.byTooltip('下一首');
      final play = find.byKey(const ValueKey('player-play-toggle'));
      expect(prev.hitTestable(), findsOneWidget);
      expect(next.hitTestable(), findsOneWidget);
      expect(play.hitTestable(), findsOneWidget);
      for (final f in [prev, next, play]) {
        final r = tester.getRect(f);
        expect(r.left, greaterThanOrEqualTo(0));
        expect(r.right, lessThanOrEqualTo(size.width));
        expect(r.top, greaterThanOrEqualTo(0));
        expect(r.bottom, lessThanOrEqualTo(size.height));
      }

      // compact AppBar 动作：不溢出、不遮挡标题，均可点击。
      final appBar = find.byKey(const ValueKey('player-compact-appbar'));
      expect(appBar, findsOneWidget);
      final appBarRect = tester.getRect(appBar);
      expect(appBarRect.right, lessThanOrEqualTo(size.width));
      for (final tooltip in ['悬浮歌词', '播放列表', '更多操作']) {
        final action = find.byTooltip(tooltip);
        expect(action.hitTestable(), findsOneWidget, reason: '$tooltip 可点');
        final r = tester.getRect(action);
        expect(r.right, lessThanOrEqualTo(size.width), reason: '$tooltip 不溢出');
      }
      final pip = find.byTooltip('悬浮歌词');
      final appBarTitle =
          find.descendant(of: appBar, matching: find.text(_Harness.song.name));
      expect(appBarTitle, findsOneWidget);
      expect(tester.getRect(appBarTitle).right,
          lessThanOrEqualTo(tester.getRect(pip).left + 0.5),
          reason: '长歌名省略后不遮挡 AppBar 动作');

      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('播放页手机横屏：刘海 + 底部手势条安全区不压封面和播控', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    const size = Size(873, 393);
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    tester.view.padding =
        const FakeViewPadding(left: 48, right: 48, top: 0, bottom: 24);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPadding);

    final h = _Harness();
    addTearDown(h.dispose);
    h.prepareSong();
    await tester.pumpWidget(h.app());
    await tester.pump(const Duration(milliseconds: 300));
    h.setLyrics();
    await tester.pump(const Duration(milliseconds: 100));

    expect(find.byKey(const ValueKey('player-layout-phone-landscape')),
        findsOneWidget);
    final coverRect = tester
        .getRect(find.byKey(const ValueKey('player-phone-landscape-cover')));
    expect(coverRect.left, greaterThanOrEqualTo(48));
    expect(coverRect.right, lessThanOrEqualTo(size.width - 48));
    expect(coverRect.bottom, lessThanOrEqualTo(size.height - 24));
    for (final f in [
      find.byTooltip('上一首'),
      find.byKey(const ValueKey('player-play-toggle')),
      find.byTooltip('下一首'),
      find.byType(Slider)
    ]) {
      final r = tester.getRect(f);
      expect(r.left, greaterThanOrEqualTo(48), reason: '$f 刘海不遮挡');
      expect(r.right, lessThanOrEqualTo(size.width - 48), reason: '$f 刘海不遮挡');
      expect(r.bottom, lessThanOrEqualTo(size.height - 24 + 0.5),
          reason: '$f 手势条不遮挡');
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('播放页 1280×800：桌面/平板横屏仍走现有宽屏双栏', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final h = _Harness();
    addTearDown(h.dispose);
    h.prepareSong();
    await tester.pumpWidget(h.app());
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.byKey(const ValueKey('player-wide-body')), findsOneWidget);
    expect(find.byKey(const ValueKey('player-wide-appbar')), findsOneWidget);
    expect(find.text('正在播放'), findsOneWidget);
    expect(find.byTooltip('音量'), findsOneWidget);
    expect(find.byKey(const ValueKey('player-phone-landscape-body')),
        findsNothing);
    expect(find.byKey(const ValueKey('player-layout-phone-landscape')),
        findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('播放页桌面 960×640 最小窗口与 1024×768 保持宽屏双栏无溢出', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final h = _Harness();
    addTearDown(h.dispose);
    h.prepareSong();

    for (final size in const [Size(960, 640), Size(1024, 768)]) {
      tester.view.physicalSize = size;
      await tester.pumpWidget(h.app());
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byKey(const ValueKey('player-wide-body')), findsOneWidget,
          reason: '$size 宽屏双栏');
      expect(find.byKey(const ValueKey('player-wide-appbar')), findsOneWidget);
      expect(find.text('正在播放'), findsOneWidget);
      expect(find.byTooltip('音量'), findsOneWidget);
      expect(find.byKey(const ValueKey('player-layout-phone-landscape')),
          findsNothing);
      expect(tester.takeException(), isNull, reason: '$size 无溢出');
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(milliseconds: 50));
    }
  });

  testWidgets('播放页 800×1280 平板竖屏与 392×873 手机竖屏保持竖屏布局无溢出', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final h = _Harness();
    addTearDown(h.dispose);
    h.prepareSong();

    for (final size in const [Size(800, 1280), Size(392, 873)]) {
      tester.view.physicalSize = size;
      await tester.pumpWidget(h.app());
      await tester.pump(const Duration(milliseconds: 300));
      expect(
          find.byKey(const ValueKey('player-layout-portrait')), findsOneWidget,
          reason: '$size 竖屏布局');
      expect(find.byKey(const ValueKey('player-mobile-body')), findsOneWidget);
      expect(find.byKey(const ValueKey('player-wide-body')), findsNothing);
      expect(find.byKey(const ValueKey('player-wide-appbar')), findsNothing);
      expect(find.byKey(const ValueKey('player-phone-landscape-body')),
          findsNothing);
      expect(find.byTooltip('音量'), findsNothing);
      // 音质入口右侧的小箭头使用官方 Icon，不再是自绘画布。
      final chevron = find.byIcon(Icons.keyboard_arrow_down_rounded);
      expect(chevron, findsOneWidget);
      expect(tester.widget<Icon>(chevron).size, 12);
      expect(tester.takeException(), isNull, reason: '$size 无溢出');
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(milliseconds: 50));
    }
  });
}
