/// 本地曲库索引模型与 Rust 落盘适配层。
/// 索引文件的读取、校验、JSON 解析与原子写入由 Rust `library` 唯一实现。
library;

import 'dart:io' show File, Platform;

import '../services/business_core.dart';
import 'local_track.dart';

const kLibrarySchema = 1;

class LibraryIndexData {
  LibraryIndexData({
    List<String>? roots,
    Map<String, LocalTrack>? tracks,
    this.lastScanMs = 0,
  })  : roots = roots ?? <String>[],
        tracks = tracks ?? <String, LocalTrack>{};

  final List<String> roots;
  final Map<String, LocalTrack> tracks;
  int lastScanMs;

  int get count => tracks.length;
}

class LibraryIndex {
  LibraryIndex(this.dir);
  final String dir;

  String get _path {
    final sep = Platform.pathSeparator;
    return dir.endsWith(sep) || dir.endsWith('/') ? '$dir${'index.json'}' : '$dir$sep${'index.json'}';
  }

  File get file => File(_path);

  Future<LibraryIndexData> load() async {
    final env = BusinessCore.instance
        .command('library', 'libraryIndexLoad', {'dir': dir});
    if (env['ok'] != true) return LibraryIndexData();
    final data = (env['result'] as Map)['data'];
    if (data is! Map) return LibraryIndexData();
    final roots = <String>[
      for (final e in (data['roots'] as List? ?? const []))
        if (e.toString().isNotEmpty) e.toString(),
    ];
    final tracks = <String, LocalTrack>{};
    for (final e in (data['tracks'] as List? ?? const [])) {
      final t = LocalTrack.fromJson(e);
      if (t != null) tracks[t.key] = t;
    }
    return LibraryIndexData(
      roots: roots,
      tracks: tracks,
      lastScanMs: (data['lastScanMs'] as num?)?.toInt() ?? 0,
    );
  }

  Future<void> save(LibraryIndexData data) async {
    final env = BusinessCore.instance.command('library', 'libraryIndexSave', {
      'dir': dir,
      'roots': data.roots,
      'lastScanMs': data.lastScanMs,
      'tracks': [for (final t in data.tracks.values) t.toJson()],
    });
    if (env['ok'] != true || (env['result'] as Map)['saved'] != true) {
      throw StateError('library.libraryIndexSave 失败');
    }
  }
}
