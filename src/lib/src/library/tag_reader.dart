/// 纯 Dart 音频标签读取器：不依赖任何原生库、不依赖 Flutter。
///
/// 为什么自己写而不引三方包：本机 Windows 构建通路（AOT assemble）容不下需要
/// build_hooks / MSBuild 的原生依赖，且移动端要求同一份代码能跑。纯 Dart 解析
/// 是唯一同时满足「三端可编译 + 零原生依赖」的选项。
///
/// 覆盖面：
/// - MP3：ID3v2.2/2.3/2.4（含 APIC 封面）+ ID3v1 兜底 + MPEG 帧头算时长/码率；
/// - FLAC：STREAMINFO（采样率/时长）+ VORBIS_COMMENT + PICTURE；
/// - M4A/MP4：moov/mvhd、udta/meta/ilst（©nam/©ART/©alb/trkn/disk/covr）；
/// - OGG/Opus：Vorbis comment / OpusTags + 末页 granule 算时长；
/// - WAV：fmt 算时长 + LIST/INFO 标签 + 内嵌 id3 块。
///
/// 歌词：ID3 `USLT`/`ULT`、Vorbis `LYRICS`/`UNSYNCEDLYRICS`、MP4 `©lyr`
/// （S1.6）。ID3 `SYLT`（二进制同步歌词）与 APE 标签不做。
///
/// 明确不做（诚实边界）：
/// - WMA/ASF 容器未解析（回落文件名）；
/// - ID3 整体 unsynchronisation（极少见）未还原；
/// - MP4 的 esds 精确码率未解析（只给估算值或 0）。
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'encrypted_audio.dart';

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

  /// 码率 bps；0 表示未取到。
  final int bitrate;
  final int sampleRate;
  final int channels;

  /// 内嵌封面原始字节（未落地）。
  final Uint8List? cover;
  final String coverMime;

  /// 内嵌歌词原文：可能是带时间轴的 LRC，也可能是纯文本，交给上层判断。
  final String lyrics;

  /// 文件内已有的 ReplayGain 响度标签；缺失或数值非法时为 null。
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

class AudioTagReader {
  /// 诊断开关：置 true 后解析过程写 stderr（排查「某格式读不到标签」时用）。
  static bool verbose = false;

  static void _log(String m) {
    if (verbose) stderr.writeln('[tag] $m');
  }

  /// 可识别的扩展名（小写，含点）。
  ///
  /// 刻意**不含 `.mp4`**：mp4 绝大多数是视频，扫进音乐库会把「聊天软件缓存 /
  /// 录屏」全当歌。音频型的 mp4（M4A 容器）正常命名为 `.m4a`，解析器同一套。
  static const extensions = <String>{
    '.mp3',
    '.flac',
    '.wav',
    '.m4a',
    '.aac',
    '.ogg',
    '.oga',
    '.opus',
    '.wma',
    ...EncryptedAudio.extensions,
  };

  /// 头部读取上限：绝大多数封面都在 2 MB 内，再大就只当无封面处理，
  /// 避免为了一首歌把整个 40 MB 文件读进内存（扫盘要跑几千个文件）。
  static const _headLimit = 4 * 1024 * 1024;

  /// 读取一个文件的标签。任何解析异常都不抛出——返回空标签，
  /// 由调用方回落文件名。这是「不能因为一个坏文件中断整盘扫描」的要求。
  ///
  /// 加密格式（NCM/QMC/KWM/KGM/VPR/XM/TM）：
  /// - NCM 优先只读文件头元数据 + 封面，不整首解码；
  /// - 其余格式解码到 [decodeCacheDir] 后按普通音频读标签（解码缓存与播放共用）；
  /// - [allowEncryptedDecode] 为 false 时不做整首解码（扫描阶段先落文件名占位条目，
  ///   由曲库后台任务再补齐标签，避免首次扫描被成批解密卡在加载转圈）。
  static Future<AudioTag> read(
    String path, {
    String? decodeCacheDir,
    String? kgmMaskPath,
    bool allowEncryptedDecode = true,
  }) async {
    final outerExt = _ext(path);
    if (EncryptedAudio.isEncryptedExtension(path)) {
      if (outerExt == '.ncm') {
        final meta = await EncryptedAudio.readNcmMeta(path);
        if (meta != null) {
          final tag = AudioTag(
            title: meta.title,
            artists: meta.artists,
            album: meta.album,
            durationMs: meta.durationMs,
            bitrate: meta.bitrate,
            cover: meta.cover,
            coverMime: meta.cover == null ? '' : _guessImageMime(meta.cover!),
          );
          if (meta.title.isNotEmpty || meta.artists.isNotEmpty) return tag;
          if (!allowEncryptedDecode) return tag;
        } else if (!allowEncryptedDecode) {
          return AudioTag.empty;
        }
      }
      if (!allowEncryptedDecode) return AudioTag.empty;
      if (decodeCacheDir == null || decodeCacheDir.isEmpty) {
        return AudioTag.empty;
      }
      try {
        final decoded = await EncryptedAudio.ensureDecoded(
          path,
          cacheDir: decodeCacheDir,
          kgmMaskPath: kgmMaskPath,
        );
        return await read(decoded,
            decodeCacheDir: decodeCacheDir, kgmMaskPath: kgmMaskPath);
      } catch (_) {
        return AudioTag.empty;
      }
    }
    RandomAccessFile? raf;
    try {
      final f = File(path);
      final len = await f.length();
      if (len <= 0) return AudioTag.empty;
      raf = await f.open();
      final headLen = len < _headLimit ? len : _headLimit;
      final head = await raf.read(headLen);
      final ext = _ext(path);

      final t = _Builder();
      switch (ext) {
        case '.flac':
          _parseFlac(head, t);
        case '.m4a':
        case '.mp4':
          _parseMp4(head, t);
        case '.ogg':
        case '.oga':
        case '.opus':
          _parseOgg(head, len, t);
        case '.wav':
          _parseWav(head, t);
        case '.aac':
          _parseAdts(head, t);
        case '.mp3':
        case '.wma':
        default:
          _parseMp3(head, len, t);
      }

      // MP3 无 ID3v2 时用 ID3v1（尾部 128 字节）兜底，只补文本不补封面。
      if (ext == '.mp3' && !t.hasAnyText && len > 128) {
        try {
          await raf.setPosition(len - 128);
          final tail = await raf.read(128);
          _parseId3v1(tail, t);
        } catch (_) {}
      }
      return t.build();
    } catch (_) {
      return AudioTag.empty;
    } finally {
      try {
        await raf?.close();
      } catch (_) {}
    }
  }

  static String _ext(String path) {
    final dot = path.lastIndexOf('.');
    return dot < 0 ? '' : path.substring(dot).toLowerCase();
  }
}

// ============================================================ 收集器

class _Builder {
  String title = '';
  final List<String> artists = [];
  String album = '';
  String albumArtist = '';
  String genre = '';
  int year = 0;
  int trackNo = 0;
  int discNo = 0;
  int durationMs = 0;
  int bitrate = 0;
  int sampleRate = 0;
  int channels = 0;
  Uint8List? cover;
  String coverMime = '';
  String lyrics = '';
  double? replayGainDb;
  double? replayGainPeak;

  bool get hasAnyText =>
      title.isNotEmpty ||
      artists.isNotEmpty ||
      album.isNotEmpty ||
      albumArtist.isNotEmpty ||
      genre.isNotEmpty;

  void addArtist(String v) {
    final s = v.trim();
    if (s.isEmpty) return;
    if (!artists.contains(s)) artists.add(s);
  }

  void setYear(Object? v) {
    if (year != 0) return;
    final s = v?.toString() ?? '';
    final m = RegExp(r'(\d{4})').firstMatch(s);
    if (m != null) year = int.tryParse(m.group(1)!) ?? 0;
  }

  void setTrack(Object? v) {
    if (trackNo != 0) return;
    trackNo = _firstInt(v?.toString() ?? '');
  }

  void setDisc(Object? v) {
    if (discNo != 0) return;
    discNo = _firstInt(v?.toString() ?? '');
  }

  void setCover(Uint8List bytes, String mime) {
    if (cover != null || bytes.isEmpty) return;
    // 太小的多半是缩略图占位，仍然保留；但空数据丢弃。
    cover = bytes;
    coverMime = mime.isEmpty ? _guessImageMime(bytes) : mime;
  }

  /// 收录歌词：优先收带时间轴的那份（一首歌可能同时有 USLT 与纯文本 TXXX）。
  void setLyrics(String v) {
    final s = v.trim();
    if (s.isEmpty) return;
    if (lyrics.isEmpty) {
      lyrics = s;
      return;
    }
    final incomingSynced = _looksSynced(s);
    if (incomingSynced && !_looksSynced(lyrics)) lyrics = s;
  }

  void setReplayGain(String key, String raw) {
    final upper = key.toUpperCase().trim();
    if (upper == 'REPLAYGAIN_TRACK_GAIN') {
      if (replayGainDb != null) return;
      final m = RegExp(r'[-+]?\d+(?:\.\d+)?').firstMatch(raw.trim());
      if (m == null) return;
      final v = double.tryParse(m.group(0)!);
      if (v != null && v.isFinite) replayGainDb = v;
    } else if (upper == 'REPLAYGAIN_TRACK_PEAK') {
      if (replayGainPeak != null) return;
      final m =
          RegExp(r'[-+]?(?:\d+(?:\.\d*)?|\.\d+)(?:[eE][-+]?\d+)?').firstMatch(raw.trim());
      if (m == null) return;
      final v = double.tryParse(m.group(0)!);
      if (v != null && v.isFinite && v >= 0) replayGainPeak = v;
    }
  }

  AudioTag build() => AudioTag(
        title: title,
        artists: List.unmodifiable(artists),
        album: album,
        albumArtist: albumArtist,
        genre: genre,
        year: year,
        trackNo: trackNo,
        discNo: discNo,
        durationMs: durationMs,
        bitrate: bitrate,
        sampleRate: sampleRate,
        channels: channels,
        cover: cover,
        coverMime: coverMime,
        lyrics: lyrics,
        replayGainTrackDb: replayGainDb,
        replayGainTrackPeak: replayGainPeak,
      );
}

/// 这段歌词是否带 LRC 时间轴（决定它能不能逐行滚动）。
bool _looksSynced(String s) => RegExp(r'\[\d{1,3}:\d{2}').hasMatch(s);

int _firstInt(String s) {
  final m = RegExp(r'\d+').firstMatch(s);
  return m == null ? 0 : (int.tryParse(m.group(0)!) ?? 0);
}

String _guessImageMime(Uint8List b) {
  if (b.length >= 3 && b[0] == 0xFF && b[1] == 0xD8) return 'image/jpeg';
  if (b.length >= 8 &&
      b[0] == 0x89 &&
      b[1] == 0x50 &&
      b[2] == 0x4E &&
      b[3] == 0x47) {
    return 'image/png';
  }
  return 'application/octet-stream';
}

// ============================================================ 字节工具

int _u8(Uint8List b, int o) => o >= 0 && o < b.length ? b[o] : 0;

int _be16(Uint8List b, int o) => (_u8(b, o) << 8) | _u8(b, o + 1);

int _be32(Uint8List b, int o) =>
    (_u8(b, o) << 24) | (_u8(b, o + 1) << 16) | (_u8(b, o + 2) << 8) | _u8(b, o + 3);

int _le16(Uint8List b, int o) => _u8(b, o) | (_u8(b, o + 1) << 8);

int _le32(Uint8List b, int o) =>
    _u8(b, o) | (_u8(b, o + 1) << 8) | (_u8(b, o + 2) << 16) | (_u8(b, o + 3) << 24);

int _le64(Uint8List b, int o) {
  var v = 0;
  for (var i = 7; i >= 0; i--) {
    v = (v << 8) | _u8(b, o + i);
  }
  return v;
}

int _syncsafe(Uint8List b, int o) =>
    ((_u8(b, o) & 0x7F) << 21) |
    ((_u8(b, o + 1) & 0x7F) << 14) |
    ((_u8(b, o + 2) & 0x7F) << 7) |
    (_u8(b, o + 3) & 0x7F);

String _ascii(Uint8List b, int s, int e) {
  final end = e > b.length ? b.length : e;
  if (s >= end) return '';
  return String.fromCharCodes(b.sublist(s, end));
}

/// UTF-16 解码（Dart 没有内置解码器）。
String _utf16(Uint8List b, {required bool bigEndian, int start = 0}) {
  final units = <int>[];
  for (var i = start; i + 1 < b.length; i += 2) {
    units.add(bigEndian ? ((b[i] << 8) | b[i + 1]) : (b[i] | (b[i + 1] << 8)));
  }
  while (units.isNotEmpty && units.last == 0) {
    units.removeLast();
  }
  return String.fromCharCodes(units);
}

// ============================================================ MP3

const _mp3BitrateV1L3 = <int>[
  0, 32, 40, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320
];
const _mp3BitrateV2L3 = <int>[
  0, 8, 16, 24, 32, 40, 48, 56, 64, 80, 96, 112, 128, 144, 160
];
const _mp3SampleRateV1 = <int>[44100, 48000, 32000];
const _mp3SampleRateV2 = <int>[22050, 24000, 16000];
const _mp3SampleRateV25 = <int>[11025, 12000, 8000];

void _parseMp3(Uint8List b, int fileLen, _Builder t) {
  var tagBytes = 0;
  if (b.length >= 10 && b[0] == 0x49 && b[1] == 0x44 && b[2] == 0x33) {
    final major = b[3];
    final flags = b[5];
    final size = _syncsafe(b, 6);
    tagBytes = 10 + size + ((flags & 0x10) != 0 ? 10 : 0);
    _parseId3(b, 0, (10 + size).clamp(0, b.length), major, t);
  }
  // 找第一帧同步字，算码率/采样率/时长。
  var p = tagBytes;
  while (p + 4 <= b.length) {
    if (b[p] == 0xFF && (b[p + 1] & 0xE0) == 0xE0) break;
    p++;
  }
  if (p + 4 > b.length) return;
  final h = _be32(b, p);
  final verBits = (h >> 19) & 3; // 3=MPEG1 2=MPEG2 0=MPEG2.5
  final layerBits = (h >> 17) & 3; // 3=L1 2=L2 1=L3
  final brIdx = (h >> 12) & 0xF;
  final srIdx = (h >> 10) & 3;
  final mode = (h >> 6) & 3;
  if (brIdx == 0 || brIdx == 15 || srIdx == 3 || layerBits == 0) return;

  final isV1 = verBits == 3;
  final sampleRate = isV1
      ? _mp3SampleRateV1[srIdx]
      : (verBits == 2 ? _mp3SampleRateV2[srIdx] : _mp3SampleRateV25[srIdx]);
  final bitrateKbps = isV1 ? _mp3BitrateV1L3[brIdx] : _mp3BitrateV2L3[brIdx];
  final channels = mode == 3 ? 1 : 2;
  t.sampleRate = sampleRate;
  t.channels = channels;
  t.bitrate = bitrateKbps * 1000;

  final samplesPerFrame =
      layerBits == 3 ? 384 : (layerBits == 2 ? 1152 : (isV1 ? 1152 : 576));

  // Xing / Info 头给出总帧数 → 精确时长（VBR 也能算准）。
  final sideInfo =
      isV1 ? (channels == 1 ? 17 : 32) : (channels == 1 ? 9 : 17);
  final xingPos = p + 4 + sideInfo;
  var frames = 0;
  if (xingPos + 12 <= b.length) {
    final tag = _ascii(b, xingPos, xingPos + 4);
    if (tag == 'Xing' || tag == 'Info') {
      final flags = _be32(b, xingPos + 4);
      if ((flags & 0x1) != 0) frames = _be32(b, xingPos + 8);
    }
  }
  if (frames > 0 && sampleRate > 0) {
    t.durationMs = (frames * samplesPerFrame * 1000 / sampleRate).round();
    final audioBytes = fileLen - tagBytes;
    if (t.durationMs > 0 && audioBytes > 0) {
      t.bitrate = (audioBytes * 8 * 1000 / t.durationMs).round();
    }
  } else if (t.bitrate > 0) {
    final audioBytes = fileLen - tagBytes;
    if (audioBytes > 0) {
      t.durationMs = (audioBytes * 8 * 1000 / t.bitrate).round();
    }
  }
}

void _parseId3v1(Uint8List tail, _Builder t) {
  if (tail.length < 128) return;
  final start = tail.length - 128;
  if (!(tail[start] == 0x54 && tail[start + 1] == 0x41 && tail[start + 2] == 0x47)) {
    return;
  }
  String field(int o, int len) {
    final end = o + len;
    var e = end;
    while (e > o && (tail[e - 1] == 0 || tail[e - 1] == 0x20)) {
      e--;
    }
    return latin1.decode(tail.sublist(o, e), allowInvalid: true).trim();
  }

  if (t.title.isEmpty) t.title = field(start + 3, 30);
  if (t.artists.isEmpty) t.addArtist(field(start + 33, 30));
  if (t.album.isEmpty) t.album = field(start + 63, 30);
  t.setYear(field(start + 93, 4));
  // ID3v1.1：comment 第 29 字节为 0 时，第 30 字节是音轨号。
  if (t.trackNo == 0 && tail[start + 125] == 0 && tail[start + 126] != 0) {
    t.trackNo = tail[start + 126];
  }
}

// ============================================================ ID3v2

bool _isFrameId(String id) {
  if (id.isEmpty) return false;
  for (final c in id.codeUnits) {
    final ok = (c >= 0x41 && c <= 0x5A) || (c >= 0x30 && c <= 0x39);
    if (!ok) return false;
  }
  return true;
}

void _parseId3(Uint8List b, int start, int end, int major, _Builder t) {
  if (start + 10 > b.length) return;
  if (!(b[start] == 0x49 && b[start + 1] == 0x44 && b[start + 2] == 0x33)) return;
  final flags = b[start + 5];
  final size = _syncsafe(b, start + 6);
  var p = start + 10;
  var limit = start + 10 + size;
  if (limit > b.length) limit = b.length;

  // 扩展头（存在时跳过）。
  if ((flags & 0x40) != 0 && p + 4 <= limit) {
    if (major >= 4) {
      final esz = _syncsafe(b, p);
      p += (esz >= 6 ? esz : 6);
    } else {
      final esz = _be32(b, p);
      p += 4 + (esz > 0 ? esz : 0);
    }
  }

  while (p < limit) {
    if (major == 2) {
      if (p + 6 > limit) break;
      final id = _ascii(b, p, p + 3);
      if (!_isFrameId(id)) break;
      final fsz = (_u8(b, p + 3) << 16) | (_u8(b, p + 4) << 8) | _u8(b, p + 5);
      if (fsz <= 0) break;
      final d = p + 6;
      _id3Frame(id, b, d, (d + fsz).clamp(0, limit), t, major);
      p = d + fsz;
    } else {
      if (p + 10 > limit) break;
      final id = _ascii(b, p, p + 4);
      if (!_isFrameId(id)) break;
      final fsz = major >= 4 ? _syncsafe(b, p + 4) : _be32(b, p + 4);
      if (fsz <= 0) break;
      final d = p + 10;
      _id3Frame(id, b, d, (d + fsz).clamp(0, limit), t, major);
      p = d + fsz;
    }
  }
}

/// ID3 文本帧解码：首字节为编码位。
String _id3Text(Uint8List b, int d, int end) {
  if (d >= end) return '';
  return _id3Decode(b, d + 1, end, b[d]);
}

/// 按编码位解码一段 ID3 文本体。
String _id3Decode(Uint8List b, int start, int end, int enc) {
  if (start >= end) return '';
  final body = b.sublist(start, end);
  switch (enc) {
    case 0:
      return latin1.decode(body, allowInvalid: true).replaceAll('\x00', '').trim();
    case 1:
      if (body.length < 2) return '';
      if (body[0] == 0xFF && body[1] == 0xFE) {
        return _utf16(body, bigEndian: false, start: 2).trim();
      }
      if (body[0] == 0xFE && body[1] == 0xFF) {
        return _utf16(body, bigEndian: true, start: 2).trim();
      }
      return _utf16(body, bigEndian: false).trim();
    case 2:
      return _utf16(body, bigEndian: true).trim();
    default:
      return utf8.decode(body, allowMalformed: true).replaceAll('\x00', '').trim();
  }
}

/// 跳过编码相关终止符，返回下一个字段起点。
int _skipTerminator(Uint8List b, int p, int end, int enc) {
  if (enc == 1 || enc == 2) {
    while (p + 1 < end) {
      if (b[p] == 0 && b[p + 1] == 0) return p + 2;
      p += 2;
    }
    return end;
  }
  while (p < end) {
    if (b[p] == 0) return p + 1;
    p++;
  }
  return end;
}

void _id3Frame(String id, Uint8List b, int d, int end, _Builder t, int major) {
  if (d >= end) return;
  switch (id) {
    case 'TIT2':
    case 'TT2':
      if (t.title.isEmpty) t.title = _id3Text(b, d, end);
    case 'TPE1':
    case 'TP1':
      final v = _id3Text(b, d, end);
      // 多艺术家常用 '/' 或 ';' 分隔。
      for (final part in v.split(RegExp(r'\s*[/;、]\s*'))) {
        t.addArtist(part);
      }
    case 'TPE2':
    case 'TP2':
      if (t.albumArtist.isEmpty) t.albumArtist = _id3Text(b, d, end);
    case 'TALB':
    case 'TAL':
      if (t.album.isEmpty) t.album = _id3Text(b, d, end);
    case 'TCON':
    case 'TCO':
      if (t.genre.isEmpty) {
        final raw = _id3Text(b, d, end);
        // 「(17)Rock」这类写法取括号后的文本。
        final cleaned = raw.replaceAll(RegExp(r'^\(\d+\)'), '').trim();
        t.genre = cleaned.isEmpty ? '' : cleaned;
      }
    case 'TYER':
    case 'TYE':
    case 'TDRC':
      t.setYear(_id3Text(b, d, end));
    case 'TRCK':
    case 'TRK':
      t.setTrack(_id3Text(b, d, end));
    case 'TPOS':
    case 'TPA':
      t.setDisc(_id3Text(b, d, end));
    case 'APIC':
      _id3Apic(b, d, end, t, v22: false);
    case 'PIC':
      _id3Apic(b, d, end, t, v22: true);
    case 'USLT':
    case 'ULT':
      t.setLyrics(_id3Uslt(b, d, end));
    case 'TXXX':
    case 'TXX':
      _id3Txxx(b, d, end, t);
  }
}

/// USLT/ULT：编码(1) + 语言(3) + 内容描述(终止符) + 歌词正文。
String _id3Uslt(Uint8List b, int d, int end) {
  if (d + 4 > end) return '';
  final enc = b[d];
  var p = _skipTerminator(b, d + 4, end, enc);
  if (p >= end) return '';
  return _id3Decode(b, p, end, enc);
}

/// TXXX：编码(1) + 描述(终止符) + 值。只认歌词语义的描述名。
void _id3Txxx(Uint8List b, int d, int end, _Builder t) {
  if (d >= end) return;
  final enc = b[d];
  final descEnd = _skipTerminator(b, d + 1, end, enc);
  final descRaw = _id3Decode(b, d + 1, descEnd, enc)
      .replaceAll('\x00', '')
      .toUpperCase()
      .trim();
  if (descRaw == 'REPLAYGAIN_TRACK_GAIN' || descRaw == 'REPLAYGAIN_TRACK_PEAK') {
    if (descEnd >= end) return;
    t.setReplayGain(descRaw, _id3Decode(b, descEnd, end, enc));
    return;
  }
  if (descRaw != 'LYRICS' &&
      descRaw != 'UNSYNCEDLYRICS' &&
      descRaw != 'UNSYNCED LYRICS') {
    return;
  }
  if (descEnd >= end) return;
  t.setLyrics(_id3Decode(b, descEnd, end, enc));
}

void _id3Apic(Uint8List b, int d, int end, _Builder t, {required bool v22}) {
  if (t.cover != null || d >= end) return;
  final enc = b[d];
  var p = d + 1;
  String mime;
  if (v22) {
    mime = _ascii(b, p, p + 3).trim(); // 'JPG' / 'PNG'
    p += 3;
    if (mime == 'JPG') mime = 'image/jpeg';
    if (mime == 'PNG') mime = 'image/png';
  } else {
    final s = p;
    while (p < end && b[p] != 0) {
      p++;
    }
    mime = latin1.decode(b.sublist(s, p), allowInvalid: true).trim();
    p += 1;
  }
  p += 1; // picture type
  p = _skipTerminator(b, p, end, enc); // description
  if (p >= end) return;
  t.setCover(b.sublist(p, end), mime);
}

// ============================================================ FLAC

void _parseFlac(Uint8List b, _Builder t) {
  if (b.length < 8) return;
  if (!(b[0] == 0x66 && b[1] == 0x4C && b[2] == 0x61 && b[3] == 0x43)) return;
  var p = 4;
  while (p + 4 <= b.length) {
    final isLast = (b[p] & 0x80) != 0;
    final type = b[p] & 0x7F;
    final len = (_u8(b, p + 1) << 16) | (_u8(b, p + 2) << 8) | _u8(b, p + 3);
    final d = p + 4;
    final end = d + len;
    if (end > b.length) break; // 头部截断（封面过大或文件不完整）
    switch (type) {
      case 0:
        _flacStreamInfo(b, d, end, t);
      case 4:
        _vorbisComment(b, d, end, t);
      case 6:
        _flacPicture(b, d, end, t);
    }
    p = end;
    if (isLast) break;
  }
}

void _flacStreamInfo(Uint8List b, int d, int end, _Builder t) {
  if (d + 18 > end) return;
  var v = 0;
  for (var i = 0; i < 8; i++) {
    v = (v << 8) | _u8(b, d + 10 + i);
  }
  final sampleRate = (v >> 44) & 0xFFFFF;
  final channels = ((v >> 41) & 0x7) + 1;
  final totalSamples = v & 0xFFFFFFFFF; // 36 bit
  t.sampleRate = sampleRate;
  t.channels = channels;
  if (sampleRate > 0 && totalSamples > 0) {
    t.durationMs = (totalSamples * 1000 / sampleRate).round();
  }
  // 码率：用文件大小推算不在此处（无文件长度）；由上层按需估算。
}

void _vorbisComment(Uint8List b, int d, int end, _Builder t) {
  var p = d;
  if (p + 4 > end) return;
  final vendorLen = _le32(b, p);
  p += 4 + vendorLen;
  if (p + 4 > end) return;
  final count = _le32(b, p);
  p += 4;
  final coverKeys = <String>{'METADATA_BLOCK_PICTURE', 'COVERART', 'COVERARTMIME'};
  for (var i = 0; i < count && p + 4 <= end; i++) {
    final len = _le32(b, p);
    p += 4;
    if (len < 0 || p + len > end) break;
    final entry = utf8.decode(b.sublist(p, p + len), allowMalformed: true);
    p += len;
    final eq = entry.indexOf('=');
    if (eq <= 0) continue;
    final key = entry.substring(0, eq).toUpperCase().trim();
    final value = entry.substring(eq + 1).trim();
    if (value.isEmpty) continue;
    switch (key) {
      case 'TITLE':
        if (t.title.isEmpty) t.title = value;
      case 'ARTIST':
        t.addArtist(value);
      case 'ALBUM':
        if (t.album.isEmpty) t.album = value;
      case 'ALBUMARTIST':
        if (t.albumArtist.isEmpty) t.albumArtist = value;
      case 'GENRE':
        if (t.genre.isEmpty) t.genre = value;
      case 'DATE':
      case 'YEAR':
        t.setYear(value);
      case 'TRACKNUMBER':
        t.setTrack(value);
      case 'DISCNUMBER':
        t.setDisc(value);
      case 'METADATA_BLOCK_PICTURE':
        if (t.cover == null) {
          try {
            final bytes = base64.decode(value);
            _flacPictureBlock(bytes, 0, bytes.length, t);
          } catch (_) {}
        }
      case 'COVERART':
        if (t.cover == null) {
          try {
            t.setCover(base64.decode(value), '');
          } catch (_) {}
        }
      case 'LYRICS':
      case 'UNSYNCEDLYRICS':
      case 'UNSYNCED LYRICS':
        t.setLyrics(value);
      case 'REPLAYGAIN_TRACK_GAIN':
      case 'REPLAYGAIN_TRACK_PEAK':
        t.setReplayGain(key, value);
    }
    if (coverKeys.contains(key)) continue;
  }
}

void _flacPicture(Uint8List b, int d, int end, _Builder t) =>
    _flacPictureBlock(b, d, end, t);

void _flacPictureBlock(Uint8List b, int d, int end, _Builder t) {
  if (t.cover != null) return;
  var p = d;
  if (p + 8 > end) return;
  p += 4; // picture type
  final mimeLen = _be32(b, p);
  p += 4;
  if (p + mimeLen > end) return;
  final mime = latin1.decode(b.sublist(p, p + mimeLen), allowInvalid: true);
  p += mimeLen;
  if (p + 4 > end) return;
  final descLen = _be32(b, p);
  p += 4 + descLen;
  p += 16; // width/height/depth/colors
  if (p + 4 > end) return;
  final dataLen = _be32(b, p);
  p += 4;
  if (p + dataLen > end || dataLen <= 0) return;
  t.setCover(b.sublist(p, p + dataLen), mime);
}

// ============================================================ MP4 / M4A

(int, int)? _findAtom(Uint8List b, int start, int end, String name) {
  var p = start;
  while (p + 8 <= end) {
    var size = _be32(b, p);
    final type = _ascii(b, p + 4, p + 8);
    var header = 8;
    if (size == 1) {
      if (p + 16 > end) return null;
      final hi = _be32(b, p + 8);
      final lo = _be32(b, p + 12);
      size = (hi << 32) | lo;
      header = 16;
    } else if (size == 0) {
      size = end - p;
    }
    if (size < header || p + size > end) {
      return null;
    }
    if (type == name) return (p + header, p + size);
    p += size;
  }
  return null;
}

void _parseMp4(Uint8List b, _Builder t) {
  final moov = _findAtom(b, 0, b.length, 'moov');
  if (moov == null) {
    AudioTagReader._log('mp4: moov not found');
    return;
  }
  final (ms, me) = moov;
  AudioTagReader._log('mp4: moov=$ms..$me');

  final mvhd = _findAtom(b, ms, me, 'mvhd');
  if (mvhd != null) {
    final (s, e) = mvhd;
    if (s + 4 <= e) {
      final version = _u8(b, s);
      if (version == 1 && s + 32 <= e) {
        final timescale = _be32(b, s + 20);
        final hi = _be32(b, s + 24);
        final lo = _be32(b, s + 28);
        final duration = (hi << 32) | lo;
        if (timescale > 0) {
          t.durationMs = (duration * 1000 / timescale).round();
        }
      } else if (s + 20 <= e) {
        final timescale = _be32(b, s + 12);
        final duration = _be32(b, s + 16);
        if (timescale > 0) {
          t.durationMs = (duration * 1000 / timescale).round();
        }
      }
    }
  }

  final udta = _findAtom(b, ms, me, 'udta');
  if (udta == null) {
    AudioTagReader._log('mp4: udta not found');
    return;
  }
  final meta = _findAtom(b, udta.$1, udta.$2, 'meta');
  if (meta == null) {
    AudioTagReader._log('mp4: meta not found');
    return;
  }
  // meta 是 fullbox：4 字节 version/flags 之后才是子 atom。
  final ilst = _findAtom(b, meta.$1 + 4, meta.$2, 'ilst');
  if (ilst == null) {
    final p = meta.$1 + 4;
    AudioTagReader._log('mp4: ilst not found (meta=${meta.$1}..${meta.$2}) '
        'probeType=${_ascii(b, p + 4, p + 8)} probeSize=${_be32(b, p)} '
        'head=${b.sublist(meta.$1, (meta.$1 + 16).clamp(0, b.length)).toList()}');
    return;
  }
  AudioTagReader._log('mp4: ilst=${ilst.$1}..${ilst.$2}');

  var p = ilst.$1;
  final end = ilst.$2;
  while (p + 8 <= end) {
    var size = _be32(b, p);
    final type = _ascii(b, p + 4, p + 8);
    var header = 8;
    if (size == 1) {
      final hi = _be32(b, p + 8);
      final lo = _be32(b, p + 12);
      size = (hi << 32) | lo;
      header = 16;
    }
    if (size < header || p + size > end) break;
    final itemStart = p + header;
    final itemEnd = p + size;
    final data = _findAtom(b, itemStart, itemEnd, 'data');
    AudioTagReader._log('mp4: item $type data=${data != null}');
    if (type == '----') {
      _mp4Freeform(b, itemStart, itemEnd, t);
    } else if (data != null) {
      _mp4Item(type, b, data.$1, data.$2, t);
    }
    p += size;
  }
}

void _mp4Freeform(Uint8List b, int start, int end, _Builder t) {
  final nameAtom = _findAtom(b, start, end, 'name');
  final dataAtom = _findAtom(b, start, end, 'data');
  if (nameAtom == null || dataAtom == null) return;
  final (ns, ne) = nameAtom;
  if (ns >= ne) return;
  final name = utf8
      .decode(b.sublist(ns, ne), allowMalformed: true)
      .replaceAll('\x00', '')
      .trim()
      .toUpperCase();
  final (ds, de) = dataAtom;
  if (ds + 8 > de) return;
  final value =
      utf8.decode(b.sublist(ds + 8, de), allowMalformed: true).trim();
  if (name == 'REPLAYGAIN_TRACK_GAIN' || name == 'REPLAYGAIN_TRACK_PEAK') {
    t.setReplayGain(name, value);
  }
}

void _mp4Item(String type, Uint8List b, int d, int end, _Builder t) {
  if (d + 8 > end) return;
  final dataType = _be32(b, d); // 1=UTF-8 文本 13=JPEG 14=PNG 0=binary
  final payloadStart = d + 8;
  if (payloadStart >= end) return;

  String text() =>
      utf8.decode(b.sublist(payloadStart, end), allowMalformed: true).trim();

  switch (type) {
    case '©nam':
      if (t.title.isEmpty) t.title = text();
    case '©ART':
      t.addArtist(text());
    case 'aART':
      if (t.albumArtist.isEmpty) t.albumArtist = text();
    case '©alb':
      if (t.album.isEmpty) t.album = text();
    case '©gen':
      if (t.genre.isEmpty) t.genre = text();
    case '©day':
      t.setYear(text());
    case 'trkn':
      if (t.trackNo == 0 && payloadStart + 4 <= end) {
        // 2 字节保留 + 2 字节 track + 2 字节 total
        t.trackNo = _be16(b, payloadStart + 2);
      }
    case 'disk':
      if (t.discNo == 0 && payloadStart + 4 <= end) {
        t.discNo = _be16(b, payloadStart + 2);
      }
    case 'covr':
      if (t.cover == null) {
        final mime = dataType == 14 ? 'image/png' : 'image/jpeg';
        t.setCover(b.sublist(payloadStart, end), mime);
      }
    case '©lyr':
      t.setLyrics(text());
  }
}

// ============================================================ OGG / Opus

/// 一个 Ogg 页的载荷区间。
(int payloadStart, int payloadEnd)? _oggPage(Uint8List b, int p) {
  if (p + 27 > b.length) return null;
  if (!(b[p] == 0x4F && b[p + 1] == 0x67 && b[p + 2] == 0x67 && b[p + 3] == 0x53)) {
    return null;
  }
  final nsegs = _u8(b, p + 26);
  if (p + 27 + nsegs > b.length) return null;
  var size = 0;
  for (var i = 0; i < nsegs; i++) {
    size += _u8(b, p + 27 + i);
  }
  final start = p + 27 + nsegs;
  final end = start + size;
  if (end > b.length) return null;
  return (start, end);
}

void _parseOgg(Uint8List b, int fileLen, _Builder t) {
  var p = 0;
  var packets = 0;
  // 头部若干页里就能拿到识别头与注释头，不需要遍历全文件。
  while (p + 27 <= b.length && packets < 8) {
    final page = _oggPage(b, p);
    if (page == null) break;
    final (s, e) = page;
    final payload = b.sublist(s, e);
    if (payload.length >= 16) {
      if (payload[0] == 0x01 && _ascii(payload, 1, 7) == 'vorbis') {
        t.channels = _u8(payload, 11);
        t.sampleRate = _le32(payload, 12);
        final nomBitrate = _le32(payload, 20); // 名义码率（部分编码器写 0）
        if (nomBitrate > 0) t.bitrate = nomBitrate;
      } else if (_ascii(payload, 0, 8) == 'OpusHead') {
        t.channels = _u8(payload, 9);
        t.sampleRate = _le32(payload, 12);
      } else if (payload[0] == 0x03 && _ascii(payload, 1, 7) == 'vorbis') {
        _vorbisComment(payload, 7, payload.length, t);
        packets++;
      } else if (_ascii(payload, 0, 8) == 'OpusTags') {
        _vorbisComment(payload, 8, payload.length, t);
        packets++;
      }
    }
    // 下一页：按段表长度推进，简单起见整页搜索下一个 'OggS'。
    var next = e;
    while (next + 4 <= b.length) {
      if (b[next] == 0x4F && b[next + 1] == 0x67 && b[next + 2] == 0x67 && b[next + 3] == 0x53) {
        break;
      }
      next++;
    }
    if (next == p) break;
    p = next;
    packets++;
  }

  // 时长：末页 granule position / 采样率。
  final rate = t.sampleRate > 0
      ? t.sampleRate
      : (_ascii(b, 0, 0).isEmpty ? 48000 : 48000);
  var last = -1;
  final from = (fileLen - 65536) < 0 ? 0 : (b.length - 65536);
  for (var i = from; i + 14 <= b.length; i++) {
    if (b[i] == 0x4F && b[i + 1] == 0x67 && b[i + 2] == 0x67 && b[i + 3] == 0x53) {
      last = i;
    }
  }
  if (last >= 0 && last + 14 <= b.length) {
    final granule = _le64(b, last + 6);
    final base = _ascii(b, 0, 0).isEmpty ? rate : rate;
    if (base > 0 && granule > 0) {
      t.durationMs = (granule * 1000 / base).round();
    }
  }
  if (t.bitrate == 0 && t.durationMs > 0) {
    t.bitrate = (fileLen * 8 * 1000 / t.durationMs).round();
  }
}

// ============================================================ WAV

void _parseWav(Uint8List b, _Builder t) {
  if (b.length < 12) return;
  if (!(_ascii(b, 0, 4) == 'RIFF' && _ascii(b, 8, 12) == 'WAVE')) return;
  var p = 12;
  var byteRate = 0;
  var dataSize = 0;
  while (p + 8 <= b.length) {
    final id = _ascii(b, p, p + 4);
    final sz = _le32(b, p + 4);
    final d = p + 8;
    if (sz < 0) break;
    if (id == 'fmt ' && d + 16 <= b.length) {
      t.channels = _le16(b, d + 2);
      t.sampleRate = _le32(b, d + 4);
      byteRate = _le32(b, d + 8);
      if (byteRate > 0) t.bitrate = byteRate * 8;
    } else if (id == 'data') {
      dataSize = sz;
    } else if (id == 'LIST' && d + 4 <= b.length && _ascii(b, d, d + 4) == 'INFO') {
      _wavInfo(b, d + 4, (d + sz).clamp(0, b.length), t);
    } else if ((id == 'id3 ' || id == 'ID3 ') && d < b.length) {
      final major = d + 3 < b.length ? _u8(b, d + 3) : 3;
      _parseId3(b, d, (d + sz).clamp(0, b.length), major, t);
    }
    if (sz <= 0) break;
    // RIFF 规定块要偶数字节对齐，但真实文件里常有省略填充字节的，直接按
    // 「sz + 填充」跳会错位一格，后面所有块都读不到（时长变 0）。这里做个容错：
    // 对齐位置看起来不像块标识、而未对齐位置像，就走未对齐的那个。
    var next = d + sz + (sz & 1);
    if ((sz & 1) == 1 &&
        !_plausibleChunkId(b, next) &&
        _plausibleChunkId(b, d + sz)) {
      next = d + sz;
    }
    p = next;
  }
  if (byteRate > 0 && dataSize > 0) {
    t.durationMs = (dataSize * 1000 / byteRate).round();
  }
}

/// 这个偏移处是否像一个 RIFF 块标识（4 个可打印 ASCII）。
bool _plausibleChunkId(Uint8List b, int p) {
  if (p < 0 || p + 4 > b.length) return false;
  for (var i = 0; i < 4; i++) {
    final c = b[p + i];
    if (c < 0x20 || c > 0x7E) return false;
  }
  return true;
}

void _wavInfo(Uint8List b, int d, int end, _Builder t) {
  var p = d;
  while (p + 8 <= end) {
    final id = _ascii(b, p, p + 4);
    final sz = _le32(b, p + 4);
    var s = p + 8;
    var e = s + sz;
    if (e > end) e = end;
    if (s < e) {
      var trimmed = e;
      while (trimmed > s && (b[trimmed - 1] == 0 || b[trimmed - 1] == 0x20)) {
        trimmed--;
      }
      final v = utf8.decode(b.sublist(s, trimmed), allowMalformed: true).trim();
      switch (id) {
        case 'INAM':
          if (t.title.isEmpty) t.title = v;
        case 'IART':
          t.addArtist(v);
        case 'IPRD':
          if (t.album.isEmpty) t.album = v;
        case 'IAAR':
          if (t.albumArtist.isEmpty) t.albumArtist = v;
        case 'IGNR':
          if (t.genre.isEmpty) t.genre = v;
        case 'ICRD':
          t.setYear(v);
        case 'ITRK':
          t.setTrack(v);
      }
    }
    if (sz <= 0) break;
    p = s + sz + (sz & 1);
  }
}

// ============================================================ ADTS (AAC)

void _parseAdts(Uint8List b, _Builder t) {
  var p = 0;
  // 跳过 ID3（部分 .aac 带标签）。
  if (b.length > 10 && _ascii(b, 0, 3) == 'ID3') {
    final size = _syncsafe(b, 6);
    _parseId3(b, 0, (10 + size).clamp(0, b.length), b[3], t);
    p = 10 + size;
  }
  while (p + 7 <= b.length) {
    if (b[p] == 0xFF && (b[p + 1] & 0xF0) == 0xF0) break;
    p++;
  }
  if (p + 7 > b.length) return;
  final srIdx = (b[p + 2] >> 2) & 0xF;
  const rates = <int>[
    96000, 88200, 64000, 48000, 44100, 32000, 24000, 22050,
    16000, 12000, 11025, 8000, 7350, 0, 0, 0
  ];
  final sr = rates[srIdx];
  final channelCfg = ((b[p + 2] & 0x1) << 2) | ((b[p + 3] >> 6) & 0x3);
  if (sr > 0) t.sampleRate = sr;
  if (channelCfg > 0 && channelCfg < 8) t.channels = channelCfg;
}
