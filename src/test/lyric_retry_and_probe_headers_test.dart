import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:music/src/framework/platform/noop_shell.dart';
import 'package:music/src/framework/platform/platform_shell.dart';
import 'package:music/src/framework/source/music_source.dart';
import 'package:music/src/framework/source/plugin_music_source.dart';
import 'package:music/src/models/models.dart';
import 'package:music/src/services/app_settings.dart';
import 'package:music/src/state/auth_controller.dart';
import 'package:music/src/state/liked_controller.dart';
import 'package:music/src/state/lyric_controller.dart';
import 'package:music/src/state/player_controller.dart';
import 'package:music/src/state/sleep_timer_controller.dart';
import 'package:music/src/ui/player_page.dart';

class _LyricFakeSource implements MusicSource {
  _LyricFakeSource();

  int lyricCalls = 0;
  Completer<SourceLyric>? retryPending;
  SourceLyric first = const SourceLyric(message: '该视频没有字幕');
  SourceLyric retryResult = const SourceLyric(lrc: '[00:00.00] 重试后的歌词');

  @override
  String get id => 'demo';
  @override
  String get displayName => '演示音源';
  @override
  Set<String> get capabilities => const {'lyric'};
  @override
  bool get hasSession => false;
  @override
  bool supports(String capability) => capability == 'lyric';

  @override
  Future<SourceLyric> lyric(int id, {bool withRomaji = false}) {
    lyricCalls++;
    if (lyricCalls == 1) return Future.value(first);
    if (retryPending != null) return retryPending!.future;
    return Future.value(retryResult);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

void main() {
  setUp(() async {
    PlatformShell.debugOverride(NoopShell());
    await AppSettings.instance.setShowRomaji(false);
  });

  group('歌词重试', () {
    test('空态保留插件 message，重试期间防重复请求，完成后更新歌词', () async {
      final api = _LyricFakeSource();
      final player = PlayerController(api);
      const song = Song(
        id: 42,
        name: '测试歌曲',
        artists: ['测试歌手'],
        album: '测试专辑',
        coverUrl: '',
        durationMs: 180000,
      );
      player.queue = [song];
      player.index = 0;
      final lyric = LyricController(api, player);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(api.lyricCalls, 1);
      expect(lyric.loading, isFalse);
      expect(lyric.emptyHint, '该视频没有字幕');
      expect(lyric.retrying, isFalse);

      api.retryPending = Completer<SourceLyric>();
      final retry = lyric.retryLyric();
      expect(lyric.retrying, isTrue);
      expect(lyric.loading, isTrue);
      // 重试请求进行中再次点击应被忽略。
      unawaited(lyric.retryLyric());
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(api.lyricCalls, 2);

      api.retryPending!.complete(api.retryResult);
      await retry;
      expect(api.lyricCalls, 2);
      expect(lyric.retrying, isFalse);
      expect(lyric.loading, isFalse);
      expect(lyric.lines, isNotEmpty);
      expect(lyric.emptyHint, '暂无歌词，享受旋律吧');

      lyric.dispose();
      player.dispose();
    });

    testWidgets('主播放页空态不显示重试按钮，全屏歌词页保留并点击正常', (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final api = _LyricFakeSource();
      final player = PlayerController(api);
      final lyric = LyricController(api, player);
      final timer = SleepTimerController(player);
      final auth = AuthController(api);
      final liked = LikedController(api);
      const song = Song(
        id: 42,
        name: '测试歌曲',
        artists: ['测试歌手'],
        album: '测试专辑',
        coverUrl: '',
        durationMs: 180000,
      );
      player.queue = [song];
      player.index = 0;
      await tester.pumpWidget(
        MultiProvider(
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
        ),
      );
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('该视频没有字幕'), findsOneWidget);
      expect(find.byKey(const ValueKey('lyric-retry-mobile')), findsNothing);
      expect(find.byKey(const ValueKey('lyric-retry-desktop')), findsNothing);

      // 进入全屏歌词页：空态保留重试按钮，点击后重试中禁用，完成后刷新。
      await tester.tapAt(const Offset(20, 300));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.byKey(const ValueKey('lyric-retry-full')), findsOneWidget);
      expect(find.text('重试歌词'), findsOneWidget);

      api.retryPending = Completer<SourceLyric>();
      await tester.tap(find.byKey(const ValueKey('lyric-retry-full')));
      await tester.pump();
      expect(find.text('重试中…'), findsOneWidget);
      final button = tester
          .widget<TextButton>(find.byKey(const ValueKey('lyric-retry-full')));
      expect(button.onPressed, isNull);

      api.retryPending!.complete(api.retryResult);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(api.lyricCalls, 2);
      expect(find.text('重试后的歌词'), findsOneWidget);
      expect(find.byKey(const ValueKey('lyric-retry-full')), findsNothing);

      await tester.pumpWidget(const SizedBox());
      lyric.dispose();
      timer.dispose();
      auth.dispose();
      liked.dispose();
      player.dispose();
    });

    testWidgets('桌面主播放页空态不显示重试按钮', (tester) async {
      tester.view.physicalSize = const Size(1200, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final api = _LyricFakeSource();
      final player = PlayerController(api);
      final lyric = LyricController(api, player);
      final timer = SleepTimerController(player);
      final auth = AuthController(api);
      final liked = LikedController(api);
      const song = Song(
        id: 43,
        name: '桌面测试歌曲',
        artists: ['测试歌手'],
        album: '测试专辑',
        coverUrl: '',
        durationMs: 180000,
      );
      player.queue = [song];
      player.index = 0;
      await tester.pumpWidget(
        MultiProvider(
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
        ),
      );
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('该视频没有字幕'), findsOneWidget);
      expect(find.byKey(const ValueKey('lyric-retry-desktop')), findsNothing);
      expect(find.byKey(const ValueKey('lyric-retry-mobile')), findsNothing);

      await tester.pumpWidget(const SizedBox());
      lyric.dispose();
      timer.dispose();
      auth.dispose();
      liked.dispose();
      player.dispose();
    });
  });

  group('取流探测 headers 与状态码', () {
    test('透传 Referer/User-Agent/Cookie，无 headers 用默认 UA，区分状态码与超时', () async {
      final prev = HttpOverrides.current;
      HttpOverrides.global = null;
      addTearDown(() => HttpOverrides.global = prev);
      final seen = <Map<String, String>>[];
      Completer<void>? slowGate;
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((req) async {
        seen.add({
          'path': req.uri.path,
          'referer': req.headers.value('referer') ?? '',
          'user-agent': req.headers.value('user-agent') ?? '',
          'cookie': req.headers.value('cookie') ?? '',
          'range': req.headers.value('range') ?? '',
        });
        if (req.uri.path == '/slow') {
          slowGate = Completer<void>();
          await slowGate!.future;
          try {
            req.response.statusCode = 200;
            await req.response.close();
          } catch (_) {}
          return;
        }
        if (req.uri.path == '/forbidden') {
          req.response.statusCode = 403;
        } else if (req.uri.path == '/missing') {
          req.response.statusCode = 404;
        } else {
          req.response.statusCode = 206;
        }
        await req.response.close();
      });
      addTearDown(() async {
        slowGate?.complete();
        await server.close(force: true);
      });
      final base = 'http://127.0.0.1:${server.port}';

      final ok = await probeStreamWithHeaders('$base/ok', headers: const {
        'Referer': 'https://music.163.com/',
        'User-Agent': 'MusicStreamUA/9.0',
        'Cookie': 'MUSIC_U=secret-cookie-value',
        'X-Custom': 'v1',
      });
      expect(ok.ok, isTrue);
      expect(ok.statusCode, 206);
      expect(seen.last['referer'], 'https://music.163.com/');
      expect(seen.last['user-agent'], 'MusicStreamUA/9.0');
      expect(seen.last['cookie'], 'MUSIC_U=secret-cookie-value');
      expect(seen.last['range'], 'bytes=0-1023');

      final defaultUa = await probeStreamWithHeaders('$base/plain');
      expect(defaultUa.ok, isTrue);
      expect(seen.last['user-agent'], contains('Mozilla/5.0'));
      expect(seen.last['range'], 'bytes=0-1023');

      final forbidden = await probeStreamWithHeaders('$base/forbidden');
      expect(forbidden.ok, isFalse);
      expect(forbidden.statusCode, 403);
      expect(forbidden.description, 'HTTP 403');
      final missing = await probeStreamWithHeaders('$base/missing');
      expect(missing.ok, isFalse);
      expect(missing.statusCode, 404);
      expect(missing.description, 'HTTP 404');

      final timedOut = await probeStreamWithHeaders('$base/slow');
      expect(timedOut.ok, isFalse);
      expect(timedOut.statusCode, isNull);
      expect(timedOut.timedOut, isTrue);
      expect(timedOut.description, '请求超时');

      final invalid = await probeStreamWithHeaders('not a url');
      expect(invalid.ok, isFalse);
      expect(invalid.description, '地址无效');
    });
  });
}
