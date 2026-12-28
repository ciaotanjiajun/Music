/// 本地音频标签写入器：纯 Dart，不依赖 Flutter / 原生库。
///
/// 目前支持现有读取器中最主流的两种可写容器：
/// - MP3：重写 ID3v2.3 文本帧（TIT2/TPE1/TALB/TPE2/TYER/TRCK），保留 APIC/USLT 等
///   其他帧与 ID3v2 之后的原始音频字节；
/// - FLAC：重写 VORBIS_COMMENT 块，保留 STREAMINFO、PICTURE 等元数据块与音频帧。
///
/// 写入流程：先在内存完成新文件 → 把原文件完整复制到备份目录 → 同目录临时文件
/// flush 后原子替换原文件。任何一步失败都保留原文件不动，并清理临时文件。
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'local_track.dart';
import 'tag_reader.dart';

/// 一次标签编辑的新值。
class LocalTagEdit {
  const LocalTagEdit({
    required this.title,
    required this.artists,
    required this.album,
    required this.albumArtist,
    required this.year,
    required this.trackNo,
  });

  final String title;
  final List<String> artists;
  final String album;
  final String albumArtist;
  final int year;
  final int trackNo;

  factory LocalTagEdit.fromTrack(LocalTrack t) => LocalTagEdit(
        title: t.title,
        artists: List<String>.from(t.artists),
        album: t.album,
        albumArtist: t.albumArtist,
        year: t.year,
        trackNo: t.trackNo,
      );

  LocalTagEdit normalized() => LocalTagEdit(
        title: title.trim(),
        artists: [
          for (final a in artists)
            if (a.trim().isNotEmpty) a.trim(),
        ],
        album: album.trim(),
        albumArtist: albumArtist.trim(),
        year: year < 0 ? 0 : year,
        trackNo: trackNo < 0 ? 0 : trackNo,
      );

  bool sameAs(LocalTagEdit other) =>
      title.trim() == other.title.trim() &&
      _sameArtists(artists, other.artists) &&
      album.trim() == other.album.trim() &&
      albumArtist.trim() == other.albumArtist.trim() &&
      year == other.year &&
      trackNo == other.trackNo;

  static bool _sameArtists(List<String> a, List<String> b) {
    final x = a.map((e) => e.trim()).where((e) => e.isNotEmpty).toList();
    final y = b.map((e) => e.trim()).where((e) => e.isNotEmpty).toList();
    if (x.length != y.length) return false;
    for (var i = 0; i < x.length; i++) {
      if (x[i] != y[i]) return false;
    }
    return true;
  }
}

enum TagWriteFailure {
  unsupportedFormat,
  invalidFile,
  fileMissing,
  notWritable,
  io
}

class TagWriteException implements Exception {
  const TagWriteException(this.failure, this.message);
  final TagWriteFailure failure;
  final String message;

  @override
  String toString() => message;
}

class TagWriteResult {
  const TagWriteResult({
    required this.path,
    required this.backupPath,
    required this.sizeBytes,
    required this.modifiedMs,
  });

  final String path;
  final String backupPath;
  final int sizeBytes;
  final int modifiedMs;
}

class AudioTagWriter {
  static const Set<String> supportedExtensions = {'.mp3', '.flac'};

  static String _extOf(String path) {
    final dot = path.lastIndexOf('.');
    return dot < 0 ? '' : path.substring(dot).toLowerCase();
  }

  /// 返回不可编辑原因；可编辑时返回 null。
  static Future<String?> checkWritable(String path) async {
    final p = path.trim();
    if (p.isEmpty) return '没有本地文件路径';
    final ext = _extOf(p);
    if (!supportedExtensions.contains(ext)) {
      return '当前格式暂不支持编辑标签 | 支持 MP3 与 FLAC';
    }
    final file = File(p);
    if (!await file.exists()) return '文件不存在或已被移动';
    try {
      // append 模式不会改动任何字节，只用于探测实际写入权限与只读属性。
      final raf = await file.open(mode: FileMode.append);
      await raf.close();
    } catch (_) {
      return '文件不可写 | 请检查只读属性或文件权限';
    }
    final probe = File(
      '${file.parent.path}${Platform.pathSeparator}.music-write-probe-${DateTime.now().microsecondsSinceEpoch}',
    );
    try {
      await probe.writeAsBytes(const [0], flush: true);
      await probe.delete();
    } catch (_) {
      try {
        if (await probe.exists()) await probe.delete();
      } catch (_) {}
      return '所在文件夹不可写 | 请检查目录权限';
    }
    return null;
  }

  /// 写入标签，成功后原文件内容被原子替换，并在 [backupDir] 留下一份完整备份。
  static Future<TagWriteResult> write(
    String path,
    LocalTagEdit edit, {
    required String backupDir,
  }) async {
    final reason = await checkWritable(path);
    if (reason != null) {
      final ext = _extOf(path);
      final exists = await File(path).exists();
      final failure = !supportedExtensions.contains(ext)
          ? TagWriteFailure.unsupportedFormat
          : (!exists
              ? TagWriteFailure.fileMissing
              : TagWriteFailure.notWritable);
      throw TagWriteException(failure, reason);
    }
    final ext = _extOf(path);
    final file = File(path);
    final Uint8List original;
    try {
      original = await file.readAsBytes();
    } catch (_) {
      throw const TagWriteException(TagWriteFailure.io, '读取原文件失败，未做任何修改');
    }
    final normalized = edit.normalized();
    final Uint8List output;
    try {
      if (ext == '.mp3') {
        output = _rewriteMp3(original, normalized);
      } else if (ext == '.flac') {
        output = _rewriteFlac(original, normalized);
      } else {
        throw const TagWriteException(
            TagWriteFailure.unsupportedFormat, '当前格式暂不支持编辑标签 | 支持 MP3 与 FLAC');
      }
    } on TagWriteException {
      rethrow;
    } catch (_) {
      throw const TagWriteException(
          TagWriteFailure.invalidFile, '文件标签结构无法解析，已取消写入');
    }

    final backupRoot = Directory(backupDir);
    String backupPath;
    try {
      await backupRoot.create(recursive: true);
      backupPath =
          '${backupRoot.path}${Platform.pathSeparator}${fnv1a(path.toLowerCase()).toRadixString(16)}-${DateTime.now().millisecondsSinceEpoch}.bak';
      await File(backupPath).writeAsBytes(original, flush: true);
    } catch (_) {
      throw const TagWriteException(TagWriteFailure.io, '无法创建备份文件，原文件未修改');
    }

    final now = DateTime.now().microsecondsSinceEpoch;
    final tempPath =
        '${file.parent.path}${Platform.pathSeparator}.${_baseName(path)}.music-tmp-$now';
    final temp = File(tempPath);
    try {
      await temp.writeAsBytes(output, flush: true);
      await _atomicReplace(temp, file, now);
    } catch (e) {
      try {
        if (await temp.exists()) await temp.delete();
      } catch (_) {}
      if (e is TagWriteException) rethrow;
      throw const TagWriteException(TagWriteFailure.io, '写入失败 | 原文件未改动');
    }
    final st = await file.stat();
    return TagWriteResult(
      path: path,
      backupPath: backupPath,
      sizeBytes: st.size,
      modifiedMs: st.modified.millisecondsSinceEpoch,
    );
  }

  static Future<void> _atomicReplace(File temp, File target, int now) async {
    try {
      await temp.rename(target.path);
      return;
    } on FileSystemException {
      // Windows 某些文件系统不允许 rename 直接覆盖：先把原文件移到旁边，
      // 替换失败时再恢复原名，保证任何失败路径下原文件仍在。
    }
    final oldPath =
        '${target.parent.path}${Platform.pathSeparator}.${_baseName(target.path)}.music-old-$now';
    final oldFile = File(oldPath);
    await target.rename(oldPath);
    try {
      await temp.rename(target.path);
      try {
        await oldFile.delete();
      } catch (_) {}
    } catch (_) {
      try {
        if (await oldFile.exists()) await oldFile.rename(target.path);
      } catch (_) {}
      rethrow;
    }
  }

  static String _baseName(String path) {
    final i = path.lastIndexOf(RegExp(r'[\\/]'));
    return i < 0 ? path : path.substring(i + 1);
  }
}

// ============================================================ MP3 / ID3v2.3

const _id3EditableFrames = <String>{
  'TIT2',
  'TPE1',
  'TALB',
  'TPE2',
  'TYER',
  'TDRC',
  'TRCK',
};

Uint8List _rewriteMp3(Uint8List bytes, LocalTagEdit edit) {
  var audioStart = 0;
  final preserved = <Uint8List>[];
  if (bytes.length >= 10 &&
      bytes[0] == 0x49 &&
      bytes[1] == 0x44 &&
      bytes[2] == 0x33) {
    final major = bytes[3];
    final flags = bytes[5];
    final tagSize = _syncSafeRead(bytes, 6);
    var total = 10 + tagSize;
    if (flags & 0x10 != 0) total += 10; // footer
    audioStart = total <= bytes.length ? total : bytes.length;
    if (major == 3 || major == 4) {
      var p = 10;
      final end = 10 + tagSize <= bytes.length ? 10 + tagSize : bytes.length;
      while (p + 10 <= end) {
        final id = ascii.decode(bytes.sublist(p, p + 4), allowInvalid: true);
        if (id.trim().isEmpty) break;
        final size =
            major == 4 ? _syncSafeRead(bytes, p + 4) : _be32Read(bytes, p + 4);
        final frameEnd = p + 10 + size;
        if (size <= 0 || frameEnd > end) break;
        if (!_id3EditableFrames.contains(id)) {
          preserved.add(bytes.sublist(p, frameEnd));
        }
        p = frameEnd;
      }
    }
  }
  final frames = <Uint8List>[];
  void addText(String id, String value) {
    if (value.trim().isEmpty) return;
    frames.add(_id3TextFrame(id, value.trim()));
  }

  addText('TIT2', edit.title);
  addText('TPE1', edit.artists.join(' / '));
  addText('TALB', edit.album);
  addText('TPE2', edit.albumArtist);
  if (edit.year > 0) addText('TYER', edit.year.toString());
  if (edit.trackNo > 0) addText('TRCK', edit.trackNo.toString());
  frames.addAll(preserved);

  final body = BytesBuilder(copy: false);
  for (final frame in frames) {
    body.add(frame);
  }
  final bodyBytes = body.takeBytes();
  final header = Uint8List(10);
  header[0] = 0x49;
  header[1] = 0x44;
  header[2] = 0x33;
  header[3] = 3;
  header[4] = 0;
  header[5] = 0;
  _writeSyncSafe(header, 6, bodyBytes.length);
  final out = BytesBuilder(copy: false)
    ..add(header)
    ..add(bodyBytes)
    ..add(bytes.sublist(audioStart));
  return out.takeBytes();
}

Uint8List _id3TextFrame(String id, String value) {
  final text = <int>[1, 0xFF, 0xFE];
  for (final unit in value.codeUnits) {
    text.add(unit & 0xFF);
    text.add((unit >> 8) & 0xFF);
  }
  final frame = Uint8List(10 + text.length);
  frame.setRange(0, 4, ascii.encode(id));
  _be32Write(frame, 4, text.length);
  frame[8] = 0;
  frame[9] = 0;
  frame.setRange(10, frame.length, text);
  return frame;
}

int _syncSafeRead(Uint8List b, int start) =>
    ((b[start] & 0x7F) << 21) |
    ((b[start + 1] & 0x7F) << 14) |
    ((b[start + 2] & 0x7F) << 7) |
    (b[start + 3] & 0x7F);

void _writeSyncSafe(Uint8List b, int start, int n) {
  b[start] = (n >> 21) & 0x7F;
  b[start + 1] = (n >> 14) & 0x7F;
  b[start + 2] = (n >> 7) & 0x7F;
  b[start + 3] = n & 0x7F;
}

int _be32Read(Uint8List b, int start) =>
    (b[start] << 24) |
    (b[start + 1] << 16) |
    (b[start + 2] << 8) |
    b[start + 3];

void _be32Write(Uint8List b, int start, int n) {
  b[start] = (n >> 24) & 0xFF;
  b[start + 1] = (n >> 16) & 0xFF;
  b[start + 2] = (n >> 8) & 0xFF;
  b[start + 3] = n & 0xFF;
}

// ============================================================ FLAC

class _MetaBlock {
  _MetaBlock(this.type, this.data);
  final int type;
  final Uint8List data;
}

Uint8List _rewriteFlac(Uint8List bytes, LocalTagEdit edit) {
  if (bytes.length < 8 ||
      bytes[0] != 0x66 ||
      bytes[1] != 0x4C ||
      bytes[2] != 0x61 ||
      bytes[3] != 0x43) {
    throw const TagWriteException(
        TagWriteFailure.invalidFile, '不是有效的 FLAC 文件，已取消写入');
  }
  final blocks = <_MetaBlock>[];
  var p = 4;
  var hasStreamInfo = false;
  Map<String, List<String>> existingComments = {};
  var foundComment = false;
  while (p + 4 <= bytes.length) {
    final isLast = bytes[p] & 0x80 != 0;
    final type = bytes[p] & 0x7F;
    final len = (bytes[p + 1] << 16) | (bytes[p + 2] << 8) | bytes[p + 3];
    final d = p + 4;
    final end = d + len;
    if (end > bytes.length) {
      throw const TagWriteException(
          TagWriteFailure.invalidFile, 'FLAC 元数据块不完整，已取消写入');
    }
    final data = Uint8List.fromList(bytes.sublist(d, end));
    if (type == 0) hasStreamInfo = true;
    if (type == 4) {
      existingComments = _parseVorbisComment(data);
      foundComment = true;
    } else {
      blocks.add(_MetaBlock(type, data));
    }
    p = end;
    if (isLast) break;
  }
  if (!hasStreamInfo) {
    throw const TagWriteException(
        TagWriteFailure.invalidFile, 'FLAC 缺少 STREAMINFO，已取消写入');
  }
  final audio = bytes.sublist(p);
  const replacedKeys = {
    'TITLE',
    'ARTIST',
    'ALBUM',
    'ALBUMARTIST',
    'YEAR',
    'DATE',
    'TRACKNUMBER',
  };
  final comments = <String>[];
  if (edit.title.isNotEmpty) comments.add('TITLE=${edit.title}');
  for (final artist in edit.artists) {
    if (artist.isNotEmpty) comments.add('ARTIST=$artist');
  }
  if (edit.album.isNotEmpty) comments.add('ALBUM=${edit.album}');
  if (edit.albumArtist.isNotEmpty) {
    comments.add('ALBUMARTIST=${edit.albumArtist}');
  }
  if (edit.year > 0) comments.add('YEAR=${edit.year}');
  if (edit.trackNo > 0) comments.add('TRACKNUMBER=${edit.trackNo}');
  existingComments.forEach((key, values) {
    if (replacedKeys.contains(key)) return;
    for (final v in values) {
      if (v.trim().isEmpty) continue;
      comments.add('$key=$v');
    }
  });
  final commentBlock = _buildVorbisComment(comments);
  final outBlocks = <_MetaBlock>[];
  var inserted = false;
  for (var i = 0; i < blocks.length; i++) {
    outBlocks.add(blocks[i]);
    if (!foundComment && i == 0) {
      outBlocks.add(_MetaBlock(4, commentBlock));
      inserted = true;
    }
  }
  if (foundComment) {
    // 新 Vorbis comment 放在 STREAMINFO 之后（若原本没有 comment 已插在首块后）。
    outBlocks.insert(
        outBlocks.isEmpty ? 0 : 1, _MetaBlock(4, commentBlock));
    inserted = true;
  }
  if (!inserted) outBlocks.add(_MetaBlock(4, commentBlock));

  final builder = BytesBuilder(copy: false)
    ..add(const [0x66, 0x4C, 0x61, 0x43]);
  for (var i = 0; i < outBlocks.length; i++) {
    final b = outBlocks[i];
    final isLast = i == outBlocks.length - 1;
    final header = Uint8List(4);
    header[0] = (isLast ? 0x80 : 0) | (b.type & 0x7F);
    header[1] = (b.data.length >> 16) & 0xFF;
    header[2] = (b.data.length >> 8) & 0xFF;
    header[3] = b.data.length & 0xFF;
    builder
      ..add(header)
      ..add(b.data);
  }
  builder.add(audio);
  return builder.takeBytes();
}

Map<String, List<String>> _parseVorbisComment(Uint8List data) {
  final out = <String, List<String>>{};
  var p = 0;
  if (p + 4 > data.length) return out;
  final vendorLen = _le32(data, p);
  p += 4 + vendorLen;
  if (p + 4 > data.length) return out;
  final count = _le32(data, p);
  p += 4;
  for (var i = 0; i < count && p + 4 <= data.length; i++) {
    final len = _le32(data, p);
    p += 4;
    if (len < 0 || p + len > data.length) break;
    final entry = utf8.decode(data.sublist(p, p + len), allowMalformed: true);
    p += len;
    final eq = entry.indexOf('=');
    if (eq <= 0) continue;
    final key = entry.substring(0, eq).toUpperCase().trim();
    final value = entry.substring(eq + 1);
    out.putIfAbsent(key, () => []).add(value);
  }
  return out;
}

Uint8List _buildVorbisComment(List<String> comments) {
  final builder = BytesBuilder(copy: false);
  void writeLe(int n) {
    builder.add([
      n & 0xFF,
      (n >> 8) & 0xFF,
      (n >> 16) & 0xFF,
      (n >> 24) & 0xFF,
    ]);
  }

  final vendor = utf8.encode('Music');
  writeLe(vendor.length);
  builder.add(vendor);
  writeLe(comments.length);
  for (final c in comments) {
    final bytes = utf8.encode(c);
    writeLe(bytes.length);
    builder.add(bytes);
  }
  return builder.takeBytes();
}

int _le32(Uint8List b, int start) =>
    b[start] |
    (b[start + 1] << 8) |
    (b[start + 2] << 16) |
    (b[start + 3] << 24);

/// 仅用于让上层按原文件状态刷新索引。
Future<AudioTag> readTagsForRefresh(String path) => AudioTagReader.read(path);
