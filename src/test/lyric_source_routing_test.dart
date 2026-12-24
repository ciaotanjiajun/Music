import 'dart:async';

import 'package:flutter_test/flutter_test.dart';

import 'package:music/src/framework/platform/noop_shell.dart';
import 'package:music/src/framework/platform/platform_shell.dart';
import 'package:music/src/framework/source/music_source.dart';
import 'package:music/src/models/models.dart';
import 'package:music/src/state/lyric_controller.dart';
import 'package:music/src/state/player_controller.dart';

typedef _LyricHandler = SourceLyric Function(int id, bool withRomaji);

class _RoutingSource implements MusicSource {
  _RoutingSource(this.id, this.result, {this.handler});

  @override
  final String id;

  SourceLyric result;
  _LyricHandler? handler;
  Completer<SourceLyric>? pending;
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
    if (pending != null) return pending!.future;
    final h = handler;
    if (h != null) return Future.value(h(id, withRomaji));
    return Future.value(result);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

Song _song(int id, String sourceId, {String name = '测试歌曲'}) => Song(
      id: id,
      name: name,
      artists: const ['测试歌手'],
      album: '测试专辑',
      coverUrl: '',
      durationMs: 180000,
      sourceId: sourceId,
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() {
    PlatformShell.debugOverride(NoopShell());
  });

  test('QQ音乐/酷狗音乐/哔哩哔哩/YouTube Music 歌曲只请求所属插件，不请求当前 active 网易云',
      () async {
    for (final sourceId in const [
      'qqmusic',
      'kugou',
      'bilibili',
      'ytmusic',
    ]) {
      final netease = _RoutingSource(
        'netease',
        const SourceLyric(lrc: '[00:00.00] 网易云歌词'),
      );
      final plugin = _RoutingSource(
        sourceId,
        SourceLyric(lrc: '[00:00.00] 来自 $sourceId 的歌词'),
      );
      MusicSource resolve(String id) => id == sourceId ? plugin : netease;
      final player = PlayerController(netease, sourceFor: resolve);
      final song = _song(101, sourceId, name: '$sourceId 歌曲');
      player.queue = [song];
      player.index = 0;
      final lyric = LyricController(netease, player, sourceFor: resolve);
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(plugin.calls.map((e) => e.$1).toList(), [song.id]);
      expect(netease.calls, isEmpty, reason: '$sourceId 的请求不能发给网易云');
      expect(lyric.lines.first.text, '来自 $sourceId 的歌词');

      lyric.dispose();
      player.dispose();
    }
  });

  test('网易云歌曲仍走网易云', () async {
    final netease = _RoutingSource(
      'netease',
      const SourceLyric(lrc: '[00:00.00] 网易云歌词'),
    );
    final qq = _RoutingSource(
      'qqmusic',
      const SourceLyric(lrc: '[00:00.00] QQ歌词'),
    );
    MusicSource resolve(String id) => id == 'qqmusic' ? qq : netease;
    final player = PlayerController(netease, sourceFor: resolve);
    final song = _song(202, 'netease');
    player.queue = [song];
    player.index = 0;
    final lyric = LyricController(netease, player, sourceFor: resolve);
    await Future<void>.delayed(const Duration(milliseconds: 20));

    expect(netease.calls.map((e) => e.$1).toList(), [song.id]);
    expect(qq.calls, isEmpty);
    expect(lyric.lines.first.text, '网易云歌词');

    lyric.dispose();
    player.dispose();
  });

  test('sourceId 为空时回退当前音源', () async {
    final api = _RoutingSource(
      'netease',
      const SourceLyric(lrc: '[00:00.00] 回退当前音源'),
    );
    final qq = _RoutingSource(
      'qqmusic',
      const SourceLyric(lrc: '[00:00.00] QQ歌词'),
    );
    MusicSource resolve(String id) => id == 'qqmusic' ? qq : api;
    final player = PlayerController(api, sourceFor: resolve);
    final song = _song(303, '');
    player.queue = [song];
    player.index = 0;
    final lyric = LyricController(api, player, sourceFor: resolve);
    await Future<void>.delayed(const Duration(milliseconds: 20));

    expect(api.calls.map((e) => e.$1).toList(), [song.id]);
    expect(qq.calls, isEmpty);
    expect(lyric.lines.first.text, '回退当前音源');

    lyric.dispose();
    player.dispose();
  });

  test('罗马音补拉走歌曲所属插件', () async {
    final netease = _RoutingSource(
      'netease',
      const SourceLyric(lrc: '[00:00.00] 网易云歌词'),
    );
    const jp = '[00:00.00] こんにちは';
    final qq = _RoutingSource(
      'qqmusic',
      const SourceLyric(lrc: jp),
      handler: (id, withRomaji) => withRomaji
          ? const SourceLyric(
              lrc: jp,
              romaji: '[00:00.00] konnichiwa',
            )
          : const SourceLyric(lrc: jp),
    );
    MusicSource resolve(String id) => id == 'qqmusic' ? qq : netease;
    final player = PlayerController(netease, sourceFor: resolve);
    final song = _song(404, 'qqmusic');
    player.queue = [song];
    player.index = 0;
    final lyric = LyricController(netease, player, sourceFor: resolve);
    await Future<void>.delayed(const Duration(milliseconds: 20));

    expect(lyric.mightHaveRomaji, isTrue);
    lyric.prefetchRomaji();
    await Future<void>.delayed(const Duration(milliseconds: 30));

    expect(qq.calls, [(song.id, false), (song.id, true)]);
    expect(netease.calls, isEmpty);
    expect(lyric.lines.first.romaji, 'konnichiwa');

    lyric.dispose();
    player.dispose();
  });

  test('切歌后旧歌词响应不会覆盖当前歌曲', () async {
    final netease = _RoutingSource(
      'netease',
      const SourceLyric(lrc: '[00:00.00] 网易云歌词'),
    );
    final qq = _RoutingSource(
      'qqmusic',
      const SourceLyric(lrc: '[00:00.00] QQ歌词'),
    );
    final kugou = _RoutingSource(
      'kugou',
      const SourceLyric(lrc: '[00:00.00] 酷狗新歌歌词'),
    );
    qq.pending = Completer<SourceLyric>();
    MusicSource resolve(String id) => switch (id) {
          'qqmusic' => qq,
          'kugou' => kugou,
          _ => netease,
        };
    final player = PlayerController(netease, sourceFor: resolve);
    final songA = _song(501, 'qqmusic', name: '旧歌');
    final songB = _song(502, 'kugou', name: '新歌');
    player.queue = [songA, songB];
    player.index = 0;
    final lyric = LyricController(netease, player, sourceFor: resolve);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(qq.calls, [(songA.id, false)]);
    expect(kugou.calls, isEmpty);

    // 切到酷狗歌曲：酷狗请求立即返回并展示新歌词。
    player.index = 1;
    player.notifyListeners();
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(kugou.calls, [(songB.id, false)]);
    expect(qq.calls, [(songA.id, false)]);
    expect(lyric.songId, songB.id);
    expect(lyric.lines.first.text, '酷狗新歌歌词');

    // 旧歌的 QQ 歌词迟到：必须丢弃，不能覆盖酷狗新歌。
    qq.pending!.complete(
      const SourceLyric(lrc: '[00:00.00] QQ旧歌迟到歌词'),
    );
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(lyric.songId, songB.id);
    expect(lyric.lines.first.text, '酷狗新歌歌词');
    expect(lyric.lines.any((l) => l.text.contains('迟到')), isFalse);
    expect(netease.calls, isEmpty);

    lyric.dispose();
    player.dispose();
  });
}