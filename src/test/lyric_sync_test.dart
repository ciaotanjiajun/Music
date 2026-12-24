import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio/just_audio.dart' show ProcessingState;
import 'package:provider/provider.dart';

import 'package:music/src/framework/platform/noop_shell.dart';
import 'package:music/src/framework/platform/platform_shell.dart';
import 'package:music/src/framework/source/music_source.dart';
import 'package:music/src/library/lyric_offset.dart';
import 'package:music/src/library/lyric_playback_position.dart';
import 'package:music/src/models/models.dart';
import 'package:music/src/services/app_settings.dart';
import 'package:music/src/state/auth_controller.dart';
import 'package:music/src/state/liked_controller.dart';
import 'package:music/src/state/lyric_controller.dart';
import 'package:music/src/state/player_controller.dart';
import 'package:music/src/state/sleep_timer_controller.dart';
import 'package:music/src/ui/lyric_offset_sheet.dart';
import 'package:music/src/ui/player_page.dart';
import 'package:music/src/utils/lrc_parser.dart';

const _syncSong = Song(
  id: 9527,
  name: '快歌同步测试',
  artists: ['测试歌手'],
  album: '测试专辑',
  coverUrl: '',
  durationMs: 180000,
  sourceId: 'netease',
);

class _SyncSource implements MusicSource {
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
      const SourceLyric(lrc: '[00:00.00]占位');
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

Future<void> _pumpSyncPlayer(
  WidgetTester tester, {
  required _SyncSource api,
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
  await tester.pump(const Duration(milliseconds: 200));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => PlatformShell.debugOverride(NoopShell()));
  tearDown(() => PlatformShell.debugOverride(null));

  group('LyricPlaybackPosition 外推状态机', () {
    test('ready+playing 才有真实锚点时外推，单次最多 400ms', () {
      final p = LyricPlaybackPosition();
      p.onRaw(const Duration(seconds: 10));
      expect(
        p.estimate(
          elapsed: const Duration(milliseconds: 250),
          rate: 1.0,
          duration: const Duration(minutes: 3),
        ),
        const Duration(milliseconds: 10250),
      );
      expect(
        p.estimate(
          elapsed: const Duration(seconds: 2),
          rate: 1.0,
          duration: const Duration(minutes: 3),
        ),
        const Duration(milliseconds: 10400),
      );
    });

    test('缓冲/暂停冻结在最近一次真实 position，不按墙钟外推', () {
      final p = LyricPlaybackPosition();
      p.onRaw(const Duration(seconds: 10));
      expect(
        p.onPlaybackStateChanged(
          wasPlaying: true,
          previousState: ProcessingState.ready,
          playing: true,
          state: ProcessingState.buffering,
        ),
        isFalse,
      );
      expect(
        p.estimate(
            elapsed: const Duration(milliseconds: 400), rate: 1.0),
        const Duration(seconds: 10),
      );
      // 暂停恢复前仍是冻结值。
      expect(
        p.onPlaybackStateChanged(
          wasPlaying: true,
          previousState: ProcessingState.ready,
          playing: false,
          state: ProcessingState.ready,
        ),
        isFalse,
      );
      expect(
        p.estimate(
            elapsed: const Duration(milliseconds: 400), rate: 1.0),
        const Duration(seconds: 10),
      );
    });

    test('恢复播放先清旧锚点，必须等新的真实 position 回调后才外推', () {
      final p = LyricPlaybackPosition();
      p.onRaw(const Duration(seconds: 10));
      p.onPlaybackStateChanged(
        wasPlaying: false,
        previousState: ProcessingState.ready,
        playing: true,
        state: ProcessingState.ready,
      );
      expect(
        p.estimate(
            elapsed: const Duration(milliseconds: 400), rate: 1.0),
        const Duration(seconds: 10),
        reason: '恢复瞬间不能用旧 _pos 立刻外推',
      );
      p.onRaw(const Duration(milliseconds: 10200));
      expect(
        p.estimate(
            elapsed: const Duration(milliseconds: 300), rate: 1.0),
        const Duration(milliseconds: 10500),
      );
    });

    test('seek 立即清旧锚点并显示目标，等真实回调重新锚定', () {
      final p = LyricPlaybackPosition();
      p.onRaw(const Duration(seconds: 10));
      p.onSeek(const Duration(seconds: 30));
      expect(p.hasFreshAnchor, isFalse);
      expect(
        p.estimate(
            elapsed: const Duration(milliseconds: 400), rate: 1.0),
        const Duration(seconds: 30),
      );
      p.onRaw(const Duration(milliseconds: 30100));
      expect(
        p.estimate(
            elapsed: const Duration(milliseconds: 200), rate: 1.0),
        const Duration(milliseconds: 30300),
      );
    });
  });

  group('LRC [offset:±ms]', () {
    test('正值整体提前，负值整体延后（标准 LRC 方向）', () {
      final early = LrcParser.parse(
          '[offset:+500]\n[00:10.00]第一句\n[00:20.00]第二句');
      expect(early[0].time, const Duration(milliseconds: 9500));
      expect(early[1].time, const Duration(milliseconds: 19500));

      final late = LrcParser.parse(
          '[offset:-300]\n[00:10.00]第一句\n[00:20.00]第二句');
      expect(late[0].time, const Duration(milliseconds: 10300));
      expect(late[1].time, const Duration(milliseconds: 20300));
      expect(LrcParser.parseOffsetMs('[offset:+500]'), 500);
      expect(LrcParser.parseOffsetMs('[offset:-300]'), -300);
      expect(LrcParser.parseOffsetMs('[00:10.00]无偏移'), 0);
    });

    test('译文与罗马音跟随同一 offset 时间轴', () {
      final lines = LrcParser.parseLyrics(
        lrc: '[offset:+500]\n[00:10.00]第一句\n[00:20.00]第二句',
        translated: '[00:10.00]译文一\n[00:20.00]译文二',
        romaji: '[00:10.00]romaji1\n[00:20.00]romaji2',
      );
      expect(lines[0].time, const Duration(milliseconds: 9500));
      expect(lines[0].translation, '译文一');
      expect(lines[0].romaji, 'romaji1');
      expect(lines[1].time, const Duration(milliseconds: 19500));
      expect(lines[1].translation, '译文二');
      expect(lines[1].romaji, 'romaji2');
      expect(
          LrcParser.indexAt(lines, const Duration(milliseconds: 9500)), 0);
      expect(
          LrcParser.indexAt(lines, const Duration(milliseconds: 9400)), -1);
    });
  });

  group('YRC 行激活时间', () {
    test('行激活时间取首个有效词起点，不被偏早的 YRC 行起点带偏', () {
      const yrc =
          '[1000,2000](1000,0,0)\n[1000,2000](1600,200,0)你(1800,200,0)好';
      final lines = LrcParser.parseYrc(yrc);
      expect(lines.length, 1);
      expect(lines.first.time, const Duration(milliseconds: 1600));
      expect(lines.first.duration, const Duration(milliseconds: 1400));
      expect(LrcParser.indexAt(lines, const Duration(milliseconds: 1300)), -1,
          reason: '首个词尚未开始，不能提前切到该行');
      expect(LrcParser.indexAt(lines, const Duration(milliseconds: 1600)), 0);
    });

    test('译文/罗马音按原始行起点匹配，并跟随行激活偏移与 LRC offset', () {
      const yrc = '[1000,2000](1600,200,0)你(1800,200,0)好';
      final lines = LrcParser.parseLyrics(
        lrc: '[offset:+500]\n[00:01.00]你好',
        yrc: yrc,
        ytlrc: '[00:01.00]你好译文',
        yromalrc: '[00:01.00]ni hao',
      );
      expect(lines.length, 1);
      expect(lines.first.time, const Duration(milliseconds: 1100));
      expect(lines.first.translation, '你好译文');
      expect(lines.first.romaji, 'ni hao');
      expect(lines.first.words.first.start,
          const Duration(milliseconds: 1100));
      expect(lines.first.words.last.start,
          const Duration(milliseconds: 1300));
    });
  });

  testWidgets('播放页 seek 立即定位，缓冲/恢复/重新锚定期间进度不越跑', (tester) async {
    tester.view.physicalSize = const Size(392, 873);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final api = _SyncSource();
    final player = PlayerController(api)
      ..queue = const [_syncSong]
      ..index = 0;
    final lyric = LyricController(api, player);
    player.debugSetPlaybackState(
      playing: false,
      processingState: ProcessingState.ready,
      notify: false,
    );
    await _pumpSyncPlayer(tester, api: api, player: player, lyric: lyric);
    double sliderMs() =>
        tester.widget<Slider>(find.byType(Slider).first).value;

    // 起播：playing 刚变 true 时没有新真实回调，不外推。
    player.debugSetPlaybackState(
        playing: true, processingState: ProcessingState.ready);
    await tester.pump(const Duration(milliseconds: 120));
    expect(sliderMs(), 0);

    player.debugEmitPosition(const Duration(seconds: 10));
    await tester.pump();
    await tester.pump();
    expect(sliderMs(), closeTo(10000, 20));

    // 缓冲：冻结在最近一次真实位置，后续 raw 仍可更新但不外推。
    player.debugSetPlaybackState(
        playing: true, processingState: ProcessingState.buffering);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(sliderMs(), 10000);

    // 缓冲恢复：等新的真实回调，不拿旧锚点继续跑。
    player.debugSetPlaybackState(
        playing: true, processingState: ProcessingState.ready);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(sliderMs(), 10000);
    player.debugEmitPosition(const Duration(milliseconds: 10200));
    await tester.pump();
    await tester.pump();
    expect(sliderMs(), closeTo(10200, 20));

    // 暂停恢复：冻结在最近一次真实位置，恢复后等新回调再外推。
    player.debugSetPlaybackState(
        playing: false, processingState: ProcessingState.ready);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(sliderMs(), 10200);
    player.debugSetPlaybackState(
        playing: true, processingState: ProcessingState.ready);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(sliderMs(), 10200, reason: '暂停恢复瞬间不能用旧位置提前外推');
    player.debugEmitPosition(const Duration(milliseconds: 10300));
    await tester.pump();
    await tester.pump();
    expect(sliderMs(), closeTo(10300, 20));

    // seek：点击后立即显示目标位置，旧锚点清掉，期间不越跑。
    player.debugEmitSeek(const Duration(seconds: 30));
    await tester.pump();
    await tester.pump();
    expect(sliderMs(), 30000);
    await tester.pump(const Duration(milliseconds: 500));
    expect(sliderMs(), 30000, reason: 'seek 后等真实 position 回调前不能外推');

    player.debugEmitPosition(const Duration(milliseconds: 30500));
    await tester.pump();
    await tester.pump();
    expect(sliderMs(), closeTo(30500, 20));
  });

  testWidgets('歌词偏移面板步进为 0.1s，点击延后增加 100ms', (tester) async {
    final api = _SyncSource();
    final player = PlayerController(api);
    final lyric = LyricController(api, player);
    addTearDown(player.dispose);
    addTearDown(lyric.dispose);
    await tester.pumpWidget(MultiProvider(
      providers: [
        Provider<MusicSource>.value(value: api),
        ChangeNotifierProvider<PlayerController>.value(value: player),
        ChangeNotifierProvider<LyricController>.value(value: lyric),
      ],
      child: MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (ctx) => Center(
              child: ElevatedButton(
                key: const ValueKey('open-offset-sheet'),
                onPressed: () => showLyricOffsetSheet(ctx, lyric),
                child: const Text('打开偏移'),
              ),
            ),
          ),
        ),
      ),
    ));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('open-offset-sheet')));
    await tester.pumpAndSettle();
    expect(find.text('提前 0.1s'), findsOneWidget);
    expect(find.text('延后 0.1s'), findsOneWidget);

    await tester.tap(find.text('延后 0.1s'));
    await tester.pump();
    expect(lyric.offsetMs, 100);
    expect(kLyricOffsetStepMs, 100);
    expect(lyricOffsetDescription(100), '歌词延后 0.1 秒');
    expect(lyricOffsetLabel(100), '+0.1s');
  });
}