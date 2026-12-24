import 'dart:async';

import 'package:flutter/foundation.dart';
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

  test('QQ音乐/酷狗音乐/哔哩哔哩/YouTube Music 歌曲只请求所属插件，不请求当前 active 网易云', () async {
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

  test('读音歌词补拉走歌曲所属插件', () async {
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

  test('跨音源相同 songId 切换重新加载歌词并重置读音探测状态', () async {
    final netease = _RoutingSource(
      'netease',
      const SourceLyric(lrc: '[00:00.00] 网易云原词'),
      handler: (id, withRomaji) => withRomaji
          ? const SourceLyric(
              lrc: '[00:00.00] 网易云原词',
              romaji: '[00:00.00] netease-reading',
            )
          : const SourceLyric(lrc: '[00:00.00] 网易云原词'),
    );
    final qq = _RoutingSource(
      'qqmusic',
      const SourceLyric(lrc: '[00:00.00] QQ同ID新歌词'),
      handler: (id, withRomaji) => withRomaji
          ? const SourceLyric(
              lrc: '[00:00.00] QQ同ID新歌词',
              romaji: '[00:00.00] qq-reading',
            )
          : const SourceLyric(lrc: '[00:00.00] QQ同ID新歌词'),
    );
    MusicSource resolve(String id) => id == 'qqmusic' ? qq : netease;
    final player = PlayerController(netease, sourceFor: resolve);
    final songA = _song(888, 'netease', name: '网易云同ID歌曲');
    final songB = _song(888, 'qqmusic', name: 'QQ同ID歌曲');
    player.queue = [songA, songB];
    player.index = 0;
    final lyric = LyricController(netease, player, sourceFor: resolve);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(lyric.songSourceId, 'netease');
    expect(lyric.lines.first.text, '网易云原词');

    lyric.prefetchRomaji();
    await Future<void>.delayed(const Duration(milliseconds: 30));
    expect(netease.calls, [(888, false), (888, true)]);
    expect(lyric.lines.first.romaji, 'netease-reading');

    // 切到另一音源但 songId 完全相同：必须触发重新加载并清空上一首歌词。
    qq.pending = Completer<SourceLyric>();
    player.index = 1;
    player.notifyListeners();
    expect(lyric.loading, isTrue);
    expect(lyric.retrying, isFalse);
    expect(lyric.songSourceId, 'qqmusic');
    expect(lyric.songId, 888);
    expect(lyric.lines, isEmpty, reason: '切换 sourceId 必须立即清空旧歌词');
    expect(qq.calls, [(888, false)]);

    qq.pending!.complete(const SourceLyric(lrc: '[00:00.00] QQ同ID新歌词'));
    qq.pending = null;
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(lyric.loading, isFalse);
    expect(lyric.lines.first.text, 'QQ同ID新歌词');
    expect(lyric.lines.first.romaji, isEmpty);

    // 读音缓存按 (sourceId, songId) 记录：同 ID 的新音源仍要重新探测。
    lyric.prefetchRomaji();
    await Future<void>.delayed(const Duration(milliseconds: 30));
    expect(qq.calls, [(888, false), (888, true)]);
    expect(lyric.lines.first.romaji, 'qq-reading');

    lyric.dispose();
    player.dispose();
  });

  test('同 songId 跨音源旧歌词响应迟到不覆盖，重试状态随切换重置', () async {
    final logs = <String>[];
    final oldDebugPrint = debugPrint;
    debugPrint = (String? message, {int? wrapWidth}) {
      if (message != null) logs.add(message);
    };
    addTearDown(() => debugPrint = oldDebugPrint);

    final netease = _RoutingSource(
      'netease',
      const SourceLyric(lrc: ''),
    );
    final qq = _RoutingSource(
      'qqmusic',
      const SourceLyric(lrc: '[00:00.00] QQ同ID新歌词'),
    );
    MusicSource resolve(String id) => id == 'qqmusic' ? qq : netease;
    final player = PlayerController(netease, sourceFor: resolve);
    final songA = _song(999, 'netease', name: '网易云同ID歌曲');
    final songB = _song(999, 'qqmusic', name: 'QQ同ID歌曲');
    player.queue = [songA, songB];
    player.index = 0;
    final lyric = LyricController(netease, player, sourceFor: resolve);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(lyric.songId, 999);
    expect(lyric.songSourceId, 'netease');
    expect(lyric.lines, isEmpty);

    // 网易云这首歌进入「重试歌词」请求中，响应先挂起。
    netease.pending = Completer<SourceLyric>();
    final retryFuture = lyric.retryLyric();
    await Future<void>.delayed(const Duration(milliseconds: 5));
    expect(lyric.loading, isTrue);
    expect(lyric.retrying, isTrue);

    // 切到 QQ 音乐相同 ID：重试/加载状态清零，新歌词立即展示。
    player.index = 1;
    player.notifyListeners();
    expect(lyric.loading, isTrue);
    expect(lyric.retrying, isFalse);
    expect(lyric.songSourceId, 'qqmusic');
    expect(lyric.lines, isEmpty);
    expect(qq.calls, [(999, false)]);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(lyric.loading, isFalse);
    expect(lyric.lines.first.text, 'QQ同ID新歌词');

    // 旧音源同 ID 的迟到响应必须按 (sourceId, songId) 身份丢弃。
    netease.pending!.complete(const SourceLyric(lrc: '[00:00.00] 网易云迟到歌词'));
    await retryFuture;
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(lyric.songId, 999);
    expect(lyric.songSourceId, 'qqmusic');
    expect(lyric.lines.first.text, 'QQ同ID新歌词');
    expect(lyric.lines.any((l) => l.text.contains('迟到')), isFalse);

    final requestLogs = logs.where((l) => l.contains('歌词请求')).toList();
    expect(requestLogs, isNotEmpty);
    for (final line in requestLogs) {
      expect(line, contains('songId='));
      expect(line, contains('sourceId='));
    }
    final stale = logs.where((l) => l.contains('丢弃过期歌词响应')).toList();
    expect(stale, isNotEmpty);
    expect(stale.last, contains('songId=999'));
    expect(stale.last, contains('sourceId=netease'));

    lyric.dispose();
    player.dispose();
  });
}
