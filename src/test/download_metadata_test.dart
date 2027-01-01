// 下载旁挂元数据测试：封面/歌词/译文/罗马音/元数据 JSON 落盘，失败不抛异常。

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:music/src/framework/source/music_source.dart';
import 'package:music/src/library/download_metadata.dart';
import 'package:music/src/library/local_lyrics.dart';
import 'package:music/src/models/models.dart';
import 'package:music/src/services/rust_core.dart';

class _MetaSource implements MusicSource {
  _MetaSource({this.failLyric = false});

  final bool failLyric;

  @override
  Future<SourceLyric> lyric(int id, {bool withRomaji = false}) async {
    if (failLyric) throw Exception('offline');
    return const SourceLyric(
      lrc: '[00:00.00]原文一行\n[00:03.00]原文二行',
      translated: '[00:00.00]译文一行',
      romaji: '[00:00.00]romaji line',
    );
  }

  @override
  Future<List<Song>> songsDetail(List<int> ids) async => const [];

  @override
  @override
  bool supports(String capability) => true;

  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  setUpAll(RustCore.ensureCoreAvailable);
  late Directory tmp;
  late HttpServer server;
  late String base;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('music_meta_test_');
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    base = 'http://127.0.0.1:${server.port}';
    server.listen((req) async {
      if (req.uri.path == '/cover.png') {
        req.response.headers.contentType = ContentType('image', 'png');
        final png = <int>[0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
          ..addAll(List<int>.filled(88, 7));
        req.response.add(png);
      } else if (req.uri.path == '/not-image.jpg') {
        req.response.headers.contentType = ContentType.text;
        req.response.write('nope');
      } else {
        req.response.statusCode = 404;
      }
      await req.response.close();
    });
  });

  tearDown(() async {
    await server.close(force: true);
    if (await tmp.exists()) await tmp.delete(recursive: true);
  });

  test('下载元数据：封面 + 原文/译文/罗马音 + music.json 全部落盘', () async {
    final audio = File('${tmp.path}${Platform.pathSeparator}三无marblue - 敢归云间宿.flac');
    await audio.writeAsBytes([1, 2, 3, 4]);
    final song = Song(
      id: 42,
      name: '敢归云间宿',
      artists: const ['三无marblue'],
      album: '专辑甲',
      coverUrl: '$base/cover.png',
      durationMs: 255000,
    );
    final out = await const DownloadMetadataWriter(
      timeout: Duration(seconds: 5),
    ).write(audioPath: audio.path, song: song, api: _MetaSource());
    expect(out.anySaved, isTrue);
    expect(out.coverSaved, isTrue);
    expect(out.lyricSaved, isTrue);
    expect(out.translationSaved, isTrue);
    expect(out.romajiSaved, isTrue);
    expect(out.metaSaved, isTrue);

    final stem = audio.path.substring(0, audio.path.length - '.flac'.length);
    expect(File('$stem.png').existsSync(), isTrue);
    expect(File('$stem.lrc').readAsStringSync(), contains('原文一行'));
    expect(File('$stem.t.lrc').readAsStringSync(), contains('译文一行'));
    expect(File('$stem.r.lrc').readAsStringSync(), contains('romaji line'));
    final meta = jsonDecode(File('$stem.music.json').readAsStringSync())
        as Map<String, dynamic>;
    expect(meta['title'], '敢归云间宿');
    expect(meta['artists'], ['三无marblue']);
    expect(meta['album'], '专辑甲');
    expect(await LocalLyrics.loadTranslation(audio.path), contains('译文一行'));
    expect(await LocalLyrics.loadRomaji(audio.path), contains('romaji line'));
  });

  test('封面请求失败或非图片时不影响歌词与元数据落盘', () async {
    final audio = File('${tmp.path}${Platform.pathSeparator}A - B.mp3');
    await audio.writeAsBytes([1, 2, 3, 4]);
    final song = Song(
      id: 7,
      name: 'B',
      artists: const ['A'],
      album: '',
      coverUrl: '$base/not-image.jpg',
      durationMs: 1000,
    );
    final out = await const DownloadMetadataWriter(
      timeout: Duration(seconds: 5),
    ).write(audioPath: audio.path, song: song, api: _MetaSource());
    expect(out.coverSaved, isFalse);
    expect(out.lyricSaved, isTrue);
    expect(out.metaSaved, isTrue);
    final stem = audio.path.substring(0, audio.path.length - '.mp3'.length);
    expect(File('$stem.png').existsSync(), isFalse);
    expect(File('$stem.jpg').existsSync(), isFalse);
  });

  test('歌词接口失败时不抛异常，封面与元数据仍成功', () async {
    final audio = File('${tmp.path}${Platform.pathSeparator}C - D.flac');
    await audio.writeAsBytes([1, 2, 3, 4]);
    final song = Song(
      id: 9,
      name: 'D',
      artists: const ['C'],
      album: '专辑乙',
      coverUrl: '$base/cover.png',
      durationMs: 1000,
    );
    final out = await const DownloadMetadataWriter(
      timeout: Duration(seconds: 5),
    ).write(
      audioPath: audio.path,
      song: song,
      api: _MetaSource(failLyric: true),
    );
    expect(out.lyricSaved, isFalse);
    expect(out.coverSaved, isTrue);
    expect(out.metaSaved, isTrue);
  });

  test('已有同名封面与歌词时不重复抓取、不覆盖', () async {
    final audio = File('${tmp.path}${Platform.pathSeparator}E - F.flac');
    await audio.writeAsBytes([1, 2, 3, 4]);
    final stem = audio.path.substring(0, audio.path.length - '.flac'.length);
    await File('$stem.jpg').writeAsBytes(List<int>.filled(40, 9));
    await File('$stem.lrc').writeAsString('[00:00.00]手改歌词');
    final song = Song(
      id: 11,
      name: 'F',
      artists: const ['E'],
      album: '专辑丙',
      coverUrl: '$base/cover.png',
      durationMs: 1000,
    );
    final out = await const DownloadMetadataWriter(
      timeout: Duration(seconds: 5),
    ).write(audioPath: audio.path, song: song, api: _MetaSource());
    expect(out.coverSaved, isFalse);
    expect(out.lyricSaved, isFalse);
    expect(File('$stem.lrc').readAsStringSync(), '[00:00.00]手改歌词');
    expect(File('$stem.png').existsSync(), isFalse);
  });
}