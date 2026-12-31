/// 本地加密音频格式解析与解码（纯 Dart，无原生依赖）。
///
/// 支持：
/// - 网易云音乐 `.ncm`（AES-128-ECB 元数据/密钥 + KeyBox 流式异或）
/// - QQ 音乐/QQ 音乐伴侣 `.qmc0/.qmc2/.qmc3/.qmcflac/.qmcogg/.mflac/.mflac0/
///   .mgg/.mgg0/.mgg1/.mggl/.tkm/.bkcmp3/.bkcflac` 及十六进制后缀变体
///   （QMCv1 静态映射 / QMCv2 Map / RC4 密钥，含 TEA 密钥解包）
/// - 酷我音乐 `.kwm`（KeyBox 32 字节轮转异或）
/// - 酷狗音乐 `.kgm/.kgma/.vpr`（4 MB MaskV2 + 17 字节 Key）
/// - 虾米音乐 `.xm`（ifmt 头 + 字节偏移解密）
/// - QQ 音乐 iOS `.tm2/.tm6`（补 ftyp 头为 m4a）与 `.tm0/.tm3`（原始 mp3）
///
/// 仅用于解码用户本地已有的加密文件供播放器播放，不修改源文件；解码结果落到
/// 应用缓存目录（同一文件按路径+大小+修改时间缓存一次），扫描标签与播放共用。
library;

import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:pointycastle/api.dart';
import 'package:pointycastle/block/aes.dart';
import 'package:pointycastle/block/modes/ecb.dart';

class EncryptedAudioException implements Exception {
  const EncryptedAudioException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// 加密文件头里携带的元数据（目前用于 NCM 快速读标签，不整首解码）。
class EncryptedHeaderMeta {
  const EncryptedHeaderMeta({
    this.title = '',
    this.artists = const [],
    this.album = '',
    this.durationMs = 0,
    this.bitrate = 0,
    this.format = '',
    this.cover,
  });

  final String title;
  final List<String> artists;
  final String album;
  final int durationMs;
  final int bitrate;
  final String format;
  final Uint8List? cover;

  bool get hasText =>
      title.isNotEmpty || artists.isNotEmpty || album.isNotEmpty || cover != null;
}

class _Decoded {
  const _Decoded(this.bytes, this.ext);
  final Uint8List bytes;
  final String ext;
}

class EncryptedAudio {
  static const Set<String> extensions = <String>{
    '.ncm',
    '.qmc0',
    '.qmc2',
    '.qmc3',
    '.qmcflac',
    '.qmcogg',
    '.mflac',
    '.mflac0',
    '.mgg',
    '.mgg0',
    '.mgg1',
    '.mggl',
    '.tkm',
    '.bkcmp3',
    '.bkcflac',
    '.666c6163',
    '.6d7033',
    '.6f6767',
    '.6d3461',
    '.776176',
    '.kwm',
    '.kgm',
    '.kgma',
    '.vpr',
    '.xm',
    '.tm0',
    '.tm2',
    '.tm3',
    '.tm6',
  };

  static const Map<String, String> _outerToExt = <String, String>{
    '.qmc0': 'mp3',
    '.qmc3': 'mp3',
    '.qmc2': 'ogg',
    '.qmcflac': 'flac',
    '.qmcogg': 'ogg',
    '.mflac': 'flac',
    '.mflac0': 'flac',
    '.mgg': 'ogg',
    '.mgg0': 'ogg',
    '.mgg1': 'ogg',
    '.mggl': 'ogg',
    '.tkm': 'm4a',
    '.bkcmp3': 'mp3',
    '.bkcflac': 'flac',
    '.666c6163': 'flac',
    '.6d7033': 'mp3',
    '.6f6767': 'ogg',
    '.6d3461': 'm4a',
    '.776176': 'wav',
    '.tm0': 'mp3',
    '.tm3': 'mp3',
    '.tm2': 'm4a',
    '.tm6': 'm4a',
  };

  static const Map<String, String> providerNames = <String, String>{
    '.ncm': '网易云音乐 NCM',
    '.qmc0': 'QQ 音乐 QMC',
    '.qmc2': 'QQ 音乐 QMC',
    '.qmc3': 'QQ 音乐 QMC',
    '.qmcflac': 'QQ 音乐 QMC',
    '.qmcogg': 'QQ 音乐 QMC',
    '.mflac': 'QQ 音乐 MFLAC',
    '.mflac0': 'QQ 音乐 MFLAC',
    '.mgg': 'QQ 音乐 MGG',
    '.mgg0': 'QQ 音乐 MGG',
    '.mgg1': 'QQ 音乐 MGG',
    '.mggl': 'QQ 音乐 MGG',
    '.tkm': 'QQ 音乐 TKM',
    '.bkcmp3': 'Moo 音乐 BKC',
    '.bkcflac': 'Moo 音乐 BKC',
    '.666c6163': 'QQ 微云加密',
    '.6d7033': 'QQ 微云加密',
    '.6f6767': 'QQ 微云加密',
    '.6d3461': 'QQ 微云加密',
    '.776176': 'QQ 微云加密',
    '.kwm': '酷我音乐 KWM',
    '.kgm': '酷狗音乐 KGM',
    '.kgma': '酷狗音乐 KGM',
    '.vpr': '酷狗音乐 VPR',
    '.xm': '虾米音乐 XM',
    '.tm0': 'QQ 音乐 TM',
    '.tm2': 'QQ 音乐 TM',
    '.tm3': 'QQ 音乐 TM',
    '.tm6': 'QQ 音乐 TM',
  };

  static String _ext(String path) {
    final dot = path.lastIndexOf('.');
    return dot < 0 ? '' : path.substring(dot).toLowerCase();
  }

  static bool isEncryptedExtension(String path) =>
      extensions.contains(_ext(path));

  /// 播放侧配置（main 启动时在数据目录就绪后设置）。
  static String playbackCacheDir = '';
  static String playbackKgmMaskPath = '';

  /// 播放器调用：加密文件先解码到缓存再返回普通音频路径；普通文件原样返回。
  static Future<String> resolveForPlayback(String path) {
    if (!isEncryptedExtension(path)) return Future<String>.value(path);
    if (playbackCacheDir.isEmpty) {
      throw const EncryptedAudioException('解码缓存目录尚未初始化');
    }
    return ensureDecoded(
      path,
      cacheDir: playbackCacheDir,
      kgmMaskPath: playbackKgmMaskPath.isEmpty ? null : playbackKgmMaskPath,
    );
  }

  /// 界面展示用：`网易云音乐 NCM` 等；普通格式返回空串。
  static String providerLabel(String path) => providerNames[_ext(path)] ?? '';

  static Future<EncryptedHeaderMeta?> readNcmMeta(String path) async {
    if (_ext(path) != '.ncm') return null;
    RandomAccessFile? raf;
    try {
      final f = File(path);
      final len = await f.length();
      if (len < 32) return null;
      raf = await f.open();
      final magic = await raf.read(8);
      if (!_bytesEq(magic, _ncmMagic)) return null;
      await raf.setPosition(10);
      final keyLenBytes = await raf.read(4);
      final keyLen = _u32le(keyLenBytes, 0);
      if (keyLen <= 0 || keyLen > 1024 * 1024) return null;
      final keyCipher = await raf.read(keyLen);
      final keyPlain = _aesEcbDecrypt(_ncmCoreKey, _xor(keyCipher, 0x64));
      if (keyPlain.length <= 17) return null;
      final metaLenBytes = await raf.read(4);
      final metaLen = _u32le(metaLenBytes, 0);
      if (metaLen == 0) return null; // 新客户端不写元数据：交给整首解码读音频头
      if (metaLen > 8 * 1024 * 1024) return null;
      final metaCipher = await raf.read(metaLen);
      final meta = _parseNcmMeta(metaCipher);
      if (meta == null) return null;

      Uint8List? cover;
      try {
        final afterMeta = 10 +
            4 +
            keyLen +
            4 +
            metaLen;
        await raf.setPosition(afterMeta + 9);
        final imgLenBytes = await raf.read(4);
        if (imgLenBytes.length == 4) {
          final imgLen = _u32le(imgLenBytes, 0);
          if (imgLen > 0 && imgLen <= 32 * 1024 * 1024 &&
              afterMeta + 13 + imgLen <= len) {
            cover = await raf.read(imgLen);
          }
        }
      } catch (_) {
        cover = null;
      }
      final title = (meta['musicName'] ?? '').toString().trim();
      final album = (meta['album'] ?? '').toString().trim();
      final artists = <String>[];
      final rawArtists = meta['artist'];
      if (rawArtists is List) {
        for (final a in rawArtists) {
          if (a is List && a.isNotEmpty) {
            final s = a.first?.toString().trim() ?? '';
            if (s.isNotEmpty && !artists.contains(s)) artists.add(s);
          } else if (a is String) {
            final s = a.trim();
            if (s.isNotEmpty && !artists.contains(s)) artists.add(s);
          }
        }
      }
      final duration = meta['duration'];
      final bitrate = meta['bitrate'];
      final format = (meta['format'] ?? '').toString().toLowerCase();
      return EncryptedHeaderMeta(
        title: title,
        artists: artists,
        album: album,
        durationMs: duration is num ? duration.round() : 0,
        bitrate: bitrate is num ? bitrate.round() : 0,
        format: format,
        cover: cover,
      );
    } catch (_) {
      return null;
    } finally {
      try {
        await raf?.close();
      } catch (_) {}
    }
  }

  /// 将加密文件解码到缓存目录并返回可直接交给播放器的普通音频文件路径。
  /// 非加密文件原样返回。同一输入并发调用只解码一次。
  static final Map<String, Future<String>> _inflight = <String, Future<String>>{};

  static Future<String> ensureDecoded(
    String path, {
    required String cacheDir,
    String? kgmMaskPath,
  }) {
    if (!isEncryptedExtension(path)) return Future<String>.value(path);
    final key = '${path.toLowerCase()}\u0000$cacheDir';
    final running = _inflight[key];
    if (running != null) return running;
    final task = _ensureDecodedInner(path,
        cacheDir: cacheDir, kgmMaskPath: kgmMaskPath);
    _inflight[key] = task;
    return task.whenComplete(() {
      if (identical(_inflight[key], task)) _inflight.remove(key);
    });
  }

  static Future<String> _ensureDecodedInner(
    String path, {
    required String cacheDir,
    String? kgmMaskPath,
  }) async {
    final outer = _ext(path);
    final file = File(path);
    if (!await file.exists()) {
      throw EncryptedAudioException('文件不存在：$path');
    }
    final stat = await file.stat();
    final dir = Directory(cacheDir);
    if (!await dir.exists()) {
      try {
        await dir.create(recursive: true);
      } catch (_) {}
    }
    final hash = _cacheKey(path, stat.size, stat.modified.millisecondsSinceEpoch);
    for (final ext in _candidateExts(outer)) {
      final cached = File('$cacheDir${Platform.pathSeparator}$hash.$ext');
      try {
        if (await cached.exists() && await cached.length() > 0) {
          return cached.path;
        }
      } catch (_) {}
    }

    // KGM/VPR：文件可能远大于 64MB，不能整文件读入内存；流式解密到缓存
    // 临时 `.part` 文件，成功后按嗅探出的真实扩展名原子改名。
    if (outer == '.kgm' || outer == '.kgma' || outer == '.vpr') {
      if (kgmMaskPath == null || kgmMaskPath.isEmpty) {
        throw const EncryptedAudioException('缺少酷狗解密资源 kgm.mask');
      }
      final mask = await File(kgmMaskPath).readAsBytes();
      final tmp = File(
          '$cacheDir${Platform.pathSeparator}.$hash.$pid.${DateTime.now().microsecondsSinceEpoch}.part');
      try {
        final ext = await decodeStreamingToFile(
          sourcePath: path,
          outputPath: tmp.path,
          kgmMask: mask,
        );
        final targetPath =
            '$cacheDir${Platform.pathSeparator}$hash.${ext.isEmpty ? 'mp3' : ext}';
        try {
          await tmp.rename(targetPath);
        } catch (_) {
          final target = File(targetPath);
          if (await target.exists() && await target.length() > 0) {
            try {
              await tmp.delete();
            } catch (_) {}
            return target.path;
          }
          rethrow;
        }
        return targetPath;
      } catch (_) {
        try {
          if (await tmp.exists()) await tmp.delete();
        } catch (_) {}
        rethrow;
      }
    }

    final raw = await file.readAsBytes();
    final decoded = _decodeBytes(raw, outer);
    final ext = decoded.ext.isEmpty
        ? _sniffAudioExt(decoded.bytes, 0, _outerToExt[outer] ?? '')
        : decoded.ext;
    final targetPath = '$cacheDir${Platform.pathSeparator}$hash.$ext';
    final tmp = File(
        '$targetPath.${pid}_${DateTime.now().microsecondsSinceEpoch}.part');
    try {
      await tmp.writeAsBytes(decoded.bytes, flush: true);
      try {
        await tmp.rename(targetPath);
      } catch (_) {
        final target = File(targetPath);
        if (await target.exists() && await target.length() > 0) {
          try {
            await tmp.delete();
          } catch (_) {}
          return target.path;
        }
        rethrow;
      }
      return targetPath;
    } catch (_) {
      try {
        if (await tmp.exists()) await tmp.delete();
      } catch (_) {}
      rethrow;
    }
  }

  /// 流式解密酷狗 KGM/KGMA/VPR 到 [outputPath]，返回嗅探出的音频扩展名。
  ///
  /// 只按固定区块读取密文并写出明文，内存占用与文件大小无关；所有区块共用
  /// 全局音频偏移计算 key1 / MaskV2 / VPR maskDiff。失败时删除未完成的输出。
  static Future<String> decodeStreamingToFile({
    required String sourcePath,
    required String outputPath,
    Uint8List? kgmMask,
    String? kgmMaskPath,
    int chunkSize = 1024 * 1024,
  }) async {
    final outer = _ext(sourcePath);
    if (outer != '.kgm' && outer != '.kgma' && outer != '.vpr') {
      throw EncryptedAudioException('不支持的流式解密格式：$outer');
    }
    final isVpr = outer == '.vpr';
    final mask = kgmMask ??
        (kgmMaskPath != null && kgmMaskPath.isNotEmpty
            ? await File(kgmMaskPath).readAsBytes()
            : null);
    if (mask == null || mask.isEmpty) {
      throw const EncryptedAudioException('缺少酷狗解密资源 kgm.mask');
    }
    RandomAccessFile? input;
    RandomAccessFile? output;
    var outputCreated = false;
    try {
      final source = File(sourcePath);
      final sourceLen = await source.length();
      if (sourceLen < 0x2c) {
        throw const EncryptedAudioException('不是有效的 KGM/VPR 文件');
      }
      input = await source.open();
      final head = await input.read(0x2c);
      final header = isVpr ? _vprHeader : _kgmHeader;
      if (head.length < 0x2c || !_bytesEqPrefix(head, header)) {
        throw const EncryptedAudioException('不是有效的 KGM/VPR 文件');
      }
      final headerLen = _u32le(head, 0x10);
      if (headerLen < 0x20 || headerLen >= sourceLen) {
        throw const EncryptedAudioException('KGM 文件头长度异常');
      }
      final key1 = Uint8List(17)..setRange(0, 16, head.sublist(0x1c, 0x2c));
      final audioLen = sourceLen - headerLen;
      final requiredMask = (audioLen + 15) >> 4;
      if (mask.length < requiredMask) {
        throw const EncryptedAudioException('酷狗 mask 数据不完整');
      }
      await input.setPosition(headerLen);
      output = await File(outputPath).open(mode: FileMode.write);
      outputCreated = true;
      final step = chunkSize < 16 ? 16 : chunkSize;
      var global = 0;
      var remaining = audioLen;
      String? sniffed;
      while (remaining > 0) {
        final want = remaining < step ? remaining : step;
        final chunk = await input.read(want);
        if (chunk.isEmpty) {
          throw const EncryptedAudioException('KGM 文件内容不完整');
        }
        var keyIdx = global % 17;
        var preIdx = global % 272;
        var maskIdx = global >> 4;
        var sub = global & 15;
        for (var i = 0; i < chunk.length; i++) {
          var med8 = key1[keyIdx] ^ chunk[i];
          med8 = (med8 ^ ((med8 & 0x0f) << 4)) & 0xff;
          var msk8 = _kgmMaskPreDef[preIdx] ^ mask[maskIdx];
          msk8 = (msk8 ^ ((msk8 & 0x0f) << 4)) & 0xff;
          var plain = (med8 ^ msk8) & 0xff;
          if (isVpr) plain ^= _vprMaskDiff[keyIdx];
          chunk[i] = plain;
          keyIdx++;
          if (keyIdx == 17) keyIdx = 0;
          preIdx++;
          if (preIdx == 272) preIdx = 0;
          sub++;
          if (sub == 16) {
            sub = 0;
            maskIdx++;
          }
        }
        if (sniffed == null && chunk.isNotEmpty) {
          sniffed = _sniffAudioExt(chunk, 0, 'mp3');
        }
        await output.writeFrom(chunk);
        global += chunk.length;
        remaining -= chunk.length;
      }
      await output.flush();
      await output.close();
      output = null;
      return sniffed ?? 'mp3';
    } catch (_) {
      try {
        await output?.close();
      } catch (_) {}
      if (outputCreated) {
        try {
          final f = File(outputPath);
          if (await f.exists()) await f.delete();
        } catch (_) {}
      }
      rethrow;
    } finally {
      try {
        await input?.close();
      } catch (_) {}
    }
  }

  static List<String> _candidateExts(String outer) {
    final known = _outerToExt[outer];
    if (known != null && known.isNotEmpty) return <String>[known];
    return const <String>['mp3', 'flac', 'ogg', 'm4a', 'wav', 'aac'];
  }

  static String _cacheKey(String path, int size, int mtime) {
    var h = 0x811C9DC5;
    for (final unit in path.toLowerCase().codeUnits) {
      h ^= unit;
      h = (h * 0x01000193) & 0xFFFFFFFF;
    }
    for (final unit in '$size:$mtime'.codeUnits) {
      h ^= unit;
      h = (h * 0x01000193) & 0xFFFFFFFF;
    }
    return h.toRadixString(16).padLeft(8, '0');
  }

  /// 测试入口：直接解一段字节，返回裸音频字节。
  static Uint8List decodeToBytes(
    Uint8List bytes,
    String outerExt, {
    Uint8List? kgmMask,
  }) =>
      _decodeBytes(bytes, outerExt, kgmMask: kgmMask).bytes;

  static String sniffExtension(Uint8List bytes, {String fallback = ''}) =>
      _sniffAudioExt(bytes, 0, fallback);

  static _Decoded _decodeBytes(
    Uint8List bytes,
    String outerExt, {
    Uint8List? kgmMask,
  }) {
    final ext = outerExt.toLowerCase();
    if (ext == '.ncm') return _decodeNcm(bytes);
    if (_isQmc(ext)) return _decodeQmc(bytes, ext);
    if (ext == '.kwm') return _decodeKwm(bytes);
    if (ext == '.kgm' || ext == '.kgma' || ext == '.vpr') {
      if (kgmMask == null || kgmMask.isEmpty) {
        throw const EncryptedAudioException('缺少酷狗解密资源 kgm.mask');
      }
      return _decodeKgm(bytes, ext == '.vpr', kgmMask);
    }
    if (ext == '.xm') return _decodeXm(bytes);
    if (ext == '.tm2' || ext == '.tm6') return _decodeTm(bytes);
    if (ext == '.tm0' || ext == '.tm3') {
      return _Decoded(bytes, _sniffAudioExt(bytes, 0, 'mp3'));
    }
    throw EncryptedAudioException('不支持的加密格式：$outerExt');
  }

  // ---------------------------------------------------------------- NCM

  static const List<int> _ncmMagic = <int>[
    0x43, 0x54, 0x45, 0x4E, 0x46, 0x44, 0x41, 0x4D, // CTENFDAM
  ];
  static final Uint8List _ncmCoreKey = _hexBytes('687a4852416d736f356b496e62617857');
  static final Uint8List _ncmMetaKey = _hexBytes('2331346C6A6B5F215C5D2630553C2728');

  static _Decoded _decodeNcm(Uint8List bytes) {
    if (bytes.length < 32 || !_bytesEqPrefix(bytes, _ncmMagic)) {
      throw const EncryptedAudioException('不是有效的 NCM 文件');
    }
    var pos = 10;
    final keyLen = _u32le(bytes, pos);
    pos += 4;
    if (keyLen <= 0 || pos + keyLen + 4 > bytes.length) {
      throw const EncryptedAudioException('NCM 密钥段损坏');
    }
    final keyCipher = _xor(bytes.sublist(pos, pos + keyLen), 0x64);
    pos += keyLen;
    final keyPlain = _aesEcbDecrypt(_ncmCoreKey, keyCipher);
    if (keyPlain.length <= 17) {
      throw const EncryptedAudioException('NCM 密钥解密失败');
    }
    final keyData = Uint8List.sublistView(keyPlain, 17);
    final keyBox = _buildNcmKeyBox(keyData);

    final metaLen = _u32le(bytes, pos);
    pos += 4;
    if (metaLen > bytes.length - pos) {
      throw const EncryptedAudioException('NCM 元数据段损坏');
    }
    var meta = <String, dynamic>{};
    if (metaLen > 0) {
      final parsed = _parseNcmMeta(bytes.sublist(pos, pos + metaLen));
      if (parsed != null) meta = parsed;
      pos += metaLen;
    }
    if (pos + 13 > bytes.length) {
      throw const EncryptedAudioException('NCM 封面段损坏');
    }
    final imageLen = _u32le(bytes, pos + 9);
    final audioStart = pos + 13 + imageLen;
    if (audioStart < 0 || audioStart >= bytes.length) {
      throw const EncryptedAudioException('NCM 音频段偏移越界');
    }
    final audio = Uint8List.sublistView(bytes, audioStart);
    _xorNcmAudio(audio, keyBox);
    var format = (meta['format'] ?? '').toString().toLowerCase();
    if (format == 'mp3' || format == 'flac') {
      final sniffed = _sniffAudioExt(audio, 0, format);
      if (sniffed.isNotEmpty) format = sniffed;
    } else {
      format = _sniffAudioExt(audio, 0, 'mp3');
    }
    return _Decoded(audio, format);
  }

  static Map<String, dynamic>? _parseNcmMeta(Uint8List cipher) {
    try {
      final x = _xor(cipher, 0x63);
      if (x.length <= 22) return null;
      final b64Text = ascii.decode(Uint8List.sublistView(x, 22),
          allowInvalid: true);
      final decoded = _base64DecodeLoose(b64Text);
      if (decoded == null) return null;
      final plain = _aesEcbDecrypt(_ncmMetaKey, decoded);
      final text = utf8.decode(plain, allowMalformed: true);
      String jsonText;
      final colon = text.indexOf(':');
      if (colon >= 0) {
        final label = text.substring(0, colon);
        final body = text.substring(colon + 1);
        if (label == 'dj') {
          final obj = jsonDecode(body);
          if (obj is Map && obj['mainMusic'] is Map) {
            return Map<String, dynamic>.from(obj['mainMusic'] as Map);
          }
          return null;
        }
        jsonText = body;
      } else {
        jsonText = text;
      }
      final obj = jsonDecode(jsonText);
      if (obj is Map) return Map<String, dynamic>.from(obj);
      return null;
    } catch (_) {
      return null;
    }
  }

  static Uint8List _buildNcmKeyBox(Uint8List keyData) {
    final box = List<int>.generate(256, (i) => i);
    final n = keyData.length;
    if (n == 0) return Uint8List(256);
    var j = 0;
    for (var i = 0; i < 256; i++) {
      j = (box[i] + j + keyData[i % n]) & 0xff;
      final t = box[i];
      box[i] = box[j];
      box[j] = t;
    }
    final mask = Uint8List(256);
    for (var i = 0; i < 256; i++) {
      final jj = (i + 1) & 0xff;
      final si = box[jj];
      final sj = box[(jj + si) & 0xff];
      mask[i] = box[(si + sj) & 0xff];
    }
    return mask;
  }

  static void _xorNcmAudio(Uint8List audio, Uint8List mask) {
    for (var i = 0; i < audio.length; i++) {
      audio[i] = audio[i] ^ mask[i & 0xff];
    }
  }

  // ---------------------------------------------------------------- QMC

  static bool _isQmc(String ext) =>
      _outerToExt.containsKey(ext) &&
      !const <String>{'.tm0', '.tm2', '.tm3', '.tm6'}.contains(ext);

  static _Decoded _decodeQmc(Uint8List bytes, String outerExt) {
    final decoder = _QmcDecoder(bytes);
    final audio = decoder.decrypt();
    final fallback = _outerToExt[outerExt] ?? '';
    final ext = _sniffAudioExt(audio, 0, fallback);
    return _Decoded(audio, ext);
  }

  // ---------------------------------------------------------------- KWM

  static const List<int> _kwmMagic = <int>[
    0x79, 0x65, 0x65, 0x6C, 0x69, 0x6F, 0x6E, 0x2D,
    0x6B, 0x75, 0x77, 0x6F, 0x2D, 0x74, 0x6D, 0x65,
  ];
  static const String _kwmPredefinedKey = 'MoOtOiTvINGwd2E6n0E1i7L5t2IoOoNk';

  static _Decoded _decodeKwm(Uint8List bytes) {
    if (bytes.length <= 0x400 || !_bytesEqPrefix(bytes, _kwmMagic)) {
      throw const EncryptedAudioException('不是有效的 KWM 文件');
    }
    final keyBytes = Uint8List.sublistView(bytes, 0x18, 0x20);
    var keyVal = BigInt.zero;
    for (var i = 0; i < 8; i++) {
      keyVal |= BigInt.from(keyBytes[i]) << (8 * i);
    }
    var keyStr = keyVal.toString();
    if (keyStr.length > 32) {
      keyStr = keyStr.substring(0, 32);
    } else if (keyStr.length < 32) {
      final original = keyStr;
      while (keyStr.length < 32) {
        keyStr += original;
      }
      keyStr = keyStr.substring(0, 32);
    }
    final mask = Uint8List(32);
    for (var i = 0; i < 32; i++) {
      mask[i] = _kwmPredefinedKey.codeUnitAt(i) ^ keyStr.codeUnitAt(i);
    }
    final audio = Uint8List.sublistView(bytes, 0x400);
    for (var i = 0; i < audio.length; i++) {
      audio[i] = audio[i] ^ mask[i & 0x1f];
    }
    final ext = _sniffAudioExt(audio, 0, 'mp3');
    return _Decoded(audio, ext);
  }

  // ---------------------------------------------------------------- KGM / VPR

  static const List<int> _vprHeader = <int>[
    0x05, 0x28, 0xBC, 0x96, 0xE9, 0xE4, 0x5A, 0x43,
    0x91, 0xAA, 0xBD, 0xD0, 0x7A, 0xF5, 0x36, 0x31,
  ];
  static const List<int> _kgmHeader = <int>[
    0x7C, 0xD5, 0x32, 0xEB, 0x86, 0x02, 0x7F, 0x4B,
    0xA8, 0xAF, 0xA6, 0x8E, 0x0F, 0xFF, 0x99, 0x14,
  ];
  static const List<int> _vprMaskDiff = <int>[
    0x25, 0xDF, 0xE8, 0xA6, 0x75, 0x1E, 0x75, 0x0E,
    0x2F, 0x80, 0xF3, 0x2D, 0xB8, 0xB6, 0xE3, 0x11,
    0x00,
  ];
  static final List<int> _kgmMaskPreDef = <int>[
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

  static _Decoded _decodeKgm(Uint8List bytes, bool isVpr, Uint8List maskV2) {
    final header = isVpr ? _vprHeader : _kgmHeader;
    if (bytes.length < 0x2c || !_bytesEqPrefix(bytes, header)) {
      throw const EncryptedAudioException('不是有效的 KGM/VPR 文件');
    }
    final headerLen = _u32le(bytes, 0x10);
    if (headerLen < 0x20 || headerLen >= bytes.length) {
      throw const EncryptedAudioException('KGM 文件头长度异常');
    }
    final audio = Uint8List.sublistView(bytes, headerLen);
    final key1 = Uint8List(17);
    key1.setRange(0, 16, Uint8List.sublistView(bytes, 0x1c, 0x2c));
    final n = audio.length;
    for (var i = 0; i < n; i++) {
      var med8 = key1[i % 17] ^ audio[i];
      med8 = (med8 ^ ((med8 & 0x0f) << 4)) & 0xff;
      final maskIdx = i >> 4;
      if (maskIdx >= maskV2.length) {
        throw const EncryptedAudioException('酷狗 mask 数据不完整');
      }
      var msk8 = _kgmMaskPreDef[i % 272] ^ maskV2[maskIdx];
      msk8 = (msk8 ^ ((msk8 & 0x0f) << 4)) & 0xff;
      audio[i] = (med8 ^ msk8) & 0xff;
    }
    if (isVpr) {
      for (var i = 0; i < n; i++) {
        audio[i] = audio[i] ^ _vprMaskDiff[i % 17];
      }
    }
    final ext = _sniffAudioExt(audio, 0, 'mp3');
    return _Decoded(audio, ext);
  }

  // ---------------------------------------------------------------- XM

  static const List<int> _xmMagic = <int>[0x69, 0x66, 0x6d, 0x74];
  static const List<int> _xmMagic2 = <int>[0xfe, 0xfe, 0xfe, 0xfe];
  static const Map<String, String> _xmTypes = <String, String>{
    ' WAV': 'wav',
    'FLAC': 'flac',
    ' MP3': 'mp3',
    ' A4M': 'm4a',
  };

  static _Decoded _decodeXm(Uint8List bytes) {
    if (bytes.length < 0x20 ||
        !_bytesEqPrefix(bytes, _xmMagic) ||
        !_bytesEqRange(bytes, 8, _xmMagic2)) {
      throw const EncryptedAudioException('不是有效的 XM 文件');
    }
    final typeText = latin1.decode(Uint8List.sublistView(bytes, 4, 8));
    final ext = _xmTypes[typeText];
    if (ext == null) {
      throw EncryptedAudioException('未知的 XM 文件类型：$typeText');
    }
    final key = bytes[0x0f];
    final dataOffset = bytes[0x0c] | (bytes[0x0d] << 8) | (bytes[0x0e] << 16);
    final audio = Uint8List.sublistView(bytes, 0x10);
    for (var cur = dataOffset; cur < audio.length; cur++) {
      audio[cur] = (((audio[cur] - key) & 0xff) ^ 0xff) & 0xff;
    }
    return _Decoded(audio, ext);
  }

  // ---------------------------------------------------------------- TM

  static _Decoded _decodeTm(Uint8List bytes) {
    if (bytes.length < 8) {
      throw const EncryptedAudioException('TM 文件过短');
    }
    final out = Uint8List.fromList(bytes);
    final h = <int>[0x00, 0x00, 0x00, 0x20, 0x66, 0x74, 0x79, 0x70];
    out.setRange(0, 8, h);
    return _Decoded(out, 'm4a');
  }

  // ---------------------------------------------------------------- helpers

  static Uint8List _hexBytes(String hex) {
    final out = Uint8List(hex.length ~/ 2);
    for (var i = 0; i < out.length; i++) {
      out[i] = int.parse(hex.substring(i * 2, i * 2 + 2), radix: 16);
    }
    return out;
  }

  static bool _bytesEqPrefix(Uint8List data, List<int> prefix) {
    if (data.length < prefix.length) return false;
    for (var i = 0; i < prefix.length; i++) {
      if (data[i] != prefix[i]) return false;
    }
    return true;
  }

  static bool _bytesEqRange(Uint8List data, int start, List<int> other) {
    if (start + other.length > data.length) return false;
    for (var i = 0; i < other.length; i++) {
      if (data[start + i] != other[i]) return false;
    }
    return true;
  }

  static bool _bytesEq(List<int> a, List<int> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  static Uint8List _xor(List<int> data, int v) {
    final out = Uint8List(data.length);
    for (var i = 0; i < data.length; i++) {
      out[i] = data[i] ^ v;
    }
    return out;
  }

  static int _u32le(List<int> data, int off) =>
      (data[off] |
          (data[off + 1] << 8) |
          (data[off + 2] << 16) |
          (data[off + 3] << 24)) &
      0xFFFFFFFF;

  static Uint8List _aesEcbDecrypt(Uint8List key, Uint8List cipherText) {
    if (cipherText.isEmpty || cipherText.length % 16 != 0) {
      throw const EncryptedAudioException('AES-ECB 密文长度异常');
    }
    final cipher = ECBBlockCipher(AESEngine())
      ..init(false, KeyParameter(key));
    final out = Uint8List(cipherText.length);
    for (var off = 0; off < cipherText.length; off += 16) {
      cipher.processBlock(cipherText, off, out, off);
    }
    return _pkcs7Unpad(out);
  }

  static Uint8List _pkcs7Unpad(Uint8List data) {
    if (data.isEmpty) return data;
    final pad = data.last;
    if (pad < 1 || pad > 16 || pad > data.length) {
      return data;
    }
    for (var i = data.length - pad; i < data.length; i++) {
      if (data[i] != pad) return data;
    }
    return Uint8List.sublistView(data, 0, data.length - pad);
  }

  static Uint8List? _base64DecodeLoose(String text) {
    try {
      var s = text.replaceAll(RegExp(r'[^A-Za-z0-9+/=]'), '');
      final rem = s.length % 4;
      if (rem != 0) s += '=' * (4 - rem);
      return base64.decode(s);
    } catch (_) {
      return null;
    }
  }

  static String _sniffAudioExt(Uint8List bytes, int offset, String fallback) {
    final n = bytes.length - offset;
    if (n >= 4) {
      final b0 = bytes[offset];
      final b1 = bytes[offset + 1];
      final b2 = bytes[offset + 2];
      final b3 = bytes[offset + 3];
      if (b0 == 0x66 && b1 == 0x4c && b2 == 0x61 && b3 == 0x43) {
        return 'flac'; // fLaC
      }
      if (b0 == 0x4f && b1 == 0x67 && b2 == 0x67 && b3 == 0x53) {
        return 'ogg'; // OggS
      }
      if (b0 == 0x52 && b1 == 0x49 && b2 == 0x46 && b3 == 0x46) {
        return 'wav'; // RIFF
      }
      if (b0 == 0x49 && b1 == 0x44 && b2 == 0x33) {
        return 'mp3'; // ID3
      }
    }
    if (n >= 8 &&
        bytes[offset + 4] == 0x66 &&
        bytes[offset + 5] == 0x74 &&
        bytes[offset + 6] == 0x79 &&
        bytes[offset + 7] == 0x70) {
      return 'm4a'; // ftyp
    }
    if (n >= 2) {
      final b0 = bytes[offset];
      final b1 = bytes[offset + 1];
      if (b0 == 0xff && (b1 & 0xe0) == 0xe0) {
        // ADTS AAC: layer bits 00; MP3: layer bits != 00
        if ((b1 & 0x06) == 0) return 'aac';
        return 'mp3';
      }
    }
    return fallback;
  }
}

// ============================================================ QMC

class _StreamCipher {
  void decrypt(Uint8List buf, int offset) {}
}

class _QmcStaticCipher extends _StreamCipher {
  static const List<int> _box = <int>[
    0x77, 0x48, 0x32, 0x73, 0xDE, 0xF2, 0xC0, 0xC8,
    0x95, 0xEC, 0x30, 0xB2, 0x51, 0xC3, 0xE1, 0xA0,
    0x9E, 0xE6, 0x9D, 0xCF, 0xFA, 0x7F, 0x14, 0xD1,
    0xCE, 0xB8, 0xDC, 0xC3, 0x4A, 0x67, 0x93, 0xD6,
    0x28, 0xC2, 0x91, 0x70, 0xCA, 0x8D, 0xA2, 0xA4,
    0xF0, 0x08, 0x61, 0x90, 0x7E, 0x6F, 0xA2, 0xE0,
    0xEB, 0xAE, 0x3E, 0xB6, 0x67, 0xC7, 0x92, 0xF4,
    0x91, 0xB5, 0xF6, 0x6C, 0x5E, 0x84, 0x40, 0xF7,
    0xF3, 0x1B, 0x02, 0x7F, 0xD5, 0xAB, 0x41, 0x89,
    0x28, 0xF4, 0x25, 0xCC, 0x52, 0x11, 0xAD, 0x43,
    0x68, 0xA6, 0x41, 0x8B, 0x84, 0xB5, 0xFF, 0x2C,
    0x92, 0x4A, 0x26, 0xD8, 0x47, 0x6A, 0x7C, 0x95,
    0x61, 0xCC, 0xE6, 0xCB, 0xBB, 0x3F, 0x47, 0x58,
    0x89, 0x75, 0xC3, 0x75, 0xA1, 0xD9, 0xAF, 0xCC,
    0x08, 0x73, 0x17, 0xDC, 0xAA, 0x9A, 0xA2, 0x16,
    0x41, 0xD8, 0xA2, 0x06, 0xC6, 0x8B, 0xFC, 0x66,
    0x34, 0x9F, 0xCF, 0x18, 0x23, 0xA0, 0x0A, 0x74,
    0xE7, 0x2B, 0x27, 0x70, 0x92, 0xE9, 0xAF, 0x37,
    0xE6, 0x8C, 0xA7, 0xBC, 0x62, 0x65, 0x9C, 0xC2,
    0x08, 0xC9, 0x88, 0xB3, 0xF3, 0x43, 0xAC, 0x74,
    0x2C, 0x0F, 0xD4, 0xAF, 0xA1, 0xC3, 0x01, 0x64,
    0x95, 0x4E, 0x48, 0x9F, 0xF4, 0x35, 0x78, 0x95,
    0x7A, 0x39, 0xD6, 0x6A, 0xA0, 0x6D, 0x40, 0xE8,
    0x4F, 0xA8, 0xEF, 0x11, 0x1D, 0xF3, 0x1B, 0x3F,
    0x3F, 0x07, 0xDD, 0x6F, 0x5B, 0x19, 0x30, 0x19,
    0xFB, 0xEF, 0x0E, 0x37, 0xF0, 0x0E, 0xCD, 0x16,
    0x49, 0xFE, 0x53, 0x47, 0x13, 0x1A, 0xBD, 0xA4,
    0xF1, 0x40, 0x19, 0x60, 0x0E, 0xED, 0x68, 0x09,
    0x06, 0x5F, 0x4D, 0xCF, 0x3D, 0x1A, 0xFE, 0x20,
    0x77, 0xE4, 0xD9, 0xDA, 0xF9, 0xA4, 0x2B, 0x76,
    0x1C, 0x71, 0xDB, 0x00, 0xBC, 0xFD, 0x0C, 0x6C,
    0xA5, 0x47, 0xF7, 0xF6, 0x00, 0x79, 0x4A, 0x11,
  ];

  static int _mask(int offset) {
    var off = offset;
    if (off > 0x7fff) off %= 0x7fff;
    return _box[(off * off + 27) & 0xff];
  }

  @override
  void decrypt(Uint8List buf, int offset) {
    for (var i = 0; i < buf.length; i++) {
      buf[i] = buf[i] ^ _mask(offset + i);
    }
  }
}

class _QmcMapCipher extends _StreamCipher {
  _QmcMapCipher(this.key) : n = key.length {
    if (key.isEmpty) {
      throw const EncryptedAudioException('QMC Map 密钥为空');
    }
  }

  final Uint8List key;
  final int n;

  static int _rotate(int value, int bits) {
    final r = (bits + 4) % 8;
    return ((value << r) | (value >> r)) & 0xff;
  }

  int _mask(int offset) {
    var off = offset;
    if (off > 0x7fff) off %= 0x7fff;
    final idx = (off * off + 71214) % n;
    return _rotate(key[idx], idx & 0x7);
  }

  @override
  void decrypt(Uint8List buf, int offset) {
    for (var i = 0; i < buf.length; i++) {
      buf[i] = buf[i] ^ _mask(offset + i);
    }
  }
}

class _QmcRc4Cipher extends _StreamCipher {
  _QmcRc4Cipher(this.key) : n = key.length {
    if (key.isEmpty) {
      throw const EncryptedAudioException('QMC RC4 密钥为空');
    }
    s = Uint8List(n);
    for (var i = 0; i < n; i++) {
      s[i] = i & 0xff;
    }
    var j = 0;
    for (var i = 0; i < n; i++) {
      j = (s[i] + j + key[i % n]) % n;
      final t = s[i];
      s[i] = s[j];
      s[j] = t;
    }
    hash = 1;
    for (var i = 0; i < n; i++) {
      final value = key[i];
      if (value == 0) continue;
      final nextHash = (hash * value) & 0xFFFFFFFF;
      if (nextHash == 0 || nextHash <= hash) break;
      hash = nextHash;
    }
  }

  static const int _firstSegmentSize = 0x80;
  static const int _segmentSize = 5120;

  final Uint8List key;
  final int n;
  late final Uint8List s;
  late int hash;

  int _segmentKey(int id) {
    final seed = key[id % n];
    if (seed == 0) return 0;
    final idx = ((hash / ((id + 1) * seed)) * 100.0).floor();
    return idx % n;
  }

  @override
  void decrypt(Uint8List buf, int offset) {
    var toProcess = buf.length;
    var processed = 0;
    if (toProcess <= 0) return;
    if (offset < _firstSegmentSize) {
      final len = math.min(toProcess, _firstSegmentSize - offset);
      _encFirstSegment(buf, processed, len, offset);
      toProcess -= len;
      processed += len;
      offset += len;
      if (toProcess == 0) return;
    }
    if (offset % _segmentSize != 0) {
      final len = math.min(_segmentSize - (offset % _segmentSize), toProcess);
      _encASegment(buf, processed, len, offset);
      toProcess -= len;
      processed += len;
      offset += len;
      if (toProcess == 0) return;
    }
    while (toProcess > _segmentSize) {
      _encASegment(buf, processed, _segmentSize, offset);
      toProcess -= _segmentSize;
      processed += _segmentSize;
      offset += _segmentSize;
    }
    if (toProcess > 0) {
      _encASegment(buf, processed, toProcess, offset);
    }
  }

  void _encFirstSegment(Uint8List buf, int start, int len, int offset) {
    for (var i = 0; i < len; i++) {
      buf[start + i] = buf[start + i] ^ key[_segmentKey(offset + i)];
    }
  }

  void _encASegment(Uint8List buf, int start, int len, int offset) {
    final sb = Uint8List.fromList(s);
    final skipLen =
        (offset % _segmentSize) + _segmentKey(offset ~/ _segmentSize);
    var j = 0;
    var k = 0;
    for (var i = -skipLen; i < len; i++) {
      j = (j + 1) % n;
      k = (sb[j] + k) % n;
      final t = sb[k];
      sb[k] = sb[j];
      sb[j] = t;
      if (i >= 0) {
        buf[start + i] = buf[start + i] ^ sb[(sb[j] + sb[k]) % n];
      }
    }
  }
}

class _QmcDecoder {
  _QmcDecoder(this.file) : size = file.length {
    _searchKey();
  }

  static const int _comma = 0x2c; // ','
  final Uint8List file;
  final int size;
  int audioSize = 0;
  _StreamCipher? cipher;

  Uint8List decrypt() {
    final c = cipher;
    if (c == null) {
      throw const EncryptedAudioException('未找到 QMC 解密密钥');
    }
    if (audioSize <= 0 || audioSize > size) {
      throw const EncryptedAudioException('QMC 音频长度异常');
    }
    final audio = Uint8List.sublistView(file, 0, audioSize);
    c.decrypt(audio, 0);
    return audio;
  }

  void _searchKey() {
    if (size < 8) {
      throw const EncryptedAudioException('QMC 文件过短');
    }
    final last4 = Uint8List.sublistView(file, size - 4, size);
    final isQtag = last4[0] == 0x51 &&
        last4[1] == 0x54 &&
        last4[2] == 0x61 &&
        last4[3] == 0x67;
    if (isQtag) {
      final keySize = _u32be(file, size - 8);
      audioSize = size - keySize - 8;
      if (audioSize <= 0 || audioSize >= size - 8) {
        throw const EncryptedAudioException('QMC QTag 密钥段异常');
      }
      final rawKey = Uint8List.sublistView(file, audioSize, size - 8);
      final keyEnd = rawKey.indexOf(_comma);
      if (keyEnd < 0) {
        throw const EncryptedAudioException('QMC 密钥缺少分隔符');
      }
      _setCipher(Uint8List.sublistView(rawKey, 0, keyEnd));
    } else {
      final keySize = EncryptedAudio._u32le(file, size - 4);
      if (keySize < 0x300) {
        audioSize = size - keySize - 4;
        if (audioSize <= 0 || audioSize >= size - 4) {
          throw const EncryptedAudioException('QMC 密钥段长度异常');
        }
        final rawKey = Uint8List.sublistView(file, audioSize, size - 4);
        _setCipher(rawKey);
      } else {
        audioSize = size;
        cipher = _QmcStaticCipher();
      }
    }
  }

  void _setCipher(Uint8List rawKey) {
    final keyDec = _qmcDeriveKey(rawKey);
    if (keyDec.length > 300) {
      cipher = _QmcRc4Cipher(keyDec);
    } else {
      cipher = _QmcMapCipher(keyDec);
    }
  }
}

Uint8List _qmcDeriveKey(Uint8List raw) {
  final text = latin1.decode(raw, allowInvalid: true);
  final decoded = EncryptedAudio._base64DecodeLoose(text);
  if (decoded == null || decoded.length < 16) {
    throw const EncryptedAudioException('QMC 密钥格式无效');
  }
  final simpleKey = List<int>.generate(8, (i) {
    final tmp = math.tan(106 + i * 0.1);
    return (tmp.abs() * 100.0).toInt() & 0xff;
  });
  final teaKey = Uint8List(16);
  for (var i = 0; i < 8; i++) {
    teaKey[i * 2] = simpleKey[i];
    teaKey[i * 2 + 1] = decoded[i];
  }
  final sub = _decryptTencentTea(
      Uint8List.sublistView(decoded, 8), teaKey);
  final out = Uint8List(8 + sub.length);
  out.setRange(0, 8, decoded);
  out.setRange(8, 8 + sub.length, sub);
  return out;
}

int _readU32be(Uint8List b, int off) =>
    ((b[off] << 24) | (b[off + 1] << 16) | (b[off + 2] << 8) | b[off + 3]) &
    0xFFFFFFFF;

int _u32be(Uint8List b, int off) => _readU32be(b, off);

void _writeU32be(Uint8List b, int off, int v) {
  b[off] = (v >> 24) & 0xff;
  b[off + 1] = (v >> 16) & 0xff;
  b[off + 2] = (v >> 8) & 0xff;
  b[off + 3] = v & 0xff;
}

Uint8List _teaDecryptBlock(Uint8List key, Uint8List src, int srcOff) {
  final k0 = _readU32be(key, 0);
  final k1 = _readU32be(key, 4);
  final k2 = _readU32be(key, 8);
  final k3 = _readU32be(key, 12);
  var v0 = _readU32be(src, srcOff);
  var v1 = _readU32be(src, srcOff + 4);
  const delta = 0x9e3779b9;
  // Tencent TEA = 32 轮（16 个双轮），初始 sum = delta * 16。
  var sum = (delta * 16) & 0xFFFFFFFF;
  for (var i = 0; i < 16; i++) {
    final t1 = (((v0 << 4) & 0xFFFFFFFF) + k2) & 0xFFFFFFFF;
    final t2 = (v0 + sum) & 0xFFFFFFFF;
    final t3 = ((v0 >> 5) + k3) & 0xFFFFFFFF;
    final mix = (t1 ^ t2 ^ t3) & 0xFFFFFFFF;
    v1 = (v1 - mix) & 0xFFFFFFFF;

    final u1 = (((v1 << 4) & 0xFFFFFFFF) + k0) & 0xFFFFFFFF;
    final u2 = (v1 + sum) & 0xFFFFFFFF;
    final u3 = ((v1 >> 5) + k1) & 0xFFFFFFFF;
    final mix2 = (u1 ^ u2 ^ u3) & 0xFFFFFFFF;
    v0 = (v0 - mix2) & 0xFFFFFFFF;

    sum = (sum - delta) & 0xFFFFFFFF;
  }
  final out = Uint8List(8);
  _writeU32be(out, 0, v0);
  _writeU32be(out, 4, v1);
  return out;
}

Uint8List _decryptTencentTea(Uint8List inBuf, Uint8List key) {
  if (inBuf.length % 8 != 0) {
    throw const EncryptedAudioException('QMC TEA 密文不是 8 字节对齐');
  }
  if (inBuf.length < 16) {
    throw const EncryptedAudioException('QMC TEA 密文过短');
  }
  var tmp = _teaDecryptBlock(key, inBuf, 0);
  final nPadLen = tmp[0] & 0x7;
  final outLen = inBuf.length - 1 - nPadLen - 2 - 7;
  if (outLen < 0) {
    throw const EncryptedAudioException('QMC TEA 解密长度异常');
  }
  final out = Uint8List(outLen);
  var ivPrev = Uint8List(8);
  var ivCur = Uint8List.sublistView(inBuf, 0, 8);
  var inBufPos = 8;
  var tmpIdx = 1 + nPadLen;

  void cryptBlock() {
    ivPrev = ivCur;
    ivCur = Uint8List.sublistView(inBuf, inBufPos, inBufPos + 8);
    for (var j = 0; j < 8; j++) {
      tmp[j] = tmp[j] ^ ivCur[j];
    }
    tmp = _teaDecryptBlock(key, tmp, 0);
    inBufPos += 8;
    tmpIdx = 0;
  }

  for (var i = 1; i <= 2;) {
    if (tmpIdx < 8) {
      tmpIdx++;
      i++;
    } else {
      cryptBlock();
    }
  }
  var outPos = 0;
  while (outPos < outLen) {
    if (tmpIdx < 8) {
      out[outPos++] = tmp[tmpIdx] ^ ivPrev[tmpIdx];
      tmpIdx++;
    } else {
      cryptBlock();
    }
  }
  for (var i = 1; i <= 7; i++) {
    if (tmpIdx >= 8) {
      throw const EncryptedAudioException('QMC TEA 校验越界');
    }
    if (tmp[tmpIdx] != ivPrev[tmpIdx]) {
      throw const EncryptedAudioException('QMC TEA 零填充校验失败');
    }
  }
  return out;
}