// 用真实数据目录里的 last_session.json 跑一遍「能不能续」的判定，供取证用。
// 用法：dart run tool/resume_probe.dart [数据根，默认 %LOCALAPPDATA%\音乐]
import 'dart:convert';
import 'dart:io';

import 'package:music/src/library/resume_point.dart';
import 'package:music/src/services/rust_core.dart';

Future<void> main(List<String> args) async {
  RustCore.ensureCoreAvailable();
  final env = Platform.environment;
  final root = args.isNotEmpty
      ? args.first
      : '${env['LOCALAPPDATA'] ?? ''}${Platform.pathSeparator}音乐';
  final f = File('$root${Platform.pathSeparator}library'
      '${Platform.pathSeparator}last_session.json');
  if (!f.existsSync()) {
    stdout.writeln('NO_RECORD  $f');
    return;
  }
  final map = jsonDecode(f.readAsStringSync());
  final p = resumeFromJson(map is Map ? Map<String, dynamic>.from(map) : null);
  if (p == null) {
    stdout.writeln('PARSE_FAIL');
    return;
  }
  stdout.writeln('schema=${p.queuePaths.isEmpty ? 1 : 2} title=${p.title} '
      'artist=${p.artist} pos=${p.posMs}/${p.durMs} worth=${worthResuming(p)} '
      'queue=${p.queuePaths.length} idx=${p.queueIndex} text="${p.queueText}"');
  final rq = resumableQueue(p, exists: (x) => File(x).existsSync());
  stdout.writeln(rq == null
      ? 'RESOLVE=null（有文件不在了）'
      : 'RESOLVE ok  ${rq.paths.length} 首 起播下标 ${rq.index}');
  if (rq != null) {
    for (var i = 0; i < rq.paths.length; i++) {
      stdout.writeln('  [$i]${i == rq.index ? '*' : ' '} ${rq.paths[i]}');
    }
  }
}
