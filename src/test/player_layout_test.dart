import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:music/src/framework/platform/noop_shell.dart';
import 'package:music/src/framework/platform/platform_shell.dart';
import 'package:music/src/framework/source/music_source.dart';
import 'package:music/src/models/models.dart';
import 'package:music/src/services/rust_core.dart';
import 'package:music/src/services/app_settings.dart';
import 'package:music/src/state/auth_controller.dart';
import 'package:music/src/state/liked_controller.dart';
import 'package:music/src/state/lyric_controller.dart';
import 'package:music/src/state/player_controller.dart';
import 'package:music/src/state/sleep_timer_controller.dart';
import 'package:music/src/ui/player_page.dart';
import 'package:music/src/utils/lrc_parser.dart';
import 'package:music/src/utils/quality_labels.dart';

class _FakeSource implements MusicSource {
  @override
  bool get hasSession => false;

  @override
  bool supports(String capability) => capability != 'playlist.readOnly';

  dynamic noSuchMethod(Invocation invocation) => null;
}

void main() {
  setUpAll(RustCore.ensureCoreAvailable);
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

  testWidgets('手机竖屏顶栏：标题左对齐，不与右侧动作重叠', (tester) async {
    final api = _FakeSource();
    final player = PlayerController(api);
    final lyric = LyricController(api, player);
    final timer = SleepTimerController(player);
    final auth = AuthController(api);
    final liked = LikedController(api);

    const song = Song(
      id: 7,
      name: '金色のマーチ',
      artists: ['下地紫野'],
      album: 'テスト',
      coverUrl: '',
      durationMs: 183000,
      filePath: r'C:\Music\test.mp3',
    );
    player.queue = [song];
    player.index = 0;

    tester.view.physicalSize = const Size(392, 873);
    tester.view.devicePixelRatio = 1.0;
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

    final titleInBar = find.descendant(
        of: find.byType(AppBar), matching: find.text(song.name));
    expect(titleInBar, findsOneWidget);
    final titleRect = tester.getRect(titleInBar);
    final backRight = tester
        .getTopRight(find.descendant(
            of: find.byType(AppBar),
            matching: find.byIcon(Icons.expand_more_rounded)))
        .dx;
    final pipLeft = tester
        .getTopLeft(find.descendant(
            of: find.byType(AppBar),
            matching: find.byIcon(Icons.picture_in_picture_alt_outlined)))
        .dx;
    // 标题紧跟返回键左对齐，右侧给三枚动作留出独立空间。
    expect(titleRect.left, greaterThan(backRight));
    expect(titleRect.right, lessThanOrEqualTo(pipLeft));
    expect(titleRect.left, lessThan(392 / 2));

    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 3));
    player.dispose();
    lyric.dispose();
    timer.dispose();
    auth.dispose();
    liked.dispose();
  });

  testWidgets('播放页「添加到歌单」只有一个入口（在线工具行 / 本地更多面板）', (tester) async {
    final api = _FakeSource();
    final player = PlayerController(api);
    final lyric = LyricController(api, player);
    final timer = SleepTimerController(player);
    final auth = AuthController(api);
    final liked = LikedController(api);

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

    tester.view.physicalSize = const Size(392, 873);
    tester.view.devicePixelRatio = 1.0;

    // 在线歌曲：工具行已有独立图标，更多面板不再重复。
    player.queue = const [
      Song(
        id: 11,
        name: '在线歌曲',
        artists: ['歌手'],
        album: '专辑',
        coverUrl: '',
        durationMs: 180000,
      )
    ];
    player.index = 0;
    await tester.pumpWidget(app());
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byTooltip('添加到歌单'), findsOneWidget);
    await tester.tap(find.byTooltip('更多操作'));
    await tester.pumpAndSettle();
    expect(find.text('添加到歌单'), findsNothing);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(milliseconds: 300));

    // 本地歌曲：工具行没有该入口，保留更多面板这一处。
    player.queue = const [
      Song(
        id: 12,
        name: '本地歌曲',
        artists: ['歌手'],
        album: '专辑',
        coverUrl: '',
        durationMs: 180000,
        filePath: r'C:\Music\local.mp3',
      )
    ];
    player.index = 0;
    await tester.pumpWidget(app());
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byTooltip('添加到歌单'), findsNothing);
    await tester.tap(find.byTooltip('更多操作'));
    await tester.pumpAndSettle();
    expect(find.text('添加到歌单'), findsOneWidget);

    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
    player.dispose();
    lyric.dispose();
    timer.dispose();
    auth.dispose();
    liked.dispose();
  });

  testWidgets('播放页：空白处原地切歌词视图，定时胶囊不抬高也不遮挡播控', (tester) async {
    final api = _FakeSource();
    final player = PlayerController(api);
    final lyric = LyricController(api, player);
    final timer = SleepTimerController(player);
    final auth = AuthController(api);
    final liked = LikedController(api);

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

    tester.view.physicalSize = const Size(392, 873);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    player.queue = const [
      Song(
        id: 21,
        name: '空白点击测试',
        artists: ['测试歌手'],
        album: '测试专辑',
        coverUrl: '',
        durationMs: 180000,
        filePath: r'C:\Music\test.mp3',
      ),
    ];
    player.index = 0;
    await tester.pumpWidget(app());
    await tester.pump(const Duration(milliseconds: 300));

    // 工具行不再有独立「歌词」入口。
    expect(find.text('歌词'), findsNothing);

    // 激活定时后三键播控位置保持不变，且顶部状态胶囊不压住播控。
    final nextBefore = tester.getCenter(find.byTooltip('下一首')).dy;
    timer.startCountdown(const Duration(minutes: 10));
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.textContaining('后自动暂停'), findsOneWidget);
    final nextAfter = tester.getCenter(find.byTooltip('下一首')).dy;
    expect(nextAfter, closeTo(nextBefore, 0.01));
    final capsule = tester.getRect(find.textContaining('后自动暂停'));
    final nextRect = tester.getRect(find.byTooltip('下一首'));
    expect(capsule.bottom, lessThan(nextRect.top));
    expect(tester.takeException(), isNull);
    timer.cancel();
    await tester.pump(const Duration(milliseconds: 100));

    // 点击空白处原地切成完整歌词视图（不 push 新路由，仍只有一个 Scaffold）。
    await tester.tapAt(const Offset(20, 260));
    await tester.pumpAndSettle();
    expect(find.byTooltip('返回播放页'), findsOneWidget);
    expect(find.byTooltip('歌词设置'), findsOneWidget);
    // 完整歌词页底部常驻播控坞：上一首 / 播放 / 下一首与进度条同屏。
    expect(find.byTooltip('下一首'), findsOneWidget);
    expect(find.byTooltip('上一首'), findsOneWidget);
    expect(find.byIcon(Icons.play_arrow_rounded), findsOneWidget);
    expect(find.byType(Scaffold), findsOneWidget);

    // 点顶部收起键原地切回播控。
    await tester.tap(find.byTooltip('返回播放页'));
    await tester.pumpAndSettle();
    expect(find.byTooltip('下一首'), findsOneWidget);

    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 4));
    player.dispose();
    lyric.dispose();
    timer.dispose();
    auth.dispose();
    liked.dispose();
  });

  testWidgets('播放页：三键播控分开、音质移入工具行、歌词槽固定不推挤信息区', (tester) async {
    final api = _FakeSource();
    final player = PlayerController(api);
    final lyric = LyricController(api, player);
    final timer = SleepTimerController(player);
    final auth = AuthController(api);
    final liked = LikedController(api);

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

    tester.view.physicalSize = const Size(392, 873);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    const song = Song(
      id: 31,
      name: '布局稳定测试',
      artists: ['测试歌手'],
      album: '测试专辑',
      coverUrl: '',
      durationMs: 180000,
    );
    player.queue = const [song];
    player.index = 0;
    await tester.pumpWidget(app());
    await tester.pump(const Duration(milliseconds: 300));

    // 音质不再是进度条下中间项，而是工具行第四项，且用短标签+下拉箭头。
    expect(find.byKey(const ValueKey('player-quality-center')), findsNothing);
    expect(
        find.byKey(const ValueKey('player-quality-utility')), findsOneWidget);
    expect(qualityShortLabel(999000), '无损');
    expect(qualityShortLabel(320000), '极高');

    // 上一首与播放键中心距：旧版 8dp 间距约 62，现在至少 75（视觉明显分开）。
    final prevCenter = tester.getCenter(find.byTooltip('上一首'));
    final playCenter = tester.getCenter(find.byIcon(Icons.play_arrow_rounded));
    expect((prevCenter.dx - playCenter.dx).abs(), greaterThanOrEqualTo(75));
    final nextCenter = tester.getCenter(find.byTooltip('下一首'));
    expect((nextCenter.dx - playCenter.dx).abs(), greaterThanOrEqualTo(75));

    // 插入带译文的当前行，信息块（歌名）纵向位置必须保持不变。
    final titleBefore = tester.getTopLeft(find.text(song.name).last).dy;
    lyric.lines = const [
      LyricLine(Duration.zero, '测试歌词第一行', '译文第一行'),
      LyricLine(Duration(seconds: 4), '测试歌词第二行', '译文第二行'),
    ];
    // ignore: invalid_use_of_protected_member
    lyric.notifyListeners();
    await tester.pump(const Duration(milliseconds: 300));
    final titleAfter = tester.getTopLeft(find.text(song.name).last).dy;
    expect(titleAfter, closeTo(titleBefore, 0.01));
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 2));
    player.dispose();
    lyric.dispose();
    timer.dispose();
    auth.dispose();
    liked.dispose();
  });

  testWidgets('播放页↔歌词页：留白一致、播控位置不跳、无额外背景暗纱层', (tester) async {
    final api = _FakeSource();
    final player = PlayerController(api);
    final lyric = LyricController(api, player);
    final timer = SleepTimerController(player);
    final auth = AuthController(api);
    final liked = LikedController(api);
    addTearDown(player.dispose);
    addTearDown(lyric.dispose);
    addTearDown(timer.dispose);
    addTearDown(auth.dispose);
    addTearDown(liked.dispose);

    tester.view.physicalSize = const Size(392, 873);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    const song = Song(
      id: 51,
      name: 'しなにお乳が垂れてきた（很长很长的歌名用于检查右侧留白）',
      artists: ['测试歌手'],
      album: '测试专辑',
      coverUrl: '',
      durationMs: 180000,
    );
    player.queue = const [song];
    player.index = 0;
    lyric.lines = const [
      LyricLine(Duration.zero, 'しなにお乳が垂れてきた', '你也下垂了'),
      LyricLine(Duration(seconds: 3), '第二行歌词', '第二行译文'),
    ];
    // ignore: invalid_use_of_protected_member
    lyric.notifyListeners();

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

    const gutter = 20.0;
    const screenW = 392.0;
    // 关键控件右侧都落在同一条 20dp 留白线上，不飞出屏幕。
    final addRect = tester.getRect(find.byTooltip('添加到歌单'));
    final totalRect = tester.getRect(find.text('03:00'));
    expect(addRect.right, lessThanOrEqualTo(screenW - gutter + 0.5));
    expect(totalRect.right, closeTo(screenW - gutter, 1.0));
    // 单行歌词右侧不再画展开箭头（点击空白处/歌词条切换歌词页）。
    expect(find.byIcon(Icons.keyboard_arrow_up_rounded), findsNothing);
    expect(
        find.byWidgetPredicate(
            (w) => w is ColoredBox && w.color == const Color(0x52000000)),
        findsNothing);

    final nextBefore = tester.getCenter(find.byTooltip('下一首'));
    final prevBefore = tester.getCenter(find.byTooltip('上一首'));
    final playBefore = tester.getCenter(find.byIcon(Icons.play_arrow_rounded));
    final sliderBefore = tester.getRect(find.byType(Slider).first);

    // 底部以上内容区必须一帧内直接切换完成，不能有推入/淡入过渡动画。
    await tester.tapAt(const Offset(20, 300));
    await tester.pump();

    expect(find.byTooltip('返回播放页').hitTestable(), findsOneWidget);
    expect(find.byTooltip('添加到歌单'), findsNothing);
    expect(find.byTooltip('歌词设置'), findsOneWidget);
    // 底部进度条与三键播控和播放页完全同一位置（共享同一条播控，不重建第二套）。
    expect(tester.getCenter(find.byTooltip('下一首')), nextBefore);
    expect(tester.getCenter(find.byTooltip('上一首')), prevBefore);
    expect(tester.getCenter(find.byIcon(Icons.play_arrow_rounded)), playBefore);
    expect(tester.getRect(find.byType(Slider).first), sliderBefore);
    expect(find.byTooltip('下一首'), findsOneWidget);
    expect(find.byTooltip('上一首'), findsOneWidget);
    expect(find.text('03:00').hitTestable(), findsOneWidget);
    expect(tester.getRect(find.text('03:00')).right,
        closeTo(screenW - gutter, 1.0));
    // 歌词页不再叠第二层全屏暗纱。
    expect(
        find.byWidgetPredicate(
            (w) => w is ColoredBox && w.color == const Color(0x52000000)),
        findsNothing);
    final settingsRect = tester.getRect(find.byTooltip('歌词设置'));
    expect(settingsRect.right, lessThanOrEqualTo(screenW - gutter + 0.5));
    final backRect = tester.getRect(find.byTooltip('返回播放页'));
    expect(backRect.left, greaterThanOrEqualTo(gutter - 0.5));
    expect(tester.takeException(), isNull);

    await tester.tap(find.byTooltip('返回播放页'));
    await tester.pump();
    expect(find.byTooltip('返回播放页'), findsNothing);
    expect(find.byTooltip('添加到歌单').hitTestable(), findsOneWidget);
    expect(tester.getCenter(find.byTooltip('下一首')), nextBefore);
    expect(tester.getCenter(find.byIcon(Icons.play_arrow_rounded)), playBefore);
    expect(tester.takeException(), isNull);
  });

  testWidgets('宽屏「下一首」尾部箭头收进内容宽度，不被长歌名挤出屏幕', (tester) async {
    final api = _FakeSource();
    final player = PlayerController(api);
    final lyric = LyricController(api, player);
    final timer = SleepTimerController(player);
    final auth = AuthController(api);
    final liked = LikedController(api);
    addTearDown(player.dispose);
    addTearDown(lyric.dispose);
    addTearDown(timer.dispose);
    addTearDown(auth.dispose);
    addTearDown(liked.dispose);

    tester.view.physicalSize = const Size(1200, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    player.queue = const [
      Song(
        id: 61,
        name: '当前歌曲',
        artists: ['歌手'],
        album: '专辑',
        coverUrl: '',
        durationMs: 180000,
      ),
      Song(
        id: 62,
        name: '下一首超级长歌名用于测试尾部箭头不能飞出屏幕外面并且要正确省略号截断',
        artists: ['下一位歌手'],
        album: '专辑',
        coverUrl: '',
        durationMs: 180000,
      ),
    ];
    player.index = 0;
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
    expect(find.textContaining('下一首：'), findsOneWidget);
    final chevron = find.byIcon(Icons.chevron_right_rounded);
    expect(chevron, findsOneWidget);
    final rect = tester.getRect(chevron);
    expect(rect.right, lessThanOrEqualTo(1200 - 20));
    expect(rect.left, greaterThan(0));
    expect(tester.takeException(), isNull);
  });

  testWidgets('歌词页打开后横屏仍可操作播放页，转回竖屏恢复歌词页', (tester) async {
    final api = _FakeSource();
    final player = PlayerController(api);
    final lyric = LyricController(api, player);
    final timer = SleepTimerController(player);
    final auth = AuthController(api);
    final liked = LikedController(api);
    addTearDown(player.dispose);
    addTearDown(lyric.dispose);
    addTearDown(timer.dispose);
    addTearDown(auth.dispose);
    addTearDown(liked.dispose);

    tester.view.physicalSize = const Size(392, 873);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    const song = Song(
      id: 71,
      name: '旋转测试',
      artists: ['歌手'],
      album: '专辑',
      coverUrl: '',
      durationMs: 180000,
    );
    player.queue = const [song];
    player.index = 0;
    lyric.lines = const [
      LyricLine(Duration.zero, '第一行', ''),
      LyricLine(Duration(seconds: 3), '第二行', ''),
    ];
    // ignore: invalid_use_of_protected_member
    lyric.notifyListeners();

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
    await tester.tapAt(const Offset(20, 300));
    await tester.pumpAndSettle();
    expect(find.byTooltip('返回播放页'), findsOneWidget);

    tester.view.physicalSize = const Size(873, 392);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byTooltip('返回播放页'), findsNothing);
    expect(tester.takeException(), isNull);
    expect(find.byTooltip('下一首').hitTestable(), findsOneWidget);
    expect(find.byIcon(Icons.play_arrow_rounded).hitTestable(), findsOneWidget);
    expect(find.byTooltip('返回播放页'), findsNothing);

    tester.view.physicalSize = const Size(392, 873);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byTooltip('返回播放页'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('完整歌词页：译文与罗马音互斥，「译」「音」胶囊二选一且无斜杠', (tester) async {
    final api = _FakeSource();
    final player = PlayerController(api);
    final lyric = LyricController(api, player);
    final timer = SleepTimerController(player);
    final auth = AuthController(api);
    final liked = LikedController(api);
    addTearDown(player.dispose);
    addTearDown(lyric.dispose);
    addTearDown(timer.dispose);
    addTearDown(auth.dispose);
    addTearDown(liked.dispose);

    tester.view.physicalSize = const Size(392, 873);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    const song = Song(
      id: 81,
      name: 'One Last Kiss',
      artists: ['宇多田ヒカル'],
      album: 'One Last Kiss',
      coverUrl: '',
      durationMs: 180000,
    );
    player.queue = const [song];
    player.index = 0;
    await AppSettings.instance.setShowTranslation(false);
    await AppSettings.instance.setShowRomaji(false);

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
    // 等 LyricController 对 fake 源的首次空加载落定后，再注入日文三行歌词。
    lyric.lines = const [
      LyricLine(Duration.zero, '初めてのルーブルは', '第一次去卢浮宫时',
          'ha ji me te no ruu bu ru wa'),
      LyricLine(Duration(seconds: 4), 'なんてことはなかったわ', '并没有发生什么特别的事',
          'na n te ko to wa na ka tta wa'),
    ];
    // ignore: invalid_use_of_protected_member
    lyric.notifyListeners();
    await tester.pump(const Duration(milliseconds: 100));
    await tester.tapAt(const Offset(20, 300));
    await tester.pump();

    expect(find.byTooltip('返回播放页'), findsOneWidget);
    expect(find.text('初めてのルーブルは'), findsOneWidget);
    // 默认所有副行效果关闭：译文 / 罗马音都不显示，胶囊两项均不高亮。
    expect(find.text('第一次去卢浮宫时'), findsNothing);
    expect(find.text('ha ji me te no ruu bu ru wa'), findsNothing);
    expect(find.byKey(const ValueKey('lyrics-yinyi-toggle')), findsOneWidget);
    expect(find.byKey(const ValueKey('lyrics-translation-toggle')), findsNothing);
    expect(find.byKey(const ValueKey('lyrics-romaji-toggle')), findsNothing);
    final baseExtent = tester.widget<ListView>(find.byType(ListView)).itemExtent;
    Color? pillBg(String key) {
      final box = tester.widget<Container>(find.byKey(ValueKey(key)));
      return (box.decoration as BoxDecoration?)?.color;
    }

    expect(pillBg('lyrics-yinyi-toggle-translation'), Colors.transparent);
    expect(pillBg('lyrics-yinyi-toggle-romaji'), Colors.transparent);

    // 点「译」开启译文：单颗胶囊内「译」「音」并列，中间不放斜杠，仅当前项高亮。
    expect(find.text('/'), findsNothing);
    await tester.tap(
        find.byKey(const ValueKey('lyrics-yinyi-toggle-translation')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('第一次去卢浮宫时'), findsOneWidget);
    expect(find.text('ha ji me te no ruu bu ru wa'), findsNothing);
    expect(pillBg('lyrics-yinyi-toggle-translation'), isNot(Colors.transparent));
    expect(pillBg('lyrics-yinyi-toggle-romaji'), Colors.transparent);
    expect(tester.widget<ListView>(find.byType(ListView)).itemExtent,
        baseExtent);

    // 直接点「音」：译文 → 音译，一步切换，不用先点一轮关闭；高亮切到「音」。
    await tester.tap(find.byKey(const ValueKey('lyrics-yinyi-toggle-romaji')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('ha ji me te no ruu bu ru wa'), findsOneWidget);
    expect(find.text('第一次去卢浮宫时'), findsNothing);
    expect(pillBg('lyrics-yinyi-toggle-translation'), Colors.transparent);
    expect(pillBg('lyrics-yinyi-toggle-romaji'), isNot(Colors.transparent));
    expect(tester.widget<ListView>(find.byType(ListView)).itemExtent,
        baseExtent);

    // 直接点「译」：音译 → 译文，同样一步切回，高亮回到「译」。
    await tester.tap(
        find.byKey(const ValueKey('lyrics-yinyi-toggle-translation')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('第一次去卢浮宫时'), findsOneWidget);
    expect(find.text('ha ji me te no ruu bu ru wa'), findsNothing);
    expect(pillBg('lyrics-yinyi-toggle-translation'), isNot(Colors.transparent));
    expect(pillBg('lyrics-yinyi-toggle-romaji'), Colors.transparent);
    expect(tester.widget<ListView>(find.byType(ListView)).itemExtent,
        baseExtent);

    // 再点当前项：关闭，副行全部隐藏，原文保留，两项都不高亮。
    await tester.tap(
        find.byKey(const ValueKey('lyrics-yinyi-toggle-translation')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('第一次去卢浮宫时'), findsNothing);
    expect(find.text('ha ji me te no ruu bu ru wa'), findsNothing);
    expect(find.text('初めてのルーブルは'), findsOneWidget);
    expect(pillBg('lyrics-yinyi-toggle-translation'), Colors.transparent);
    expect(pillBg('lyrics-yinyi-toggle-romaji'), Colors.transparent);

    // 都关闭时直接点「音」也能一步打开音译并高亮，不再走整颗循环。
    await tester.tap(find.byKey(const ValueKey('lyrics-yinyi-toggle-romaji')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('ha ji me te no ruu bu ru wa'), findsOneWidget);
    expect(pillBg('lyrics-yinyi-toggle-translation'), Colors.transparent);
    expect(pillBg('lyrics-yinyi-toggle-romaji'), isNot(Colors.transparent));
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 2));
  });
}
