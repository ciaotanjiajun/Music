/// M3U / M3U8 歌单互转模型与 Rust 适配层：解析、生成、路径归一与文件读写由 Rust `library` 实现。
library;

import '../framework/platform/platform_facts.dart';
import '../services/business_core.dart';
import 'local_track.dart';

class M3uEntry {
  const M3uEntry({
    required this.path,
    this.durationMs = 0,
    this.title = '',
    this.artist = '',
  });
  final String path;
  final int durationMs;
  final String title;
  final String artist;
}

Map<String, dynamic> _call(String action, Map<String, dynamic> payload) {
  final env = BusinessCore.instance.command('library', action, payload);
  if (env['ok'] != true) {
    throw StateError('library.$action 失败：${env['error']}');
  }
  return Map<String, dynamic>.from(env['result'] as Map);
}

List<M3uEntry> _entries(List raw) => [
      for (final e in raw.cast<Map>())
        M3uEntry(
          path: e['path'].toString(),
          durationMs: (e['durationMs'] as num?)?.toInt() ?? 0,
          title: e['title']?.toString() ?? '',
          artist: e['artist']?.toString() ?? '',
        ),
    ];

String buildM3u(Iterable<LocalTrack> tracks) =>
    _call('m3uBuild', {
      'tracks': [
        for (final t in tracks)
          {
            'path': t.path,
            'durationMs': t.durationMs,
            'artists': t.artists,
            'title': t.title,
          },
      ],
    })['text'] as String;

List<M3uEntry> parseM3u(String text, {required String baseDir}) => _entries(
      _call('m3uParse', {
        'text': text,
        'baseDir': baseDir,
        'isWindows': PlatformFacts.current().isWindows,
      })['entries'] as List,
    );

/// 读文件并按文件所在目录解析相对路径，单次跨 FFI 完成。
List<M3uEntry> readM3uFile(String filePath) => _entries(
      _call('m3uReadFile', {
        'path': filePath,
        'isWindows': PlatformFacts.current().isWindows,
      })['entries'] as List,
    );

void writeM3uFile(String filePath, Iterable<LocalTrack> tracks) {
  final text = buildM3u(tracks);
  final saved = _call('m3uWriteFile', {'path': filePath, 'text': text})['saved'];
  if (saved != true) {
    throw StateError('library.m3uWriteFile 失败');
  }
}

String resolveM3uPath(String raw, String baseDir) => _call('m3uResolvePath', {
      'raw': raw,
      'baseDir': baseDir,
      'isWindows': PlatformFacts.current().isWindows,
    })['path'].toString();

String m3uFileNameFor(String name) =>
    _call('m3uFileNameFor', {'name': name})['name'].toString();
