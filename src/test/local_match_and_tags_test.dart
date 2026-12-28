import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:music/src/framework/source/music_source.dart';
import 'package:music/src/library/library_service.dart';
import 'package:music/src/library/local_match_service.dart';
import 'package:music/src/library/lyric_file.dart';
import 'package:music/src/library/local_tag_writer.dart';
import 'package:music/src/library/local_track.dart';
import 'package:music/src/library/tag_reader.dart';
import 'package:music/src/models/models.dart';
import 'package:music/src/state/lyric_controller.dart';
import 'package:music/src/state/player_controller.dart';
import 'package:music/src/ui/local_match_sheet.dart';

class _MatchSource implements MusicSource {
  _MatchSource({required this.id, required this.displayName});

  @override
  final String id;

  @override
  final String displayName;

  @override
  String get version => '1.0.0';

  @override
  bool get hasSession => false;

  @override
  bool supports(String cap) =>
      cap == 'search' || cap == 'search.tracks' || cap == 'lyric';

  @override
  Future<SourcePage<Song>> searchTracks(String keyword,
          {int limit = 30, int offset = 0}) async =>
      SourcePage(items: [
        Song(
          id: 77,
          name: '测试歌曲',
          artists: const ['测试歌手'],
          album: '在线专辑',
          coverUrl: 'https://example.com/cover.jpg',
          durationMs: 200000,
          sourceId: id,
        ),
      ]);

  @override
  Future<SourceLyric> lyric(int id, {bool withRomaji = false}) async =>
      const SourceLyric(lrc: '[00:01.00]在线匹配歌词');

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

Uint8List _flacBytes() {
  // STREAMINFO：44100 Hz / 2ch / 16bit / 441000 samples = 10s
  final stream = Uint8List(34);
  final v = (44100 << 44) | (1 << 41) | (15 << 36) | 441000;
  for (var i = 0; i < 8; i++) {
    stream[10 + i] = (v >> (8 * (7 - i))) & 0xFF;
  }
  // 旧 Vorbis comment：TITLE=旧标题、ARTIST=旧歌手
  final vendor = utf8.encode('old');
  final comments = ['TITLE=旧标题', 'ARTIST=旧歌手'];
  final vc = BytesBuilder();
  void le(int n) =>
      vc.add([n & 0xFF, (n >> 8) & 0xFF, (n >> 16) & 0xFF, (n >> 24) & 0xFF]);
  le(vendor.length);
  vc.add(vendor);
  le(comments.length);
  for (final c in comments) {
    final b = utf8.encode(c);
    le(b.length);
    vc.add(b);
  }
  final vcBytes = vc.takeBytes();
  final out = BytesBuilder()
    ..add(utf8.encode('fLaC'))
    ..add([0x00, 0x00, 0x00, 34])
    ..add(stream)
    ..add([
      0x84,
      (vcBytes.length >> 16) & 0xFF,
      (vcBytes.length >> 8) & 0xFF,
      vcBytes.length & 0xFF,
    ])
    ..add(vcBytes)
    ..add([9, 8, 7, 6, 5]);
  return out.takeBytes();
}

Uint8List _mp3Bytes() {
  // 一个极简 MP3：任意音频尾字节，没有旧 ID3 标签。
  return Uint8List.fromList([0xFF, 0xFB, 0x90, 0x64, 1, 2, 3, 4, 5]);
}

void main() {
  late Directory temp;

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('music_local_match_test_');
  });

  tearDown(() async {
    try {
      if (await temp.exists()) await temp.delete(recursive: true);
    } catch (_) {}
  });

  group('本地标签写入', () {
    test('FLAC 标签读写往返、时长不变、保留音频尾与备份', () async {
      final file = File('${temp.path}/sample.flac');
      final original = _flacBytes();
      await file.writeAsBytes(original, flush: true);
      final before = await AudioTagReader.read(file.path);
      expect(before.title, '旧标题');
      expect(before.durationMs, 10000);

      final backupDir = Directory('${temp.path}/backups');
      final result = await AudioTagWriter.write(
        file.path,
        const LocalTagEdit(
          title: '新标题',
          artists: ['周杰伦', '方文山'],
          album: '新专辑',
          albumArtist: '周杰伦',
          year: 2026,
          trackNo: 3,
        ),
        backupDir: backupDir.path,
      );
      expect(await File(result.backupPath).readAsBytes(), original);
      final after = await AudioTagReader.read(file.path);
      expect(after.title, '新标题');
      expect(after.artists, ['周杰伦', '方文山']);
      expect(after.album, '新专辑');
      expect(after.albumArtist, '周杰伦');
      expect(after.year, 2026);
      expect(after.trackNo, 3);
      expect(after.durationMs, 10000);
      expect(after.sampleRate, 44100);
      final written = await file.readAsBytes();
      expect(written.sublist(written.length - 5), [9, 8, 7, 6, 5]);
    });

    test('MP3 无旧标签写入 ID3v2 后可读回且不改变尾部音频', () async {
      final file = File('${temp.path}/sample.mp3');
      final original = _mp3Bytes();
      await file.writeAsBytes(original, flush: true);
      await AudioTagWriter.write(
        file.path,
        const LocalTagEdit(
          title: 'MP3 新标题',
          artists: ['歌手甲'],
          album: 'MP3 专辑',
          albumArtist: '歌手甲',
          year: 2025,
          trackNo: 7,
        ),
        backupDir: '${temp.path}/backups',
      );
      final tag = await AudioTagReader.read(file.path);
      expect(tag.title, 'MP3 新标题');
      expect(tag.artists, ['歌手甲']);
      expect(tag.album, 'MP3 专辑');
      expect(tag.albumArtist, '歌手甲');
      expect(tag.year, 2025);
      expect(tag.trackNo, 7);
      final bytes = await file.readAsBytes();
      expect(bytes.sublist(bytes.length - original.length), original);
    });

    test('写入失败不损坏原文件，不可写或格式不支持给出原因', () async {
      final invalidFlac = File('${temp.path}/bad.flac');
      final original = Uint8List.fromList([1, 2, 3, 4, 5]);
      await invalidFlac.writeAsBytes(original, flush: true);
      await expectLater(
        AudioTagWriter.write(
          invalidFlac.path,
          const LocalTagEdit(
            title: 'x',
            artists: [],
            album: '',
            albumArtist: '',
            year: 0,
            trackNo: 0,
          ),
          backupDir: '${temp.path}/backups',
        ),
        throwsA(isA<TagWriteException>()),
      );
      expect(await invalidFlac.readAsBytes(), original);

      final valid = File('${temp.path}/valid.flac');
      final validBytes = _flacBytes();
      await valid.writeAsBytes(validBytes, flush: true);
      // 备份目录指向一个普通文件，制造写入失败。
      final blocker = File('${temp.path}/blocker');
      await blocker.writeAsString('not a dir');
      await expectLater(
        AudioTagWriter.write(
          valid.path,
          const LocalTagEdit(
            title: '不会写入',
            artists: [],
            album: '',
            albumArtist: '',
            year: 0,
            trackNo: 0,
          ),
          backupDir: blocker.path,
        ),
        throwsA(isA<TagWriteException>()),
      );
      expect(await valid.readAsBytes(), validBytes);

      final unsupported = File('${temp.path}/note.txt');
      await unsupported.writeAsString('hello');
      expect(await AudioTagWriter.checkWritable(unsupported.path),
          contains('当前格式暂不支持'));
    });

    test('标签写回后索引合并保持曲目身份与来源、应用封面绑定', () async {
      final cover = File('${temp.path}/cover.jpg');
      await cover.writeAsBytes([1, 2, 3]);
      final prev = LocalTrack(
        path: r'D:\Music\a.flac',
        title: '旧标题',
        artists: const ['旧歌手'],
        sourceId: 'qq',
        coverPath: r'D:\Music\old.jpg',
      );
      final refreshed = LocalTrack(
        path: r'D:\Music\a.flac',
        title: '新标题',
        artists: const ['新歌手'],
        album: '新专辑',
        year: 2026,
        trackNo: 2,
      );
      final merged = LibraryService.mergeRefreshedTrack(
        previous: prev,
        refreshed: refreshed,
        coverBinding: cover.path,
      );
      expect(merged.path, prev.path);
      expect(merged.numericId, prev.numericId);
      expect(merged.title, '新标题');
      expect(merged.sourceId, 'qq');
      expect(merged.coverPath, cover.path);
    });
  });

  group('本地匹配歌词与封面', () {
    test('歌词保存到应用数据并绑定持久化，重启后仍可读回', () async {
      final audio = '${temp.path}/song.mp3';
      final saved = await LocalMatchService.saveLyricFile(
        audio,
        '[00:01.00]匹配歌词',
        lyricsDir: '${temp.path}/appdata/lyrics',
      );
      expect(saved.startsWith('${temp.path}/appdata/lyrics'), isTrue);
      expect(saved.startsWith(temp.path), isTrue);

      // 模拟重启：绑定 JSON 写盘再读回，清空内存歌词缓存后按绑定加载。
      final json = encodeLyricBindings(
          withLyricBinding(<String, String>{}, audio, saved));
      final decoded = decodeLyricBindings(json);
      final bound = lyricPathForBinding(decoded, audio);
      expect(bound, saved);
      final loaded = await LocalMatchService.loadBoundLyric(audio, bound);
      expect(loaded, '[00:01.00]匹配歌词');
    });

    test('封面绑定 JSON 持久化往返', () {
      final cover = '${temp.path}/covers_matched/abc.jpg';
      final raw = LibraryService.encodeCoverBindings({
        r'D:\Music\song.mp3': cover,
      });
      final decoded = LibraryService.decodeCoverBindings(raw);
      expect(decoded[r'd:\music\song.mp3'], cover);
      expect(LibraryService.decodeCoverBindings('bad json'), isEmpty);
    });

    test('应用匹配：歌词与封面各走回调保存，一项失败不影响另一项', () async {
      final source = _MatchSource(id: 'qq', displayName: 'QQ 音乐');
      final track = const LocalTrack(
        path: r'D:\Music\local.mp3',
        title: '测试歌曲',
        artists: ['测试歌手'],
        durationMs: 200000,
      );
      final candidate = Song(
        id: 77,
        name: '测试歌曲',
        artists: const ['测试歌手'],
        album: '在线专辑',
        coverUrl: 'https://example.com/cover.jpg',
        durationMs: 200000,
        sourceId: 'qq',
      );
      String? lyricText;
      List<int>? coverBytes;
      final service = LocalMatchService(timeout: const Duration(seconds: 1));
      final ok = await service.apply(
        track: track,
        source: source,
        candidate: candidate,
        saveLyric: (lrc) async {
          lyricText = lrc;
          return '${temp.path}/matched.lrc';
        },
        saveCover: (bytes, mime) async {
          coverBytes = bytes;
          final f = File('${temp.path}/matched.jpg');
          await f.writeAsBytes(bytes, flush: true);
          return f.path;
        },
        fetchCoverBytes: (url) async => [1, 2, 3, 4],
      );
      expect(ok.lyricSaved, isTrue);
      expect(ok.coverSaved, isTrue);
      expect(lyricText, '[00:01.00]在线匹配歌词');
      expect(coverBytes, [1, 2, 3, 4]);

      final failedCover = await service.apply(
        track: track,
        source: source,
        candidate: candidate,
        saveLyric: (lrc) async => '${temp.path}/matched2.lrc',
        saveCover: (bytes, mime) async => '${temp.path}/never.jpg',
        fetchCoverBytes: (url) async => throw Exception('network'),
      );
      expect(failedCover.lyricSaved, isTrue);
      expect(failedCover.coverSaved, isFalse);
      expect(failedCover.coverError, contains('回退原封面'));
    });

    testWidgets('已有自定义歌词绑定时确认框警告，取消不会覆盖原歌词', (tester) async {
      final source = _MatchSource(id: 'qq', displayName: 'QQ 音乐');
      final oldLrc = File('${temp.path}/old.lrc');
      oldLrc.writeAsStringSync('[00:00.00]旧歌词', flush: true);
      final track = LocalTrack(
        path: '${temp.path}/local.mp3',
        title: '测试歌曲',
        artists: const ['测试歌手'],
        durationMs: 200000,
      );
      final player = PlayerController(source);
      final lyric = LyricController(source, player);
      addTearDown(() {
        lyric.dispose();
        player.dispose();
      });
      await tester.runAsync(
          () => lyric.setLyricFileFor(track.toSong(), oldLrc.path));
      expect(lyric.lyricFileFor(track.toSong()), oldLrc.path);

      await tester.pumpWidget(
        MultiProvider(
          providers: [
            Provider<MusicSource>.value(value: source),
            ChangeNotifierProvider<PlayerController>.value(value: player),
            ChangeNotifierProvider<LyricController>.value(value: lyric),
          ],
          child: MaterialApp(
            home: Scaffold(
              body: LocalMatchSheet(track: track, sources: [source]),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('local-match-source-qq')));
      await tester.pumpAndSettle();
      await tester
          .tap(find.byKey(const ValueKey('local-match-candidate-qq-77')));
      await tester.pumpAndSettle();
      expect(find.textContaining('已有自定义歌词绑定，确认后将被覆盖'), findsOneWidget);
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(lyric.lyricFileFor(track.toSong()), oldLrc.path);
      expect(File(oldLrc.path).readAsStringSync(), '[00:00.00]旧歌词');
      await tester.pumpWidget(const SizedBox());
    });
  });
}
