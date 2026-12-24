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

typedef _Handler = SourceLyric Function(int id, bool withRomaji);

class _ReadingSource implements MusicSource {
  _ReadingSource(this.id, {this.handler});

  @override
  final String id;

  final _Handler? handler;
  final List<(int, bool)> calls = [];

  @override
  String get displayName => id;
  @override
  String get version => '1.0.0';
  @override
  Set<String> get capabilities => const {'lyric'};
  @override
  bool get hasSession => false;
  @override
  bool supports(String capability) => capability == 'lyric';

  @override
  Future<SourceLyric> lyric(int id, {bool withRomaji = false}) {
    calls.add((id, withRomaji));
    final h = handler;
    if (h != null) return Future.value(h(id, withRomaji));
    return Future.value(const SourceLyric(lrc: '[00:00.00] 原歌词'));
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

const _cantonese = '[00:00.00] 原諒我這一生不羈放縱愛自由\n[00:04.00] 也會怕有一天會跌倒';
const _cantoneseReading =
    '[00:00.00] jyun4 leung5 ngo5 ze2 jat1 saang1 bat1 gei1 fong3 zung3 oi3 zi6 jau4\n'
    '[00:04.00] jaa5 wui5 paa3 jau5 jat1 tin1 wui5 dit3 dou2';
const _japanese = '[00:00.00] こんにちは\n[00:04.00] さようなら';
const _japaneseReading = '[00:00.00] konnichiwa\n[00:04.00] sayounara';

Song _song(int id, String sourceId) => Song(
      id: id,
      name: '测试歌曲',
      artists: const ['测试歌手'],
      album: '测试专辑',
      coverUrl: '',
      durationMs: 180000,
      sourceId: sourceId,
    );

Future<void> _wait([int ms = 30]) =>
    Future<void>.delayed(Duration(milliseconds: ms));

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

  test('日语歌词开启读音设置后首屏完成后自动补拉', () async {
    await AppSettings.instance.setShowRomaji(true);
    final netease = _ReadingSource(
      'netease',
      handler: (id, withRomaji) => SourceLyric(
        lrc: _japanese,
        romaji: withRomaji ? _japaneseReading : '',
      ),
    );
    final player = PlayerController(netease);
    final song = _song(701, 'netease');
    player.queue = [song];
    player.index = 0;
    final lyric = LyricController(netease, player);
    await _wait();

    expect(netease.calls, [(song.id, false), (song.id, true)]);
    expect(lyric.lines.first.text, 'こんにちは');
    expect(lyric.lines.first.romaji, 'konnichiwa');

    lyric.dispose();
    player.dispose();
  });

  test('粤语等非假名歌词只要插件返回读音行即可探测并展示', () async {
    final netease = _ReadingSource(
      'netease',
      handler: (id, withRomaji) => SourceLyric(
        lrc: _cantonese,
        romaji: withRomaji ? _cantoneseReading : '',
      ),
    );
    final player = PlayerController(netease);
    final song = _song(702, 'netease');
    player.queue = [song];
    player.index = 0;
    final lyric = LyricController(netease, player);
    await _wait();
    expect(netease.calls, [(song.id, false)]);

    lyric.prefetchRomaji();
    await _wait();

    expect(netease.calls, [(song.id, false), (song.id, true)]);
    expect(lyric.lines.first.text, '原諒我這一生不羈放縱愛自由');
    expect(lyric.lines.first.romaji, contains('jyun4'));
    expect(lyric.lines.any((l) => l.romaji.isNotEmpty), isTrue);

    lyric.dispose();
    player.dispose();
  });

  test('设置页打开读音开关时非假名歌曲立即补拉读音', () async {
    final netease = _ReadingSource(
      'netease',
      handler: (id, withRomaji) => SourceLyric(
        lrc: _cantonese,
        romaji: withRomaji ? _cantoneseReading : '',
      ),
    );
    final player = PlayerController(netease);
    final song = _song(703, 'netease');
    player.queue = [song];
    player.index = 0;
    final lyric = LyricController(netease, player);
    await _wait();
    expect(netease.calls, [(song.id, false)]);

    await AppSettings.instance.setShowRomaji(true);
    await _wait();

    expect(netease.calls, [(song.id, false), (song.id, true)]);
    expect(lyric.lines.first.romaji, contains('jyun4'));

    lyric.dispose();
    player.dispose();
  });

  test('非假名歌词无读音行时标记已探测，不反复请求', () async {
    final netease = _ReadingSource(
      'netease',
      handler: (id, withRomaji) => SourceLyric(
        lrc: _cantonese,
        romaji: withRomaji ? '[00:00.00]   ' : '',
      ),
    );
    final player = PlayerController(netease);
    final song = _song(704, 'netease');
    player.queue = [song];
    player.index = 0;
    final lyric = LyricController(netease, player);
    await _wait();

    lyric.prefetchRomaji();
    await _wait();
    expect(netease.calls, [(song.id, false), (song.id, true)]);
    expect(lyric.lines.any((l) => l.romaji.isNotEmpty), isFalse);

    lyric.prefetchRomaji();
    await _wait();
    expect(netease.calls, [(song.id, false), (song.id, true)]);

    lyric.dispose();
    player.dispose();
  });

  test('withRomaji 返回的 yromalrc 也能解析出非空读音行', () async {
    final netease = _ReadingSource(
      'netease',
      handler: (id, withRomaji) => SourceLyric(
        lrc: '[0,4000]你好',
        yrc: withRomaji ? '[0,4000]你好' : '',
        yromalrc: withRomaji ? '[00:00.00] nei5 hou2' : '',
      ),
    );
    final player = PlayerController(netease);
    final song = _song(705, 'netease');
    player.queue = [song];
    player.index = 0;
    final lyric = LyricController(netease, player);
    await _wait();
    expect(netease.calls, [(song.id, false)]);

    lyric.prefetchRomaji();
    await _wait();

    expect(netease.calls, [(song.id, false), (song.id, true)]);
    expect(lyric.lines.first.romaji, 'nei5 hou2');

    lyric.dispose();
    player.dispose();
  });

  test('读音请求按 sourceId 路由，不发给 active 音源', () async {
    await AppSettings.instance.setShowRomaji(true);
    const lrc = '[00:00.00] 来自 QQ 的歌词';
    final netease = _ReadingSource(
      'netease',
      handler: (id, withRomaji) =>
          const SourceLyric(lrc: lrc, romaji: '[00:00.00] wrong'),
    );
    final qq = _ReadingSource(
      'qqmusic',
      handler: (id, withRomaji) => SourceLyric(
        lrc: lrc,
        romaji: withRomaji ? '[00:00.00] from qq' : '',
      ),
    );
    MusicSource resolve(String id) => id == 'qqmusic' ? qq : netease;
    final player = PlayerController(netease, sourceFor: resolve);
    final song = _song(706, 'qqmusic');
    player.queue = [song];
    player.index = 0;
    final lyric = LyricController(netease, player, sourceFor: resolve);
    await _wait();

    expect(qq.calls, [(song.id, false), (song.id, true)]);
    expect(netease.calls, isEmpty);
    expect(lyric.lines.first.romaji, 'from qq');

    lyric.dispose();
    player.dispose();
  });

  test('读音请求找不到对应来源时跳过，不回退 active', () async {
    await AppSettings.instance.setShowRomaji(true);
    const lrc = '[00:00.00] 主歌词';
    final netease = _ReadingSource(
      'netease',
      handler: (id, withRomaji) =>
          const SourceLyric(lrc: lrc, romaji: '[00:00.00] active fallback'),
    );
    MusicSource resolve(String id) => netease;
    final player = PlayerController(netease, sourceFor: resolve);
    final song = _song(707, 'ghost');
    player.queue = [song];
    player.index = 0;
    final lyric = LyricController(netease, player, sourceFor: resolve);
    await _wait();

    expect(lyric.lines.first.text, '主歌词');
    expect(netease.calls, [(song.id, false)]);
    expect(lyric.lines.any((l) => l.romaji.isNotEmpty), isFalse);

    lyric.dispose();
    player.dispose();
  });

  testWidgets('进入全屏歌词页触发一次读音探测，返回非空后显示「音」按钮', (tester) async {
    tester.view.physicalSize = const Size(392, 873);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final api = _ReadingSource(
      'netease',
      handler: (id, withRomaji) => SourceLyric(
        lrc: _cantonese,
        romaji: withRomaji ? _cantoneseReading : '',
      ),
    );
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

    final song = _song(708, 'netease');
    player.queue = [song];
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
    expect(api.calls, [(song.id, false)]);

    await tester.tapAt(const Offset(20, 300));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));

    expect(api.calls, [(song.id, false), (song.id, true)]);
    expect(find.byKey(const ValueKey('lyrics-yinyi-toggle-romaji')),
        findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('lyrics-yinyi-toggle-romaji')));
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.textContaining('jyun4'), findsOneWidget);

    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('读音返回为空时不显示空「音」按钮且不重复探测', (tester) async {
    tester.view.physicalSize = const Size(392, 873);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final api = _ReadingSource(
      'netease',
      handler: (id, withRomaji) => const SourceLyric(lrc: _cantonese),
    );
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

    final song = _song(709, 'netease');
    player.queue = [song];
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

    await tester.tapAt(const Offset(20, 300));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));

    expect(api.calls, [(song.id, false), (song.id, true)]);
    expect(
        find.byKey(const ValueKey('lyrics-yinyi-toggle-romaji')), findsNothing);
    expect(find.text('音'), findsNothing);

    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
  });
}
