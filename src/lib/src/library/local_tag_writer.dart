/// 本地音频标签写入适配层。
///
/// 容器重写、备份、原子替换与可写性检查全部由 Rust `music_core` 的
/// `tag_write` 模块实现；这里只保留结果模型与异常类型。
library;

import 'dart:async';
import 'dart:isolate';

import '../services/business_core.dart';
import '../services/rust_core.dart';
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

  Map<String, dynamic> _toPayload() => {
        'title': title,
        'artists': artists,
        'album': album,
        'albumArtist': albumArtist,
        'year': year,
        'trackNo': trackNo,
      };

  LocalTagEdit normalized() {
    final env =
        BusinessCore.instance.command('tag_write', 'tagEditNormalized', {
      'edit': _toPayload(),
    });
    final result = env['result'];
    if (env['ok'] == true && result is Map && result['edit'] is Map) {
      final m = Map<String, dynamic>.from(result['edit'] as Map);
      return LocalTagEdit(
        title: (m['title'] ?? '').toString(),
        artists: List<String>.unmodifiable(
          (m['artists'] as List? ?? const []).map((e) => e.toString()),
        ),
        album: (m['album'] ?? '').toString(),
        albumArtist: (m['albumArtist'] ?? '').toString(),
        year: (m['year'] as num?)?.round() ?? 0,
        trackNo: (m['trackNo'] as num?)?.round() ?? 0,
      );
    }
    return const LocalTagEdit(
      title: '',
      artists: [],
      album: '',
      albumArtist: '',
      year: 0,
      trackNo: 0,
    );
  }

  bool sameAs(LocalTagEdit other) {
    final a = normalized();
    final b = other.normalized();
    if (a.title != b.title ||
        a.album != b.album ||
        a.albumArtist != b.albumArtist ||
        a.year != b.year ||
        a.trackNo != b.trackNo ||
        a.artists.length != b.artists.length) {
      return false;
    }
    for (var i = 0; i < a.artists.length; i++) {
      if (a.artists[i] != b.artists[i]) return false;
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

TagWriteFailure _failureFrom(String? name) {
  for (final f in TagWriteFailure.values) {
    if (f.name == name) return f;
  }
  return TagWriteFailure.io;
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

Map<String, dynamic> _tagWriteCall(
  String action,
  Map<String, dynamic> payload, {
  bool useBusinessCore = true,
}) {
  final env = useBusinessCore
      ? BusinessCore.instance.command('tag_write', action, payload)
      : RustCore.coreCommand('tag_write', action, payload);
  final result = env['result'];
  if (env['ok'] == true && result is Map) {
    return Map<String, dynamic>.from(result);
  }
  return <String, dynamic>{
    'ok': false,
    'error': env['error']?.toString() ?? 'tag_write.$action 失败',
  };
}

Map<String, dynamic> _checkWorker(String path) =>
    _tagWriteCall('tagCheckWritable', {'path': path}, useBusinessCore: false);

Map<String, dynamic> _writeWorker(
  String path,
  Map<String, dynamic> edit,
  String backupDir,
) =>
    _tagWriteCall(
      'tagWrite',
      {'path': path, 'edit': edit, 'backupDir': backupDir},
      useBusinessCore: false,
    );

class AudioTagWriter {
  static final Set<String> supportedExtensions = Set.unmodifiable(
    ((_tagWriteCall('tagWriteSupported', const <String, dynamic>{})[
                    'extensions'] as List?) ??
            const [])
        .map((e) => e.toString()),
  );

  static String get unsupportedMessage =>
      (_tagWriteCall('tagWriteSupported', const <String, dynamic>{})[
                  'unsupportedMessage'] ??
              '')
          .toString();

  /// 返回不可编辑原因；可编辑时返回 null。
  static Future<String?> checkWritable(String path) async {
    final r = await Isolate.run(() => _checkWorker(path));
    if (r['ok'] != true) return '文件不可写 | 请检查只读属性或文件权限';
    if (r['writable'] == true) return null;
    return r['reason']?.toString() ?? '文件不可写 | 请检查只读属性或文件权限';
  }

  /// 写入标签，成功后原文件内容被原子替换，并在 [backupDir] 留下一份完整备份。
  static Future<TagWriteResult> write(
    String path,
    LocalTagEdit edit, {
    required String backupDir,
  }) async {
    final normalized = edit.normalized();
    final r = await Isolate.run(
      () => _writeWorker(path, normalized._toPayload(), backupDir),
    );
    if (r['ok'] != true) {
      throw TagWriteException(
        TagWriteFailure.io,
        r['error']?.toString() ?? '写入失败 | 原文件未改动',
      );
    }
    if (r['success'] != true) {
      throw TagWriteException(
        _failureFrom(r['failure']?.toString()),
        (r['message'] ?? '写入失败 | 原文件未改动').toString(),
      );
    }
    return TagWriteResult(
      path: (r['path'] ?? path).toString(),
      backupPath: (r['backupPath'] ?? '').toString(),
      sizeBytes: (r['sizeBytes'] as num?)?.round() ?? 0,
      modifiedMs: (r['modifiedMs'] as num?)?.round() ?? 0,
    );
  }
}

/// 仅用于让上层按原文件状态刷新索引。
Future<AudioTag> readTagsForRefresh(String path) => AudioTagReader.read(path);
