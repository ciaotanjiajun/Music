import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:music/src/library/encrypted_audio.dart';
import 'package:music/src/library/local_track.dart';
import 'package:music/src/library/tag_reader.dart';
import 'package:pointycastle/api.dart';
import 'package:pointycastle/block/aes.dart';
import 'package:pointycastle/block/modes/ecb.dart';

Uint8List _read(String name) =>
    Uint8List.fromList(File('test/fixtures/qmc/$name').readAsBytesSync());

Uint8List _hex(String s) => Uint8List.fromList([
      for (var i = 0; i < s.length; i += 2)
        int.parse(s.substring(i, i + 2), radix: 16)
    ]);

Uint8List _aesEncrypt(Uint8List key, Uint8List plain) {
  final pad = 16 - (plain.length % 16);
  final data = Uint8List(plain.length + pad)
    ..setAll(0, plain)
    ..fillRange(plain.length, plain.length + pad, pad);
  final cipher = ECBBlockCipher(AESEngine())..init(true, KeyParameter(key));
  final out = Uint8List(data.length);
  for (var off = 0; off < data.length; off += 16) {
    cipher.processBlock(data, off, out, off);
  }
  return out;
}

void _putU32(Uint8List buf, int off, int v) {
  buf[off] = v & 0xff;
  buf[off + 1] = (v >> 8) & 0xff;
  buf[off + 2] = (v >> 16) & 0xff;
  buf[off + 3] = (v >> 24) & 0xff;
}

/// 按 NCM 规范组一个带真实头部元数据与 KeyBox 异或音频的最小文件。
Uint8List _buildNcm({
  required Uint8List audio,
  required Map<String, Object?> meta,
}) {
  final coreKey = _hex('687a4852416d736f356b496e62617857');
  final metaKey = _hex('2331346C6A6B5F215C5D2630553C2728');
  final keyData = List<int>.generate(15, (i) => (i * 7 + 3) & 0xff);
  final keyPlain = Uint8List.fromList([
    ...List<int>.filled(17, 0x41),
    ...keyData,
  ]);
  final keyCipher = _aesEncrypt(coreKey, keyPlain).map((b) => b ^ 0x64).toList();

  final metaCipher = _aesEncrypt(
    metaKey,
    Uint8List.fromList(utf8.encode('music:${jsonEncode(meta)}')),
  );
  const prefix = "163 key(Don't modify):";
  final metaBody = [
    ...ascii.encode(prefix),
    ...ascii.encode(base64Encode(metaCipher)),
  ].map((b) => b ^ 0x63).toList();

  // 复刻 NCM KeyBox，把明文音频异或成密文。
  final box = List<int>.generate(256, (i) => i);
  var j = 0;
  for (var i = 0; i < 256; i++) {
    j = (box[i] + j + keyData[i % keyData.length]) & 0xff;
    final t = box[i];
    box[i] = box[j];
    box[j] = t;
  }
  final keyBox = Uint8List(256);
  for (var i = 0; i < 256; i++) {
    final k = (i + 1) & 0xff;
    final si = box[k];
    final sj = box[(k + si) & 0xff];
    keyBox[i] = box[(si + sj) & 0xff];
  }
  final audioCipher = Uint8List(audio.length);
  for (var i = 0; i < audio.length; i++) {
    audioCipher[i] = audio[i] ^ keyBox[i & 0xff];
  }

  final b = BytesBuilder();
  b.add([0x43, 0x54, 0x45, 0x4E, 0x46, 0x44, 0x41, 0x4D, 0, 0]);
  final len4 = Uint8List(4);
  _putU32(len4, 0, keyCipher.length);
  b.add(len4);
  b.add(keyCipher);
  _putU32(len4, 0, metaBody.length);
  b.add(len4);
  b.add(metaBody);
  b.add(Uint8List(4)); // CRC32
  b.add(Uint8List(5)); // 保留位
  _putU32(len4, 0, 0); // 封面长度
  b.add(len4);
  b.add(audioCipher);
  return b.toBytes();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('QMC 真实测试向量', () {
    test('qmc0 静态映射', () {
      final raw = _read('qmc0_static_raw.bin');
      final target = _read('qmc0_static_target.bin');
      final out = EncryptedAudio.decodeToBytes(raw, '.qmc0');
      expect(listEquals(out, target), isTrue);
    });

    test('mflac map 密钥', () {
      final raw = _read('mflac_map_raw.bin');
      final suffix = _read('mflac_map_suffix.bin');
      final input = Uint8List(raw.length + suffix.length)
        ..setAll(0, raw)
        ..setAll(raw.length, suffix);
      final target = _read('mflac_map_target.bin');
      final out = EncryptedAudio.decodeToBytes(input, '.mflac');
      expect(listEquals(out, target), isTrue);
    });

    test('mflac rc4 密钥', () {
      final raw = _read('mflac_rc4_raw.bin');
      final suffix = _read('mflac_rc4_suffix.bin');
      final input = Uint8List(raw.length + suffix.length)
        ..setAll(0, raw)
        ..setAll(raw.length, suffix);
      final target = _read('mflac_rc4_target.bin');
      final out = EncryptedAudio.decodeToBytes(input, '.mflac');
      expect(listEquals(out, target), isTrue);
    });

    test('mgg map 密钥', () {
      final raw = _read('mgg_map_raw.bin');
      final suffix = _read('mgg_map_suffix.bin');
      final input = Uint8List(raw.length + suffix.length)
        ..setAll(0, raw)
        ..setAll(raw.length, suffix);
      final target = _read('mgg_map_target.bin');
      final out = EncryptedAudio.decodeToBytes(input, '.mgg');
      expect(listEquals(out, target), isTrue);
    });

    test('扩展名识别与平台标签', () {
      expect(EncryptedAudio.isEncryptedExtension('a.NCM'), isTrue);
      expect(EncryptedAudio.isEncryptedExtension('a.mflac'), isTrue);
      expect(EncryptedAudio.isEncryptedExtension('a.flac'), isFalse);
      expect(EncryptedAudio.providerLabel('x.kwm'), contains('酷我'));
      expect(EncryptedAudio.providerLabel('x.kgm'), contains('酷狗'));
    });
  });

  group('本地各平台加密格式', () {
    test('NCM：KeyBox 流式解密 + 头部元数据读取', () async {
      final audio = Uint8List.fromList([
        ...ascii.encode('ID3'),
        ...List<int>.generate(300, (i) => (i * 13 + 7) & 0xff),
      ]);
      final ncm = _buildNcm(audio: audio, meta: {
        'musicName': '夜航',
        'artist': [
          ['林火', 1],
          ['远方', 2],
        ],
        'album': '专辑甲',
        'format': 'mp3',
        'duration': 91000,
        'bitrate': 128000,
      });
      final out = EncryptedAudio.decodeToBytes(ncm, '.ncm');
      expect(listEquals(out, audio), isTrue);

      final dir = Directory.systemTemp.createTempSync('ncm_meta_');
      addTearDown(() => dir.deleteSync(recursive: true));
      final f = File('${dir.path}/夜航.ncm')..writeAsBytesSync(ncm);
      final meta = await EncryptedAudio.readNcmMeta(f.path);
      expect(meta, isNotNull);
      expect(meta!.title, '夜航');
      expect(meta.album, '专辑甲');
      expect(meta.artists, ['林火', '远方']);
      expect(meta.durationMs, 91000);
    });

    test('KWM：32 字节轮转异或', () {
      const pre = 'MoOtOiTvINGwd2E6n0E1i7L5t2IoOoNk';
      final keyBytes = Uint8List(8)..[0] = 1;
      final keyStr = '1' * 32;
      final mask = List<int>.generate(
          32, (i) => pre.codeUnitAt(i) ^ keyStr.codeUnitAt(i));
      final plain = Uint8List.fromList(
          [...ascii.encode('fLaC'), ...List<int>.generate(700, (i) => i & 0xff)]);
      final file = Uint8List(0x400 + plain.length);
      file.setAll(0, ascii.encode('yeelion-kuwo-tme'));
      file.setAll(0x18, keyBytes);
      for (var i = 0; i < plain.length; i++) {
        file[0x400 + i] = plain[i] ^ mask[i & 0x1f];
      }
      final out = EncryptedAudio.decodeToBytes(file, '.kwm');
      expect(listEquals(out, plain), isTrue);
    });

    test('XM：ifmt 头与偏移解密', () {
      final plain = Uint8List.fromList([
        ...ascii.encode('fLaC'),
        ...List<int>.generate(120, (i) => (i * 9 + 5) & 0xff),
      ]);
      const key = 0x35;
      final file = Uint8List(0x10 + plain.length);
      file.setAll(0, ascii.encode('ifmt'));
      file.setAll(4, ascii.encode('FLAC'));
      file.setAll(8, [0xfe, 0xfe, 0xfe, 0xfe]);
      file[0x0c] = 0;
      file[0x0d] = 0;
      file[0x0e] = 0;
      file[0x0f] = key;
      for (var i = 0; i < plain.length; i++) {
        file[0x10 + i] = ((plain[i] ^ 0xff) + key) & 0xff;
      }
      final out = EncryptedAudio.decodeToBytes(file, '.xm');
      expect(listEquals(out, plain), isTrue);
      expect(EncryptedAudio.sniffExtension(out), 'flac');
    });

    test('TM：补 ftyp 头并识别为 m4a', () {
      final raw = Uint8List.fromList(
          [...List<int>.generate(32, (i) => 0xaa), ...List<int>.generate(64, (i) => i)]);
      final out = EncryptedAudio.decodeToBytes(raw, '.tm2');
      expect(listEquals(out.sublist(0, 8), [0, 0, 0, 0x20, 0x66, 0x74, 0x79, 0x70]),
          isTrue);
      expect(listEquals(out.sublist(8), raw.sublist(8)), isTrue);
      expect(EncryptedAudio.sniffExtension(out), 'm4a');
    });
  });

  group('首页扫描不被加密解码拖住', () {
    test('allowEncryptedDecode=false 时扫描只读占位，不落解码缓存', () async {
      final dir = Directory.systemTemp.createTempSync('music_enc_scan_');
      addTearDown(() {
        try {
          dir.deleteSync(recursive: true);
        } catch (_) {}
      });
      final raw = _read('mflac_map_raw.bin');
      final suffix = _read('mflac_map_suffix.bin');
      final file = File('${dir.path}${Platform.pathSeparator}歌手 - 歌名.mflac')
        ..writeAsBytesSync([...raw, ...suffix]);
      final cacheDir = '${dir.path}${Platform.pathSeparator}decoded';
      final tag = await AudioTagReader.read(
        file.path,
        decodeCacheDir: cacheDir,
        allowEncryptedDecode: false,
      );
      expect(tag.title, isEmpty);
      expect(tag.artists, isEmpty);
      expect(File(cacheDir).existsSync(), isFalse);

      final decoded = await AudioTagReader.read(
        file.path,
        decodeCacheDir: cacheDir,
      );
      expect(decoded.title, '岁月如歌');
      expect(Directory(cacheDir).listSync().whereType<File>(), isNotEmpty);
    });

    test('tagPending 随 LocalTrack JSON 往返保留', () {
      const track = LocalTrack(
        path: r'C:\Music\a.mflac',
        title: 'a',
        tagPending: true,
      );
      final back = LocalTrack.fromJson(track.toJson());
      expect(back, isNotNull);
      expect(back!.tagPending, isTrue);
      const done = LocalTrack(path: r'C:\Music\a.mflac', title: 'a');
      expect(LocalTrack.fromJson(done.toJson())!.tagPending, isFalse);
    });
  });
}