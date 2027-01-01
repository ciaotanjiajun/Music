/// 本地曲库内核自检（纯 Dart，可长期反复跑）。
///
/// 用法（工作目录 `src\`）：
///   ```text
///   dart run tool/verify_library.dart
///   ```
///
/// 覆盖：
/// 1. 标签解析：WAV / FLAC / MP3(ID3v2.3) / M4A / OGG 五容器，样本由本脚本
///    以字节级合成，不依赖任何外部素材；
/// 2. 索引往返：写入 → 读回 → 逐字段比对；
/// 3. 稳定 id：同一路径两次哈希一致、不同路径不撞。
///
/// 任何一项不通过，退出码非 0，可直接接进 CI。
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:music/src/library/library_index.dart';
import 'package:music/src/library/local_lyrics.dart';
import 'package:music/src/library/local_track.dart';
import 'package:music/src/library/tag_reader.dart';
import 'package:music/src/services/rust_core.dart';

int _fail = 0;

void check(String name, bool ok, [String extra = '']) {
  if (ok) {
    stdout.writeln('PASS  $name${extra.isEmpty ? '' : '  ($extra)'}');
  } else {
    _fail++;
    stdout.writeln('FAIL  $name${extra.isEmpty ? '' : '  ($extra)'}');
  }
}

void checkEq(String name, Object? got, Object? want) =>
    check(name, '$got' == '$want', 'got=$got want=$want');

Future<void> main(List<String> argv) async {
  RustCore.ensureCoreAvailable();
  AudioTagReader.verbose = Platform.environment['LIB_VERBOSE'] == '1';

  // 真实目录诊断：dart run tool/verify_library.dart --scan <目录>
  final at = argv.indexOf('--scan');
  if (at >= 0 && at + 1 < argv.length) {
    await _scanReal(argv[at + 1]);
    return;
  }

  // 生成端到端样本：dart run tool/verify_library.dart --emit <目录>
  // 产出一个「文件名与标签故意不一致」的可播放 WAV（含内嵌封面），用来验证
  // 双击打开 / 曲库 / 播放页 / 媒体卡读的是标签而不是文件名。
  final emitAt = argv.indexOf('--emit');
  if (emitAt >= 0 && emitAt + 1 < argv.length) {
    _emitSamples(argv[emitAt + 1]);
    return;
  }

  // 生成一套演示曲库：3 张专辑 / 2 位艺术家 / 8 首歌，用来验证「专辑页 / 艺术家页」
  final setAt = argv.indexOf('--emit-set');
  if (setAt >= 0 && setAt + 1 < argv.length) {
    _emitSet(argv[setAt + 1]);
    return;
  }

  final tmp = Directory.systemTemp.createTempSync('music_lib_verify_');
  try {
    await _checkTags(tmp);
    await _checkIndex(tmp);
    _checkHash();
  } finally {
    try {
      tmp.deleteSync(recursive: true);
    } catch (_) {}
  }
  stdout.writeln(_fail == 0 ? '\nALL DONE' : '\n$_fail CHECK(S) FAILED');
  exit(_fail == 0 ? 0 : 1);
}

// ============================================================ 真实目录诊断

/// 对着真实音乐目录跑一遍解析，打印统计与样本。
///
/// 用途：拿到「某台机器上到底有多少文件读不出标签 / 读不出时长」的事实，
/// 而不是靠推测。只读，不写索引、不动文件。
Future<void> _scanReal(String root) async {
  final dir = Directory(root);
  if (!dir.existsSync()) {
    stdout.writeln('目录不存在：$root');
    exit(2);
  }
  final sw = Stopwatch()..start();
  final files = <File>[];
  await for (final e in dir.list(recursive: true, followLinks: false)) {
    if (e is File && AudioTagReader.extensions.contains(_extOf(e.path))) {
      files.add(e);
    }
  }
  stdout.writeln('扫描目录：$root');
  stdout.writeln('音频文件：${files.length} 个');

  var withTitle = 0, withAlbum = 0, withCover = 0, zeroDuration = 0, empty = 0;
  var shown = 0;
  for (final f in files) {
    final t = await AudioTagReader.read(f.path);
    if (t.hasAnyText) {
      withTitle++;
    } else {
      empty++;
    }
    if (t.album.isNotEmpty) withAlbum++;
    if ((t.cover?.length ?? 0) > 0) withCover++;
    if (t.durationMs <= 0) zeroDuration++;
    if (shown < 12) {
      shown++;
      stdout.writeln('  - ${f.uri.pathSegments.last} | '
          'title=${t.title} | artist=${t.artists.join('/')} | '
          'album=${t.album} | ${t.durationMs}ms | ${t.bitrate}bps | '
          'cover=${t.cover?.length ?? 0}B');
    }
  }
  sw.stop();
  stdout.writeln('有文本标签：$withTitle，无标签：$empty');
  stdout.writeln('有专辑：$withAlbum，有封面：$withCover，时长未知：$zeroDuration');
  stdout.writeln('耗时：${sw.elapsedMilliseconds} ms');
}

String _extOf(String path) {
  final dot = path.lastIndexOf('.');
  return dot < 0 ? '' : path.substring(dot).toLowerCase();
}

// ============================================================ 端到端样本

/// 生成一份「标签与文件名不一致」的可播放 WAV：内嵌 ID3（标题/歌手/专辑/封面）。
///
/// 用途：手工验证「双击打开读的是标签」——文件名故意写成 `文件名歌手 - 文件名歌名`，
/// 播放器若显示 `波表样本` / `标签歌手`，说明走的是标签链路。
void _emitSamples(String dirPath) {
  final dir = Directory(dirPath)..createSync(recursive: true);
  final cover = _png(240, 240, const [0x7C, 0x4D, 0xFF]);
  final wav = _wavWithId3(
    title: '波表样本',
    artist: '标签歌手',
    album: '标签专辑',
    cover: cover,
    seconds: 6,
    sampleRate: 22050,
    channels: 1,
    // 内嵌 LRC：6 秒里三句，够验证「播放 → 歌词行跟着走」。
    lyrics: '[00:00.00]第一句：标签里的歌词\n'
        '[00:02.00]第二句：不靠同名 lrc\n'
        '[00:04.00]第三句：内嵌 USLT',
  );
  final f = File('${dir.path}${Platform.pathSeparator}文件名歌手 - 文件名歌名.wav');
  f.writeAsBytesSync(wav, flush: true);
  stdout.writeln('EMIT  ${f.path}');
  stdout.writeln('      ${f.lengthSync()} B | 期望：title=波表样本 artist=标签歌手 '
      'album=标签专辑 duration≈6000ms cover=${cover.length}B lyrics=3 行');
}

/// 极简 PNG 编码（纯色）：够当封面用，且能被 Flutter 真正解码。
List<int> _png(int w, int h, List<int> rgb) {
  final raw = BytesBuilder();
  for (var y = 0; y < h; y++) {
    raw.addByte(0); // 每行滤波类型 0
    for (var x = 0; x < w; x++) {
      raw.add(rgb);
    }
  }
  final idat = ZLibCodec().encode(raw.toBytes());

  List<int> chunk(String type, List<int> data) {
    final t = latin1.encode(type);
    return [
      ..._u32be(data.length),
      ...t,
      ...data,
      ..._u32be(_crc32([...t, ...data])),
    ];
  }

  return <int>[
    0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
    ...chunk('IHDR', [
      ..._u32be(w),
      ..._u32be(h),
      8, // 位深
      2, // 颜色类型：真彩 RGB
      0, 0, 0,
    ]),
    ...chunk('IDAT', idat),
    ...chunk('IEND', const []),
  ];
}

List<int> _u32be(int v) =>
    [v >> 24 & 0xFF, v >> 16 & 0xFF, v >> 8 & 0xFF, v & 0xFF];

int _crc32(List<int> bytes) {
  var crc = 0xFFFFFFFF;
  for (final b in bytes) {
    crc ^= b & 0xFF;
    for (var i = 0; i < 8; i++) {
      crc = (crc & 1) != 0 ? (crc >> 1) ^ 0xEDB88320 : crc >> 1;
    }
  }
  return crc ^ 0xFFFFFFFF;
}

/// 生成一套**演示曲库**：3 张专辑 / 2 位艺术家 / 8 首，全部是能播的 WAV。
///
/// 用途：验证「专辑页 / 艺术家页」的形态与聚合（真实音乐目录通常一堆无标签文件，
/// 看不出多专辑多艺术家的排布）。把这些歌临时挂成扫描根即可。
void _emitSet(String dirPath) {
  final root = Directory(dirPath)..createSync(recursive: true);
  final albums = <({String album, String artist, List<int> color, List<String> titles})>[
    (
      album: '夜航',
      artist: '林火',
      color: const [0x5B, 0x8D, 0xEF],
      titles: const ['起雾的港口', '夜航', '北纬三十度'],
    ),
    (
      album: '白噪音',
      artist: '雾岛',
      color: const [0x2E, 0xC4, 0xA6],
      titles: const ['雨落在铁皮上', '空调外机', '远处施工'],
    ),
    (
      album: '周一早晨',
      artist: '林火',
      color: const [0xEF, 0x7A, 0x5B],
      titles: const ['七点二十', '地铁换乘'],
    ),
  ];
  var n = 0;
  for (final a in albums) {
    final dir = Directory('${root.path}${Platform.pathSeparator}${a.album}')
      ..createSync(recursive: true);
    final cover = _png(240, 240, a.color);
    for (var i = 0; i < a.titles.length; i++) {
      final wav = _wavWithId3(
        title: a.titles[i],
        artist: a.artist,
        album: a.album,
        cover: cover,
        seconds: 4,
        sampleRate: 22050,
        channels: 1,
        track: i + 1,
        // 每首带两行内嵌歌词：曲库 → 播放 → 歌词的链路能直接用这套样本验。
        lyrics: '[00:00.00]${a.titles[i]}\n[00:02.00]${a.album} | ${a.artist}',
      );
      final name = '${(i + 1).toString().padLeft(2, '0')} ${a.titles[i]}.wav';
      File('${dir.path}${Platform.pathSeparator}$name').writeAsBytesSync(wav, flush: true);
      n++;
    }
  }
  stdout.writeln('EMIT SET  ${root.path}');
  stdout.writeln('          $n 首 / ${albums.length} 张专辑 / 2 位艺术家（林火、雾岛），全部可播');
}

// ============================================================ 标签

Future<void> _checkTags(Directory tmp) async {
  const jpeg = <int>[0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10, 0xFF, 0xD9];

  // ---- WAV：fmt + LIST/INFO ----
  final wav = _wav(
    title: '波表测试',
    artist: '本地歌手',
    album: '本地专辑',
    year: '2024',
    seconds: 10,
    sampleRate: 44100,
    channels: 2,
  );
  final wavPath = _write(tmp, 'tone.wav', wav);
  final wavTag = await AudioTagReader.read(wavPath);
  checkEq('wav.title', wavTag.title, '波表测试');
  checkEq('wav.artist', wavTag.artists.join(','), '本地歌手');
  checkEq('wav.album', wavTag.album, '本地专辑');
  checkEq('wav.year', wavTag.year, 2024);
  checkEq('wav.durationMs', wavTag.durationMs, 10000);
  checkEq('wav.sampleRate', wavTag.sampleRate, 44100);
  checkEq('wav.channels', wavTag.channels, 2);

  // ---- FLAC：STREAMINFO + VORBIS_COMMENT + PICTURE ----
  final flac = _flac(
    title: '无损测试',
    artist: '无损歌手',
    album: '无损专辑',
    totalSamples: 441000,
    sampleRate: 44100,
    channels: 2,
    cover: jpeg,
  );
  final flacPath = _write(tmp, 'lossless.flac', flac);
  final flacTag = await AudioTagReader.read(flacPath);
  checkEq('flac.title', flacTag.title, '无损测试');
  checkEq('flac.artist', flacTag.artists.join(','), '无损歌手');
  checkEq('flac.album', flacTag.album, '无损专辑');
  checkEq('flac.durationMs', flacTag.durationMs, 10000);
  checkEq('flac.sampleRate', flacTag.sampleRate, 44100);
  checkEq('flac.channels', flacTag.channels, 2);
  check('flac.cover', (flacTag.cover?.length ?? 0) > 4,
      '${flacTag.cover?.length ?? 0} B');

  // ---- MP3：ID3v2.3 + 一帧 MPEG1 L3 ----
  final mp3 = _mp3(
    title: '有损测试',
    artist: '有损歌手',
    album: '有损专辑',
    track: 3,
    cover: jpeg,
  );
  final mp3Path = _write(tmp, 'lossy.mp3', mp3);
  final mp3Tag = await AudioTagReader.read(mp3Path);
  checkEq('mp3.title', mp3Tag.title, '有损测试');
  checkEq('mp3.artist', mp3Tag.artists.join(','), '有损歌手');
  checkEq('mp3.album', mp3Tag.album, '有损专辑');
  checkEq('mp3.trackNo', mp3Tag.trackNo, 3);
  checkEq('mp3.bitrate', mp3Tag.bitrate, 128000);
  checkEq('mp3.sampleRate', mp3Tag.sampleRate, 44100);
  check('mp3.durationMs', mp3Tag.durationMs > 0, '${mp3Tag.durationMs} ms');
  check('mp3.cover', (mp3Tag.cover?.length ?? 0) > 4,
      '${mp3Tag.cover?.length ?? 0} B');

  // ---- M4A：mvhd + ilst（©nam/©ART/©alb/trkn/covr）----
  final m4a = _m4a(
    title: '容器测试',
    artist: '容器歌手',
    album: '容器专辑',
    track: 7,
    cover: jpeg,
  );
  final m4aPath = _write(tmp, 'container.m4a', m4a);
  final m4aTag = await AudioTagReader.read(m4aPath);
  checkEq('m4a.title', m4aTag.title, '容器测试');
  checkEq('m4a.artist', m4aTag.artists.join(','), '容器歌手');
  checkEq('m4a.album', m4aTag.album, '容器专辑');
  checkEq('m4a.trackNo', m4aTag.trackNo, 7);
  checkEq('m4a.durationMs', m4aTag.durationMs, 10000);
  check('m4a.cover', (m4aTag.cover?.length ?? 0) > 4,
      '${m4aTag.cover?.length ?? 0} B');

  // ---- OGG：识别头 + 注释头 + 末页 granule ----
  final ogg = _ogg(title: '流测试', artist: '流歌手');
  final oggPath = _write(tmp, 'stream.ogg', ogg);
  final oggTag = await AudioTagReader.read(oggPath);
  checkEq('ogg.title', oggTag.title, '流测试');
  checkEq('ogg.artist', oggTag.artists.join(','), '流歌手');
  checkEq('ogg.sampleRate', oggTag.sampleRate, 44100);
  checkEq('ogg.channels', oggTag.channels, 2);
  checkEq('ogg.durationMs', oggTag.durationMs, 10000);

  // ---- 歌词：ID3 USLT / Vorbis LYRICS / MP4 ©lyr（S1.6）----
  const lrcBody = '[00:00.00]第一句\n[00:02.50]第二句\n[00:05.00]第三句';
  final lyrMp3Path = _write(
    tmp,
    'lyrics.mp3',
    _mp3(
      title: '歌词测试',
      artist: '歌词歌手',
      album: '歌词专辑',
      track: 1,
      cover: jpeg,
      lyrics: lrcBody,
    ),
  );
  final lyrMp3 = await AudioTagReader.read(lyrMp3Path);
  check('mp3.lyrics.has-timecode', lyrMp3.lyrics.contains('[00:02.50]'),
      '${lyrMp3.lyrics.length} chars');
  checkEq('mp3.lyrics.last-line', lyrMp3.lyrics.split('\n').last.trim(),
      '[00:05.00]第三句');

  final lyrFlacTag = await AudioTagReader.read(_write(
    tmp,
    'lyrics.flac',
    _flac(
      title: '无损歌词',
      artist: '无损歌手',
      album: '无损专辑',
      totalSamples: 441000,
      sampleRate: 44100,
      channels: 2,
      cover: jpeg,
      lyrics: '纯文本第一行\n纯文本第二行',
    ),
  ));
  checkEq('flac.lyrics.plain', lyrFlacTag.lyrics, '纯文本第一行\n纯文本第二行');

  final lyrM4aTag = await AudioTagReader.read(_write(
    tmp,
    'lyrics.m4a',
    _m4a(
      title: '容器歌词',
      artist: '容器歌手',
      album: '容器专辑',
      track: 2,
      cover: jpeg,
      lyrics: lrcBody,
    ),
  ));
  check('m4a.lyrics', lyrM4aTag.lyrics.contains('第二句'),
      '${lyrM4aTag.lyrics.length} chars');

  // 同名 .lrc 必须压过内嵌歌词；删掉之后回落到内嵌。
  final sidecar = File('${lyrMp3Path.substring(0, lyrMp3Path.length - 4)}.lrc');
  sidecar.writeAsStringSync('[00:01.00]磁盘上的歌词');
  LocalLyrics.clear();
  final viaSidecar = await LocalLyrics.load(lyrMp3Path);
  checkEq('lyrics.sidecar-wins', viaSidecar.trim(), '[00:01.00]磁盘上的歌词');
  sidecar.deleteSync();
  LocalLyrics.clear();
  final viaTag = await LocalLyrics.load(lyrMp3Path);
  check('lyrics.embedded-fallback', viaTag.contains('第一句'),
      '${viaTag.length} chars');
  checkEq('lyrics.none', wavTag.lyrics, '');

  // ---- 坏文件：不抛异常、返回空标签 ----
  final brokenPath = _write(tmp, 'broken.mp3', <int>[0x00, 0x01, 0x02, 0x03]);
  final broken = await AudioTagReader.read(brokenPath);
  check('broken.file.no-throw', broken.title.isEmpty);
}

// ============================================================ 索引

Future<void> _checkIndex(Directory tmp) async {
  final dir = '${tmp.path}${Platform.pathSeparator}library';
  final index = LibraryIndex(dir);

  final tracks = <String, LocalTrack>{
    'a': const LocalTrack(
      path: r'C:\Music\A.flac',
      title: 'A 曲',
      artists: ['甲', '乙'],
      album: '合集',
      albumArtist: '甲',
      genre: 'Rock',
      trackNo: 2,
      discNo: 1,
      year: 2023,
      durationMs: 215000,
      bitrate: 900000,
      sampleRate: 44100,
      channels: 2,
      sizeBytes: 12345678,
      modifiedMs: 1700000000000,
      coverPath: r'C:\covers\a.jpg',
    ),
    'b': const LocalTrack(
      path: r'C:\Music\B.mp3',
      title: 'B 曲',
      durationMs: 180000,
    ),
  };

  await index.save(LibraryIndexData(
    roots: const [r'C:\Music'],
    tracks: tracks,
    lastScanMs: 42,
  ));
  check('index.file.exists', index.file.existsSync());
  check('index.tmp.cleaned',
      !File('${index.file.path}.tmp').existsSync());

  final back = await index.load();
  checkEq('index.count', back.count, 2);
  checkEq('index.roots', back.roots.join('|'), r'C:\Music');
  checkEq('index.lastScanMs', back.lastScanMs, 42);

  final a = back.tracks[r'c:\music\a.flac'];
  check('index.a.present', a != null);
  if (a != null) {
    checkEq('index.a.title', a.title, 'A 曲');
    checkEq('index.a.artists', a.artists.join('/'), '甲/乙');
    checkEq('index.a.albumArtist', a.albumArtist, '甲');
    checkEq('index.a.genre', a.genre, 'Rock');
    checkEq('index.a.trackNo', a.trackNo, 2);
    checkEq('index.a.durationMs', a.durationMs, 215000);
    checkEq('index.a.coverPath', a.coverPath, r'C:\covers\a.jpg');
    checkEq('index.a.modifiedMs', a.modifiedMs, 1700000000000);
    checkEq('index.a.numericId', a.numericId, tracks['a']!.numericId);
    checkEq('index.a.toSong.filePath', a.toSong().filePath, r'C:\Music\A.flac');
  }

  // 损坏索引：丢弃重建，不抛异常。
  File(index.file.path).writeAsStringSync('{not json');
  final recovered = await index.load();
  checkEq('index.corrupt.recovered', recovered.count, 0);
}

void _checkHash() {
  final h1 = fnv1a(r'c:\music\a.flac');
  final h2 = fnv1a(r'c:\music\a.flac');
  final h3 = fnv1a(r'c:\music\b.flac');
  checkEq('hash.stable', h1, h2);
  check('hash.distinct', h1 != h3, '$h1 vs $h3');
  check('hash.positive', h1 > 0 && h1 <= 0x7FFFFFFF);
}

// ============================================================ 样本合成

String _write(Directory dir, String name, List<int> bytes) {
  final f = File('${dir.path}${Platform.pathSeparator}$name');
  f.writeAsBytesSync(bytes, flush: true);
  return f.path;
}

class _B {
  final BytesBuilder _b = BytesBuilder(copy: false);
  _B u8(int v) {
    _b.addByte(v & 0xFF);
    return this;
  }

  _B u16le(int v) => u8(v).u8(v >> 8);

  _B u16be(int v) => u8(v >> 8).u8(v);

  _B u24be(int v) => u8(v >> 16).u8(v >> 8).u8(v);

  _B u32le(int v) => u8(v).u8(v >> 8).u8(v >> 16).u8(v >> 24);

  _B u32be(int v) => u8(v >> 24).u8(v >> 16).u8(v >> 8).u8(v);

  _B u64be(int v) {
    for (var i = 7; i >= 0; i--) {
      u8(v >> (8 * i));
    }
    return this;
  }

  _B str(String s) {
    _b.add(latin1.encode(s));
    return this;
  }

  _B bytes(List<int> v) {
    _b.add(v);
    return this;
  }

  _B zeros(int n) {
    for (var i = 0; i < n; i++) {
      _b.addByte(0);
    }
    return this;
  }

  Uint8List get out => _b.toBytes();
}

int _syncsafe(int v) => ((v >> 21) & 0x7F) << 24 |
    ((v >> 14) & 0x7F) << 16 |
    ((v >> 7) & 0x7F) << 8 |
    (v & 0x7F);

List<int> _wav({
  required String title,
  required String artist,
  required String album,
  required String year,
  required int seconds,
  required int sampleRate,
  required int channels,
}) {
  const bits = 16;
  final byteRate = sampleRate * channels * bits ~/ 8;
  final info = _B();
  void sub(String id, String value) {
    final v = [...utf8.encode(value), 0];
    final pad = v.length.isOdd ? 1 : 0;
    info.str(id).u32le(v.length).bytes(v).zeros(pad);
  }

  sub('INAM', title);
  sub('IART', artist);
  sub('IPRD', album);
  sub('ICRD', year);
  final infoBytes = [...latin1.encode('INFO'), ...info.out];
  final dataSize = byteRate * seconds;

  final body = _B();
  body.str('WAVE');
  body.str('fmt ').u32le(16).u16le(1).u16le(channels).u32le(sampleRate)
      .u32le(byteRate).u16le(channels * bits ~/ 8).u16le(bits);
  body.str('LIST').u32le(infoBytes.length).bytes(infoBytes);
  body.str('data').u32le(dataSize);
  // 不真的写几十 MB 音频：时长由 data 声明长度决定，解析器只读头部。
  final payload = body.out;
  return _B().str('RIFF').u32le(payload.length + 4).bytes(payload).out;
}

List<int> _flac({
  required String title,
  required String artist,
  required String album,
  required int totalSamples,
  required int sampleRate,
  required int channels,
  required List<int> cover,
  String lyrics = '',
}) {
  final out = _B().str('fLaC');

  // STREAMINFO（type 0）
  final si = _B()
    ..u16be(4096)
    ..u16be(4096)
    ..u24be(0)
    ..u24be(0);
  final packed = (sampleRate << 44) |
      ((channels - 1) << 41) |
      ((16 - 1) << 36) |
      totalSamples;
  si.u64be(packed);
  final siBytes = si.out;
  out.u8(0x00).u24be(siBytes.length).bytes(siBytes);

  // VORBIS_COMMENT（type 4）
  final vc = _B();
  final vendor = utf8.encode('verify_library');
  final comments = <String>[
    'TITLE=$title',
    'ARTIST=$artist',
    'ALBUM=$album',
    if (lyrics.isNotEmpty) 'LYRICS=$lyrics',
  ];
  vc.u32le(vendor.length).bytes(vendor).u32le(comments.length);
  for (final kv in comments) {
    final e = utf8.encode(kv);
    vc.u32le(e.length).bytes(e);
  }
  final vcBytes = vc.out;
  out.u8(0x04).u24be(vcBytes.length).bytes(vcBytes);

  // PICTURE（type 6，last）
  final mime = latin1.encode('image/jpeg');
  final pic = _B()
    ..u32be(3)
    ..u32be(mime.length)
    ..bytes(mime)
    ..u32be(0)
    ..u32be(1)
    ..u32be(1)
    ..u32be(24)
    ..u32be(0)
    ..u32be(cover.length)
    ..bytes(cover);
  final picBytes = pic.out;
  out.u8(0x80 | 0x06).u24be(picBytes.length).bytes(picBytes);

  return out.out;
}

List<int> _mp3({
  required String title,
  required String artist,
  required String album,
  required int track,
  required List<int> cover,
  String lyrics = '',
}) {
  final out = BytesBuilder(copy: false)
    ..add(_id3v23(
      title: title,
      artist: artist,
      album: album,
      track: track,
      cover: cover,
      lyrics: lyrics,
    ));
  // 一帧 MPEG1 Layer3：128 kbps / 44100 Hz / 立体声。
  out.add(<int>[0xFF, 0xFB, 0x90, 0x00]);
  // 补足数据，让「按文件长度估算时长」为正。
  out.add(List<int>.filled(417 * 20, 0));
  return out.toBytes();
}

/// 可播放 WAV（真 PCM 静音）+ 内嵌 `id3 ` 块：一次验证「标签 + 封面 + 能放」。
List<int> _wavWithId3({
  required String title,
  required String artist,
  required String album,
  required List<int> cover,
  required int seconds,
  required int sampleRate,
  required int channels,
  int track = 0,
  String lyrics = '',
}) {
  const bits = 16;
  final byteRate = sampleRate * channels * bits ~/ 8;
  final dataSize = byteRate * seconds;
  final id3 = _id3v23(
      title: title,
      artist: artist,
      album: album,
      track: track,
      cover: cover,
      lyrics: lyrics);
  final body = _B();
  body.str('WAVE');
  body.str('fmt ').u32le(16).u16le(1).u16le(channels).u32le(sampleRate)
      .u32le(byteRate).u16le(channels * bits ~/ 8).u16le(bits);
  body.str('id3 ').u32le(id3.length).bytes(id3);
  if (id3.length.isOdd) body.zeros(1); // RIFF 块必须偶数字节对齐
  body.str('data').u32le(dataSize).zeros(dataSize);
  final payload = body.out;
  return _B().str('RIFF').u32le(payload.length + 4).bytes(payload).out;
}

/// ID3v2.3 标签块（UTF-16LE + BOM 存中文，与真实文件一致）。
List<int> _id3v23({
  required String title,
  required String artist,
  required String album,
  int track = 0,
  List<int>? cover,
  String lyrics = '',
}) {
  final frames = _B();
  List<int> utf16(String value) => <int>[
        0xFF,
        0xFE,
        for (final u in value.codeUnits) ...[u & 0xFF, (u >> 8) & 0xFF],
      ];
  void text(String id, String value) {
    final payload = <int>[1, ...utf16(value)];
    frames.str(id).u32be(payload.length).u16be(0).bytes(payload);
  }

  text('TIT2', title);
  text('TPE1', artist);
  text('TALB', album);
  if (track > 0) text('TRCK', '$track/12');

  if (lyrics.isNotEmpty) {
    // USLT：编码 1(UTF-16LE+BOM) + 语言 3 字节 + 描述终止符(2 字节) + 歌词
    final uslt = <int>[1, 0x63, 0x68, 0x69, 0, 0, ...utf16(lyrics)];
    frames.str('USLT').u32be(uslt.length).u16be(0).bytes(uslt);
  }

  if (cover != null && cover.isNotEmpty) {
    // APIC：编码 0 + mime\0 + 图片类型 3 + 描述\0 + 数据
    final mime = latin1.encode('image/png');
    final apic = <int>[0, ...mime, 0, 3, 0, ...cover];
    frames.str('APIC').u32be(apic.length).u16be(0).bytes(apic);
  }

  final frameBytes = frames.out;
  return _B()
      .str('ID3')
      .u8(3)
      .u8(0)
      .u8(0)
      .bytes(<int>[
        (_syncsafe(frameBytes.length) >> 24) & 0xFF,
        (_syncsafe(frameBytes.length) >> 16) & 0xFF,
        (_syncsafe(frameBytes.length) >> 8) & 0xFF,
        _syncsafe(frameBytes.length) & 0xFF,
      ])
      .bytes(frameBytes)
      .out;
}

List<int> _m4a({
  required String title,
  required String artist,
  required String album,
  required int track,
  required List<int> cover,
  String lyrics = '',
}) {
  List<int> box(String type, List<int> payload) =>
      _B().u32be(payload.length + 8).str(type).bytes(payload).out;

  List<int> dataBox(int type, List<int> payload) =>
      box('data', _B().u32be(type).u32be(0).bytes(payload).out);

  List<int> textItem(String name, String value) =>
      box(name, dataBox(1, utf8.encode(value)));

  final trkn = <int>[0, 0, 0, track, 0, 12, 0, 0];
  final ilstB = _B()
      .bytes(textItem('©nam', title))
      .bytes(textItem('©ART', artist))
      .bytes(textItem('©alb', album))
      .bytes(box('trkn', dataBox(0, trkn)))
      .bytes(box('covr', dataBox(13, cover)));
  if (lyrics.isNotEmpty) ilstB.bytes(textItem('©lyr', lyrics));
  final ilstPayload = ilstB.out;
  final ilst = box('ilst', ilstPayload);
  final meta = box('meta', _B().u32be(0).bytes(ilst).out);
  final udta = box('udta', meta);

  final mvhdPayload = _B()
      .u32be(0) // version 0 + flags
      .u32be(0)
      .u32be(0)
      .u32be(44100) // timescale
      .u32be(441000) // duration
      .out;
  final mvhd = box('mvhd', mvhdPayload);

  final moov = box('moov', _B().bytes(mvhd).bytes(udta).out);
  final ftyp = box('ftyp', _B().str('M4A ').u32be(0).str('M4A mp42isom').out);
  return _B().bytes(ftyp).bytes(moov).out;
}

List<int> _ogg({required String title, required String artist}) {
  List<int> page({
    required int headerType,
    required int granule,
    required int seq,
    required List<int> payload,
  }) {
    final segs = <int>[];
    var left = payload.length;
    while (left >= 255) {
      segs.add(255);
      left -= 255;
    }
    segs.add(left);
    final head = _B()
        .str('OggS')
        .u8(0)
        .u8(headerType)
        .bytes(<int>[
          for (var i = 0; i < 8; i++) (granule >> (8 * i)) & 0xFF,
        ])
        .u32le(1)
        .u32le(seq)
        .u32le(0) // CRC 不校验，留 0
        .u8(segs.length)
        .bytes(segs)
        .out;
    return [...head, ...payload];
  }

  final ident = _B()
      .u8(0x01)
      .str('vorbis')
      .u32le(0)
      .u8(2) // 声道
      .u32le(44100)
      .u32le(0)
      .u32le(128000)
      .u32le(0)
      .u8(0xB8)
      .u8(0x01)
      .u8(0x01)
      .out;

  final comments = <String>['TITLE=$title', 'ARTIST=$artist'];
  final vc = _B();
  final vendor = utf8.encode('verify_library');
  vc.u32le(vendor.length).bytes(vendor).u32le(comments.length);
  for (final c in comments) {
    final e = utf8.encode(c);
    vc.u32le(e.length).bytes(e);
  }
  final commentPayload = <int>[0x03, ...latin1.encode('vorbis'), ...vc.out];

  return [
    ...page(headerType: 2, granule: 0, seq: 0, payload: ident),
    ...page(headerType: 0, granule: 441000, seq: 1, payload: commentPayload),
  ];
}
