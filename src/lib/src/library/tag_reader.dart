/// 本地音频标签适配层。
///
/// MP3 / FLAC / M4A / OGG / WAV / AAC 标签解析、编码判定、封面与歌词提取、
/// ReplayGain 标签解析以及加密格式标签桥接全部由 Rust `music_core` 的 `tags`
/// 模块完成；这里只做结果模型映射。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:isolate';
import 'dart:typed_data';

import '../services/business_core.dart';
import '../services/rust_core.dart';

/// 从文件里读到的标签与音频参数。
class AudioTag {
  const AudioTag({
    this.title = '',
    this.artists = const [],
    this.album = '',
    this.albumArtist = '',
    this.genre = '',
    this.year = 0,
    this.trackNo = 0,
    this.discNo = 0,
    this.durationMs = 0,
    this.bitrate = 0,
    this.sampleRate = 0,
    this.channels = 0,
    this.cover,
    this.coverMime = '',
    this.lyrics = '',
    this.replayGainTrackDb,
    this.replayGainTrackPeak,
  });

  final String title;
  final List<String> artists;
  final String album;
  final String albumArtist;
  final String genre;
  final int year;
  final int trackNo;
  final int discNo;
  final int durationMs;
  final int bitrate;
  final int sampleRate;
  final int channels;
  final Uint8List? cover;
  final String coverMime;
  final String lyrics;
  final double? replayGainTrackDb;
  final double? replayGainTrackPeak;

  bool get hasReplayGainTag =>
      replayGainTrackDb != null && replayGainTrackPeak != null;

  bool get hasAnyText =>
      title.isNotEmpty ||
      artists.isNotEmpty ||
      album.isNotEmpty ||
      albumArtist.isNotEmpty ||
      genre.isNotEmpty;

  static const AudioTag empty = AudioTag();
}

Map<String, dynamic> _tagsCall(
  String action,
  Map<String, dynamic> payload, {
  bool useBusinessCore = true,
}) {
  final env = useBusinessCore
      ? BusinessCore.instance.command('tags', action, payload)
      : RustCore.coreCommand('tags', action, payload);
  final result = env['result'];
  if (env['ok'] == true && result is Map) {
    return Map<String, dynamic>.from(result);
  }
  return <String, dynamic>{'ok': false, 'error': env['error']?.toString() ?? ''};
}

Map<String, dynamic> _readTagWorker(
  String path,
  String? decodeCacheDir,
  String? kgmMaskPath,
  bool allowEncryptedDecode,
) {
  return _tagsCall(
    'readTag',
    {
      'path': path,
      if (decodeCacheDir != null) 'decodeCacheDir': decodeCacheDir,
      if (kgmMaskPath != null) 'kgmMaskPath': kgmMaskPath,
      'allowEncryptedDecode': allowEncryptedDecode,
    },
    useBusinessCore: false,
  );
}

AudioTag _decodeTag(Map<String, dynamic> m) {
  Uint8List? cover;
  final coverB64 = m['coverBase64'];
  if (coverB64 is String && coverB64.isNotEmpty) {
    try {
      cover = base64Decode(coverB64);
    } catch (_) {
      cover = null;
    }
  }
  return AudioTag(
    title: (m['title'] ?? '').toString(),
    artists: List<String>.unmodifiable(
      (m['artists'] as List? ?? const []).map((e) => e.toString()),
    ),
    album: (m['album'] ?? '').toString(),
    albumArtist: (m['albumArtist'] ?? '').toString(),
    genre: (m['genre'] ?? '').toString(),
    year: (m['year'] as num?)?.round() ?? 0,
    trackNo: (m['trackNo'] as num?)?.round() ?? 0,
    discNo: (m['discNo'] as num?)?.round() ?? 0,
    durationMs: (m['durationMs'] as num?)?.round() ?? 0,
    bitrate: (m['bitrate'] as num?)?.round() ?? 0,
    sampleRate: (m['sampleRate'] as num?)?.round() ?? 0,
    channels: (m['channels'] as num?)?.round() ?? 0,
    cover: cover,
    coverMime: (m['coverMime'] ?? '').toString(),
    lyrics: (m['lyrics'] ?? '').toString(),
    replayGainTrackDb: (m['replayGainTrackDb'] as num?)?.toDouble(),
    replayGainTrackPeak: (m['replayGainTrackPeak'] as num?)?.toDouble(),
  );
}

class AudioTagReader {
  /// 诊断开关保留为兼容字段；解析本身在 Rust 中完成。
  static bool verbose = false;

  /// 可识别的扩展名（小写，含点）。
  static final Set<String> extensions = Set.unmodifiable(
    ((_tagsCall('tagExtensions', const <String, dynamic>{})['extensions']
                as List?) ??
            const [])
        .map((e) => e.toString()),
  );

  /// 读取一个文件的标签。任何解析异常都不抛出——返回空标签。
  static Future<AudioTag> read(
    String path, {
    String? decodeCacheDir,
    String? kgmMaskPath,
    bool allowEncryptedDecode = true,
  }) async {
    try {
      final r = await Isolate.run(
        () => _readTagWorker(
          path,
          decodeCacheDir,
          kgmMaskPath,
          allowEncryptedDecode,
        ),
      );
      if (r['ok'] != true) return AudioTag.empty;
      final tag = r['tag'];
      if (tag is! Map) return AudioTag.empty;
      return _decodeTag(Map<String, dynamic>.from(tag));
    } catch (_) {
      return AudioTag.empty;
    }
  }
}
