/// 本地加密音频格式适配层。
///
/// 识别、解码、缓存键、缓存复用与 KGM/VPR 流式解密全部由 Rust
/// `music_core` 的 `encrypted` 模块唯一实现；这里只转发参数与结果，不保留算法或兜底。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io' show FileSystemException;
import 'dart:isolate';
import 'dart:typed_data';

import '../services/business_core.dart';
import '../services/rust_core.dart';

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

Map<String, dynamic> _rawCall(
  String action,
  Map<String, dynamic> payload, {
  bool useBusinessCore = true,
}) {
  final env = useBusinessCore
      ? BusinessCore.instance.command('encrypted', action, payload)
      : RustCore.coreCommand('encrypted', action, payload);
  final result = env['result'];
  if (env['ok'] == true && result is Map) {
    return Map<String, dynamic>.from(result);
  }
  final message = result is Map && result['error'] != null
      ? result['error'].toString()
      : (env['error']?.toString() ?? 'encrypted.$action 失败');
  return <String, dynamic>{'ok': false, 'error': message};
}

Map<String, dynamic> _call(String action, Map<String, dynamic> payload) {
  final r = _rawCall(action, payload);
  if (r['ok'] != true) {
    throw EncryptedAudioException(r['error']?.toString() ?? 'encrypted.$action 失败');
  }
  return r;
}

String _ensureDecodedWorker(
  String path,
  String cacheDir,
  String? kgmMaskPath,
) {
  final r = _rawCall('ensureDecoded', {
    'path': path,
    'cacheDir': cacheDir,
    if (kgmMaskPath != null && kgmMaskPath.isNotEmpty)
      'kgmMaskPath': kgmMaskPath,
  }, useBusinessCore: false);
  if (r['ok'] != true) {
    throw EncryptedAudioException(r['error']?.toString() ?? '解密缓存失败');
  }
  return r['path'].toString();
}

String _resolveWorker(String path, String cacheDir, String kgmMaskPath) {
  final r = _rawCall('ensureDecoded', {
    'path': path,
    'cacheDir': cacheDir,
    if (kgmMaskPath.isNotEmpty) 'kgmMaskPath': kgmMaskPath,
  }, useBusinessCore: false);
  if (r['ok'] != true) {
    throw EncryptedAudioException(r['error']?.toString() ?? '解密缓存失败');
  }
  return r['path'].toString();
}

Map<String, dynamic> _streamWorker(
  String sourcePath,
  String outputPath,
  String? maskBase64,
  String? maskPath,
  int chunkSize,
) {
  return _rawCall('decodeStreamingToFile', {
    'sourcePath': sourcePath,
    'outputPath': outputPath,
    'chunkSize': chunkSize,
    if (maskBase64 != null) 'kgmMaskBase64': maskBase64,
    if (maskPath != null) 'kgmMaskPath': maskPath,
  }, useBusinessCore: false);
}

Map<String, dynamic> _ncmMetaWorker(String path) =>
    _rawCall('readNcmMeta', {'path': path}, useBusinessCore: false);

class EncryptedAudio {
  static final Set<String> extensions = Set.unmodifiable(
    ((_call('extensions', const <String, dynamic>{})['extensions'] as List?) ??
            const [])
        .map((e) => e.toString()),
  );

  static Map<String, dynamic> get _playbackConfig =>
      _call('playbackConfig', const <String, dynamic>{});

  /// 播放侧配置（由启动流程在数据目录就绪后写入 Rust 核心）。
  static String get playbackCacheDir =>
      (_playbackConfig['cacheDir'] as String?) ?? '';

  static set playbackCacheDir(String value) {
    final cfg = _playbackConfig;
    _call('setPlaybackConfig', {
      'cacheDir': value,
      'kgmMaskPath': cfg['kgmMaskPath'] ?? '',
    });
  }

  static String get playbackKgmMaskPath =>
      (_playbackConfig['kgmMaskPath'] as String?) ?? '';

  static set playbackKgmMaskPath(String value) {
    final cfg = _playbackConfig;
    _call('setPlaybackConfig', {
      'cacheDir': cfg['cacheDir'] ?? '',
      'kgmMaskPath': value,
    });
  }

  static bool isEncryptedExtension(String path) =>
      _call('isEncrypted', {'path': path})['encrypted'] == true;

  /// 播放器调用：加密文件先解码到缓存再返回普通音频路径；普通文件原样返回。
  static Future<String> resolveForPlayback(String path) async {
    if (!isEncryptedExtension(path)) return path;
    final cfg = _playbackConfig;
    final cacheDir = (cfg['cacheDir'] as String?) ?? '';
    if (cacheDir.isEmpty) {
      throw const EncryptedAudioException('解码缓存目录尚未初始化');
    }
    final maskPath = (cfg['kgmMaskPath'] as String?) ?? '';
    try {
      return await Isolate.run(() => _resolveWorker(path, cacheDir, maskPath));
    } on EncryptedAudioException {
      rethrow;
    } catch (e) {
      throw EncryptedAudioException(e.toString());
    }
  }

  /// 界面展示用：`网易云音乐 NCM` 等；普通格式返回空串。
  static String providerLabel(String path) =>
      _call('providerLabel', {'path': path})['label']?.toString() ?? '';

  static Future<EncryptedHeaderMeta?> readNcmMeta(String path) async {
    if (path.toLowerCase().endsWith('.ncm') == false) return null;
    Map<String, dynamic> r;
    try {
      r = await Isolate.run(() => _ncmMetaWorker(path));
    } catch (_) {
      return null;
    }
    if (r['ok'] != true) return null;
    final meta = r['meta'];
    if (meta is! Map) return null;
    final m = Map<String, dynamic>.from(meta);
    final coverB64 = m['coverBase64'];
    Uint8List? cover;
    if (coverB64 is String && coverB64.isNotEmpty) {
      try {
        cover = base64Decode(coverB64);
      } catch (_) {
        cover = null;
      }
    }
    return EncryptedHeaderMeta(
      title: (m['title'] ?? '').toString(),
      artists: (m['artists'] as List? ?? const [])
          .map((e) => e.toString())
          .toList(growable: false),
      album: (m['album'] ?? '').toString(),
      durationMs: (m['durationMs'] as num?)?.round() ?? 0,
      bitrate: (m['bitrate'] as num?)?.round() ?? 0,
      format: (m['format'] ?? '').toString(),
      cover: cover,
    );
  }

  /// 将加密文件解码到缓存目录并返回可直接交给播放器的普通音频文件路径。
  /// 非加密文件原样返回。
  static Future<String> ensureDecoded(
    String path, {
    required String cacheDir,
    String? kgmMaskPath,
  }) async {
    if (!isEncryptedExtension(path)) return path;
    try {
      return await Isolate.run(
        () => _ensureDecodedWorker(path, cacheDir, kgmMaskPath),
      );
    } on EncryptedAudioException {
      rethrow;
    } catch (e) {
      throw EncryptedAudioException(e.toString());
    }
  }

  /// 流式解密酷狗 KGM/KGMA/VPR 到 [outputPath]，返回嗅探出的音频扩展名。
  static Future<String> decodeStreamingToFile({
    required String sourcePath,
    required String outputPath,
    Uint8List? kgmMask,
    String? kgmMaskPath,
    int chunkSize = 1024 * 1024,
  }) async {
    final maskB64 = kgmMask == null ? null : base64Encode(kgmMask);
    final r = await Isolate.run(
      () => _streamWorker(sourcePath, outputPath, maskB64, kgmMaskPath, chunkSize),
    );
    if (r['ok'] != true) {
      final message =
          r['error']?.toString() ?? 'encrypted.decodeStreamingToFile 失败';
      if (message.contains('创建输出文件失败') ||
          message.contains('写入解密文件失败') ||
          message.contains('刷新解密文件失败')) {
        throw FileSystemException(message, outputPath);
      }
      throw EncryptedAudioException(message);
    }
    return r['ext']?.toString() ?? '';
  }

  /// 测试入口：直接解一段字节，返回裸音频字节。
  static Uint8List decodeToBytes(
    Uint8List bytes,
    String outerExt, {
    Uint8List? kgmMask,
  }) {
    final r = _call('decodeBytes', {
      'bytesBase64': base64Encode(bytes),
      'outerExt': outerExt,
      if (kgmMask != null) 'kgmMaskBase64': base64Encode(kgmMask),
    });
    return base64Decode(r['bytesBase64'].toString());
  }

  static String sniffExtension(Uint8List bytes, {String fallback = ''}) =>
      _call('sniffExtension', {
        'bytesBase64': base64Encode(bytes),
        'fallback': fallback,
      })['ext']
          ?.toString() ??
      fallback;
}
