/// 「从命令行 / 文件关联 / 第二实例转发」打开一个音频文件。
///
/// 口径（S1.1）：**打开与曲库同源**——同一套标签解析、同一份封面缓存、同一个
/// 稳定 id。以前这里按文件名拆「歌手 - 歌名」，于是同一首歌在曲库里显示标签、
/// 双击打开却显示「本地音乐」，媒体卡也跟着错。
///
/// 打开是**快捷路径**，任何一步失败都必须退化成「按文件名拆」而不是打不开；
/// 解析失败不能变成用户看不到的静默失败。
library;

import 'dart:io';

import '../models/models.dart';
import 'library_service.dart';
import 'local_track.dart';
import 'tag_reader.dart';

/// 是否是可打开的音频文件（扩展名白名单与曲库共用一份，避免口径漂移）。
bool isOpenableAudio(String path) {
  final dot = path.lastIndexOf('.');
  if (dot < 0) return false;
  return AudioTagReader.extensions.contains(path.substring(dot).toLowerCase());
}

/// 把一批原始路径解析成可入队的 [Song]。
///
/// - 去引号、去空白、去重（大小写不敏感）；
/// - 过滤不存在 / 非音频 / 目录；
/// - 每首歌带 [LocalTrack] 的稳定 id，跟曲库里的同一条是同 id。
Future<List<Song>> songsFromOpenPaths(Iterable<String> raw) async {
  final seen = <String>{};
  final out = <Song>[];
  for (final arg in raw) {
    final p = arg.trim().replaceAll('"', '');
    if (p.isEmpty || !isOpenableAudio(p)) continue;
    final f = File(p);
    if (!f.existsSync()) continue;
    if (!seen.add(p.toLowerCase())) continue;
    LocalTrack? track;
    try {
      track = await LibraryService.instance.readOne(p);
    } catch (_) {
      track = null;
    }
    out.add(track?.toSong() ?? fallbackSong(f));
  }
  return out;
}

/// 兜底：标签读不出来时按「歌手 - 歌名」拆文件名（老行为），保证一定能播。
Song fallbackSong(File f) {
  final base = f.path
      .split(RegExp(r'[\\/]'))
      .last
      .replaceAll(RegExp(r'\.[^.]+$'), '');
  final parts = base.split(' - ');
  return Song(
    // 稳定 id：与曲库同一算法，同一个文件永远是同一个 id。
    id: fnv1a(f.path.toLowerCase()),
    name: parts.length > 1 ? parts.sublist(1).join(' - ').trim() : base.trim(),
    artists: [parts.length > 1 ? parts.first.trim() : '未知歌手'],
    album: '未知专辑',
    coverUrl: '',
    durationMs: 0,
    filePath: f.path,
  );
}
