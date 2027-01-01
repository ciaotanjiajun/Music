/// M3U 互转自检（纯 Dart）：`dart run tool/verify_m3u.dart`。
///
/// 覆盖真实文件里会遇到的脏情况：BOM、CRLF、相对路径、反斜杠、`file://`、
/// 混进图片/网址的行。这些不测，导入别人的歌单就会静默少歌。
library;

import 'dart:convert';
import 'dart:io';

import 'package:music/src/library/local_track.dart';
import 'package:music/src/library/m3u.dart';
import 'package:music/src/services/rust_core.dart';

int _fail = 0;

void check(String name, bool ok, [String extra = '']) {
  if (ok) {
    stdout.writeln('PASS  $name${extra.isEmpty ? '' : '  ($extra)'}');
  } else {
    _fail++;
    stdout.writeln('FAIL  $name${extra.isEmpty ? '' : '  ($extra)'}');
  }
}

Future<void> main() async {
  RustCore.ensureCoreAvailable();
  final sep = Platform.pathSeparator;
  final root = 'C:${sep}Music';

  // ---------------------------------------------------------------- 生成
  final a = LocalTrack(
      path: '$root${sep}夜航${sep}02 夜航.wav',
      title: '夜航',
      artists: const ['林火'],
      durationMs: 213400);
  final b = LocalTrack(
      path: '$root${sep}白噪音${sep}01 雨.wav', title: '雨落在铁皮上', durationMs: 0);
  final text = buildM3u([a, b]);
  final lines = text.split('\n');
  check('头行 #EXTM3U', lines.first == '#EXTM3U');
  check('EXTINF 秒数四舍五入', lines[1] == '#EXTINF:213,林火 - 夜航', lines[1]);
  check('路径行紧跟', lines[2] == a.path, lines[2]);
  check('无艺人时不留前导横杠', lines[3] == '#EXTINF:0,雨落在铁皮上', lines[3]);
  check('时长未知写 0', lines[3].startsWith('#EXTINF:0,'));

  // ---------------------------------------------------------------- 解析
  final raw = '\uFEFF#EXTM3U\r\n'
      '# 这是注释\r\n'
      '\r\n'
      '#EXTINF:125,某歌手 - 某歌\r\n'
      'sub${Platform.isWindows ? '\\' : '/'}a.wav\r\n'
      '#EXTINF:0\r\n'
      'C:${sep}Music${sep}b.FLAC\r\n'
      'file:///C:/Music/c.mp3\r\n'
      'http://example.com/stream.mp3\r\n'
      'cover.jpg\r\n';
  final parsed = parseM3u(raw, baseDir: '$root${sep}x');
  check('BOM/CRLF/注释/空行都被吃掉', parsed.length == 3, '${parsed.length}');
  check('相对路径按 baseDir 拼接',
      parsed[0].path == '$root${sep}x${sep}sub${sep}a.wav', parsed[0].path);
  check('EXTINF 时长与歌手标题', parsed[0].durationMs == 125000 && parsed[0].artist == '某歌手' && parsed[0].title == '某歌');
  check('无标题的 EXTINF 不炸', parsed[1].durationMs == 0 && parsed[1].title.isEmpty);
  check('反斜杠/大小写扩展名都认', parsed[1].path.toLowerCase().endsWith('b.flac'));
  check('file:// URI 转本地路径', parsed[2].path.toLowerCase().endsWith('c.mp3'), parsed[2].path);
  check('网络地址被丢弃', !parsed.any((e) => e.path.contains('example.com')));
  check('非音频文件被丢弃', !parsed.any((e) => e.path.toLowerCase().endsWith('.jpg')));

  // ---------------------------------------------------------------- 往返
  final round = parseM3u(buildM3u([a, b]), baseDir: root);
  check('往返条数一致', round.length == 2);
  check('往返路径一致', round[0].path == a.path && round[1].path == b.path);
  check('往返时长一致', round[0].durationMs == 213000);

  // ---------------------------------------------------------------- 文件名
  check('非法字符替换',
      m3uFileNameFor('a/b:c*?"<>|') == 'a_b_c______.m3u8', m3uFileNameFor('a/b:c*?"<>|'));
  check('空名回落', m3uFileNameFor('   ') == '歌单.m3u8');
  check('超长截断', m3uFileNameFor('x' * 80).length <= 60 + '.m3u8'.length);

  // ---------------------------------------------------------------- 真文件
  final tmp = await Directory.systemTemp.createTemp('music_m3u_');
  final f = File('${tmp.path}${sep}list.m3u8');
  await f.writeAsString('\uFEFF#EXTM3U\n${a.path}\n', flush: true);
  final back = parseM3u(utf8.decode(await f.readAsBytes()), baseDir: tmp.path);
  check('磁盘文件往返（BOM 字节）', back.length == 1 && back.first.path == a.path,
      back.isEmpty ? '' : back.first.path);
  try {
    await tmp.delete(recursive: true);
  } catch (_) {}

  stdout.writeln(_fail == 0 ? '\nALL DONE' : '\n$_fail CHECK(S) FAILED');
  if (_fail != 0) exitCode = 1;
}
