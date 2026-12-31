/// 本地音频标签写入器：纯 Dart，不依赖 Flutter / 原生库。
///
/// 目前支持现有读取器中最主流的可写容器：
/// - MP3：重写 ID3v2.3 文本帧（TIT2/TPE1/TALB/TPE2/TYER/TRCK），保留 APIC/USLT 等
///   其他帧与 ID3v2 之后的原始音频字节；
/// - FLAC：重写 VORBIS_COMMENT 块，保留 STREAMINFO、PICTURE 等元数据块与音频帧；
/// - M4A：重写 moov/udta/meta/ilst 的 iTunes 元数据项，保留 covr/©lyr/disk 与
///   未知 atom，并按 moov 大小变化修补 stco/co64 偏移；
/// - OGG / Opus：重写 Vorbis Comment / OpusTags，保留原 vendor、未知字段与音频包，
///   重算受影响页面的 CRC、序号与分段表；
/// - WAV：更新或插入 LIST INFO 块，保留 fmt、data、内嵌 id3 与其他块，更新 RIFF
///   总长度并保持偶数对齐补位。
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
  static const Set<String> supportedExtensions = {
    '.mp3',
    '.flac',
    '.m4a',
    '.ogg',
    '.oga',
    '.opus',
    '.wav',
  };

  static const String unsupportedMessage =
      '当前格式暂不支持编辑标签 | 支持 MP3、FLAC、M4A、OGG、Opus 与 WAV';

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
      return unsupportedMessage;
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
      } else if (ext == '.m4a') {
        output = _rewriteM4a(original, normalized);
      } else if (ext == '.ogg' || ext == '.oga' || ext == '.opus') {
        output = _rewriteOgg(original, normalized);
      } else if (ext == '.wav') {
        output = _rewriteWav(original, normalized);
      } else {
        throw const TagWriteException(
            TagWriteFailure.unsupportedFormat, unsupportedMessage);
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

int _le64(Uint8List b, int start) {
  var v = 0;
  for (var i = 7; i >= 0; i--) {
    v = (v << 8) | b[start + i];
  }
  return v;
}

// ============================================================ M4A / MP4

class _Mp4Box {
  const _Mp4Box(this.type, this.start, this.headerSize, this.end);
  final String type;
  final int start;
  final int headerSize;
  final int end;
  int get payloadStart => start + headerSize;
}

List<_Mp4Box> _parseMp4Boxes(Uint8List b, int start, int end) {
  final out = <_Mp4Box>[];
  var p = start;
  while (p < end) {
    if (p + 8 > end) {
      throw const TagWriteException(
          TagWriteFailure.invalidFile, 'M4A atom 结构不完整，已取消写入');
    }
    var size = _be32Read(b, p);
    final type = String.fromCharCodes(b.sublist(p + 4, p + 8));
    var header = 8;
    if (size == 1) {
      if (p + 16 > end) {
        throw const TagWriteException(
            TagWriteFailure.invalidFile, 'M4A atom 结构不完整，已取消写入');
      }
      size = _be64Read(b, p + 8);
      header = 16;
    } else if (size == 0) {
      size = end - p;
    }
    if (size < header || p + size > end) {
      throw const TagWriteException(
          TagWriteFailure.invalidFile, 'M4A atom 长度越界，已取消写入');
    }
    out.add(_Mp4Box(type, p, header, p + size));
    p += size;
  }
  return out;
}

int _be64Read(Uint8List b, int start) {
  final hi = _be32Read(b, start);
  final lo = _be32Read(b, start + 4);
  return hi * 0x100000000 + lo;
}

void _be64Write(Uint8List b, int start, int value) {
  final hi = value ~/ 0x100000000;
  final lo = value % 0x100000000;
  _be32Write(b, start, hi);
  _be32Write(b, start + 4, lo);
}

Uint8List _mp4Box(String type, List<int> payload) {
  final typeBytes = latin1.encode(type);
  if (typeBytes.length != 4) {
    throw StateError('MP4 atom type must be 4 bytes: $type');
  }
  final total = 8 + payload.length;
  final out = Uint8List(total);
  _be32Write(out, 0, total);
  out.setRange(4, 8, typeBytes);
  out.setRange(8, total, payload);
  return out;
}

Uint8List _mp4TextItem(String type, String value) => _mp4Box(
      type,
      _mp4Box('data', [
        0x00,
        0x00,
        0x00,
        0x01, // UTF-8
        0x00,
        0x00,
        0x00,
        0x00, // locale
        ...utf8.encode(value),
      ]),
    );

Uint8List _rewriteM4a(Uint8List bytes, LocalTagEdit edit) {
  final top = _parseMp4Boxes(bytes, 0, bytes.length);
  _Mp4Box? moov;
  for (final box in top) {
    if (box.type == 'moov') {
      moov = box;
      break;
    }
  }
  if (moov == null) {
    throw const TagWriteException(
        TagWriteFailure.invalidFile, 'M4A 缺少 moov atom，已取消写入');
  }
  final oldMoovEnd = moov.end;
  var newMoov = _rebuildM4aMoov(bytes, moov, edit);
  final delta = newMoov.length - (moov.end - moov.start);
  if (delta != 0) {
    _patchM4aChunkOffsets(newMoov, delta, oldMoovEnd);
  }
  final out = BytesBuilder(copy: false);
  for (final box in top) {
    if (identical(box, moov)) {
      out.add(newMoov);
    } else {
      out.add(Uint8List.sublistView(bytes, box.start, box.end));
    }
  }
  return out.takeBytes();
}

Uint8List _rebuildM4aMoov(Uint8List bytes, _Mp4Box moov, LocalTagEdit edit) {
  final children = _parseMp4Boxes(bytes, moov.payloadStart, moov.end);
  var hasUdta = false;
  final out = BytesBuilder(copy: false);
  for (final child in children) {
    if (child.type == 'udta') {
      hasUdta = true;
      out.add(_rebuildM4aUdta(bytes, child, edit));
    } else {
      out.add(Uint8List.sublistView(bytes, child.start, child.end));
    }
  }
  if (!hasUdta) {
    out.add(_rebuildM4aUdta(bytes, null, edit));
  }
  return _mp4Box('moov', out.takeBytes());
}

Uint8List _rebuildM4aUdta(
    Uint8List bytes, _Mp4Box? udta, LocalTagEdit edit) {
  final out = BytesBuilder(copy: false);
  var hasMeta = false;
  if (udta != null) {
    final children = _parseMp4Boxes(bytes, udta.payloadStart, udta.end);
    for (final child in children) {
      if (child.type == 'meta') {
        hasMeta = true;
        out.add(_rebuildM4aMeta(bytes, child, edit));
      } else {
        out.add(Uint8List.sublistView(bytes, child.start, child.end));
      }
    }
  }
  if (!hasMeta) {
    final hdlrPayload = <int>[
      0, 0, 0, 0, // version + flags
      0, 0, 0, 0, // pre_defined
      ...latin1.encode('mdir'),
      0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, // reserved
      ...latin1.encode('appl'),
    ];
    final metaPayload = BytesBuilder(copy: false)
      ..add(const [0, 0, 0, 0])
      ..add(_mp4Box('hdlr', hdlrPayload))
      ..add(_buildM4aIlst(const <Uint8List>[], edit));
    out.add(_mp4Box('meta', metaPayload.takeBytes()));
  }
  return _mp4Box('udta', out.takeBytes());
}

Uint8List _rebuildM4aMeta(Uint8List bytes, _Mp4Box meta, LocalTagEdit edit) {
  final payloadStart = meta.payloadStart;
  if (payloadStart + 4 > meta.end) {
    throw const TagWriteException(
        TagWriteFailure.invalidFile, 'M4A meta atom 不完整，已取消写入');
  }
  final fullBox = Uint8List.sublistView(bytes, payloadStart, payloadStart + 4);
  final children = _parseMp4Boxes(bytes, payloadStart + 4, meta.end);
  var hasIlst = false;
  final out = BytesBuilder(copy: false)..add(fullBox);
  for (final child in children) {
    if (child.type == 'ilst') {
      hasIlst = true;
      out.add(_rebuildM4aIlst(bytes, child, edit));
    } else {
      out.add(Uint8List.sublistView(bytes, child.start, child.end));
    }
  }
  if (!hasIlst) {
    out.add(_buildM4aIlst(const <Uint8List>[], edit));
  }
  return _mp4Box('meta', out.takeBytes());
}

const _m4aEditableItems = <String>{
  '©nam',
  '©ART',
  'aART',
  '©alb',
  '©day',
  'trkn',
};

Uint8List _rebuildM4aIlst(
    Uint8List bytes, _Mp4Box ilst, LocalTagEdit edit) {
  final preserved = <Uint8List>[];
  for (final item in _parseMp4Boxes(bytes, ilst.payloadStart, ilst.end)) {
    if (_m4aEditableItems.contains(item.type)) continue;
    preserved.add(Uint8List.sublistView(bytes, item.start, item.end));
  }
  return _buildM4aIlst(preserved, edit);
}

Uint8List _buildM4aIlst(List<Uint8List> preserved, LocalTagEdit edit) {
  final out = BytesBuilder(copy: false);
  final title = edit.title.trim();
  if (title.isNotEmpty) out.add(_mp4TextItem('©nam', title));
  for (final artist in edit.artists) {
    final a = artist.trim();
    if (a.isNotEmpty) out.add(_mp4TextItem('©ART', a));
  }
  final album = edit.album.trim();
  if (album.isNotEmpty) out.add(_mp4TextItem('©alb', album));
  final albumArtist = edit.albumArtist.trim();
  if (albumArtist.isNotEmpty) out.add(_mp4TextItem('aART', albumArtist));
  if (edit.year > 0) out.add(_mp4TextItem('©day', edit.year.toString()));
  if (edit.trackNo > 0) {
    final t = edit.trackNo & 0xFFFF;
    out.add(_mp4Box(
      'trkn',
      _mp4Box('data', [
        0, 0, 0, 0, // binary
        0, 0, 0, 0, // locale
        0, 0,
        (t >> 8) & 0xFF,
        t & 0xFF,
        0, 0, // total
        0, 0,
      ]),
    ));
  }
  for (final p in preserved) {
    out.add(p);
  }
  return _mp4Box('ilst', out.takeBytes());
}

const _mp4ContainerTypes = <String>{
  'moov',
  'trak',
  'mdia',
  'minf',
  'stbl',
};

void _patchM4aChunkOffsets(
    Uint8List moov, int delta, int oldMoovEnd) {
  final boxes = _parseMp4Boxes(moov, 0, moov.length);
  for (final box in boxes) {
    _patchM4aBox(box, moov, delta, oldMoovEnd);
  }
}

void _patchM4aBox(
    _Mp4Box box, Uint8List bytes, int delta, int oldMoovEnd) {
  if (_mp4ContainerTypes.contains(box.type)) {
    for (final child in _parseMp4Boxes(bytes, box.payloadStart, box.end)) {
      _patchM4aBox(child, bytes, delta, oldMoovEnd);
    }
    return;
  }
  if (box.type != 'stco' && box.type != 'co64') return;
  final p = box.payloadStart;
  if (p + 8 > box.end) return;
  final count = _be32Read(bytes, p + 4);
  if (box.type == 'stco') {
    for (var i = 0; i < count; i++) {
      final o = p + 8 + i * 4;
      if (o + 4 > box.end) break;
      final old = _be32Read(bytes, o);
      if (old >= oldMoovEnd) _be32Write(bytes, o, old + delta);
    }
  } else {
    for (var i = 0; i < count; i++) {
      final o = p + 8 + i * 8;
      if (o + 8 > box.end) break;
      final old = _be64Read(bytes, o);
      if (old >= oldMoovEnd) _be64Write(bytes, o, old + delta);
    }
  }
}

// ============================================================ OGG / Opus

class _OggPageView {
  _OggPageView({
    required this.start,
    required this.headerLen,
    required this.payloadStart,
    required this.end,
    required this.headerType,
    required this.granule,
    required this.serial,
    required this.sequence,
    required this.lacing,
  });

  final int start;
  final int headerLen;
  final int payloadStart;
  final int end;
  final int headerType;
  final int granule;
  final int serial;
  final int sequence;
  final List<int> lacing;
}

List<_OggPageView> _parseOggPages(Uint8List bytes) {
  final pages = <_OggPageView>[];
  var p = 0;
  while (p < bytes.length) {
    if (p + 27 > bytes.length ||
        bytes[p] != 0x4F ||
        bytes[p + 1] != 0x67 ||
        bytes[p + 2] != 0x67 ||
        bytes[p + 3] != 0x53) {
      throw const TagWriteException(
          TagWriteFailure.invalidFile, 'OGG 页结构不完整，已取消写入');
    }
    final nsegs = bytes[p + 26];
    if (p + 27 + nsegs > bytes.length) {
      throw const TagWriteException(
          TagWriteFailure.invalidFile, 'OGG 分段表不完整，已取消写入');
    }
    final lacing = <int>[];
    var payloadLen = 0;
    for (var i = 0; i < nsegs; i++) {
      final v = bytes[p + 27 + i];
      lacing.add(v);
      payloadLen += v;
    }
    final payloadStart = p + 27 + nsegs;
    final end = payloadStart + payloadLen;
    if (end > bytes.length) {
      throw const TagWriteException(
          TagWriteFailure.invalidFile, 'OGG 页负载不完整，已取消写入');
    }
    pages.add(_OggPageView(
      start: p,
      headerLen: 27 + nsegs,
      payloadStart: payloadStart,
      end: end,
      headerType: bytes[p + 5],
      granule: _le64(bytes, p + 6),
      serial: _le32(bytes, p + 14),
      sequence: _le32(bytes, p + 18),
      lacing: lacing,
    ));
    p = end;
  }
  return pages;
}

class _OggPacket {
  _OggPacket(this.bytes, this.endPage, this.granule);
  final Uint8List bytes;
  final int endPage;
  final int granule;
}

List<_OggPacket> _extractOggPackets(
    Uint8List bytes, List<_OggPageView> pages) {
  final out = <_OggPacket>[];
  var current = BytesBuilder(copy: false);
  var hasData = false;
  for (var pi = 0; pi < pages.length; pi++) {
    final page = pages[pi];
    var p = page.payloadStart;
    for (final lace in page.lacing) {
      if (lace > 0) {
        current.add(Uint8List.sublistView(bytes, p, p + lace));
        hasData = true;
      }
      p += lace;
      if (lace < 255) {
        out.add(_OggPacket(
          current.takeBytes(),
          pi,
          page.granule,
        ));
        current = BytesBuilder(copy: false);
        hasData = false;
      }
    }
  }
  if (hasData) {
    throw const TagWriteException(
        TagWriteFailure.invalidFile, 'OGG 音频包不完整，已取消写入');
  }
  return out;
}

const _oggEditableKeys = <String>{
  'TITLE',
  'ARTIST',
  'ALBUM',
  'ALBUMARTIST',
  'DATE',
  'YEAR',
  'TRACKNUMBER',
};

class _VorbisRawComment {
  _VorbisRawComment(this.key, this.entryBytes);
  final String key;
  final List<int> entryBytes;
}

class _VorbisRaw {
  _VorbisRaw(this.vendor, this.comments, this.suffix);
  final List<int> vendor;
  final List<_VorbisRawComment> comments;

  /// 注释列表之后的原始尾字节（Vorbis 的 framing bit 等），原样保留。
  final List<int> suffix;
}

_VorbisRaw _parseVorbisRaw(Uint8List data) {
  var p = 0;
  if (p + 4 > data.length) {
    throw const TagWriteException(
        TagWriteFailure.invalidFile, 'Vorbis Comment 不完整，已取消写入');
  }
  final vendorLen = _le32(data, p);
  p += 4;
  if (vendorLen < 0 || p + vendorLen + 4 > data.length) {
    throw const TagWriteException(
        TagWriteFailure.invalidFile, 'Vorbis Comment 不完整，已取消写入');
  }
  final vendor = List<int>.from(data.sublist(p, p + vendorLen));
  p += vendorLen;
  final count = _le32(data, p);
  p += 4;
  final comments = <_VorbisRawComment>[];
  for (var i = 0; i < count; i++) {
    if (p + 4 > data.length) {
      throw const TagWriteException(
          TagWriteFailure.invalidFile, 'Vorbis Comment 不完整，已取消写入');
    }
    final len = _le32(data, p);
    p += 4;
    if (len < 0 || p + len > data.length) {
      throw const TagWriteException(
          TagWriteFailure.invalidFile, 'Vorbis Comment 不完整，已取消写入');
    }
    final entry = List<int>.from(data.sublist(p, p + len));
    p += len;
    final text = utf8.decode(entry, allowMalformed: true);
    final eq = text.indexOf('=');
    if (eq <= 0) continue;
    comments.add(_VorbisRawComment(
      text.substring(0, eq).trim().toUpperCase(),
      entry,
    ));
  }
  return _VorbisRaw(
    vendor,
    comments,
    List<int>.from(data.sublist(p)),
  );
}

Uint8List _buildVorbisRaw(
    List<int> vendor, List<List<int>> entries, {List<int> suffix = const []}) {
  final out = BytesBuilder(copy: false);
  void le(int n) =>
      out.add([n & 0xFF, (n >> 8) & 0xFF, (n >> 16) & 0xFF, (n >> 24) & 0xFF]);
  le(vendor.length);
  out.add(vendor);
  le(entries.length);
  for (final e in entries) {
    le(e.length);
    out.add(e);
  }
  out.add(suffix);
  return out.takeBytes();
}

List<_OggPacket> _rebuildOggHeaderPackets(
    List<_OggPacket> packets, LocalTagEdit edit) {
  final first = packets[0].bytes;
  final isOpus = first.length >= 8 &&
      String.fromCharCodes(first.sublist(0, 8)) == 'OpusHead';
  final isVorbis = first.length >= 7 &&
      first[0] == 0x01 &&
      String.fromCharCodes(first.sublist(1, 7)) == 'vorbis';
  if (!isOpus && !isVorbis) {
    throw const TagWriteException(
        TagWriteFailure.invalidFile, 'OGG 文件不含可编辑的 Vorbis/Opus 标签');
  }
  final headerCount = isOpus ? 2 : 3;
  if (packets.length < headerCount) {
    throw const TagWriteException(
        TagWriteFailure.invalidFile, 'OGG 头部包不完整，已取消写入');
  }
  final commentPacket = packets[1].bytes;
  final prefixLen = isOpus ? 8 : 7;
  if (commentPacket.length < prefixLen) {
    throw const TagWriteException(
        TagWriteFailure.invalidFile, 'OGG 注释头不完整，已取消写入');
  }
  final prefix = commentPacket.sublist(0, prefixLen);
  final raw = _parseVorbisRaw(commentPacket.sublist(prefixLen));
  final entries = <List<int>>[];
  void add(String key, String value) {
    if (value.trim().isEmpty) return;
    entries.add(utf8.encode('$key=${value.trim()}'));
  }

  add('TITLE', edit.title);
  for (final artist in edit.artists) {
    add('ARTIST', artist);
  }
  add('ALBUM', edit.album);
  add('ALBUMARTIST', edit.albumArtist);
  if (edit.year > 0) add('DATE', edit.year.toString());
  if (edit.trackNo > 0) add('TRACKNUMBER', edit.trackNo.toString());
  for (final c in raw.comments) {
    if (_oggEditableKeys.contains(c.key)) continue;
    entries.add(c.entryBytes);
  }
  final newComment = Uint8List.fromList([
    ...prefix,
    ..._buildVorbisRaw(raw.vendor, entries, suffix: raw.suffix),
  ]);
  final out = <_OggPacket>[
    packets[0],
    _OggPacket(newComment, 0, 0),
    if (!isOpus) packets[2],
  ];
  return out;
}
int _oggCrc(Uint8List page, List<int> table) {
  var crc = 0;
  for (final b in page) {
    crc = ((crc << 8) & 0xFFFFFFFF) ^ table[((crc >> 24) & 0xFF) ^ b];
  }
  return crc & 0xFFFFFFFF;
}

List<int> _buildOggCrcTable() {
  final table = List<int>.filled(256, 0);
  for (var i = 0; i < 256; i++) {
    var r = i << 24;
    for (var j = 0; j < 8; j++) {
      if ((r & 0x80000000) != 0) {
        r = ((r << 1) ^ 0x04C11DB7) & 0xFFFFFFFF;
      } else {
        r = (r << 1) & 0xFFFFFFFF;
      }
    }
    table[i] = r & 0xFFFFFFFF;
  }
  return table;
}

final List<int> _oggCrcTableCache = _buildOggCrcTable();

Uint8List _buildOggPage({
  required int serial,
  required int sequence,
  required int headerType,
  required int granule,
  required List<int> segments,
  required List<int> payload,
}) {
  if (segments.length > 255) {
    throw StateError('Ogg page cannot have more than 255 segments');
  }
  final page = Uint8List(27 + segments.length + payload.length);
  page.setRange(0, 4, const [0x4F, 0x67, 0x67, 0x53]);
  page[4] = 0;
  page[5] = headerType & 0xFF;
  // granule 8 LE（-1 会写为全 0xFF）
  if (granule < 0) {
    for (var i = 0; i < 8; i++) {
      page[6 + i] = 0xFF;
    }
  } else {
    var g = granule;
    for (var i = 0; i < 8; i++) {
      page[6 + i] = g & 0xFF;
      g = g >> 8;
    }
  }
  page[14] = serial & 0xFF;
  page[15] = (serial >> 8) & 0xFF;
  page[16] = (serial >> 16) & 0xFF;
  page[17] = (serial >> 24) & 0xFF;
  page[18] = sequence & 0xFF;
  page[19] = (sequence >> 8) & 0xFF;
  page[20] = (sequence >> 16) & 0xFF;
  page[21] = (sequence >> 24) & 0xFF;
  // checksum zeroed for calculation
  page[26] = segments.length;
  page.setRange(27, 27 + segments.length, segments);
  page.setRange(
      27 + segments.length, page.length, payload);
  final crc = _oggCrc(page, _oggCrcTableCache);
  page[22] = crc & 0xFF;
  page[23] = (crc >> 8) & 0xFF;
  page[24] = (crc >> 16) & 0xFF;
  page[25] = (crc >> 24) & 0xFF;
  return page;
}

List<int> _oggLacingForPacket(int len) {
  final out = <int>[];
  var remain = len;
  while (remain >= 255) {
    out.add(255);
    remain -= 255;
  }
  out.add(remain);
  return out;
}

List<Uint8List> _paginateOggHeaderPackets({
  required List<_OggPacket> packets,
  required int serial,
  required bool bos,
}) {
  // 先展开为全局分段序列，再按 255 个分装配一页：页的续包标志和 granule
  // 都由上一分段是否结束当前包、本页最后完成的包决定。
  // 规范要求识别头（Vorbis 第 1 个包 / OpusHead）单独占第一页；其余头部包
  // （Vorbis 注释+setup / OpusTags）从下一页开始，因此按包边界强制分页。
  final segLaces = <int>[];
  final segPayload = <List<int>>[];
  final segPacketEnd = <bool>[];
  final segGranule = <int>[];
  int? firstPacketEndSeg;
  for (var pi = 0; pi < packets.length; pi++) {
    final packet = packets[pi];
    final lacing = _oggLacingForPacket(packet.bytes.length);
    var offset = 0;
    for (var i = 0; i < lacing.length; i++) {
      final lace = lacing[i];
      segLaces.add(lace);
      if (lace > 0) {
        segPayload.add(packet.bytes.sublist(offset, offset + lace));
        offset += lace;
      } else {
        segPayload.add(const []);
      }
      final isEnd = i == lacing.length - 1;
      segPacketEnd.add(isEnd);
      segGranule.add(packet.granule);
      if (pi == 0 && isEnd) firstPacketEndSeg = segLaces.length;
    }
  }
  final pages = <Uint8List>[];
  var seq = 0;
  var index = 0;
  var previousEndedPacket = true;
  final split = firstPacketEndSeg ?? 0;
  while (index < segLaces.length) {
    // 第一页只装识别头；之后所有头部包可以共页，必要时继续按 255 分段跨页。
    final groupEnd = index < split ? split : segLaces.length;
    final count = (groupEnd - index) < 255 ? groupEnd - index : 255;
    final segments = segLaces.sublist(index, index + count);
    final payload = <int>[];
    var granule = -1;
    for (var i = 0; i < count; i++) {
      payload.addAll(segPayload[index + i]);
      if (segPacketEnd[index + i]) granule = segGranule[index + i];
    }
    final continued = index > 0 && !previousEndedPacket;
    final headerType =
        (seq == 0 && bos ? 0x02 : 0) | (continued ? 0x01 : 0);
    pages.add(_buildOggPage(
      serial: serial,
      sequence: seq,
      headerType: headerType,
      granule: granule,
      segments: segments,
      payload: payload,
    ));
    seq++;
    previousEndedPacket = segPacketEnd[index + count - 1];
    index += count;
  }
  return pages;
}

Uint8List _rewriteOgg(Uint8List bytes, LocalTagEdit edit) {
  final pages = _parseOggPages(bytes);
  if (pages.isEmpty) {
    throw const TagWriteException(
        TagWriteFailure.invalidFile, 'OGG 文件为空，已取消写入');
  }
  final packets = _extractOggPackets(bytes, pages);
  final newHeaders = _rebuildOggHeaderPackets(packets, edit);
  final headerCount = newHeaders.length;
  // 找最后一个头部包结束的页；仅当该页恰好在该包结束处结束时，后面的页
  // 才能原样保留并只重编号/重算 CRC。常见的编码器输出都满足这一布局。
  final lastHeaderPacket = packets[headerCount - 1];
  final lastHeaderPageIndex = lastHeaderPacket.endPage;
  final lastHeaderPage = pages[lastHeaderPageIndex];
  // 计算最后一个头部包在该页内的结束位置是否就是页尾。
  var packetEndOffset = -1;
  {
    var p = lastHeaderPage.payloadStart;
    var segIndex = 0;
    // 重新按整页分段扫描，找到所有完成包的位置；最后一个头部包是第 headerCount 个完成包。
    var completed = 0;
    for (var pi = 0; pi <= lastHeaderPageIndex; pi++) {
      final pg = pages[pi];
      p = pg.payloadStart;
      for (final lace in pg.lacing) {
        p += lace;
        if (lace < 255) {
          completed++;
          if (completed == headerCount) {
            packetEndOffset = p;
            segIndex = -1;
            break;
          }
        }
      }
      if (segIndex == -1) break;
    }
  }
  final headerEndsAtPageEnd = packetEndOffset == lastHeaderPage.end;
  if (!headerEndsAtPageEnd) {
    throw const TagWriteException(
        TagWriteFailure.invalidFile, 'OGG 头部与音频共享页面，暂不支持重写');
  }
  final cutPage = lastHeaderPageIndex + 1;
  final serial = pages[0].serial;
  final newHeaderPages = _paginateOggHeaderPackets(
    packets: newHeaders,
    serial: serial,
    bos: true,
  );
  final oldHeaderPageCount = cutPage;
  final delta = newHeaderPages.length - oldHeaderPageCount;
  final out = BytesBuilder(copy: false);
  for (final pg in newHeaderPages) {
    out.add(pg);
  }
  for (var i = cutPage; i < pages.length; i++) {
    final pg = pages[i];
    final raw = Uint8List.fromList(bytes.sublist(pg.start, pg.end));
    final seq = pg.sequence + delta;
    raw[18] = seq & 0xFF;
    raw[19] = (seq >> 8) & 0xFF;
    raw[20] = (seq >> 16) & 0xFF;
    raw[21] = (seq >> 24) & 0xFF;
    raw[22] = 0;
    raw[23] = 0;
    raw[24] = 0;
    raw[25] = 0;
    final crc = _oggCrc(raw, _oggCrcTableCache);
    raw[22] = crc & 0xFF;
    raw[23] = (crc >> 8) & 0xFF;
    raw[24] = (crc >> 16) & 0xFF;
    raw[25] = (crc >> 24) & 0xFF;
    out.add(raw);
  }
  return out.takeBytes();
}

// ============================================================ WAV / RIFF

class _WavChunk {
  _WavChunk(this.id, this.data);
  final String id;
  final Uint8List data;
}

List<_WavChunk> _parseWavChunks(Uint8List bytes) {
  if (bytes.length < 12 ||
      String.fromCharCodes(bytes.sublist(0, 4)) != 'RIFF' ||
      String.fromCharCodes(bytes.sublist(8, 12)) != 'WAVE') {
    throw const TagWriteException(
        TagWriteFailure.invalidFile, '不是有效的 WAV 文件，已取消写入');
  }
  final chunks = <_WavChunk>[];
  var p = 12;
  while (p < bytes.length) {
    if (p + 8 > bytes.length) break;
    final id = String.fromCharCodes(bytes.sublist(p, p + 4));
    final size = _le32(bytes, p + 4);
    var d = p + 8;
    if (size < 0 || d + size > bytes.length) {
      throw const TagWriteException(
          TagWriteFailure.invalidFile, 'WAV 块结构不完整，已取消写入');
    }
    chunks.add(_WavChunk(id, Uint8List.fromList(bytes.sublist(d, d + size))));
    p = d + size;
    if ((size & 1) == 1 && p < bytes.length) p += 1;
  }
  return chunks;
}

Uint8List _buildWavChunk(String id, List<int> data) {
  final out = Uint8List(8 + data.length + (data.length & 1));
  out.setRange(0, 4, ascii.encode(id));
  _le32Write(out, 4, data.length);
  out.setRange(8, 8 + data.length, data);
  return out;
}

void _le32Write(Uint8List b, int start, int n) {
  b[start] = n & 0xFF;
  b[start + 1] = (n >> 8) & 0xFF;
  b[start + 2] = (n >> 16) & 0xFF;
  b[start + 3] = (n >> 24) & 0xFF;
}

List<_WavChunk> _parseWavInfo(Uint8List info) {
  if (info.length < 4 || String.fromCharCodes(info.sublist(0, 4)) != 'INFO') {
    return const [];
  }
  final out = <_WavChunk>[];
  var p = 4;
  while (p + 8 <= info.length) {
    final id = String.fromCharCodes(info.sublist(p, p + 4));
    final size = _le32(info, p + 4);
    if (size < 0 || p + 8 + size > info.length) break;
    out.add(
        _WavChunk(id, Uint8List.fromList(info.sublist(p + 8, p + 8 + size))));
    p += 8 + size + (size & 1);
  }
  return out;
}

const _wavEditableInfoIds = <String>{
  'INAM',
  'IART',
  'IPRD',
  'ICRD',
  'ITRK',
  'IAAR',
};

List<int> _wavInfoValue(String value) {
  final bytes = utf8.encode(value.trim());
  return <int>[...bytes, 0];
}

Uint8List _buildWavInfo(List<_WavChunk> existing, LocalTagEdit edit) {
  final preserved = <_WavChunk>[
    for (final c in existing)
      if (!_wavEditableInfoIds.contains(c.id)) c,
  ];
  final out = BytesBuilder(copy: false)..add(ascii.encode('INFO'));
  void addText(String id, String value) {
    if (value.trim().isEmpty) return;
    out.add(_buildWavChunk(id, _wavInfoValue(value)));
  }

  addText('INAM', edit.title);
  for (final artist in edit.artists) {
    addText('IART', artist);
  }
  addText('IPRD', edit.album);
  addText('IAAR', edit.albumArtist);
  if (edit.year > 0) addText('ICRD', edit.year.toString());
  if (edit.trackNo > 0) addText('ITRK', edit.trackNo.toString());
  for (final c in preserved) {
    out.add(_buildWavChunk(c.id, c.data));
  }
  return out.takeBytes();
}

Uint8List _rewriteWav(Uint8List bytes, LocalTagEdit edit) {
  final chunks = _parseWavChunks(bytes);
  _WavChunk? existingInfo;
  for (final c in chunks) {
    if (c.id == 'LIST' &&
        c.data.length >= 4 &&
        String.fromCharCodes(c.data.sublist(0, 4)) == 'INFO') {
      existingInfo = c;
      break;
    }
  }
  var replacedInfo = false;
  final outChunks = <_WavChunk>[];
  // 已有 LIST INFO 就在原位置替换；没有时插到 data 之前，避免放在大音频
  // 数据之后导致读取器只读文件头时看不到标签。
  var inserted = existingInfo != null;
  for (final c in chunks) {
    final isInfo = c.id == 'LIST' &&
        c.data.length >= 4 &&
        String.fromCharCodes(c.data.sublist(0, 4)) == 'INFO';
    if (isInfo) {
      if (!replacedInfo) {
        outChunks.add(
            _WavChunk('LIST', _buildWavInfo(_parseWavInfo(c.data), edit)));
        replacedInfo = true;
        inserted = true;
      }
      continue;
    }
    if (c.id == 'data' && !inserted) {
      final info = _buildWavInfo(
          existingInfo == null
              ? const []
              : _parseWavInfo(existingInfo.data),
          edit);
      outChunks.add(_WavChunk('LIST', info));
      inserted = true;
    }
    outChunks.add(c);
  }
  if (!inserted) {
    final info = _buildWavInfo(const [], edit);
    outChunks.add(_WavChunk('LIST', info));
  }

  final body = BytesBuilder(copy: false);
  for (final c in outChunks) {
    body.add(_buildWavChunk(c.id, c.data));
  }
  final bodyBytes = body.takeBytes();
  final out = Uint8List(12 + bodyBytes.length);
  out.setRange(0, 4, ascii.encode('RIFF'));
  _le32Write(out, 4, 4 + bodyBytes.length);
  out.setRange(8, 12, ascii.encode('WAVE'));
  out.setRange(12, out.length, bodyBytes);
  return out;
}

/// 仅用于让上层按原文件状态刷新索引。
Future<AudioTag> readTagsForRefresh(String path) => AudioTagReader.read(path);
