/// 本地曲库索引的落盘格式（纯 Dart，无 Flutter 依赖）。
///
/// 格式：单个 JSON 文件，`{schema, roots, tracks[], lastScanMs}`。
/// 为什么不引 SQLite：本机 Windows 构建通路（`assemble ... aot_elf_release`）
/// 容不下需要 build_hooks / MSBuild 的原生依赖；曲库规模（万级以内）用单文件
/// 索引完全够用，且三端零成本跑通。规模真的上来时，替换点只有本文件。
library;

import 'dart:convert';
import 'dart:io';

import 'local_track.dart';

/// 索引文件结构版本：结构不兼容时直接丢弃重建，不做迁移（重建只是重扫一次）。
const kLibrarySchema = 1;

class LibraryIndexData {
  LibraryIndexData({
    List<String>? roots,
    Map<String, LocalTrack>? tracks,
    this.lastScanMs = 0,
  })  : roots = roots ?? <String>[],
        tracks = tracks ?? <String, LocalTrack>{};

  /// 参与扫描的根目录（顺序即优先级）。
  final List<String> roots;

  /// key = 路径小写归一。
  final Map<String, LocalTrack> tracks;

  /// 上次扫描完成时间（毫秒时间戳）。
  int lastScanMs;

  int get count => tracks.length;
}

/// 读写索引文件。
class LibraryIndex {
  LibraryIndex(this.dir);

  /// 索引所在目录（由上层给定，服务层传数据根的 `library\`）。
  final String dir;

  File get file => File(_join(dir, 'index.json'));

  Future<LibraryIndexData> load() async {
    final empty = LibraryIndexData();
    try {
      if (!await file.exists()) return empty;
      final raw = jsonDecode(await file.readAsString());
      if (raw is! Map) return empty;
      if ((raw['schema'] as num?)?.toInt() != kLibrarySchema) return empty;
      final roots = <String>[];
      final r = raw['roots'];
      if (r is List) {
        for (final e in r) {
          final s = e?.toString() ?? '';
          if (s.isNotEmpty) roots.add(s);
        }
      }
      final tracks = <String, LocalTrack>{};
      final list = raw['tracks'];
      if (list is List) {
        for (final e in list) {
          final t = LocalTrack.fromJson(e);
          if (t != null) tracks[t.key] = t;
        }
      }
      return LibraryIndexData(
        roots: roots,
        tracks: tracks,
        lastScanMs: (raw['lastScanMs'] as num?)?.toInt() ?? 0,
      );
    } catch (_) {
      // 索引损坏不是故障：丢掉重建即可，曲目数据本身在磁盘上。
      return empty;
    }
  }

  /// 原子落盘：先写 `.tmp` 再改名，避免进程中途被杀导致索引半截。
  Future<void> save(LibraryIndexData data) async {
    final d = Directory(dir);
    if (!await d.exists()) {
      await d.create(recursive: true);
    }
    final tmp = File(_join(dir, 'index.json.tmp'));
    final payload = jsonEncode({
      'schema': kLibrarySchema,
      'roots': data.roots,
      'lastScanMs': data.lastScanMs,
      'tracks': [for (final t in data.tracks.values) t.toJson()],
    });
    await tmp.writeAsString(payload, flush: true);
    // Windows 上 rename 不能覆盖已存在文件，先删目标。
    if (await file.exists()) {
      try {
        await file.delete();
      } catch (_) {}
    }
    await tmp.rename(file.path);
  }
}

String _join(String a, String b) {
  final sep = Platform.pathSeparator;
  if (a.endsWith(sep) || a.endsWith('/')) return '$a$b';
  return '$a$sep$b';
}
