/// M3U / M3U8 歌单互转（纯 Dart，无 Flutter 依赖）。
///
/// 为什么是 M3U：它是所有本地播放器都认的最小公约数，纯文本、不用额外依赖。
/// 语义层面只做两件事——**把本地歌单写成路径清单**、**把路径清单读成歌单**；
/// 不尝试兼容「流媒体 URL」条目（本地播放器不负责播别人的地址）。
library;

import 'dart:convert';
import 'dart:io';

import '../framework/platform/platform_facts.dart';
import 'local_track.dart';
import 'tag_reader.dart';

/// M3U 里的一行曲目。
class M3uEntry {
  const M3uEntry({
    required this.path,
    this.durationMs = 0,
    this.title = '',
    this.artist = '',
  });

  /// 绝对路径（已按当前平台分隔符归一）。
  final String path;
  final int durationMs;
  final String title;
  final String artist;
}

/// 生成 M3U 文本（UTF-8，无 BOM）。
///
/// 只写绝对路径：相对路径依赖「播放器从哪个目录打开这个文件」，换个入口就全丢，
/// 对本地播放器来说得不偿失。
String buildM3u(Iterable<LocalTrack> tracks) {
  final b = StringBuffer('#EXTM3U\n');
  for (final t in tracks) {
    final sec = t.durationMs <= 0 ? 0 : (t.durationMs / 1000).round();
    // 不用 `artistText`：它对无艺人返回「未知歌手」，写进文件会把占位文案固化成标签。
    final who = t.artists.where((e) => e.trim().isNotEmpty).join(' / ');
    // EXTINF 的标题是「 artist - title 」惯例，但播放器只把它当一行显示文本。
    b.write('#EXTINF:$sec,${who.isEmpty ? '' : '$who - '}${t.title}\n');
    b.write('${t.path}\n');
  }
  return b.toString();
}

/// 解析 M3U / M3U8 文本。
///
/// 容错口径（都会在真实文件里遇到）：
/// - 带 UTF-8 BOM；Windows 记事本存盘默认加；
/// - CRLF / LF 混用；
/// - `#EXTINF:123,Artist - Title` 里的时长和标题（标题只用于界面提示，不参与匹配）；
/// - 相对路径（相对于 m3u 文件所在目录）、正斜杠与反斜杠混用、`file:///` URI；
/// - 非音频扩展名的行直接丢弃（m3u 里常混进 `#` 注释、空行、甚至图片路径）。
List<M3uEntry> parseM3u(String text, {required String baseDir}) {
  var src = text;
  if (src.isNotEmpty && src.codeUnitAt(0) == 0xFEFF) {
    src = src.substring(1);
  }
  final out = <M3uEntry>[];
  var pendingMs = 0;
  var pendingTitle = '';
  var pendingArtist = '';

  for (var line in const LineSplitter().convert(src)) {
    line = line.trim();
    if (line.isEmpty) continue;
    if (line.startsWith('#')) {
      final m = RegExp(r'^#EXTINF:\s*(-?\d+)\s*,\s*(.*)$', caseSensitive: false)
          .firstMatch(line);
      if (m != null) {
        final sec = int.tryParse(m.group(1) ?? '') ?? 0;
        pendingMs = sec > 0 ? sec * 1000 : 0;
        final label = (m.group(2) ?? '').trim();
        final dash = label.indexOf(' - ');
        if (dash > 0) {
          pendingArtist = label.substring(0, dash).trim();
          pendingTitle = label.substring(dash + 3).trim();
        } else {
          pendingTitle = label;
        }
      }
      continue;
    }

    final path = resolveM3uPath(line, baseDir);
    if (path.isEmpty) continue;
    final ext = _extOf(path);
    if (!AudioTagReader.extensions.contains(ext)) continue;
    out.add(M3uEntry(
      path: path,
      durationMs: pendingMs,
      title: pendingTitle,
      artist: pendingArtist,
    ));
    pendingMs = 0;
    pendingTitle = '';
    pendingArtist = '';
  }
  return out;
}

/// 把 m3u 里的一行路径解析成绝对路径；认不出来返回空串。
String resolveM3uPath(String raw, String baseDir) {
  var p = raw.trim();
  if (p.isEmpty) return '';
  if (p.toLowerCase().startsWith('file://')) {
    try {
      p = Uri.parse(p).toFilePath(windows: PlatformFacts.current().isWindows);
    } catch (_) {
      return '';
    }
  }
  // 纯网络地址不属于本地歌单，直接丢弃（不做「悄悄变成在线源」这种事）。
  if (p.contains('://')) return '';

  final isAbsolute = _isAbsolute(p);
  if (!isAbsolute) {
    final sep = Platform.pathSeparator;
    final base = baseDir.endsWith(sep) || baseDir.endsWith('/')
        ? baseDir
        : '$baseDir$sep';
    p = '$base$p';
  }
  return _normalize(p);
}

bool _isAbsolute(String p) {
  if (p.startsWith('/')) return true; // unix 绝对路径
  if (RegExp(r'^[a-zA-Z]:[\\/]').hasMatch(p)) return true; // C:\ 或 C:/
  if (p.startsWith(r'\\')) return true; // UNC
  return false;
}

/// 分隔符统一成当前平台的；顺手吃掉 `a/./b` 与重复分隔符。
String _normalize(String p) {
  final sep = Platform.pathSeparator;
  var s = p.replaceAll(RegExp(r'[\\/]+'), sep);
  s = s.replaceAll('$sep.$sep', sep);
  if (s.length > 3 && s.endsWith(sep)) s = s.substring(0, s.length - 1);
  return s;
}

String _extOf(String p) {
  final i = p.lastIndexOf('.');
  if (i < 0) return '';
  return p.substring(i).toLowerCase();
}

/// 给歌单名生成一个安全的文件名（去掉 Windows 不允许的字符）。
String m3uFileNameFor(String name) {
  var n = name.trim();
  if (n.isEmpty) n = '歌单';
  n = n.replaceAll(RegExp(r'[\\/:*?"<>|]'), '_');
  if (n.length > 60) n = n.substring(0, 60);
  return '$n.m3u8';
}
