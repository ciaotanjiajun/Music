/// 歌单自定义封面数据层自检（纯 Dart，续81）：
/// `dart run tool/verify_playlist_cover.dart`。
///
/// 覆盖：schema 3 往返与 1/2 兼容、封面解析与设置纯规则、来源校验、安全文件名、
/// 复制安装（临时目录真实 IO）、目录外删除拒绝、孤儿 / 临时文件清理。
library;

import 'dart:convert';
import 'dart:io';

import 'package:music/src/library/local_playlist.dart';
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
  final tmp = await Directory.systemTemp.createTemp('music_playlist_cover_');
  final sep = Platform.pathSeparator;
  final dataDir = '${tmp.path}${sep}library';

  // ------------------------------------------------ schema 3 / JSON 往返
  final p = LocalPlaylist(
    id: 'p1',
    name: '通勤',
    tracks: ['C:\\Music\\a.mp3'],
    createdAtMs: 1,
    updatedAtMs: 2,
    coverPath: '  C:\\covers\\a.png  ',
  );
  check('构造时 cover trim', p.coverPath == 'C:\\covers\\a.png', p.coverPath);
  check('toJson 写入 cover', p.toJson()['cover'] == 'C:\\covers\\a.png');
  final parsed = LocalPlaylist.fromJson(p.toJson());
  check('fromJson 读回 cover', parsed?.coverPath == 'C:\\covers\\a.png');
  final empty = LocalPlaylist(id: 'p2', name: '空', createdAtMs: 1, updatedAtMs: 1);
  check('默认无自定义封面为空串', empty.coverPath.isEmpty);
  check('空封面不写 JSON 字段', !empty.toJson().containsKey('cover'));
  check('缺 cover 字段读成空串',
      LocalPlaylist.fromJson({'id': 'x', 'name': 'n'})?.coverPath == '');

  final f = LocalPlaylistFile(dataDir);
  await f.save([p]);
  final raw = jsonDecode(await f.file.readAsString());
  check('落盘写的是 schema 3', raw['schema'] == 3, '${raw['schema']}');
  check('kPlaylistSchema 为 3', kPlaylistSchema == 3);
  final back = await f.load();
  check('往返保留自定义封面', back.length == 1 && back[0].coverPath == 'C:\\covers\\a.png');

  await f.file.writeAsString(jsonEncode({
    'schema': 2,
    'playlists': [
      {'id': 'old2', 'name': '旧二', 'tracks': ['x'], 'snapshots': {}},
    ],
  }));
  final old2 = await f.load();
  check('schema 2 平滑读取', old2.length == 1 && old2[0].coverPath.isEmpty);

  await f.file.writeAsString(jsonEncode({
    'schema': 2,
    'playlists': [
      {'id': 'old2', 'name': '旧二', 'tracks': ['x'], 'cover': 'C:\\c.png'},
    ],
  }));
  check('schema 2 带 cover 也容忍读取', (await f.load()).single.coverPath == 'C:\\c.png');

  // ------------------------------------------------ 封面解析与设置纯规则
  check('自定义封面优先',
      resolvePlaylistCover('C:\\c.png', 'C:\\first.png') == 'C:\\c.png');
  check('空 / 空白自定义回退首曲',
      resolvePlaylistCover('   ', ' C:\\first.png ') == 'C:\\first.png');
  check('两者都空返回空串', resolvePlaylistCover('', '') == '');

  final q = LocalPlaylist(id: 'q', name: 'q', createdAtMs: 1, updatedAtMs: 10);
  check('设置封面返回 true', setPlaylistCover(q, ' C:\\c.png ', nowMs: 20));
  check('设置后字段 trim 且推时间',
      q.coverPath == 'C:\\c.png' && q.updatedAtMs == 20);
  check('同路径再设 false 不推时间',
      !setPlaylistCover(q, 'C:\\c.png', nowMs: 30) && q.updatedAtMs == 20);
  check('清除封面返回 true', setPlaylistCover(q, '', nowMs: 40));
  check('清除后空串且推时间', q.coverPath.isEmpty && q.updatedAtMs == 40);
  check('空串再清 false 不推时间',
      !setPlaylistCover(q, '   ', nowMs: 50) && q.updatedAtMs == 40);

  // ------------------------------------------------ 来源校验
  check('空路径',
      validatePlaylistCoverSource('', exists: true, sizeBytes: 1) ==
          PlaylistCoverIssue.emptyPath);
  check('无扩展名不支持',
      validatePlaylistCoverSource('cover', exists: true, sizeBytes: 1) ==
          PlaylistCoverIssue.unsupportedFormat);
  check('gif 不支持',
      validatePlaylistCoverSource('a.gif', exists: true, sizeBytes: 1) ==
          PlaylistCoverIssue.unsupportedFormat);
  check('txt 不支持',
      validatePlaylistCoverSource('a.txt', exists: true, sizeBytes: 1) ==
          PlaylistCoverIssue.unsupportedFormat);
  check('存在性缺失',
      validatePlaylistCoverSource('a.png', exists: false, sizeBytes: 0) ==
          PlaylistCoverIssue.missingSource);
  check('零字节拒绝',
      validatePlaylistCoverSource('a.png', exists: true, sizeBytes: 0) ==
          PlaylistCoverIssue.emptyFile);
  check('20MB 边界通过',
      validatePlaylistCoverSource('a.png',
              exists: true, sizeBytes: kPlaylistCoverMaxBytes) ==
          PlaylistCoverIssue.none);
  check('超过 20MB 拒绝',
      validatePlaylistCoverSource('a.png',
              exists: true, sizeBytes: kPlaylistCoverMaxBytes + 1) ==
          PlaylistCoverIssue.tooLarge);
  check('大写扩展名通过',
      validatePlaylistCoverSource('A.PNG', exists: true, sizeBytes: 10) ==
          PlaylistCoverIssue.none);
  check('jpeg 与 webp 通过',
      validatePlaylistCoverSource('a.JPEG', exists: true, sizeBytes: 10) ==
              PlaylistCoverIssue.none &&
          validatePlaylistCoverSource('a.webp', exists: true, sizeBytes: 10) ==
              PlaylistCoverIssue.none);

  for (final issue in PlaylistCoverIssue.values) {
    check('文案非空：${issue.name}', playlistCoverIssueMessage(issue).isNotEmpty);
  }
  check('太大文案点明 20 MB',
      playlistCoverIssueMessage(PlaylistCoverIssue.tooLarge).contains('20 MB'));
  check('格式文案点明三种格式',
      playlistCoverIssueMessage(PlaylistCoverIssue.unsupportedFormat)
          .contains('PNG'));

  // ------------------------------------------------ 安全文件名与目标路径
  check('普通 id 加固定前缀',
      playlistCoverFileBase('p123abc') == 'pl_p123abc');
  check('保留连字符下划线',
      playlistCoverFileBase('a-b_c') == 'pl_a-b_c');
  final dirty = playlistCoverFileBase('../a\\b:c');
  check('路径分隔与点被清洗',
      !dirty.contains('.') && !dirty.contains('/') && !dirty.contains('\\'),
      dirty);
  check('空 id 仍产出非空前缀',
      playlistCoverFileBase('   ').startsWith('pl_') &&
          playlistCoverFileBase('   ').length > 3);
  final target = playlistCoverTargetPath(
      dataDir: dataDir, playlistId: 'p1', stampMicros: 123);
  check('目标在 playlist_covers 目录且带时间戳 .img',
      target.contains(kPlaylistCoverDirName) &&
          target.endsWith('pl_p1_123.img') &&
          File(target).parent.path.endsWith(kPlaylistCoverDirName),
      target);

  // ------------------------------------------------ 真实 IO：复制安装
  final srcDir = Directory('${tmp.path}${sep}src')..createSync(recursive: true);
  final src = File('${srcDir.path}${sep}cover.PNG')
    ..writeAsBytesSync([1, 2, 3, 4, 5]);
  final r1 = await installPlaylistCover(
      playlistId: 'p1', sourcePath: src.path, dataDir: dataDir, stampMicros: 111);
  check('安装成功', r1.ok && r1.issue == PlaylistCoverIssue.none);
  check('文件存在且内容一致',
      File(r1.path).existsSync() &&
          jsonEncode(File(r1.path).readAsBytesSync()) == jsonEncode([1, 2, 3, 4, 5]));
  check('无 .tmp 残留', !File('${r1.path}.tmp').existsSync());

  final r2 = await installPlaylistCover(
      playlistId: 'p1', sourcePath: src.path, dataDir: dataDir, stampMicros: 222);
  check('二次安装生成不同路径', r2.ok && r2.path != r1.path);

  final gif = File('${srcDir.path}${sep}c.gif')..writeAsBytesSync([1]);
  final rBad = await installPlaylistCover(
      playlistId: 'p1', sourcePath: gif.path, dataDir: dataDir, stampMicros: 333);
  check('不支持格式返回原因且不落文件',
      rBad.issue == PlaylistCoverIssue.unsupportedFormat &&
          rBad.path.isEmpty &&
          !File(playlistCoverTargetPath(
                  dataDir: dataDir, playlistId: 'p1', stampMicros: 333))
              .existsSync());

  final rMissing = await installPlaylistCover(
      playlistId: 'p1',
      sourcePath: '${srcDir.path}${sep}missing.png',
      dataDir: dataDir,
      stampMicros: 333);
  check('源文件缺失返回 missingSource',
      rMissing.issue == PlaylistCoverIssue.missingSource && rMissing.path.isEmpty);

  // ------------------------------------------------ 删除与目录边界
  check('删除封面目录内文件',
      await removePlaylistCoverFile(r1.path, dataDir: dataDir) &&
          !File(r1.path).existsSync());
  check('目录外路径拒绝删除，原图仍在',
      !(await removePlaylistCoverFile(src.path, dataDir: dataDir)) &&
          src.existsSync());
  check('不存在文件删除返回 false',
      !(await removePlaylistCoverFile(r1.path, dataDir: dataDir)));

  // ------------------------------------------------ 孤儿与临时文件清理
  final p2r = await installPlaylistCover(
      playlistId: 'p2', sourcePath: src.path, dataDir: dataDir, stampMicros: 444);
  final coverDir = Directory(playlistCoverDirPath(dataDir));
  final orphan = File('${coverDir.path}${sep}pl_gone_999.img')
    ..writeAsBytesSync([9]);
  final tmpFile = File('${coverDir.path}${sep}left.img.tmp')
    ..writeAsBytesSync([8]);
  final deleted = await pruneOrphanPlaylistCovers(
    dataDir: dataDir,
    referencedPaths: [r2.path, p2r.path, src.path],
  );
  check('被引用封面保留',
      File(r2.path).existsSync() && File(p2r.path).existsSync());
  check('孤儿 .img 与遗留 .tmp 被删',
      !orphan.existsSync() && !tmpFile.existsSync());
  check('返回删除文件列表按名排序',
      deleted.length == 2 &&
          deleted[0] == 'left.img.tmp' &&
          deleted[1] == 'pl_gone_999.img',
      deleted.join(','));
  check('目录外引用路径不受影响', src.existsSync());

  final noDir = await pruneOrphanPlaylistCovers(
      dataDir: '${tmp.path}${sep}not_there', referencedPaths: []);
  check('封面目录不存在返回空表', noDir.isEmpty);

  try {
    await tmp.delete(recursive: true);
  } catch (_) {}

  stdout.writeln(_fail == 0 ? '\nALL DONE' : '\n$_fail CHECK(S) FAILED');
  if (_fail != 0) exitCode = 1;
}