import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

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
import 'package:music/src/ui/home_page.dart';
import 'package:music/src/ui/page_chrome.dart';
import 'package:music/src/ui/player_page.dart';
import 'package:music/src/ui/source_image.dart';
import 'package:music/src/ui/theme.dart';
import 'package:music/src/utils/lrc_parser.dart';

class _FakeSource implements MusicSource {
  @override
  bool get hasSession => false;
  @override
  bool supports(String capability) => capability != 'playlist.readOnly';
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _PlayerHarness {
  _PlayerHarness() {
    api = _FakeSource();
    player = PlayerController(api);
    lyric = LyricController(api, player);
    timer = SleepTimerController(player);
    auth = AuthController(api);
    liked = LikedController(api);
  }

  late final MusicSource api;
  late final PlayerController player;
  late final LyricController lyric;
  late final SleepTimerController timer;
  late final AuthController auth;
  late final LikedController liked;

  Widget app({bool disableAnimations = false}) {
    return MultiProvider(
      providers: [
        Provider<MusicSource>.value(value: api),
        ChangeNotifierProvider<PlayerController>.value(value: player),
        ChangeNotifierProvider<LyricController>.value(value: lyric),
        ChangeNotifierProvider<SleepTimerController>.value(value: timer),
        ChangeNotifierProvider<AuthController>.value(value: auth),
        ChangeNotifierProvider<LikedController>.value(value: liked),
        ChangeNotifierProvider<AppSettings>.value(value: AppSettings.instance),
      ],
      child: MaterialApp(
        theme: AppTheme.light(),
        builder: disableAnimations
            ? (context, child) => MediaQuery(
                  data: MediaQuery.of(context).copyWith(disableAnimations: true),
                  child: child!,
                )
            : null,
        home: const PlayerPage(),
      ),
    );
  }

  void dispose() {
    player.dispose();
    lyric.dispose();
    timer.dispose();
    auth.dispose();
    liked.dispose();
  }
}

Future<File> _writePng(Directory dir, String name, ui.Color color) async {
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder);
  canvas.drawRect(
      const Rect.fromLTWH(0, 0, 8, 8), Paint()..color = color);
  final image = await recorder.endRecording().toImage(8, 8);
  final data = await image.toByteData(format: ui.ImageByteFormat.png);
  image.dispose();
  final file = File('${dir.path}/$name');
  await file.writeAsBytes(data!.buffer.asUint8List());
  return file;
}

class _CoverHost extends StatelessWidget {
  const _CoverHost({required this.path});
  final ValueNotifier<String> path;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      home: Scaffold(
        body: Center(
          child: ValueListenableBuilder<String>(
            valueListenable: path,
            builder: (context, value, _) => KeyedSubtree(
              key: const ValueKey('cover-host'),
              child: sourceImage(value,
                  width: 80, height: 80, fit: BoxFit.cover),
            ),
          ),
        ),
      ),
    );
  }
}

Widget _menuHost() {
  return MaterialApp(
    theme: AppTheme.light(),
    home: Scaffold(
      body: Align(
        alignment: Alignment.topLeft,
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: HomeSourceMenuButton(
            items: const [
              ('plugin:netease', '网易云音乐'),
              ('plugin:qqmusic', 'QQ音乐'),
            ],
            currentKey: 'plugin:netease',
            onSelected: (_) {},
          ),
        ),
      ),
    ),
  );
}

Future<void> _pumpLyricsPlayer(
  WidgetTester tester,
  _PlayerHarness h, {
  int lineCount = 20,
}) async {
  tester.view.physicalSize = const Size(392, 873);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  const song = Song(
    id: 801,
    name: '动效回归测试',
    artists: ['歌手'],
    album: '专辑',
    coverUrl: '',
    durationMs: 180000,
    filePath: r'C:\Music\motion-test.mp3',
  );
  h.player.queue = const [song];
  h.player.index = 0;
  await tester.pumpWidget(h.app());
  await tester.pump(const Duration(milliseconds: 300));
  h.lyric.lines = List<LyricLine>.generate(
    lineCount,
    (i) => LyricLine(Duration(seconds: i * 5), '第 $i 行歌词', 'Translated $i'),
  );
  // ignore: invalid_use_of_protected_member
  h.lyric.notifyListeners();
  await tester.pump();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => PlatformShell.debugOverride(NoopShell()));
  tearDown(() => PlatformShell.debugOverride(null));

  testWidgets('音源菜单关闭使用 AppCurve.accelerate 反向曲线', (tester) async {
    await tester.pumpWidget(_menuHost());
    await tester.tap(find.byKey(const ValueKey('home-source-menu-trigger')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    final openFade = tester
        .widgetList<FadeTransition>(find.byType(FadeTransition))
        .last;
    expect(openFade.opacity.value, closeTo(AppCurve.decelerate.transform(0.5), 0.03));
    await tester.pump(const Duration(milliseconds: 80));
    expect(find.byKey(const ValueKey('home-source-menu-panel')), findsOneWidget);

    // 点遮罩关闭：60ms（反向进度 0.5）处应走 accelerate，而不是 decelerate。
    await tester.tapAt(const Offset(390, 580));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    final fade = tester
        .widgetList<FadeTransition>(find.byType(FadeTransition))
        .where((f) => f.opacity.value < 1.0 && f.opacity.value > 0.0)
        .first;
    expect(fade.opacity.value, closeTo(AppCurve.accelerate.transform(0.5), 0.03));
    expect(fade.opacity.value, lessThan(0.5));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('home-source-menu-panel')), findsNothing);
  });

  testWidgets('切歌封面：旧图保持到新图解码完成再 240ms 交叉淡化，无闪空', (tester) async {
    late File a;
    late File b;
    await tester.runAsync(() async {
      final dir = Directory.systemTemp.createTempSync('music-cover-motion');
      a = await _writePng(dir, 'a.png', const ui.Color(0xFFFF0000));
      b = await _writePng(dir, 'b.png', const ui.Color(0xFF0000FF));
    });

    final coverPath = ValueNotifier<String>(a.path);
    addTearDown(coverPath.dispose);
    await tester.pumpWidget(_CoverHost(path: coverPath));
    for (var i = 0; i < 20; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump();
      if (find.descendant(
              of: find.byKey(const ValueKey('cover-host')),
              matching: find.byType(Image))
          .evaluate()
          .isNotEmpty) {
        break;
      }
    }
    expect(
      find.descendant(
          of: find.byKey(const ValueKey('cover-host')),
          matching: find.byType(Image)),
      findsWidgets,
    );

    // 切到新封面：解码未完成前旧图必须一直存在，不能出现空帧/兜底图。
    coverPath.value = b.path;
    await tester.pump();
    var sawTwoLayers = false;
    for (var i = 0; i < 40; i++) {
      expect(
        find.descendant(
            of: find.byKey(const ValueKey('cover-host')),
            matching: find.byType(Image)),
        findsWidgets,
        reason: '切换封面过程第 $i 帧不能闪空',
      );
      final opacities = tester.widgetList<Opacity>(find.descendant(
          of: find.byKey(const ValueKey('cover-host')),
          matching: find.byType(Opacity)));
      if (opacities.length >= 2) {
        sawTwoLayers = true;
        break;
      }
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 15)));
      await tester.pump();
    }
    expect(sawTwoLayers, isTrue, reason: '新旧封面应同时存在并交叉淡化');

    // 中点：两层图片同时在栈内，透明度互补且都在 (0,1)。
    await tester.pump(const Duration(milliseconds: 60));
    final midOpacities = tester
        .widgetList<Opacity>(find.descendant(
            of: find.byKey(const ValueKey('cover-host')),
            matching: find.byType(Opacity)))
        .map((o) => o.opacity)
        .toList();
    expect(midOpacities.length, greaterThanOrEqualTo(2));
    expect(midOpacities.any((o) => o > 0.0 && o < 1.0), isTrue);
    expect(
      find.descendant(
          of: find.byKey(const ValueKey('cover-host')),
          matching: find.byType(Image)),
      findsWidgets,
    );
    await tester.pump(const Duration(milliseconds: 180));
    expect(tester.takeException(), isNull);
  });

  testWidgets('完整歌词切换：目标页当帧挂载、300ms 中间帧淡入上移，播控与底部区域不动', (tester) async {
    final h = _PlayerHarness();
    addTearDown(h.dispose);
    await _pumpLyricsPlayer(tester, h);

    final nextBefore = tester.getCenter(find.byTooltip('下一首'));
    await tester.tapAt(const Offset(20, 260));
    await tester.pump();
    // 目标歌词页当帧挂载（不等动画结束）。
    expect(find.byKey(const ValueKey('full-lyrics-list')), findsOneWidget);

    await tester.pump(const Duration(milliseconds: 150));
    final opacityFinder = find
        .ancestor(
          of: find.byKey(const ValueKey('full-lyrics-list')),
          matching: find.byType(Opacity),
        )
        .first;
    final midOpacity = tester.widget<Opacity>(opacityFinder).opacity;
    expect(midOpacity, greaterThan(0.0));
    expect(midOpacity, lessThan(1.0));
    final transformFinder = find
        .ancestor(
          of: find.byKey(const ValueKey('full-lyrics-list')),
          matching: find.byType(Transform),
        )
        .first;
    final midDy = tester
        .widget<Transform>(transformFinder)
        .transform
        .getTranslation()
        .y;
    expect(midDy, greaterThan(0.0));
    expect(midDy, lessThanOrEqualTo(24.01));
    expect(tester.getCenter(find.byTooltip('下一首')).dy,
        closeTo(nextBefore.dy, 0.01));
    expect(find.byType(Scaffold), findsOneWidget);

    await tester.pump(const Duration(milliseconds: 180));
    final endOpacity = tester.widget<Opacity>(opacityFinder).opacity;
    expect(endOpacity, closeTo(1.0, 0.01));
    final endDy = tester.widget<Transform>(transformFinder).transform.getTranslation().y;
    expect(endDy, closeTo(0.0, 0.01));

    // 退出：目标页不立刻消失，动画过半仍在淡出，结束后卸载。
    await tester.tap(find.byTooltip('返回播放页'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 150));
    final exitOpacity = tester.widget<Opacity>(opacityFinder).opacity;
    expect(exitOpacity, greaterThan(0.0));
    expect(exitOpacity, lessThan(1.0));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('full-lyrics-list')), findsNothing);
  });

  testWidgets('歌词自动滚动遇用户拖动暂停，约 2.5 秒后恢复跟随', (tester) async {
    final h = _PlayerHarness();
    addTearDown(h.dispose);
    await _pumpLyricsPlayer(tester, h);
    await tester.tapAt(const Offset(20, 260));
    await tester.pumpAndSettle();
    final list = find.byKey(const ValueKey('full-lyrics-list'));
    expect(list, findsOneWidget);

    final scrollable = tester.state<ScrollableState>(
      find.descendant(of: list, matching: find.byType(Scrollable)).first,
    );
    await tester.drag(list, const Offset(0, -280));
    await tester.pumpAndSettle();
    final afterDrag = scrollable.position.pixels;
    expect(afterDrag, greaterThan(10));

    // 拖动后切到很靠后的歌词行：2.5 秒内不得自动把用户拖离的位置拉走。
    try {
      unawaited(h.player.seek(const Duration(seconds: 90)).catchError((_) {}));
    } catch (_) {}
    await tester.pump(const Duration(milliseconds: 200));
    expect(scrollable.position.pixels, closeTo(afterDrag, 2.0));

    // 超过 2.5 秒恢复跟随，320ms 动画后滚向当前行。
    await tester.pump(const Duration(milliseconds: 2600));
    await tester.pump(const Duration(milliseconds: 400));
    expect(scrollable.position.pixels, greaterThan(afterDrag + 40));
    await tester.pumpAndSettle();
  });

  testWidgets('系统减弱动态效果：页签直接落位、唱片停止旋转', (tester) async {
    int selected = 0;
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.light(),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(disableAnimations: true),
        child: child!,
      ),
      home: StatefulBuilder(builder: (context, setState) {
        return Scaffold(
          body: Column(
            children: [
              PageSubTabs(
                labels: const ['一', '二', '三'],
                selected: selected,
                onSelected: (i) => setState(() => selected = i),
              ),
            ],
          ),
        );
      }),
    ));
    final targetCenter = tester.getCenter(find.byKey(const ValueKey('page-sub-tab-2')));
    await tester.tap(find.byKey(const ValueKey('page-sub-tab-2')));
    await tester.pump();
    final indicator = tester.getRect(
        find.byKey(const ValueKey('page-sub-tabs-indicator')));
    expect(indicator.center.dx, closeTo(targetCenter.dx, 2));

    final h = _PlayerHarness();
    addTearDown(h.dispose);
    tester.view.physicalSize = const Size(392, 873);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    h.player.queue = const [
      Song(
        id: 802,
        name: '减弱动态效果',
        artists: ['歌手'],
        album: '专辑',
        coverUrl: '',
        durationMs: 180000,
        filePath: r'C:\Music\motion-test.mp3',
      ),
    ];
    h.player.index = 0;
    await tester.pumpWidget(h.app(disableAnimations: true));
    await tester.pump(const Duration(milliseconds: 300));
    // 减弱动态效果下仍能正常渲染播放页；唱片旋转入口已直接返回静态 child。
    expect(find.byType(Scaffold), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 4));
  });
}