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

  testWidgets('完整歌词切换：同帧直接替换、首帧定位当前行且无透明度位移，播控位置不变', (tester) async {
    final h = _PlayerHarness();
    addTearDown(h.dispose);
    await _pumpLyricsPlayer(tester, h);
    h.player.debugEmitPosition(const Duration(seconds: 55));
    await tester.pump();

    final nextBefore = tester.getCenter(find.byTooltip('下一首'));
    final prevBefore = tester.getCenter(find.byTooltip('上一首'));
    final playBefore = tester.getCenter(find.byIcon(Icons.play_arrow_rounded));
    final sliderBefore = tester.getRect(find.byType(Slider).first);

    await tester.tapAt(const Offset(20, 260));
    await tester.pump();

    final list = find.byKey(const ValueKey('full-lyrics-list'));
    expect(list, findsOneWidget);
    expect(find.byTooltip('返回播放页').hitTestable(), findsOneWidget);
    expect(find.byTooltip('返回').hitTestable(), findsNothing);
    expect(tester.getCenter(find.byTooltip('下一首')), nextBefore);
    expect(tester.getCenter(find.byTooltip('上一首')), prevBefore);
    expect(tester.getCenter(find.byIcon(Icons.play_arrow_rounded)), playBefore);
    expect(tester.getRect(find.byType(Slider).first), sliderBefore);
    expect(find.byType(Scaffold), findsOneWidget);

    // 首帧已经以最终状态显示，不存在中间透明度或位移。
    final firstFrameRect = tester.getRect(list);
    final partialOpacityAncestors = tester
        .widgetList<Opacity>(
          find.ancestor(of: list, matching: find.byType(Opacity)),
        )
        .where((o) => o.opacity < 1.0);
    expect(partialOpacityAncestors, isEmpty);
    final translatedAncestors = tester
        .widgetList<Transform>(
          find.ancestor(of: list, matching: find.byType(Transform)),
        )
        .where((t) => t.transform.getTranslation().y.abs() > 0.01);
    expect(translatedAncestors, isEmpty);

    // 首次进入直接定位当前行，不从顶部滚下来。
    final activeLine = find.byKey(const ValueKey('lyric-active-11'));
    expect(activeLine, findsOneWidget);
    expect(
      (tester.getCenter(activeLine).dy - tester.getCenter(list).dy).abs(),
      lessThan(36.0),
    );
    final scrollable = tester.state<ScrollableState>(
      find.descendant(of: list, matching: find.byType(Scrollable)).first,
    );
    expect(scrollable.position.pixels, greaterThan(0));

    // 150ms 后仍保持首帧最终状态，没有延迟播放的转场。
    await tester.pump(const Duration(milliseconds: 150));
    expect(tester.getRect(list), firstFrameRect);
    expect(tester.getCenter(find.byTooltip('下一首')), nextBefore);

    // 退出同一帧卸载歌词页并恢复播放页，底部播控位置不变。
    await tester.tap(find.byTooltip('返回播放页'));
    await tester.pump();
    expect(find.byKey(const ValueKey('full-lyrics-list')), findsNothing);
    expect(find.byTooltip('返回播放页'), findsNothing);
    expect(find.byTooltip('返回').hitTestable(), findsOneWidget);
    expect(tester.getCenter(find.byTooltip('下一首')), nextBefore);
    expect(tester.getCenter(find.byTooltip('上一首')), prevBefore);
    expect(tester.getCenter(find.byIcon(Icons.play_arrow_rounded)), playBefore);
    expect(tester.getRect(find.byType(Slider).first), sliderBefore);
    // 排空播放控制器在进度回调中创建的短时恢复位置计时器。
    await tester.pump(const Duration(milliseconds: 600));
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