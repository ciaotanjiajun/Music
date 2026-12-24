// 续132 回归：歌词空态原因透传（lyric.get message）、MV 请求头透传
// （mv.detail headers + 桌面回环转发）、封面为空回退动态品牌音符。
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:music/src/framework/plugin/plugin_process.dart';
import 'package:music/src/framework/source/music_source.dart';
import 'package:music/src/framework/source/plugin_music_source.dart';
import 'package:music/src/models/models.dart';
import 'package:music/src/services/mv_header_relay.dart';
import 'package:music/src/state/lyric_controller.dart';
import 'package:music/src/ui/brand_mark.dart';
import 'package:music/src/ui/playlist_detail_page.dart';
import 'package:music/src/ui/source_image.dart';

class _FakePluginProcess implements PluginProcessHandle {
  _FakePluginProcess(this.onCall);

  final Future<Object?> Function(String method, Map<String, Object?>? params)
      onCall;

  @override
  Future<Object?> call(
    String method, [
    Map<String, Object?>? params,
    Duration timeout = const Duration(seconds: 30),
  ]) =>
      onCall(method, params);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

PluginMusicSource _source(Future<Object?> Function(String, Map?) onCall) =>
    PluginMusicSource(
      manifestId: 'demo-video',
      displayName: '演示视频源',
      version: '1.0.0',
      capabilities: const {'mv'},
      process: _FakePluginProcess(onCall),
    );

class _DetailFakeSource implements MusicSource {
  _DetailFakeSource(this.playlist, this.tracks);

  final Playlist playlist;
  final List<Song> tracks;

  @override
  String get id => 'demo';

  @override
  String get displayName => '演示插件';

  @override
  Set<String> get capabilities => const {};

  @override
  bool get hasSession => false;

  @override
  bool supports(String capability) => false;

  @override
  Future<SourcePlaylistDetail> playlistDetail(int id) async =>
      SourcePlaylistDetail(info: playlist, tracks: tracks);

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

void main() {
  group('歌词原因透传', () {
    test('SourceLyric 增加 message 字段，默认空串', () {
      const plain = SourceLyric(lrc: '[00:01.00] hi');
      expect(plain.message, '');
      const withReason = SourceLyric(message: '该视频没有字幕');
      expect(withReason.message, '该视频没有字幕');
      expect(withReason.isEmpty, isTrue);
    });

    test('PluginMusicSource.lyric 透传插件 lyric.get 的 message', () async {
      final calls = <String>[];
      final source = _source((method, params) async {
        calls.add(method);
        if (method == 'lyric.get') {
          expect(params?['id'], 42);
          expect(params?['withRomaji'], false);
          return {
            'lrc': '',
            'translated': '',
            'romaji': '',
            'message': '字幕需要登录后查看',
          };
        }
        return null;
      });
      final lyric = await source.lyric(42);
      expect(calls, ['lyric.get']);
      expect(lyric.isEmpty, isTrue);
      expect(lyric.message, '字幕需要登录后查看');
    });

    test('空歌词时图标区优先显示插件原因，缺省回退通用文案', () {
      expect(
        LyricController.emptyHintFor(message: '该视频没有字幕'),
        '该视频没有字幕',
      );
      expect(
        LyricController.emptyHintFor(error: '歌词加载失败', message: '该视频没有字幕'),
        '歌词加载失败',
      );
      expect(LyricController.emptyHintFor(message: '   '), '暂无歌词，享受旋律吧');
      expect(LyricController.emptyHintFor(), '暂无歌词，享受旋律吧');
    });
  });

  group('MV 请求头', () {
    test('SourceMv.fromJson 解析 headers，缺省/非法值为空表', () {
      final mv = SourceMv.fromJson({
        'id': 9,
        'url': 'https://cdn.example/v.mp4',
        'headers': {
          'Referer': 'https://www.bilibili.com/video/BV1',
          'User-Agent': 'UA/1.0',
          'X-Empty': null,
          'X-Num': 3,
        },
      });
      expect(mv.headers['Referer'], 'https://www.bilibili.com/video/BV1');
      expect(mv.headers['User-Agent'], 'UA/1.0');
      expect(mv.headers.containsKey('X-Empty'), isFalse);
      expect(mv.headers['X-Num'], '3');
      expect(SourceMv.fromJson(const {}).headers, isEmpty);
      expect(SourceMv.fromJson(const {'headers': 'oops'}).headers, isEmpty);
    });

    test('PluginMusicSource.mvDetail 透传 headers', () async {
      final source = _source((method, params) async {
        if (method == 'mv.detail') {
          expect(params?['id'], 7);
          return {
            'id': 7,
            'name': '测试 MV',
            'url': 'https://cdn.example/v.mp4',
            'headers': {
              'Referer': 'https://www.bilibili.com/video/BV7',
              'User-Agent': 'UA/2.0',
            },
          };
        }
        return null;
      });
      final mv = await source.mvDetail(7);
      expect(mv.headers['Referer'], 'https://www.bilibili.com/video/BV7');
      expect(mv.headers['User-Agent'], 'UA/2.0');
    });

    test('MvHeaderRelay 为上游请求补插件 headers，并透传 Range / 拒绝无效 token', () async {
      // flutter_test 默认把所有 HttpClient 请求拦成 400；本用例要连本机回环
      // 转发口，临时恢复真实 HttpClient。
      final prevOverrides = HttpOverrides.current;
      HttpOverrides.global = null;
      addTearDown(() => HttpOverrides.global = prevOverrides);
      final body = List<int>.generate(2048, (i) => i % 251);
      final upstream = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      upstream.listen((req) async {
        final res = req.response;
        if (req.headers.value('referer') !=
                'https://www.bilibili.com/video/BV1' ||
            req.headers.value('user-agent') != 'AppUA/1.0') {
          res.statusCode = HttpStatus.forbidden;
          await res.close();
          return;
        }
        res.headers.set('content-type', 'video/mp4');
        if (req.headers.value('range') == 'bytes=100-199') {
          res.statusCode = HttpStatus.partialContent;
          res.headers.set('content-range', 'bytes 100-199/${body.length}');
          res.headers.set('content-length', '100');
          res.add(body.sublist(100, 200));
        } else {
          res.statusCode = HttpStatus.ok;
          res.headers.set('content-length', '${body.length}');
          res.add(body);
        }
        await res.close();
      });
      final relay = MvHeaderRelay.instance;
      await relay.close();
      addTearDown(() async {
        await relay.close();
        await upstream.close(force: true);
      });

      final local = await relay.wrap(
        'http://127.0.0.1:${upstream.port}/v.mp4',
        const {
          'Referer': 'https://www.bilibili.com/video/BV1',
          'User-Agent': 'AppUA/1.0',
        },
      );
      expect(local, isNotNull);
      expect(local!, startsWith('http://127.0.0.1:${relay.port}/mv/'));

      final client = HttpClient();
      addTearDown(() => client.close(force: true));

      // 完整拉取：代理补上 Referer/UA，上游才放行。
      final resp = await (await client.getUrl(Uri.parse(local))).close();
      expect(resp.statusCode, 200);
      expect(resp.headers.value('content-type'), 'video/mp4');
      final full = await resp.fold<List<int>>(<int>[], (a, b) => a..addAll(b));
      expect(full, body);

      // Range 透传：拖动进度条的 206 局部请求。
      final rangeReq = await client.getUrl(Uri.parse(local));
      rangeReq.headers.set(HttpHeaders.rangeHeader, 'bytes=100-199');
      final part = await rangeReq.close();
      expect(part.statusCode, 206);
      expect(part.headers.value('content-range'), 'bytes 100-199/2048');
      final partBytes =
          await part.fold<List<int>>(<int>[], (a, b) => a..addAll(b));
      expect(partBytes, body.sublist(100, 200));

      // 直接访问上游（不带头）会被拒，证明放行靠的是代理补的头。
      final raw = await (await client
              .getUrl(Uri.parse('http://127.0.0.1:${upstream.port}/v.mp4')))
          .close();
      await raw.drain<void>();
      expect(raw.statusCode, 403);

      // 未登记的 token 一律 404。
      final bad = await (await client
              .getUrl(Uri.parse('http://127.0.0.1:${relay.port}/mv/nope.mp4')))
          .close();
      await bad.drain<void>();
      expect(bad.statusCode, 404);
    });
  });

  group('空封面回退动态品牌音符', () {
    Finder appIconImage() => find.byWidgetPredicate(
          (w) =>
              w is Image &&
              w.image is AssetImage &&
              (w.image as AssetImage).assetName == 'assets/app_icon.png',
        );

    testWidgets('sourceImage 在封面为空时显示 BrandMark 而非静态 app_icon.png',
        (tester) async {
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: Center(child: sourceImage('', width: 110, height: 110)),
        ),
      ));
      expect(find.byType(BrandMark), findsOneWidget);
      expect(appIconImage(), findsNothing);
      expect(find.byIcon(Icons.album), findsNothing);
    });

    testWidgets('带 errorBuilder 的调用点（如头像）仍由 errorBuilder 接管空封面',
        (tester) async {
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: sourceImage(
            '',
            width: 44,
            height: 44,
            errorBuilder: (_, __, ___) => const Icon(Icons.person),
          ),
        ),
      ));
      expect(find.byIcon(Icons.person), findsOneWidget);
      expect(find.byType(BrandMark), findsNothing);
      expect(appIconImage(), findsNothing);
    });

    testWidgets('歌单详情页封面为空（音乐榜）时显示动态品牌音符而非 Icons.album',
        (tester) async {
      const playlist = Playlist(
        id: 1,
        name: '音乐榜',
        coverUrl: '',
        trackCount: 0,
        creatorName: '',
        subscribed: false,
      );
      final source = _DetailFakeSource(playlist, const []);
      await tester.pumpWidget(Provider<MusicSource>.value(
        value: source,
        child: const MaterialApp(home: PlaylistDetailPage(playlist: playlist)),
      ));
      await tester.pumpAndSettle();
      expect(find.byType(BrandMark), findsWidgets);
      expect(appIconImage(), findsNothing);
      expect(find.byIcon(Icons.album), findsNothing);
      expect(tester.takeException(), isNull);
    });
  });
}
