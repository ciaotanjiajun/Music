import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:music/src/library/encrypted_audio.dart';

const List<int> _vprHeader = [
  0x05, 0x28, 0xBC, 0x96, 0xE9, 0xE4, 0x5A, 0x43,
  0x91, 0xAA, 0xBD, 0xD0, 0x7A, 0xF5, 0x36, 0x31,
];
const List<int> _kgmHeader = [
  0x7C, 0xD5, 0x32, 0xEB, 0x86, 0x02, 0x7F, 0x4B,
  0xA8, 0xAF, 0xA6, 0x8E, 0x0F, 0xFF, 0x99, 0x14,
];
const List<int> _vprMaskDiff = [
  0x25, 0xDF, 0xE8, 0xA6, 0x75, 0x1E, 0x75, 0x0E,
  0x2F, 0x80, 0xF3, 0x2D, 0xB8, 0xB6, 0xE3, 0x11, 0x00,
];
// 与实现相同的 272 字节预处理表（测试独立拷贝一份，避免依赖私有常量）。
const List<int> _preDef = [
  0xb8, 0xd5, 0x3d, 0xb2, 0xe9, 0xaf, 0x78, 0x8c,
  0x83, 0x33, 0x71, 0x51, 0x76, 0xa0, 0xcd, 0x37,
  0x2f, 0x3e, 0x35, 0x8d, 0xa9, 0xbe, 0x98, 0xb7,
  0xe7, 0x8c, 0x22, 0xce, 0x5a, 0x61, 0xdf, 0x68,
  0x69, 0x89, 0xfe, 0xa5, 0xb6, 0xde, 0xa9, 0x77,
  0xfc, 0xc8, 0xbd, 0xbd, 0xe5, 0x6d, 0x3e, 0x5a,
  0x36, 0xef, 0x69, 0x4e, 0xbe, 0xe1, 0xe9, 0x66,
  0x1c, 0xf3, 0xd9, 0x02, 0xb6, 0xf2, 0x12, 0x9b,
  0x44, 0xd0, 0x6f, 0xb9, 0x35, 0x89, 0xb6, 0x46,
  0x6d, 0x73, 0x82, 0x06, 0x69, 0xc1, 0xed, 0xd7,
  0x85, 0xc2, 0x30, 0xdf, 0xa2, 0x62, 0xbe, 0x79,
  0x2d, 0x62, 0x62, 0x3d, 0x0d, 0x7e, 0xbe, 0x48,
  0x89, 0x23, 0x02, 0xa0, 0xe4, 0xd5, 0x75, 0x51,
  0x32, 0x02, 0x53, 0xfd, 0x16, 0x3a, 0x21, 0x3b,
  0x16, 0x0f, 0xc3, 0xb2, 0xbb, 0xb3, 0xe2, 0xba,
  0x3a, 0x3d, 0x13, 0xec, 0xf6, 0x01, 0x45, 0x84,
  0xa5, 0x70, 0x0f, 0x93, 0x49, 0x0c, 0x64, 0xcd,
  0x31, 0xd5, 0xcc, 0x4c, 0x07, 0x01, 0x9e, 0x00,
  0x1a, 0x23, 0x90, 0xbf, 0x88, 0x1e, 0x3b, 0xab,
  0xa6, 0x3e, 0xc4, 0x73, 0x47, 0x10, 0x7e, 0x3b,
  0x5e, 0xbc, 0xe3, 0x00, 0x84, 0xff, 0x09, 0xd4,
  0xe0, 0x89, 0x0f, 0x5b, 0x58, 0x70, 0x4f, 0xfb,
  0x65, 0xd8, 0x5c, 0x53, 0x1b, 0xd3, 0xc8, 0xc6,
  0xbf, 0xef, 0x98, 0xb0, 0x50, 0x4f, 0x0f, 0xea,
  0xe5, 0x83, 0x58, 0x8c, 0x28, 0x2c, 0x84, 0x67,
  0xcd, 0xd0, 0x9e, 0x47, 0xdb, 0x27, 0x50, 0xca,
  0xf4, 0x63, 0x63, 0xe8, 0x97, 0x7f, 0x1b, 0x4b,
  0x0c, 0xc2, 0xc1, 0x21, 0x4c, 0xcc, 0x58, 0xf5,
  0x94, 0x52, 0xa3, 0xf3, 0xd3, 0xe0, 0x68, 0xf4,
  0x00, 0x23, 0xf3, 0x5e, 0x0a, 0x7b, 0x93, 0xdd,
  0xab, 0x12, 0xb2, 0x13, 0xe8, 0x84, 0xd7, 0xa7,
  0x9f, 0x0f, 0x32, 0x4c, 0x55, 0x1d, 0x04, 0x36,
  0x52, 0xdc, 0x03, 0xf3, 0xf9, 0x4e, 0x42, 0xe9,
  0x3d, 0x61, 0xef, 0x7c, 0xb6, 0xb3, 0x93, 0x50,
];

Uint8List _headerBytes({
  required bool isVpr,
  required int headerLen,
  required List<int> key16,
}) {
  final h = Uint8List(headerLen);
  h.setRange(0, 16, isVpr ? _vprHeader : _kgmHeader);
  h[0x10] = headerLen & 0xff;
  h[0x11] = (headerLen >> 8) & 0xff;
  h[0x12] = (headerLen >> 16) & 0xff;
  h[0x13] = (headerLen >> 24) & 0xff;
  h.setRange(0x1c, 0x2c, key16);
  return h;
}

int _f(int x) => ((x ^ ((x & 0x0f) << 4)) & 0xff);

/// 生成指定全局范围的密文块；和实现的解密流程严格互为逆运算。
Uint8List _encryptRange(
  List<int> plain,
  int globalStart, {
  required bool isVpr,
  required List<int> key16,
  required List<int> mask,
}) {
  final out = Uint8List(plain.length);
  for (var i = 0; i < plain.length; i++) {
    final g = globalStart + i;
    final ki = g % 17;
    final key = ki < 16 ? key16[ki] : 0; // key1[16] 固定为 0
    final pre = _preDef[g % 272];
    final msk = _f(pre ^ mask[g >> 4]);
    var target = plain[i] ^ msk;
    if (isVpr) target ^= _vprMaskDiff[ki];
    out[i] = _f(target) ^ key;
  }
  return out;
}

int _plainByte(int i) {
  const magic = [0x49, 0x44, 0x33]; // "ID3"
  if (i < magic.length) return magic[i];
  return (i * 29 + (i >> 8) * 7 + 5) & 0xff;
}

Uint8List _plainRange(int start, int len) {
  final out = Uint8List(len);
  for (var i = 0; i < len; i++) {
    out[i] = _plainByte(start + i);
  }
  return out;
}

Future<void> _writeEncryptedSmall({
  required String path,
  required bool isVpr,
  required int audioLen,
  required List<int> key16,
  required List<int> mask,
  int headerLen = 0x40,
}) async {
  final header = _headerBytes(
      isVpr: isVpr, headerLen: headerLen, key16: key16);
  final plain = _plainRange(0, audioLen);
  final cipher = _encryptRange(
    plain,
    0,
    isVpr: isVpr,
    key16: key16,
    mask: mask,
  );
  await File(path).writeAsBytes([...header, ...cipher], flush: true);
}

void main() {
  late Directory temp;
  setUp(() async {
    temp = await Directory.systemTemp.createTemp('music_kgm_stream_');
  });
  tearDown(() async {
    try {
      if (await temp.exists()) await temp.delete(recursive: true);
    } catch (_) {}
  });

  List<int> key16() => List<int>.generate(16, (i) => 0x40 + i * 3);
  List<int> smallMask(int audioLen) =>
      List<int>.generate((audioLen + 15) >> 4,
          (i) => (i * 53 + 0x17) & 0xff);

  test('小样本 KGM/VPR 流式解密与旧 decodeToBytes 逐字节一致', () async {
    const audioLen = 5003;
    final key = key16();
    final mask = smallMask(audioLen);
    for (final isVpr in [false, true]) {
      final ext = isVpr ? '.vpr' : '.kgm';
      final source = '${temp.path}/small$ext';
      await _writeEncryptedSmall(
        path: source,
        isVpr: isVpr,
        audioLen: audioLen,
        key16: key,
        mask: mask,
      );
      final cipher = await File(source).readAsBytes();
      final legacy = EncryptedAudio.decodeToBytes(
        cipher,
        ext,
        kgmMask: Uint8List.fromList(mask),
      );
      final out = '${temp.path}/small_$isVpr.out';
      final sniffed = await EncryptedAudio.decodeStreamingToFile(
        sourcePath: source,
        outputPath: out,
        kgmMask: Uint8List.fromList(mask),
        chunkSize: 333, // 故意不按 16/17/272 对齐，验证全局偏移
      );
      expect(sniffed, 'mp3');
      final streamed = await File(out).readAsBytes();
      expect(streamed.length, legacy.length);
      expect(streamed, legacy);
      expect(streamed.sublist(0, 3), [0x49, 0x44, 0x33]);
    }
  });

  test('大于 64MB 的合成 KGM 流式解密完成且内容正确，不整文件常驻内存', () async {
    const audioLen = 65 * 1024 * 1024 + 123; // 超过旧的 64MB 限制
    final key = key16();
    final mask = Uint8List((audioLen + 15) >> 4);
    for (var i = 0; i < mask.length; i++) {
      mask[i] = (i * 37 + 0x5a) & 0xff;
    }
    final source = File('${temp.path}/big.kgm');
    final header = _headerBytes(isVpr: false, headerLen: 0x40, key16: key);
    final raf = await source.open(mode: FileMode.write);
    try {
      await raf.writeFrom(header);
      const chunk = 1024 * 1024;
      var global = 0;
      while (global < audioLen) {
        final n = audioLen - global < chunk ? audioLen - global : chunk;
        final plain = _plainRange(global, n);
        final cipher = _encryptRange(
          plain,
          global,
          isVpr: false,
          key16: key,
          mask: mask,
        );
        await raf.writeFrom(cipher);
        global += n;
      }
      await raf.flush();
    } finally {
      await raf.close();
    }
    expect(await source.length(), 0x40 + audioLen);

    final outPath = '${temp.path}/big.decoded.mp3';
    final ext = await EncryptedAudio.decodeStreamingToFile(
      sourcePath: source.path,
      outputPath: outPath,
      kgmMask: mask,
      chunkSize: 1024 * 1024,
    );
    expect(ext, 'mp3');
    expect(await File(outPath).length(), audioLen);
    // 分块读回校验，测试进程也不整文件读入内存。
    final decoded = await File(outPath).open();
    try {
      const chunk = 1024 * 1024;
      var global = 0;
      while (global < audioLen) {
        final n = audioLen - global < chunk ? audioLen - global : chunk;
        final got = await decoded.read(n);
        expect(got.length, n);
        for (var i = 0; i < n; i++) {
          final expected = _plainByte(global + i);
          if (got[i] != expected) {
            fail('偏移 ${global + i} 解密结果不匹配：'
                'got=${got[i]} expected=$expected');
          }
        }
        global += n;
      }
      expect((await decoded.read(1)).length, 0);
    } finally {
      await decoded.close();
    }
    await source.delete();
  }, timeout: const Timeout(Duration(minutes: 2)));

  test('ensureDecoded 缓存键包含路径/大小/修改时间，已有缓存复用，失败不破坏旧缓存', () async {
    const audioLen = 3000;
    final key = key16();
    final mask = smallMask(audioLen);
    final maskFile = File('${temp.path}/kgm.mask');
    await maskFile.writeAsBytes(mask, flush: true);
    final source = '${temp.path}/song.kgm';
    await _writeEncryptedSmall(
      path: source,
      isVpr: false,
      audioLen: audioLen,
      key16: key,
      mask: mask,
    );
    final cacheDir = '${temp.path}/cache';
    final first = await EncryptedAudio.ensureDecoded(
      source,
      cacheDir: cacheDir,
      kgmMaskPath: maskFile.path,
    );
    expect(first.endsWith('.mp3'), isTrue);
    final firstBytes = await File(first).readAsBytes();
    expect(firstBytes, _plainRange(0, audioLen));
    // 第二次直接命中缓存，不再读取 mask 也能返回。
    await maskFile.delete();
    final second = await EncryptedAudio.ensureDecoded(
      source,
      cacheDir: cacheDir,
      kgmMaskPath: maskFile.path,
    );
    expect(second, first);

    // 恢复 mask 文件后修改源文件（长度变化）使缓存失效；同时让它变成损坏文件头。
    await maskFile.writeAsBytes(mask, flush: true);
    final broken = await File(source).readAsBytes();
    broken[0] = broken[0] ^ 0xff;
    await File(source).writeAsBytes([...broken, 1], flush: true);
    await expectLater(
      EncryptedAudio.ensureDecoded(
        source,
        cacheDir: cacheDir,
        kgmMaskPath: maskFile.path,
      ),
      throwsA(isA<EncryptedAudioException>()),
    );
    // 旧缓存完好，缓存目录没有残留 .part。
    expect(await File(first).exists(), isTrue);
    expect(await File(first).readAsBytes(), firstBytes);
    final leftovers = Directory(cacheDir)
        .listSync()
        .where((e) => e.path.endsWith('.part'))
        .toList();
    expect(leftovers, isEmpty);
  });

  test('不完整文件头、mask 不足、写入失败均报错且清理临时文件', () async {
    final key = key16();
    final maskFile = File('${temp.path}/kgm.mask');
    await maskFile.writeAsBytes(smallMask(300), flush: true);
    final cacheDir = '${temp.path}/cache';

    // 1) 不完整文件头
    final shortFile = File('${temp.path}/short.kgm');
    await shortFile.writeAsBytes(List<int>.filled(20, 0), flush: true);
    final out1 = '${temp.path}/short.out';
    await expectLater(
      EncryptedAudio.decodeStreamingToFile(
        sourcePath: shortFile.path,
        outputPath: out1,
        kgmMask: Uint8List.fromList(smallMask(300)),
      ),
      throwsA(isA<EncryptedAudioException>()),
    );
    expect(await File(out1).exists(), isFalse);
    await expectLater(
      EncryptedAudio.ensureDecoded(
        shortFile.path,
        cacheDir: cacheDir,
        kgmMaskPath: maskFile.path,
      ),
      throwsA(isA<EncryptedAudioException>()),
    );
    expect(Directory(cacheDir).listSync().where((e) => e.path.endsWith('.part')),
        isEmpty);

    // 2) mask 不足
    final validFile = File('${temp.path}/valid.kgm');
    await _writeEncryptedSmall(
      path: validFile.path,
      isVpr: false,
      audioLen: 300,
      key16: key,
      mask: smallMask(300),
    );
    final out2 = '${temp.path}/mask_short.out';
    await expectLater(
      EncryptedAudio.decodeStreamingToFile(
        sourcePath: validFile.path,
        outputPath: out2,
        kgmMask: Uint8List.fromList([1, 2, 3]),
      ),
      throwsA(isA<EncryptedAudioException>().having(
        (e) => e.message,
        'message',
        contains('mask'),
      )),
    );
    expect(await File(out2).exists(), isFalse);
    final badMask = File('${temp.path}/bad.mask');
    await badMask.writeAsBytes([1, 2, 3], flush: true);
    await expectLater(
      EncryptedAudio.ensureDecoded(
        validFile.path,
        cacheDir: cacheDir,
        kgmMaskPath: badMask.path,
      ),
      throwsA(isA<EncryptedAudioException>()),
    );
    expect(
        Directory(cacheDir).listSync().where((e) => e.path.endsWith('.part')),
        isEmpty);

    // 3) 写入目标无效（不存在的父目录）时不留下临时文件和半成品。
    final out3 = '${temp.path}/missing_dir/nested/out.mp3';
    await expectLater(
      EncryptedAudio.decodeStreamingToFile(
        sourcePath: validFile.path,
        outputPath: out3,
        kgmMask: Uint8List.fromList(smallMask(300)),
      ),
      throwsA(isA<FileSystemException>()),
    );
    expect(await File(out3).exists(), isFalse);
    expect(await File('${temp.path}/missing_dir').exists(), isFalse);
    // 正常路径仍能成功，说明失败没有污染后续缓存流程。
    final ok = await EncryptedAudio.ensureDecoded(
      validFile.path,
      cacheDir: cacheDir,
      kgmMaskPath: maskFile.path,
    );
    expect(await File(ok).readAsBytes(), _plainRange(0, 300));
  });
}
