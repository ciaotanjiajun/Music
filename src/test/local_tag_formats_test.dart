import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:music/src/library/local_tag_writer.dart';
import 'package:music/src/library/tag_reader.dart';

// ------------------------------------------------------------------ 通用字节工具

Uint8List _be32(int v) => Uint8List.fromList([
      (v >> 24) & 0xff,
      (v >> 16) & 0xff,
      (v >> 8) & 0xff,
      v & 0xff,
    ]);

Uint8List _le32(int v) => Uint8List.fromList([
      v & 0xff,
      (v >> 8) & 0xff,
      (v >> 16) & 0xff,
      (v >> 24) & 0xff,
    ]);

void _putBe32(Uint8List b, int off, int v) {
  b[off] = (v >> 24) & 0xff;
  b[off + 1] = (v >> 16) & 0xff;
  b[off + 2] = (v >> 8) & 0xff;
  b[off + 3] = v & 0xff;
}

void _putLe32(Uint8List b, int off, int v) {
  b[off] = v & 0xff;
  b[off + 1] = (v >> 8) & 0xff;
  b[off + 2] = (v >> 16) & 0xff;
  b[off + 3] = (v >> 24) & 0xff;
}

Uint8List _concat(List<List<int>> parts) {
  final out = BytesBuilder(copy: false);
  for (final p in parts) {
    out.add(p);
  }
  return out.takeBytes();
}

// ------------------------------------------------------------------ MP4 / M4A

class _BoxView {
  _BoxView(this.type, this.start, this.headerLen, this.end);
  final String type;
  final int start;
  final int headerLen;
  final int end;
  int get payloadStart => start + headerLen;
  int get length => end - start;
}

List<_BoxView> _parseBoxes(Uint8List b, int start, int end) {
  final out = <_BoxView>[];
  var p = start;
  while (p + 8 <= end) {
    var size = (b[p] << 24) | (b[p + 1] << 16) | (b[p + 2] << 8) | b[p + 3];
    final type = String.fromCharCodes(b.sublist(p + 4, p + 8));
    var header = 8;
    if (size == 1) {
      var hi = 0;
      for (var i = 0; i < 4; i++) {
        hi = (hi << 8) | b[p + 8 + i];
      }
      var lo = 0;
      for (var i = 0; i < 4; i++) {
        lo = (lo << 8) | b[p + 12 + i];
      }
      size = hi * 0x100000000 + lo;
      header = 16;
    } else if (size == 0) {
      size = end - p;
    }
    if (size < header || p + size > end) break;
    out.add(_BoxView(type, p, header, p + size));
    p += size;
  }
  return out;
}

Uint8List _box(String type, List<int> payload) {
  final typeBytes = latin1.encode(type);
  if (typeBytes.length != 4) throw StateError('bad box type $type');
  final out = Uint8List(8 + payload.length);
  _putBe32(out, 0, out.length);
  out.setRange(4, 8, typeBytes);
  out.setRange(8, out.length, payload);
  return out;
}

Uint8List _dataBox(int type, List<int> payload) => _box('data', [
      0,
      0,
      0,
      type,
      0,
      0,
      0,
      0,
      ...payload,
    ]);

Uint8List _textItem(String type, String text) => _box(
      type,
      _dataBox(1, utf8.encode(text)),
    );

Uint8List _freeformItem(String name, String value) => _box('----', [
      ..._box('mean', [0, 0, 0, 0, ...utf8.encode('com.apple.iTunes')]),
      ..._box('name', [0, 0, 0, 0, ...utf8.encode(name)]),
      ..._dataBox(1, utf8.encode(value)),
    ]);

class _M4aFixture {
  _M4aFixture({
    required this.bytes,
    required this.audioPayload,
    required this.mdatPayloadStart,
    required this.stcoOffset,
    required this.co64Offset,
  });
  final Uint8List bytes;
  final Uint8List audioPayload;
  final int mdatPayloadStart;
  final int stcoOffset;
  final int co64Offset;
}

_M4aFixture _buildM4a({
  required bool moovFirst,
  required bool withExistingMeta,
}) {
  final audioPayload =
      Uint8List.fromList(List<int>.generate(733, (i) => (i * 37 + 11) & 0xff));
  const timescale = 44100;
  const duration = 44100 * 180;
  final ftyp = _box('ftyp', [
    ...ascii.encode('M4A '),
    0,
    0,
    0,
    0,
    ...ascii.encode('M4A '),
    ...ascii.encode('isom'),
  ]);
  final mvhdPayload = Uint8List(100);
  _putBe32(mvhdPayload, 12, timescale);
  _putBe32(mvhdPayload, 16, duration);
  final mvhd = _box('mvhd', mvhdPayload);

  List<int> buildIlst() {
    if (!withExistingMeta) {
      return const <int>[];
    }
    final jpeg = Uint8List.fromList([0xff, 0xd8, 0xff, 0xe0, 1, 2, 3, 4, 5]);
    return _box('ilst', [
      ..._textItem('©nam', '旧歌名'),
      ..._textItem('©ART', '旧歌手'),
      ..._textItem('©alb', '旧专辑'),
      ..._textItem('aART', '旧专辑歌手'),
      ..._textItem('©day', '2019'),
      ..._box('trkn', _dataBox(0, [0, 0, 0, 9, 0, 0, 0, 0])),
      ..._box('covr', _dataBox(13, jpeg)),
      ..._textItem('©lyr', '原歌词第一行'),
      ..._box('disk', _dataBox(0, [0, 0, 0, 1, 0, 2])),
      ..._textItem('©too', '原编码器原子'),
      ..._freeformItem('REPLAYGAIN_TRACK_GAIN', '-6.00 dB'),
    ]);
  }

  Uint8List buildMoov(int chunkOffset) {
    final stco = _box('stco', [
      ..._be32(0),
      ..._be32(1),
      ..._be32(chunkOffset),
    ]);
    final co64Payload = Uint8List(4 + 4 + 8);
    _putBe32(co64Payload, 4, 1);
    final hi = chunkOffset ~/ 0x100000000;
    final lo = chunkOffset % 0x100000000;
    _putBe32(co64Payload, 8, hi);
    _putBe32(co64Payload, 12, lo);
    final co64 = _box('co64', co64Payload);
    final stbl1 = _box('stbl', [...stco]);
    final stbl2 = _box('stbl', [...co64]);
    final trak1 = _box('trak', [
      ..._box('mdia', [
        ..._box('minf', [...stbl1]),
      ]),
    ]);
    final trak2 = _box('trak', [
      ..._box('mdia', [
        ..._box('minf', [...stbl2]),
      ]),
    ]);
    final children = <int>[
      ...mvhd,
      ...trak1,
      ...trak2,
    ];
    if (withExistingMeta) {
      final hdlr = _box('hdlr', [
        0, 0, 0, 0,
        0, 0, 0, 0,
        ...ascii.encode('mdir'),
        ...List<int>.filled(12, 0),
        ...ascii.encode('appl'),
      ]);
      final meta = _box('meta', [
        0, 0, 0, 0,
        ...hdlr,
        ...buildIlst(),
      ]);
      children.addAll(_box('udta', meta));
    }
    return _box('moov', children);
  }

  final mdatHeader = _box('mdat', audioPayload);
  // 第一次用 0 占位得到 moov 长度，再计算真实偏移并重建同长度 moov。
  final probeMoov = buildMoov(0);
  late final int chunkOffset;
  if (moovFirst) {
    chunkOffset = ftyp.length + probeMoov.length + 8;
  } else {
    chunkOffset = ftyp.length + 8;
  }
  final moov = buildMoov(chunkOffset);
  expect(moov.length, probeMoov.length);
  final bytes = moovFirst
      ? _concat([ftyp, moov, mdatHeader])
      : _concat([ftyp, mdatHeader, moov]);
  final mdatStart = moovFirst ? ftyp.length + moov.length : ftyp.length;
  return _M4aFixture(
    bytes: bytes,
    audioPayload: audioPayload,
    mdatPayloadStart: mdatStart + 8,
    stcoOffset: chunkOffset,
    co64Offset: chunkOffset,
  );
}

List<_BoxView> _findBoxesByType(Uint8List bytes, Iterable<String> wanted) {
  const containers = {
    'moov',
    'trak',
    'mdia',
    'minf',
    'stbl',
    'udta',
    'ilst',
  };
  final found = <_BoxView>[];
  void walk(int start, int end) {
    for (final box in _parseBoxes(bytes, start, end)) {
      if (wanted.contains(box.type)) found.add(box);
      if (containers.contains(box.type)) {
        walk(box.payloadStart, box.end);
      } else if (box.type == 'meta') {
        // meta 是 fullbox：跳过 4 字节 version/flags 再遍历子 atom。
        walk(box.payloadStart + 4, box.end);
      }
    }
  }

  walk(0, bytes.length);
  return found;
}

int _readStcoFirst(Uint8List bytes) {
  final box = _findBoxesByType(bytes, const ['stco']).single;
  return (bytes[box.payloadStart + 8] << 24) |
      (bytes[box.payloadStart + 9] << 16) |
      (bytes[box.payloadStart + 10] << 8) |
      bytes[box.payloadStart + 11];
}

int _readCo64First(Uint8List bytes) {
  final box = _findBoxesByType(bytes, const ['co64']).single;
  var v = 0;
  for (var i = 0; i < 8; i++) {
    v = (v << 8) | bytes[box.payloadStart + 8 + i];
  }
  return v;
}

// ------------------------------------------------------------------ OGG / Opus

List<int> _oggCrcTable() {
  final table = List<int>.filled(256, 0);
  for (var i = 0; i < 256; i++) {
    var r = i << 24;
    for (var j = 0; j < 8; j++) {
      if ((r & 0x80000000) != 0) {
        r = ((r << 1) ^ 0x04C11DB7) & 0xffffffff;
      } else {
        r = (r << 1) & 0xffffffff;
      }
    }
    table[i] = r & 0xffffffff;
  }
  return table;
}

final List<int> _crcTable = _oggCrcTable();

int _crc(Uint8List page) {
  var crc = 0;
  for (final b in page) {
    crc = ((crc << 8) & 0xffffffff) ^ _crcTable[((crc >> 24) & 0xff) ^ b];
  }
  return crc & 0xffffffff;
}

List<int> _lacing(int len) {
  final out = <int>[];
  var remain = len;
  while (remain >= 255) {
    out.add(255);
    remain -= 255;
  }
  out.add(remain);
  return out;
}

Uint8List _oggPage({
  required int serial,
  required int seq,
  required int flags,
  required int granule,
  required List<int> lacing,
  required List<int> payload,
}) {
  final page = Uint8List(27 + lacing.length + payload.length);
  page.setAll(0, const [0x4f, 0x67, 0x67, 0x53]);
  page[4] = 0;
  page[5] = flags;
  for (var i = 0; i < 8; i++) {
    page[6 + i] = (granule >> (8 * i)) & 0xff;
  }
  _putLe32(page, 14, serial);
  _putLe32(page, 18, seq);
  page[26] = lacing.length;
  page.setAll(27, lacing);
  page.setAll(27 + lacing.length, payload);
  final c = _crc(page);
  _putLe32(page, 22, c);
  return page;
}

Uint8List _packetPage(int serial, int seq, int flags, int granule,
    List<int> packet) {
  return _oggPage(
    serial: serial,
    seq: seq,
    flags: flags,
    granule: granule,
    lacing: _lacing(packet.length),
    payload: packet,
  );
}

Uint8List _vorbisIdPacket() {
  final p = Uint8List(30);
  p[0] = 1;
  p.setRange(1, 7, ascii.encode('vorbis'));
  // version 0
  p[11] = 2;
  _putLe32(p, 12, 44100);
  _putLe32(p, 16, 192000);
  _putLe32(p, 20, 128000);
  _putLe32(p, 24, 96000);
  p[28] = 0xb8;
  p[29] = 1;
  return p;
}

List<int> _commentBody(
    String vendor, List<String> comments, List<int> suffix) {
  final out = BytesBuilder(copy: false);
  final vb = utf8.encode(vendor);
  out.add(_le32(vb.length));
  out.add(vb);
  out.add(_le32(comments.length));
  for (final c in comments) {
    final b = utf8.encode(c);
    out.add(_le32(b.length));
    out.add(b);
  }
  out.add(suffix);
  return out.takeBytes();
}

Uint8List _vorbisCommentPacket(String vendor, List<String> comments) => Uint8List
    .fromList([3, ...ascii.encode('vorbis'), ..._commentBody(vendor, comments, const [1])]);

Uint8List _vorbisSetupPacket() =>
    Uint8List.fromList([5, ...ascii.encode('vorbis'), 0, 1, 2, 3, 4]);

Uint8List _opusHeadPacket() {
  final p = Uint8List(19);
  p.setAll(0, ascii.encode('OpusHead'));
  p[8] = 1;
  p[9] = 2;
  p[10] = 0;
  p[11] = 0;
  _putLe32(p, 12, 48000);
  return p;
}

Uint8List _opusTagsPacket(String vendor, List<String> comments) => Uint8List
    .fromList([...ascii.encode('OpusTags'), ..._commentBody(vendor, comments, const [])]);

class _OggParsed {
  _OggParsed({
    required this.pages,
    required this.sequences,
    required this.packets,
    required this.crcOk,
  });
  final List<_BoxView> pages;
  final List<int> sequences;
  final List<Uint8List> packets;
  final bool crcOk;
}

_OggParsed _parseOggStrict(Uint8List bytes) {
  final pages = <_BoxView>[];
  final sequences = <int>[];
  final packets = <Uint8List>[];
  var crcOk = true;
  var current = <int>[];
  var p = 0;
  while (p < bytes.length) {
    expect(p + 27, lessThanOrEqualTo(bytes.length), reason: 'OGG 页头不完整');
    expect(String.fromCharCodes(bytes.sublist(p, p + 4)), 'OggS');
    final nsegs = bytes[p + 26];
    final headerLen = 27 + nsegs;
    final lacing = bytes.sublist(p + 27, p + headerLen);
    var payloadLen = 0;
    for (final l in lacing) {
      payloadLen += l;
    }
    final end = p + headerLen + payloadLen;
    expect(end, lessThanOrEqualTo(bytes.length));
    final raw = Uint8List.fromList(bytes.sublist(p, end));
    final stored = raw[22] | (raw[23] << 8) | (raw[24] << 16) | (raw[25] << 24);
    raw[22] = 0;
    raw[23] = 0;
    raw[24] = 0;
    raw[25] = 0;
    if (_crc(raw) != stored) crcOk = false;
    final seq = bytes[p + 18] |
        (bytes[p + 19] << 8) |
        (bytes[p + 20] << 16) |
        (bytes[p + 21] << 24);
    sequences.add(seq);
    pages.add(_BoxView('OggS', p, headerLen, end));
    var q = p + headerLen;
    for (final l in lacing) {
      if (l > 0) current.addAll(bytes.sublist(q, q + l));
      q += l;
      if (l < 255) {
        packets.add(Uint8List.fromList(current));
        current = <int>[];
      }
    }
    p = end;
  }
  expect(current, isEmpty, reason: 'OGG 末尾存在未完成包');
  return _OggParsed(
    pages: pages,
    sequences: sequences,
    packets: packets,
    crcOk: crcOk,
  );
}

List<String> _vorbisCommentsOf(Uint8List packet, int prefixLen) {
  var p = prefixLen;
  int le() {
    final v = packet[p] |
        (packet[p + 1] << 8) |
        (packet[p + 2] << 16) |
        (packet[p + 3] << 24);
    p += 4;
    return v;
  }

  final vendorLen = le();
  final vendor = utf8.decode(packet.sublist(p, p + vendorLen));
  p += vendorLen;
  final count = le();
  final out = <String>['VENDOR=$vendor'];
  for (var i = 0; i < count; i++) {
    final len = le();
    out.add(utf8.decode(packet.sublist(p, p + len)));
    p += len;
  }
  return out;
}

// ------------------------------------------------------------------ WAV

Uint8List _wavChunk(String id, List<int> data) {
  final out = Uint8List(8 + data.length + (data.length & 1));
  out.setRange(0, 4, ascii.encode(id));
  _putLe32(out, 4, data.length);
  out.setRange(8, 8 + data.length, data);
  return out;
}

List<int> _wavInfoValue(String value) => [...utf8.encode(value), 0];

Uint8List _wavInfoList(List<String> idsAndValues) {
  final b = BytesBuilder(copy: false)..add(ascii.encode('INFO'));
  for (var i = 0; i < idsAndValues.length; i += 2) {
    b.add(_wavChunk(idsAndValues[i], _wavInfoValue(idsAndValues[i + 1])));
  }
  return b.takeBytes();
}

Uint8List _wavFile(List<List<int>> chunkBytes) {
  final body = _concat(chunkBytes);
  final out = Uint8List(12 + body.length);
  out.setRange(0, 4, ascii.encode('RIFF'));
  _putLe32(out, 4, 4 + body.length);
  out.setRange(8, 12, ascii.encode('WAVE'));
  out.setRange(12, out.length, body);
  return out;
}

List<Map<String, Object>> _wavChunks(Uint8List bytes) {
  final out = <Map<String, Object>>[];
  var p = 12;
  while (p + 8 <= bytes.length) {
    final id = String.fromCharCodes(bytes.sublist(p, p + 4));
    final size = bytes[p + 4] |
        (bytes[p + 5] << 8) |
        (bytes[p + 6] << 16) |
        (bytes[p + 7] << 24);
    final data = bytes.sublist(p + 8, p + 8 + size);
    out.add({'id': id, 'size': size, 'data': Uint8List.fromList(data)});
    p += 8 + size + (size & 1);
  }
  return out;
}

Uint8List _fmtChunk() => _wavChunk('fmt ', [
      1, 0, // PCM
      1, 0, // mono
      ..._le32(44100),
      ..._le32(88200),
      2, 0,
      16, 0,
    ]);

void main() {
  late Directory temp;
  setUp(() async {
    temp = await Directory.systemTemp.createTemp('music_tag_formats_');
  });
  tearDown(() async {
    try {
      if (await temp.exists()) await temp.delete(recursive: true);
    } catch (_) {}
  });

  group('标签写入格式扩展', () {
    test('支持格式与不支持格式提示正确', () async {
      expect(
        AudioTagWriter.supportedExtensions,
        containsAll(<String>[
          '.mp3',
          '.flac',
          '.m4a',
          '.ogg',
          '.oga',
          '.opus',
          '.wav',
        ]),
      );
      expect(AudioTagWriter.unsupportedMessage, contains('M4A'));
      expect(AudioTagWriter.unsupportedMessage, contains('Opus'));
      expect(AudioTagWriter.unsupportedMessage, contains('WAV'));
      final txt = File('${temp.path}/note.txt');
      await txt.writeAsString('hello');
      final reason = await AudioTagWriter.checkWritable(txt.path);
      expect(reason, AudioTagWriter.unsupportedMessage);
      expect(reason, contains('当前格式暂不支持编辑标签'));
      await expectLater(
        AudioTagWriter.write(
          txt.path,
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
        throwsA(isA<TagWriteException>().having(
          (e) => e.failure,
          'failure',
          TagWriteFailure.unsupportedFormat,
        )),
      );
    });

    test('M4A：moov 在 mdat 前时写入并保留封面歌词碟号未知 atom，修补 stco/co64', () async {
      final fixture = _buildM4a(moovFirst: true, withExistingMeta: true);
      final file = File('${temp.path}/before_mdat.m4a');
      await file.writeAsBytes(fixture.bytes, flush: true);
      final before = await AudioTagReader.read(file.path);
      expect(before.title, '旧歌名');
      expect(before.artists, ['旧歌手']);
      expect(before.coverMime, 'image/jpeg');
      expect(before.cover, isNotNull);
      expect(before.lyrics, '原歌词第一行');
      expect(before.discNo, 1);
      expect(before.replayGainTrackDb, -6.0);

      final result = await AudioTagWriter.write(
        file.path,
        const LocalTagEdit(
          title: '新歌名',
          artists: ['新歌手甲', '新歌手乙'],
          album: '新专辑',
          albumArtist: '新专辑歌手',
          year: 2026,
          trackNo: 12,
        ),
        backupDir: '${temp.path}/backups',
      );
      expect(await File(result.backupPath).readAsBytes(), fixture.bytes);
      final written = await file.readAsBytes();
      final after = await AudioTagReader.read(file.path);
      expect(after.title, '新歌名');
      expect(after.artists, ['新歌手甲', '新歌手乙']);
      expect(after.album, '新专辑');
      expect(after.albumArtist, '新专辑歌手');
      expect(after.year, 2026);
      expect(after.trackNo, 12);
      expect(after.durationMs, 180000);
      // 原有封面、歌词、碟号与 freeform ReplayGain 未丢失。
      expect(after.coverMime, 'image/jpeg');
      expect(listEquals(after.cover!, before.cover!), isTrue);
      expect(after.lyrics, '原歌词第一行');
      expect(after.discNo, 1);
      expect(after.replayGainTrackDb, -6.0);
      expect(utf8.decode(written, allowMalformed: true),
          contains('原编码器原子'));

      final mdat = _findBoxesByType(written, const ['mdat']).single;
      expect(listEquals(written.sublist(mdat.payloadStart, mdat.end),
          fixture.audioPayload), isTrue);
      expect(mdat.payloadStart, isNot(fixture.mdatPayloadStart));
      expect(_readStcoFirst(written), mdat.payloadStart);
      expect(_readCo64First(written), mdat.payloadStart);
      expect(_findBoxesByType(written, const ['covr']), hasLength(1));
      expect(_findBoxesByType(written, const ['----']), hasLength(1));
      expect(temp.listSync().where((e) => e.path.contains('music-tmp')),
          isEmpty);
    });

    test('M4A：moov 位于 mdat 之后、原无 udta/meta 时插入标签且保持偏移与音频', () async {
      final fixture = _buildM4a(moovFirst: false, withExistingMeta: false);
      final file = File('${temp.path}/after_mdat.m4a');
      await file.writeAsBytes(fixture.bytes, flush: true);
      final before = await AudioTagReader.read(file.path);
      expect(before.title, isEmpty);

      final result = await AudioTagWriter.write(
        file.path,
        const LocalTagEdit(
          title: '尾部布局标题',
          artists: ['歌手α', '歌手β'],
          album: '尾部专辑',
          albumArtist: '尾部专辑歌手',
          year: 2025,
          trackNo: 4,
        ),
        backupDir: '${temp.path}/backups',
      );
      expect(await File(result.backupPath).readAsBytes(), fixture.bytes);
      final written = await file.readAsBytes();
      final after = await AudioTagReader.read(file.path);
      expect(after.title, '尾部布局标题');
      expect(after.artists, ['歌手α', '歌手β']);
      expect(after.album, '尾部专辑');
      expect(after.albumArtist, '尾部专辑歌手');
      expect(after.year, 2025);
      expect(after.trackNo, 4);
      expect(after.durationMs, 180000);
      final mdat = _findBoxesByType(written, const ['mdat']).single;
      expect(mdat.payloadStart, fixture.mdatPayloadStart);
      expect(listEquals(written.sublist(mdat.payloadStart, mdat.end),
          fixture.audioPayload), isTrue);
      // mdat 在 moov 之前，chunk offset 不应被 moov 增长带偏。
      expect(_readStcoFirst(written), fixture.stcoOffset);
      expect(_readCo64First(written), fixture.co64Offset);
      expect(_findBoxesByType(written, const ['ilst']), hasLength(1));
    });

    test('OGG Vorbis：重写注释，保留 vendor/未知字段/音频包，页 CRC 与序号自洽', () async {
      const serial = 0x11223344;
      final id = _vorbisIdPacket();
      final comment = _vorbisCommentPacket('old-vendor-vorbis', [
        'TITLE=旧标题',
        'ARTIST=旧歌手',
        'ARTIST=第二旧歌手',
        'ALBUM=旧专辑',
        'ALBUMARTIST=旧专辑歌手',
        'DATE=2018',
        'TRACKNUMBER=2',
        'CUSTOM=保留字段',
        'REPLAYGAIN_TRACK_GAIN=-5.5 dB',
      ]);
      final setup = _vorbisSetupPacket();
      final audio1 = Uint8List.fromList(
          List<int>.generate(1800, (i) => (i * 17 + 5) & 0xff));
      final audio2 = Uint8List.fromList(
          List<int>.generate(300, (i) => (i * 3 + 1) & 0xff));
      // 旧布局为常见的三个头部页（识别头 / 注释 / setup）+ 两页音频。
      // 新头部合并为两页（识别头独占第一页，注释+setup 第二页），因此后面
      // 音频页必须整体重编号并重算 CRC。
      final page0 = _packetPage(serial, 0, 0x02, 0, id);
      final page1 = _packetPage(serial, 1, 0, 0, comment);
      final page2 = _packetPage(serial, 2, 0, 0, setup);
      final page3 = _packetPage(serial, 3, 0, 44100, audio1);
      final page4 = _packetPage(serial, 4, 0, 88200, audio2);
      final oldFile = File('${temp.path}/sample.ogg');
      await oldFile.writeAsBytes(
          _concat([page0, page1, page2, page3, page4]),
          flush: true);

      final result = await AudioTagWriter.write(
        oldFile.path,
        const LocalTagEdit(
          title: '新标题 OGG',
          artists: ['歌手甲', '歌手乙'],
          album: '新专辑 OGG',
          albumArtist: '新专辑歌手 OGG',
          year: 2026,
          trackNo: 7,
        ),
        backupDir: '${temp.path}/backups',
      );
      expect(File(result.backupPath).existsSync(), isTrue);
      final written = await oldFile.readAsBytes();
      final parsed = _parseOggStrict(written);
      expect(parsed.crcOk, isTrue, reason: '所有 Ogg 页 CRC 必须正确');
      expect(parsed.sequences,
          List<int>.generate(parsed.pages.length, (i) => i));
      expect(parsed.pages.length, 4); // 识别头1页 + 注释/setup1页 + 两页音频
      expect(parsed.packets.length, 5);
      // 第 0 包为识别头，第 1 包为注释头，第 2 包为 setup，后面是音频包。
      expect(listEquals(parsed.packets[0], id), isTrue);
      expect(listEquals(parsed.packets[2], setup), isTrue);
      expect(listEquals(parsed.packets[3], audio1), isTrue);
      expect(listEquals(parsed.packets[4], audio2), isTrue,
          reason: '音频包必须原样保留');
      final entries = _vorbisCommentsOf(parsed.packets[1], 7);
      expect(entries, contains('VENDOR=old-vendor-vorbis'));
      expect(entries, contains('TITLE=新标题 OGG'));
      expect(entries, contains('ARTIST=歌手甲'));
      expect(entries, contains('ARTIST=歌手乙'));
      expect(entries, contains('ALBUM=新专辑 OGG'));
      expect(entries, contains('ALBUMARTIST=新专辑歌手 OGG'));
      expect(entries, contains('DATE=2026'));
      expect(entries, contains('TRACKNUMBER=7'));
      expect(entries, contains('CUSTOM=保留字段'));
      expect(entries, contains('REPLAYGAIN_TRACK_GAIN=-5.5 dB'));
      expect(entries.where((e) => e.startsWith('TITLE=')).length, 1);
      expect(entries.any((e) => e.contains('旧标题')), isFalse);
      // Vorbis 注释头 framing bit 保留。
      expect(parsed.packets[1].last, 1);

      final after = await AudioTagReader.read(oldFile.path);
      expect(after.title, '新标题 OGG');
      expect(after.artists, ['歌手甲', '歌手乙']);
      expect(after.album, '新专辑 OGG');
      expect(after.albumArtist, '新专辑歌手 OGG');
      expect(after.year, 2026);
      expect(after.trackNo, 7);
      expect(after.durationMs, 2000);
      expect(after.replayGainTrackDb, -5.5);
    });

    test('OGG Vorbis 与 Opus：标准三页/两页头部写回读回一致', () async {
      const serial = 0x55667788;
      final vorbisId = _vorbisIdPacket();
      final vorbisComment = _vorbisCommentPacket('vendor', [
        'TITLE=旧标题',
        'ARTIST=旧歌手',
        'ALBUM=旧专辑',
        'ALBUMARTIST=旧专辑歌手',
        'DATE=2017',
        'TRACKNUMBER=1',
        'UNKNOWN=保留',
      ]);
      final vorbisSetup = _vorbisSetupPacket();
      final vorbisAudio = Uint8List.fromList(
          List<int>.generate(700, (i) => (i * 5 + 9) & 0xff));
      final oggFile = File('${temp.path}/standard.ogg');
      await oggFile.writeAsBytes(
        _concat([
          _packetPage(serial, 0, 0x02, 0, vorbisId),
          _packetPage(serial, 1, 0, 0, vorbisComment),
          _packetPage(serial, 2, 0, 0, vorbisSetup),
          _packetPage(serial, 3, 0, 88200, vorbisAudio),
        ]),
        flush: true,
      );
      await AudioTagWriter.write(
        oggFile.path,
        const LocalTagEdit(
          title: '标准 Vorbis',
          artists: ['甲', '乙'],
          album: '专辑 V',
          albumArtist: '专辑歌手 V',
          year: 2024,
          trackNo: 11,
        ),
        backupDir: '${temp.path}/backups',
      );
      final parsedOgg = _parseOggStrict(await oggFile.readAsBytes());
      expect(parsedOgg.crcOk, isTrue);
      expect(parsedOgg.sequences,
          List<int>.generate(parsedOgg.pages.length, (i) => i));
      expect(listEquals(parsedOgg.packets.last, vorbisAudio), isTrue);
      final vorbisTag = await AudioTagReader.read(oggFile.path);
      expect(vorbisTag.title, '标准 Vorbis');
      expect(vorbisTag.artists, ['甲', '乙']);
      expect(vorbisTag.album, '专辑 V');
      expect(vorbisTag.albumArtist, '专辑歌手 V');
      expect(vorbisTag.year, 2024);
      expect(vorbisTag.trackNo, 11);
      expect(vorbisTag.durationMs, 2000);

      // .oga 扩展名复用同一套 Vorbis 重写逻辑。
      final oga = File('${temp.path}/alias.oga');
      await oga.writeAsBytes(
        _concat([
          _packetPage(serial, 0, 0x02, 0, vorbisId),
          _packetPage(serial, 1, 0, 0, vorbisComment),
          _packetPage(serial, 2, 0, 0, vorbisSetup),
        ]),
        flush: true,
      );
      await AudioTagWriter.write(
        oga.path,
        const LocalTagEdit(
          title: 'OGA 标题',
          artists: ['OGA 歌手'],
          album: '',
          albumArtist: '',
          year: 0,
          trackNo: 0,
        ),
        backupDir: '${temp.path}/backups',
      );
      expect((await AudioTagReader.read(oga.path)).title, 'OGA 标题');

      // Opus：OpusHead 单独一页 + OpusTags 一页 + 音频页。
      const opusSerial = 0x01020304;
      final opusHead = _opusHeadPacket();
      final opusTags = _opusTagsPacket('old-opus-vendor', [
        'TITLE=旧 Opus',
        'ARTIST=旧 Opus 歌手',
        'ALBUM=旧 Opus 专辑',
        'DATE=2016',
        'TRACKNUMBER=3',
        'CUSTOM_OPUS=保留',
      ]);
      final opusAudio = Uint8List.fromList(
          List<int>.generate(900, (i) => (i * 11 + 3) & 0xff));
      final opusFile = File('${temp.path}/sample.opus');
      await opusFile.writeAsBytes(
        _concat([
          _packetPage(opusSerial, 0, 0x02, 0, opusHead),
          _packetPage(opusSerial, 1, 0, 0, opusTags),
          _packetPage(opusSerial, 2, 0, 96000, opusAudio),
        ]),
        flush: true,
      );
      final opusResult = await AudioTagWriter.write(
        opusFile.path,
        const LocalTagEdit(
          title: '新 Opus',
          artists: ['Opus 甲', 'Opus 乙'],
          album: 'Opus 专辑',
          albumArtist: 'Opus 专辑歌手',
          year: 2026,
          trackNo: 8,
        ),
        backupDir: '${temp.path}/backups',
      );
      expect(File(opusResult.backupPath).existsSync(), isTrue);
      final parsedOpus = _parseOggStrict(await opusFile.readAsBytes());
      expect(parsedOpus.crcOk, isTrue);
      expect(parsedOpus.sequences,
          List<int>.generate(parsedOpus.pages.length, (i) => i));
      expect(parsedOpus.pages.length, 3);
      expect(listEquals(parsedOpus.packets[0], opusHead), isTrue);
      expect(listEquals(parsedOpus.packets[2], opusAudio), isTrue);
      final opusEntries = _vorbisCommentsOf(parsedOpus.packets[1], 8);
      expect(opusEntries, contains('VENDOR=old-opus-vendor'));
      expect(opusEntries, contains('CUSTOM_OPUS=保留'));
      expect(opusEntries, contains('TITLE=新 Opus'));
      expect(opusEntries, contains('ALBUMARTIST=Opus 专辑歌手'));
      expect(opusEntries.where((e) => e.startsWith('TITLE=')).length, 1);
      final opusTag = await AudioTagReader.read(opusFile.path);
      expect(opusTag.title, '新 Opus');
      expect(opusTag.artists, ['Opus 甲', 'Opus 乙']);
      expect(opusTag.album, 'Opus 专辑');
      expect(opusTag.albumArtist, 'Opus 专辑歌手');
      expect(opusTag.year, 2026);
      expect(opusTag.trackNo, 8);
      expect(opusTag.durationMs, 2000);
    });

    test('WAV：更新已有 LIST INFO，保留 fmt/data/内嵌 id3 与其他块并保持偶数对齐', () async {
      final data = Uint8List.fromList(
          List<int>.generate(101, (i) => (i * 19 + 7) & 0xff));
      final junk = Uint8List.fromList([1, 2, 3, 4, 5, 6, 7]);
      final embeddedId3 = Uint8List.fromList([
        0x49, 0x44, 0x33, 3, 0, 0, 0, 0, 0, 0, 0xaa, 0xbb, 0xcc,
      ]);
      final oldInfo = _wavInfoList([
        'INAM', '旧 WAV 标题',
        'IART', '旧 WAV 歌手',
        'IPRD', '旧 WAV 专辑',
        'ICRD', '2015',
        'ITRK', '2',
        'ISFT', '保留软件',
        'ICMT', '保留备注',
      ]);
      final original = _wavFile([
        _fmtChunk(),
        _wavChunk('JUNK', junk),
        _wavChunk('LIST', oldInfo),
        _wavChunk('data', data),
        _wavChunk('id3 ', embeddedId3),
      ]);
      final file = File('${temp.path}/sample.wav');
      await file.writeAsBytes(original, flush: true);
      final before = await AudioTagReader.read(file.path);
      expect(before.title, '旧 WAV 标题');
      expect(before.durationMs, 1);

      final result = await AudioTagWriter.write(
        file.path,
        const LocalTagEdit(
          title: '新 WAV 标题',
          artists: ['WAV 甲', 'WAV 乙'],
          album: '新 WAV 专辑',
          albumArtist: '新 WAV 专辑歌手',
          year: 2026,
          trackNo: 9,
        ),
        backupDir: '${temp.path}/backups',
      );
      expect(await File(result.backupPath).readAsBytes(), original);
      final written = await file.readAsBytes();
      expect(written.length.isEven, isTrue, reason: 'RIFF 块必须偶数对齐');
      final riffSize = written[4] |
          (written[5] << 8) |
          (written[6] << 16) |
          (written[7] << 24);
      expect(riffSize, written.length - 8);
      final chunks = _wavChunks(written);
      final ids = chunks.map((c) => c['id'] as String).toList();
      expect(ids, ['fmt ', 'JUNK', 'LIST', 'data', 'id3 ']);
      expect(listEquals(chunks[0]['data'] as Uint8List, _fmtChunk().sublist(8, 24)),
          isTrue);
      expect(listEquals(chunks[1]['data'] as Uint8List, junk), isTrue);
      expect(listEquals(chunks[3]['data'] as Uint8List, data), isTrue,
          reason: 'data 音频字节不能变化');
      expect(listEquals(chunks[4]['data'] as Uint8List, embeddedId3), isTrue);
      final after = await AudioTagReader.read(file.path);
      expect(after.title, '新 WAV 标题');
      expect(after.artists, ['WAV 甲', 'WAV 乙']);
      expect(after.album, '新 WAV 专辑');
      expect(after.albumArtist, '新 WAV 专辑歌手');
      expect(after.year, 2026);
      expect(after.trackNo, 9);
      expect(after.durationMs, 1);
      final infoBytes = chunks[2]['data'] as Uint8List;
      final infoText = utf8.decode(infoBytes, allowMalformed: true);
      expect(infoText, contains('保留软件'));
      expect(infoText, contains('保留备注'));
      expect(infoText, isNot(contains('旧 WAV 标题')));
    });

    test('WAV：没有 LIST INFO 时插入到 data 前并保持原有块', () async {
      final data = Uint8List.fromList(
          List<int>.generate(33, (i) => (i * 7 + 1) & 0xff));
      final id3 = Uint8List.fromList([0x49, 0x44, 0x33, 3, 0, 0, 0, 0, 0, 0]);
      final original = _wavFile([
        _fmtChunk(),
        _wavChunk('JUNK', [9, 8, 7]),
        _wavChunk('data', data),
        _wavChunk('id3 ', id3),
      ]);
      final file = File('${temp.path}/insert.wav');
      await file.writeAsBytes(original, flush: true);
      await AudioTagWriter.write(
        file.path,
        const LocalTagEdit(
          title: '插入标题',
          artists: ['插入歌手'],
          album: '插入专辑',
          albumArtist: '插入专辑歌手',
          year: 2025,
          trackNo: 3,
        ),
        backupDir: '${temp.path}/backups',
      );
      final written = await file.readAsBytes();
      final chunks = _wavChunks(written);
      final ids = chunks.map((c) => c['id'] as String).toList();
      expect(ids, ['fmt ', 'JUNK', 'LIST', 'data', 'id3 ']);
      expect(listEquals(chunks[3]['data'] as Uint8List, data), isTrue);
      expect(listEquals(chunks[4]['data'] as Uint8List, id3), isTrue);
      final riffSize = written[4] |
          (written[5] << 8) |
          (written[6] << 16) |
          (written[7] << 24);
      expect(riffSize, written.length - 8);
      expect(written.length.isEven, isTrue);
      final after = await AudioTagReader.read(file.path);
      expect(after.title, '插入标题');
      expect(after.artists, ['插入歌手']);
      expect(after.album, '插入专辑');
      expect(after.albumArtist, '插入专辑歌手');
      expect(after.year, 2025);
      expect(after.trackNo, 3);
    });
  });
}
