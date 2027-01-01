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
import 'package:music/src/ui/login_page.dart';
import 'package:music/src/ui/sleep_timer_sheet.dart';

class _MicShell extends NoopShell {
  bool started = false;

  @override
  bool get hasSleepSound => true;

  @override
  Future<bool> startSleepSound() async {
    started = true;
    return true;
  }

  @override
  Future<void> stopSleepSound() async {
    started = false;
  }

  @override
  double? takeSleepSoundLevel() => 0.01;
}

class _FakeSource implements MusicSource {
  _FakeSource({
    this.playlists = const [],
    this.capabilities = const {'auth', 'playlist', 'recommend', 'fm', 'chart'},
  });

  final List<Playlist> playlists;
  final Set<String> capabilities;

  @override
  String get id => 'netease';

  @override
  String get displayName => '网易云音乐';

  @override
  bool get hasSession => false;

  @override
  Future<List<Song>> dailySongs() async => const [];

  @override
  Future<List<Playlist>> hotPlaylists({int limit = 30, int offset = 0}) async =>
      playlists;

  @override
  bool supports(String capability) => capabilities.contains(capability);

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
        final box = find.byKey(ValueKey('sleep-minute-$m'));
        expect(box, findsOneWidget);
        expect(tester.widget(box), isA<ChoiceChip>());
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

  testWidgets('无 fm 能力的源不显示私人FM入口，排行榜独占整行', (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final api = _FakeSource(capabilities: const {'recommend', 'chart'});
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

    expect(find.text('私人FM'), findsNothing);
    expect(find.text('排行榜'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Cookie 登录旧插件回退通用说明，不再写死 MUSIC_U', (tester) async {
    await tester.binding.setSurfaceSize(const Size(360, 640));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final auth = AuthController(_FakeSource());
    await tester.pumpWidget(
      ChangeNotifierProvider<AuthController>.value(
        value: auth,
        child: const MaterialApp(
          home: Scaffold(body: SingleChildScrollView(child: CookieLoginTab())),
        ),
      ),
    );
    await tester.pump();

    expect(find.textContaining('MUSIC_U'), findsNothing);
    expect(find.text('请粘贴完整 Cookie，必须包含登录凭证字段'), findsOneWidget);
    expect(find.textContaining('网络 / Network'), findsOneWidget);
    final field =
        tester.widget<TextField>(find.byKey(const ValueKey('cookie-input')));
    expect(field.decoration?.hintText, '粘贴完整 Cookie');
    expect(tester.takeException(), isNull);
  });

  testWidgets('手机端智能关闭开启后显示枕边引导且整张面板间距不变', (tester) async {
    final mic = _MicShell();
    PlatformShell.debugOverride(mic);
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final api = _FakeSource();
    final player = PlayerController(api);
    final timer = SleepTimerController(player);
    addTearDown(timer.dispose);
    addTearDown(player.dispose);
    await tester.pumpWidget(
      ChangeNotifierProvider<SleepTimerController>.value(
        value: timer,
        child: const MaterialApp(home: Scaffold(body: SleepTimerSheet())),
      ),
    );
    await tester.pump();

    expect(
      tester
          .widget<Visibility>(find.byKey(const ValueKey('sleep-time-card')))
          .visible,
      isTrue,
    );
    expect(
      tester
          .widget<Visibility>(find.byKey(const ValueKey('sleep-guide-card')))
          .visible,
      isFalse,
    );
    expect(find.text('根据睡眠状况动态调整定时'), findsNothing);
    final mainBefore =
        tester.getRect(find.byKey(const ValueKey('sleep-main-card')));
    final smartBefore =
        tester.getRect(find.byKey(const ValueKey('sleep-smart-card')));
    expect(find.byKey(const ValueKey('sleep-after-current')), findsOneWidget);

    await tester.tap(find.byType(Switch).last);
    await tester.pumpAndSettle();

    expect(timer.autoSleepEnabled, isTrue);
    expect(mic.started, isTrue);
    expect(find.text('把手机放在枕边'), findsOneWidget);
    expect(timer.lastAction, '智能关闭已开启，请把手机放在枕边');
    expect(
      tester
          .widget<Visibility>(find.byKey(const ValueKey('sleep-time-card')))
          .visible,
      isFalse,
    );
    expect(
      tester
          .widget<Visibility>(find.byKey(const ValueKey('sleep-guide-card')))
          .visible,
      isTrue,
    );
    expect(find.text('播放时自动检测睡眠状态'), findsNothing);
    // 智能关闭接管面板：底部勾选项始终显示，并固定选中且不可取消。
    final finishChip = find.byKey(const ValueKey('sleep-after-current'));
    expect(finishChip, findsOneWidget);
    expect(find.text('播完整首歌再停止播放'), findsOneWidget);
    expect(tester.widget<ChoiceChip>(finishChip).selected, isTrue);
    expect(tester.widget<ChoiceChip>(finishChip).onSelected, isNull);
    // 开关切换只换卡 1 的内部内容，不改变卡 1/卡 2/底部胶囊的矩形，
    // 否则底部弹层会整体长高，用户看到间距跳动。
    expect(
      tester.getRect(find.byKey(const ValueKey('sleep-main-card'))),
      mainBefore,
    );
    expect(
      tester.getRect(find.byKey(const ValueKey('sleep-smart-card'))),
      smartBefore,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('智能关闭开启时取消定时只关闭定时选项，不显示已取消定时关闭', (tester) async {
    final mic = _MicShell();
    PlatformShell.debugOverride(mic);
    final api = _FakeSource();
    final player = PlayerController(api);
    final timer = SleepTimerController(player);
    addTearDown(timer.dispose);
    addTearDown(player.dispose);

    // 智能关闭关闭时，取消倒计时仍提示已取消定时关闭。
    timer.setFinishCurrentTrack(true);
    timer.startCountdown(const Duration(minutes: 5));
    timer.cancel();
    expect(timer.countdownActive, isFalse);
    expect(timer.remaining, Duration.zero);
    expect(timer.pendingFinishCurrentTrack, isFalse);
    expect(timer.lastAction, '已取消定时关闭');
    expect(timer.autoSleepEnabled, isFalse);
    expect(timer.finishCurrentTrack, isTrue);

    // 开启智能关闭后旧状态被替换，不残留「已取消定时关闭」；
    // 手动勾选偏好不被智能关闭改写，智能模式下显示为固定选中。
    expect(await timer.setAutoSleep(true), isTrue);
    expect(timer.autoSleepEnabled, isTrue);
    expect(timer.finishCurrentTrack, isTrue);
    expect(timer.finishCurrentTrackLocked, isTrue);
    expect(timer.countdownActive, isFalse);
    expect(timer.lastAction, '智能关闭已开启，请把手机放在枕边');
    expect(timer.active, isTrue);

    // 取消倒计时：只关定时选项，智能关闭继续运行，lastAction 清空。
    timer.startCountdown(const Duration(minutes: 15));
    expect(timer.lastAction, isNull);
    timer.cancel();
    expect(timer.countdownActive, isFalse);
    expect(timer.remaining, Duration.zero);
    expect(timer.autoSleepEnabled, isTrue);
    expect(timer.lastAction, isNull);
    expect(timer.active, isTrue);

    // 关闭智能关闭后，取消倒计时恢复「已取消定时关闭」。
    await timer.setAutoSleep(false);
    expect(timer.autoSleepEnabled, isFalse);
    expect(timer.lastAction, '智能关闭已关闭');
    timer.startCountdown(const Duration(minutes: 5));
    expect(timer.lastAction, isNull);
    timer.cancel();
    expect(timer.lastAction, '已取消定时关闭');
    expect(timer.autoSleepEnabled, isFalse);
    expect(timer.active, isFalse);
  });

  testWidgets('智能关闭开启时面板底部固定显示已勾选胶囊，关闭后恢复手动偏好且不影响倒计时', (tester) async {
    final mic = _MicShell();
    PlatformShell.debugOverride(mic);
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final api = _FakeSource();
    final player = PlayerController(api);
    final timer = SleepTimerController(player);
    addTearDown(timer.dispose);
    addTearDown(player.dispose);
    await tester.pumpWidget(
      ChangeNotifierProvider<SleepTimerController>.value(
        value: timer,
        child: const MaterialApp(home: Scaffold(body: SleepTimerSheet())),
      ),
    );
    await tester.pump();

    await tester.tap(find.byType(Switch).last);
    await tester.pumpAndSettle();
    expect(timer.autoSleepEnabled, isTrue);
    final finishCurrent = find.byKey(const ValueKey('sleep-after-current'));
    expect(finishCurrent, findsOneWidget);
    expect(find.text('播完整首歌再停止播放'), findsOneWidget);
    expect(find.text('已取消定时关闭'), findsNothing);
    expect(timer.finishCurrentTrackLocked, isTrue);
    expect(tester.widget<ChoiceChip>(finishCurrent).selected, isTrue);
    expect(tester.widget<ChoiceChip>(finishCurrent).onSelected, isNull);
    await tester.tap(finishCurrent, warnIfMissed: false);
    await tester.pump();
    expect(timer.finishCurrentTrack, isTrue);

    // 关闭智能关闭：恢复手动偏好（默认未勾选），底部胶囊仍始终显示。
    await tester.tap(find.byType(Switch).last);
    await tester.pumpAndSettle();
    expect(timer.autoSleepEnabled, isFalse);
    expect(timer.finishCurrentTrackLocked, isFalse);
    expect(finishCurrent, findsOneWidget);
    expect(tester.widget<ChoiceChip>(finishCurrent).selected, isFalse);

    // 未开启倒计时时勾选只切换布尔值，不安排倒计时/待暂停。
    await tester.ensureVisible(finishCurrent);
    await tester.tap(finishCurrent);
    await tester.pump();
    expect(timer.finishCurrentTrack, isTrue);
    expect(timer.countdownActive, isFalse);
    expect(timer.pendingFinishCurrentTrack, isFalse);
    expect(timer.active, isFalse);
    await tester.tap(finishCurrent);
    await tester.pump();
    expect(timer.finishCurrentTrack, isFalse);

    // 开启倒计时后点击勾选项只切换布尔值，不能取消倒计时。
    await tester.tap(find.byKey(const ValueKey('sleep-minute-20')));
    await tester.pump();
    expect(timer.countdownActive, isTrue);
    expect(timer.countdownTotal, const Duration(minutes: 20));
    await tester.tap(finishCurrent);
    await tester.pump();
    expect(timer.finishCurrentTrack, isTrue);
    expect(timer.countdownActive, isTrue);
    expect(timer.countdownTotal, const Duration(minutes: 20));
    expect(timer.lastAction, isNull);
    expect(find.text('已取消定时关闭'), findsNothing);

    // 关闭倒计时开关才真正取消并更新状态字段（面板不再显示小字提示）。
    await tester.tap(find.byType(Switch).first);
    await tester.pumpAndSettle();
    expect(timer.countdownActive, isFalse);
    expect(timer.lastAction, '已取消定时关闭');
    expect(find.text('已取消定时关闭'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
