/// 本地歌单数据层自检（纯 Dart）：`dart run tool/verify_playlists.dart`。
///
/// 只测「数据规则」——去重、越界、顺序、原子落盘、坏文件回落。UI 层不在这里测，
/// 因为本机没有 Flutter 测试通路（历史一致做法，见交接文档 §4）。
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
  final tmp = await Directory.systemTemp.createTemp('music_playlists_');

  // ---------------------------------------------------------------- 纯函数
  final p = LocalPlaylist(
    id: newPlaylistId(1000, 0),
    name: '测试',
    createdAtMs: 1000,
    updatedAtMs: 1000,
  );
  final added = addTracksTo(p, ['C:\\a\\1.mp3', 'c:\\A\\1.MP3', '', '  ', 'C:\\a\\2.flac'],
      nowMs: 2000);
  check('addTracksTo 去重 + 跳过空串', added == 2 && p.count == 2, 'added=$added count=${p.count}');
  check('addTracksTo 更新 updatedAtMs', p.updatedAtMs == 2000);
  check('contains 大小写不敏感', p.contains('C:\\A\\1.mp3'));
  check('含去重后仍显式重复新增=0', addTracksTo(p, ['C:\\a\\2.flac']) == 0);

  check('removeTrackAt 越界不抛', removeTrackAt(p, 99) == false && p.count == 2);
  check('removeTrackAt 负下标不抛', removeTrackAt(p, -1) == false);
  check('removeTrackAt 正常', removeTrackAt(p, 0) == true && p.count == 1);

  addTracksTo(p, ['B', 'C', 'D']);
  check('moveTrack 前移', moveTrack(p, 3, 0) && p.tracks.first == 'D',
      p.tracks.join(','));
  check('moveTrack 同位置=false', moveTrack(p, 1, 1) == false);
  check('moveTrack 越界=false', moveTrack(p, 0, 99) == false && moveTrack(p, 99, 0) == false);
  check('moveTrack 顺序正确', p.tracks.join(',') == 'D,C:\\a\\2.flac,B,C',
      p.tracks.join(','));

  check('id 同毫秒不撞', newPlaylistId(1, 0) != newPlaylistId(1, 1));
  check('id 稳定', newPlaylistId(1, 0) == newPlaylistId(1, 0));

  // ------------------------------------------------- 拖拽重排（S1.4.1）
  // 歌单里混着一条「暂时找不到文件」的条目（MISSING）：它不在界面上显示，
  // 拖拽只能动看得见的那些，MISSING 的槽位必须原地不动。
  LocalPlaylist vp() => LocalPlaylist(
        id: 'pv',
        name: '拖拽',
        createdAtMs: 1,
        updatedAtMs: 1,
        tracks: ['A1', 'MISSING', 'A2', 'A3', 'A4'],
      );

  var v = vp();
  var okv = applyVisibleOrder(v, ['A4', 'A1', 'A3', 'A2'],
      resolvable: {'a4', 'a1', 'a3', 'a2'}, nowMs: 5);
  check('applyVisibleOrder 返回 true', okv);
  check('applyVisibleOrder 可见顺序正确', v.tracks.join(',') == 'A4,MISSING,A1,A3,A2',
      v.tracks.join(','));
  check('applyVisibleOrder 更新 updatedAtMs', v.updatedAtMs == 5);

  v = vp();
  check('applyVisibleOrder 同顺序=true', applyVisibleOrder(v, ['A1', 'A2', 'A3', 'A4']));
  check('applyVisibleOrder 同顺序不改内容',
      v.tracks.join(',') == 'A1,MISSING,A2,A3,A4', v.tracks.join(','));

  v = vp();
  final beforeBad = v.tracks.join(',');
  check('applyVisibleOrder 漏条目=false',
      applyVisibleOrder(v, ['A1', 'A2', 'A3'],
          resolvable: {'A1', 'A2', 'A3', 'A4'}) ==
          false,
      v.tracks.join(','));
  check('applyVisibleOrder 漏条目不改数据', v.tracks.join(',') == beforeBad);
  check('applyVisibleOrder 多条目=false',
      applyVisibleOrder(v, ['A1', 'A2', 'A3', 'A4', 'A5']) == false);
  check('applyVisibleOrder 未知路径=false',
      applyVisibleOrder(v, ['A1', 'A2', 'A3', 'ZZZ']) == false);
  check('applyVisibleOrder 重复条目=false',
      applyVisibleOrder(v, ['A1', 'A1', 'A3', 'A4']) == false);
  check('applyVisibleOrder 空串=false', applyVisibleOrder(v, ['A1', '', 'A3', 'A4']) == false);
  check('applyVisibleOrder 脏数据后数据完好', v.tracks.join(',') == beforeBad,
      v.tracks.join(','));

  v = vp();
  v.tracks[0] = 'c:\\Music\\x.flac';
  check('applyVisibleOrder 大小写保留原写法',
      applyVisibleOrder(v, ['C:\\MUSIC\\X.FLAC', 'A2', 'A3', 'A4']) &&
          v.tracks.first == 'c:\\Music\\x.flac',
      v.tracks.first);
  check('applyVisibleOrder 全部缺失时只传空列表', applyVisibleOrder(
      LocalPlaylist(id: 'q', name: 'q', createdAtMs: 1, updatedAtMs: 1, tracks: ['X']),
      <String>[]));

  // ------------------------------------------------- 批量移除（S1.4.1）
  v = vp();
  final removed = removePaths(v, ['a1', ' A3 ', '', 'nope'], nowMs: 9);
  check('removePaths 批量 + 大小写不敏感', removed == 2, 'removed=$removed');
  check('removePaths 结果正确', v.tracks.join(',') == 'MISSING,A2,A4', v.tracks.join(','));
  check('removePaths 更新 updatedAtMs', v.updatedAtMs == 9);
  check('removePaths 空输入=0', removePaths(v, const <String>[]) == 0);
  check('removePaths 全不匹配=0', removePaths(v, ['zzz']) == 0 && v.tracks.length == 3);

  // --------------------------------------- 失效条目（续46：可查、可清）
  check('playlistFileName Windows 路径', playlistFileName(r'C:\Music\甲\01 同名.flac') == '01 同名.flac');
  check('playlistFileName Unix 路径', playlistFileName('/mnt/music/a/b.mp3') == 'b.mp3');
  check('playlistFileName 无分隔符原样返回', playlistFileName('just-a-name') == 'just-a-name');
  check('playlistFileName 结尾分隔符不抛', playlistFileName(r'C:\Music\') == r'C:\Music\');
  check('playlistParentDir Windows', playlistParentDir(r'C:\Music\甲\01.flac') == r'C:\Music\甲');
  check('playlistParentDir Unix', playlistParentDir('/mnt/music/a/b.mp3') == '/mnt/music/a');
  check('playlistParentDir 无分隔符为空', playlistParentDir('nofolder') == '');

  final ghosts = LocalPlaylist(
    id: 'g',
    name: '带影子条目',
    createdAtMs: 1,
    updatedAtMs: 1,
    tracks: [r'C:\M\live1.flac', r'D:\Gone\x.mp3', r'C:\M\live2.flac', r'D:\Gone\X.MP3'],
  );
  bool exists(String path) => path.toLowerCase().startsWith(r'c:\m\');
  final missingList = unresolvedTracks(ghosts.tracks, exists);
  check('unresolvedTracks 只挑失效的、按原顺序', missingList.length == 2 && missingList[0].endsWith('x.mp3') && missingList[1].endsWith('X.MP3'), missingList.join(' | '));
  check('unresolvedTracks 保留落盘大小写', missingList[1] == r'D:\Gone\X.MP3');
  check('unresolvedTracks 全可解析为空', unresolvedTracks([r'C:\M\a.flac'], exists).isEmpty);
  check('unresolvedTracks 重复条目各计一次', unresolvedTracks([r'D:\Gone\x.mp3', r'D:\Gone\x.mp3'], exists).length == 2);

  // 串联：清单交给 removePaths，只掉失效的那几条，可播顺序不变。
  final cleaned = removePaths(ghosts, missingList, nowMs: 5);
  check('清理串联：只清失效条目', cleaned == 2 && ghosts.count == 2, 'cleaned=$cleaned count=${ghosts.count}');
  check('清理串联：可播条目顺序不变', ghosts.tracks.join(',') == r'C:\M\live1.flac,C:\M\live2.flac', ghosts.tracks.join(','));
  check('清理串联：没有失效条目时清理=0', removePaths(ghosts, unresolvedTracks(ghosts.tracks, exists)) == 0);

  // --------------------------------------- 重新定位（续47：把失效条目救回来）
  final rel = LocalPlaylist(
    id: 'r',
    name: '搬过家',
    createdAtMs: 1,
    updatedAtMs: 1,
    tracks: [r'D:\Old\01.flac', r'D:\Old\02.flac', r'D:\Old\03.flac'],
  );
  check('replaceTrackPath 命中并替换', replaceTrackPath(rel, r'D:\Old\02.flac', r'E:\New\02.flac', nowMs: 7));
  check('replaceTrackPath 只换目标、顺序不变', rel.tracks[1] == r'E:\New\02.flac' && rel.tracks[0] == r'D:\Old\01.flac' && rel.tracks[2] == r'D:\Old\03.flac', rel.tracks.join(','));
  check('replaceTrackPath 更新 updatedAtMs', rel.updatedAtMs == 7);
  check('replaceTrackPath 旧路径大小写不敏感', replaceTrackPath(rel, r'd:\old\01.FLAC', r'E:\New\01.flac'));
  check('replaceTrackPath 新路径为空拒绝', !replaceTrackPath(rel, r'D:\Old\03.flac', '   '));
  check('replaceTrackPath 旧路径不存在拒绝', !replaceTrackPath(rel, r'Z:\none.flac', r'E:\New\9.flac'));
  check('replaceTrackPath 指向已有另一条时拒绝', !replaceTrackPath(rel, r'D:\Old\03.flac', r'e:\new\01.FLAC'));
  check('replaceTrackPath 拒绝后一条都不改', rel.tracks.length == 3 && rel.tracks[2] == r'D:\Old\03.flac' && rel.tracks[1] == r'E:\New\02.flac');
  // 只改大小写：允许。Linux 文件系统区分大小写时，这正是「路径拼错大小写」的修法。
  check('replaceTrackPath 同一首只改大小写=允许', replaceTrackPath(rel, r'E:\New\02.flac', r'E:\NEW\02.FLAC', nowMs: 9));
  check('replaceTrackPath 大小写改法原样落盘', rel.tracks[1] == r'E:\NEW\02.FLAC' && rel.updatedAtMs == 9);
  check('replaceTrackPath 原样传回=不改', !replaceTrackPath(rel, r'E:\NEW\02.FLAC', r'E:\NEW\02.FLAC'));

  // ------------------------------------- 批量配对（续48：一次选一批文件救回来）
  const miss = [
    r'D:\Old\专辑甲\01 第一首.flac',
    r'D:\Old\专辑甲\02 第二首.flac',
    r'E:\Old\某现场.mp3',
    r'E:\Old\撞名\01 第一首.flac', // 同名两份 → 不配
  ];
  const picked = [
    r'F:\New\专辑甲\02 第二首.flac',
    r'F:\New\某现场.mp3',
    r'F:\New\撞名\01 第一首.flac',
  ];
  final m1 = matchRelinkTargets(miss, picked);
  check('matchRelinkTargets 只配无歧义的两条', m1.length == 2, m1.keys.join(' | '));
  check('matchRelinkTargets 配到正确的新路径',
      m1[r'E:\Old\某现场.mp3'] == r'F:\New\某现场.mp3' &&
          m1[r'D:\Old\专辑甲\02 第二首.flac'] ==
              r'F:\New\专辑甲\02 第二首.flac');
  check('matchRelinkTargets 同名多份不猜', !m1.containsKey(r'E:\Old\撞名\01 第一首.flac'));
  check('matchRelinkTargets 大小写不敏感配对',
      matchRelinkTargets([r'D:\Old\A.FLAC'], [r'F:\New\a.flac']).length == 1);
  check('matchRelinkTargets 已存在于歌单的目标跳过',
      matchRelinkTargets([r'D:\Old\a.flac'], [r'F:\New\a.flac'],
              existing: [r'F:\New\A.flac'])
          .isEmpty);
  check('matchRelinkTargets 候选同名多份不配',
      matchRelinkTargets([r'D:\Old\a.flac'],
              [r'F:\New\a.flac', r'G:\Other\a.flac'])
          .isEmpty);
  check('matchRelinkTargets 空清单返回空表', matchRelinkTargets(const [], picked).isEmpty);
  check('matchRelinkTargets 候选为空返回空表', matchRelinkTargets(miss, const []).isEmpty);
  check('matchRelinkTargets 不在清单里的候选不产出',
      matchRelinkTargets([r'D:\Old\a.flac'], [r'F:\New\b.flac']).isEmpty);
  check('matchRelinkTargets 扩展名不同不配（换格式需逐条指定）',
      matchRelinkTargets([r'D:\Old\a.flac'], [r'F:\New\a.mp3']).isEmpty);
  check('matchRelinkTargets 扩展名大小写不敏感',
      matchRelinkTargets([r'D:\Old\a.flac'], [r'F:\New\a.FLAC']).length == 1);

  // ---------------------------------------- 快照（续50：重新定位的内容参照）
  final sp = LocalPlaylist(
    id: 'sp',
    name: '快照',
    tracks: [r'D:\Old\a.flac'],
    createdAtMs: 1,
    updatedAtMs: 1,
  );
  putSnapshot(sp, r'D:\Old\a.flac',
      const TrackSnapshot(sizeBytes: 1000, durationMs: 200000, title: 'A'));
  check('快照写入并按小写键读取',
      snapshotOf(sp, r'd:\old\A.FLAC')?.title == 'A');
  check('空快照不写入', () {
    putSnapshot(sp, r'D:\Old\b.flac', const TrackSnapshot());
    return snapshotOf(sp, r'D:\Old\b.flac') == null;
  }());
  check('快照大小差百分比', snapshotSizeDeltaPercent(
          const TrackSnapshot(sizeBytes: 1000), 1100) ==
      10);
  check('无快照时大小差为 null', snapshotSizeDeltaPercent(null, 100) == null);
  check('快照大小为 0 时差为 null',
      snapshotSizeDeltaPercent(const TrackSnapshot(), 100) == null);
  check('replaceTrackPath 迁移快照', () {
    final ok = replaceTrackPath(sp, r'D:\Old\a.flac', r'E:\New\a.flac');
    return ok &&
        snapshotOf(sp, r'E:\New\a.flac')?.sizeBytes == 1000 &&
        snapshotOf(sp, r'D:\Old\a.flac') == null;
  }());
  check('removePaths 清掉对应快照', () {
    final p2 = LocalPlaylist(
      id: 'p2',
      name: '删',
      tracks: [r'D:\x\1.flac'],
      snapshots: {r'd:\x\1.flac': const TrackSnapshot(sizeBytes: 1)},
      createdAtMs: 1,
      updatedAtMs: 1,
    );
    final n = removePaths(p2, [r'D:\X\1.FLAC']);
    return n == 1 && p2.snapshots.isEmpty;
  }());

  // ------------------------------- 存量补记（续51：schema 1 歌单没有基线）
  TrackSnapshot? fakeLookup(String path) {
    if (path.toLowerCase().contains('missing')) return null;
    return const TrackSnapshot(sizeBytes: 500, durationMs: 30000, title: '补');
  }

  final bp = LocalPlaylist(
    id: 'bp',
    name: '存量',
    tracks: [r'D:\o\a.flac', r'D:\o\missing.flac', r'D:\o\c.flac'],
    snapshots: {r'd:\o\a.flac': const TrackSnapshot(sizeBytes: 999)},
    createdAtMs: 5,
    updatedAtMs: 7,
  );
  final backfilled = backfillSnapshots(bp, fakeLookup);
  check('补记只补缺快照的条目', backfilled == 1, '$backfilled');
  check('已有快照不被覆盖', snapshotOf(bp, r'D:\o\a.flac')?.sizeBytes == 999);
  check('找不到文件的不写空快照', snapshotOf(bp, r'D:\o\missing.flac') == null);
  check('补记写入可解析条目', snapshotOf(bp, r'D:\o\c.flac')?.sizeBytes == 500);
  check('补记不动 updatedAtMs', bp.updatedAtMs == 7);
  check('补记幂等', backfillSnapshots(bp, fakeLookup) == 0);
  check('补记的快照可用于大小差告警',
      snapshotSizeDeltaPercent(snapshotOf(bp, r'D:\o\c.flac'), 1000) == 100);
  check('空歌单补记返回 0',
      backfillSnapshots(
          LocalPlaylist(id: 'e', name: '空', createdAtMs: 1, updatedAtMs: 1),
          fakeLookup) ==
          0);

  // ---------------------------------------- 撤回（续54：撤销已应用的重定位）
  final rp = LocalPlaylist(
    id: 'rp',
    name: '撤回',
    tracks: [r'D:\a\1.flac', r'D:\a\2.flac'],
    snapshots: {r'd:\a\1.flac': const TrackSnapshot(sizeBytes: 10)},
    createdAtMs: 1,
    updatedAtMs: 2,
  );
  replaceTrackPath(rp, r'D:\a\1.flac', r'E:\b\1.flac');
  replaceTrackPath(rp, r'D:\a\2.flac', r'E:\b\2.flac');
  final undone = revertRelink(rp, {r'D:\a\1.flac': r'E:\b\1.flac'}, nowMs: 9);
  check('撤回恢复原路径与顺序',
      undone == 1 && rp.tracks[0] == r'D:\a\1.flac' && rp.tracks[1] == r'E:\b\2.flac');
  check('撤回把快照搬回旧键',
      snapshotOf(rp, r'D:\a\1.flac')?.sizeBytes == 10 &&
          snapshotOf(rp, r'E:\b\1.flac') == null);
  check('撤回更新时间戳', rp.updatedAtMs == 9);
  check('只撤回真的应用过的（新路径不在了就跳过）',
      revertRelink(rp, {r'D:\a\2.flac': r'E:\b\3.flac'}) == 0);
  final rp2 = LocalPlaylist(
    id: 'rp2',
    name: '占位',
    tracks: [r'C:\n\1.flac', r'C:\o\1.flac'],
    createdAtMs: 1,
    updatedAtMs: 1,
  );
  check('撤回目标已被占用时拒绝该条',
      revertRelink(rp2, {r'C:\o\1.flac': r'C:\n\1.flac'}) == 0 &&
          rp2.tracks[0] == r'C:\n\1.flac');
  check('空撤回返回 0', revertRelink(rp2, const {}) == 0);

  // ---------------------------------------- 撤回明细（续57：清单按它逐行回填）
  final rd = LocalPlaylist(
    id: 'rd',
    name: '撤回明细',
    tracks: [r'D:\x\1.flac', r'D:\x\2.flac', r'D:\x\3.flac'],
    createdAtMs: 1,
    updatedAtMs: 1,
  );
  replaceTrackPath(rd, r'D:\x\1.flac', r'E:\y\1.flac');
  replaceTrackPath(rd, r'D:\x\2.flac', r'E:\y\2.flac');
  final partial = revertRelinkDetailed(rd, {
    r'D:\x\2.flac': r'E:\y\2.flac',
    r'D:\x\1.flac': r'E:\y\错的.flac',
  });
  check('撤回明细只列真的撤回来的旧路径',
      partial.length == 1 && partial.first == r'D:\x\2.flac', '$partial');
  check('撤回明细恢复该条、没撤回的不动',
      rd.tracks[1] == r'D:\x\2.flac' && rd.tracks[0] == r'E:\y\1.flac');
  final detail = revertRelinkDetailed(rd, {r'D:\x\1.flac': r'E:\y\1.flac'});
  check('撤回明细把旧路径按入参原样带回',
      detail.length == 1 && detail.first == r'D:\x\1.flac', '$detail');
  check('撤回明细 | 空映射返回空表', revertRelinkDetailed(rd, const {}).isEmpty);
  check('撤回明细 | 全都撤不回时返回空表',
      revertRelinkDetailed(rd, {r'D:\x\3.flac': r'E:\y\不存在.flac'}).isEmpty);

  // ---------------------------------------- 清理带回原位置 + 撤销清理（续59）
  final rc = LocalPlaylist(
    id: 'rc',
    name: '清理撤回',
    tracks: [r'C:\m\a.mp3', r'C:\m\b.mp3', r'C:\m\c.mp3', r'C:\m\d.mp3', r'C:\m\e.mp3'],
    createdAtMs: 1,
    updatedAtMs: 1,
  );
  putSnapshot(rc, r'C:\m\b.mp3',
      const TrackSnapshot(sizeBytes: 123, durationMs: 4567, title: 'B'));
  final gone =
      removePathsDetailed(rc, [r'C:\M\B.MP3', r'c:\m\d.mp3', '', 'nope'], nowMs: 50);
  check('清理明细按移除前下标升序带回',
      gone.length == 2 && gone[0].index == 1 && gone[1].index == 3,
      '${gone.length}');
  check('清理明细保留原路径写法 + 原快照',
      gone[0].path == r'C:\m\b.mp3' &&
          gone[0].snapshot?.sizeBytes == 123 &&
          gone[0].snapshot?.title == 'B');
  check('清理明细 | 没快照的那条 snapshot=null',
      gone[1].snapshot == null && gone[1].path == r'C:\m\d.mp3');
  check('清理明细移除后顺序不变',
      rc.tracks.join(',') == r'C:\m\a.mp3,C:\m\c.mp3,C:\m\e.mp3', rc.tracks.join(','));
  check('清理明细连带移出快照', snapshotOf(rc, r'C:\m\b.mp3') == null);
  check('清理明细 | 一条没匹配=空表且不动 updatedAtMs',
      removePathsDetailed(rc, const ['zzz'], nowMs: 99).isEmpty && rc.updatedAtMs == 50);
  final restored = restoreRemoved(rc, gone, nowMs: 60);
  check(
      '撤销清理按原位置回填（5 条顺序全对）',
      rc.tracks.join(',') ==
          r'C:\m\a.mp3,C:\m\b.mp3,C:\m\c.mp3,C:\m\d.mp3,C:\m\e.mp3',
      rc.tracks.join(','));
  check('撤销清理返回恢复的路径',
      restored.length == 2 &&
          restored[0] == r'C:\m\b.mp3' &&
          restored[1] == r'C:\m\d.mp3',
      '$restored');
  check('撤销清理把快照一并还原',
      snapshotOf(rc, r'C:\m\b.mp3')?.durationMs == 4567 && rc.updatedAtMs == 60);
  check('重复撤销：已在歌单里的跳过、返回空表、不造两条',
      restoreRemoved(rc, gone).isEmpty && rc.count == 5);
  check('撤销清理 | 空输入返回空表且不动 updatedAtMs', () {
    final x = LocalPlaylist(
        id: 'x', name: 'x', tracks: ['p1'], createdAtMs: 1, updatedAtMs: 1);
    return restoreRemoved(x, const <RemovedTrack>[], nowMs: 77).isEmpty &&
        x.updatedAtMs == 1;
  }());
  check('撤销清理 | 下标越界夹到末尾', () {
    final x = LocalPlaylist(
        id: 'x', name: 'x', tracks: ['p1', 'p2'], createdAtMs: 1, updatedAtMs: 1);
    final r = restoreRemoved(x, const [RemovedTrack(index: 99, path: 'p3')]);
    return r.length == 1 && x.tracks.join(',') == 'p1,p2,p3';
  }());
  check('removePaths 仍与明细同口径（委派后条数不变）',
      removePaths(rc, [r'C:\m\a.mp3']) == 1 && rc.count == 4);

  // ---------------------------------------- 单条移除带明细 + 撤销（续60）
  final r1 = LocalPlaylist(
    id: 'r1',
    name: '单条撤回',
    tracks: [r'C:\s\1.mp3', r'C:\s\2.mp3', r'C:\s\3.mp3'],
    createdAtMs: 1,
    updatedAtMs: 1,
  );
  putSnapshot(r1, r'C:\s\2.mp3',
      const TrackSnapshot(sizeBytes: 88, durationMs: 999, title: '二'));
  final badLo = removeTrackAtDetailed(r1, -1, nowMs: 70);
  final badHi = removeTrackAtDetailed(r1, 3, nowMs: 70);
  check(
      '单条移除明细 | 越界返回 null 且歌单/时间戳不动',
      badLo == null &&
          badHi == null &&
          r1.count == 3 &&
          r1.updatedAtMs == 1);
  final one = removeTrackAtDetailed(r1, 1, nowMs: 50);
  check(
      '单条移除明细 | 带回原下标/原路径/快照',
      one != null &&
          one.index == 1 &&
          one.path == r'C:\s\2.mp3' &&
          one.snapshot?.sizeBytes == 88 &&
          one.snapshot?.durationMs == 999 &&
          one.snapshot?.title == '二',
      '$one');
  check(
      '单条移除明细 | 移除后其余顺序不变、快照被带走、updatedAtMs 更新',
      r1.tracks.join(',') == r'C:\s\1.mp3,C:\s\3.mp3' &&
          snapshotOf(r1, r'C:\s\2.mp3') == null &&
          r1.updatedAtMs == 50,
      r1.tracks.join(','));
  final oneList = <RemovedTrack>[if (one != null) one];
  final backOne = restoreRemoved(r1, oneList, nowMs: 60);
  check(
      '撤销单条移除 | 按原位置放回并还原快照',
      r1.tracks.join(',') == r'C:\s\1.mp3,C:\s\2.mp3,C:\s\3.mp3' &&
          snapshotOf(r1, r'C:\s\2.mp3')?.durationMs == 999 &&
          backOne.length == 1 &&
          backOne[0] == r'C:\s\2.mp3' &&
          r1.updatedAtMs == 60,
      r1.tracks.join(','));
  check('撤销单条移除 | 重复撤销返回空表不造重复',
      restoreRemoved(r1, oneList).isEmpty && r1.count == 3);
  final noSnap = removeTrackAtDetailed(r1, 0, nowMs: 70);
  check('单条移除明细 | 没快照的那条 snapshot=null',
      noSnap != null && noSnap.index == 0 && noSnap.snapshot == null);
  final r2 = LocalPlaylist(
      id: 'r2', name: 'bool', tracks: ['a', 'b'], createdAtMs: 1, updatedAtMs: 1);
  check(
      'removeTrackAt 仍返 bool 且与明细同结果',
      removeTrackAt(r2, 5) == false &&
          r2.count == 2 &&
          r2.updatedAtMs == 1 &&
          removeTrackAt(r2, 0, nowMs: 9) == true &&
          r2.tracks.join(',') == 'b' &&
          r2.updatedAtMs == 9,
      r2.tracks.join(','));

  // ---------------------------------------- 撤销排序（续61）
  final s1 = LocalPlaylist(
    id: 's1',
    name: '排序撤回',
    tracks: ['a.mp3', 'b.mp3', 'c.mp3', 'd.mp3'],
    createdAtMs: 1,
    updatedAtMs: 1,
  );
  putSnapshot(s1, 'c.mp3',
      const TrackSnapshot(sizeBytes: 7, durationMs: 70, title: '丙'));
  final beforeS1 = List<String>.from(s1.tracks);
  // 模拟拖拽：把 d 拖到最前 —— a,b,c,d → d,a,b,c
  final dragged = List<String>.from(s1.tracks)
    ..removeAt(3)
    ..insert(0, 'd.mp3');
  final okDrag = applyVisibleOrder(s1, dragged, nowMs: 20);
  check(
      '排序后撤销 | 准备：重排生效',
      okDrag &&
          s1.tracks.join(',') == 'd.mp3,a.mp3,b.mp3,c.mp3' &&
          s1.updatedAtMs == 20,
      s1.tracks.join(','));
  final okBack = restoreTracksOrder(s1, beforeS1, nowMs: 30);
  check(
      '撤销排序 | 恢复原顺序并推 updatedAtMs',
      okBack &&
          s1.tracks.join(',') == 'a.mp3,b.mp3,c.mp3,d.mp3' &&
          s1.updatedAtMs == 30,
      s1.tracks.join(','));
  check('撤销排序 | 快照原样不动', snapshotOf(s1, 'c.mp3')?.durationMs == 70);
  check(
      '撤销排序 | 顺序本来一致 → true 且不推时间戳',
      restoreTracksOrder(s1, ['a.mp3', 'b.mp3', 'c.mp3', 'd.mp3'],
              nowMs: 99) ==
          true &&
          s1.updatedAtMs == 30 &&
          s1.tracks.join(',') == 'a.mp3,b.mp3,c.mp3,d.mp3');
  removeTrackAt(s1, 3);
  check(
      '撤销排序 | 排序后又删了一首 → false 且歌单不动',
      restoreTracksOrder(s1, beforeS1, nowMs: 110) == false &&
          s1.tracks.join(',') == 'a.mp3,b.mp3,c.mp3' &&
          s1.updatedAtMs == 30,
      s1.tracks.join(','));
  final s2 = LocalPlaylist(
      id: 's2',
      name: '换歌',
      tracks: ['a.mp3', 'x.mp3', 'c.mp3'],
      createdAtMs: 1,
      updatedAtMs: 1);
  check(
      '撤销排序 | 同一批但换了一条 → false 且不动',
      restoreTracksOrder(s2, ['a.mp3', 'b.mp3', 'c.mp3'], nowMs: 50) ==
              false &&
          s2.tracks.join(',') == 'a.mp3,x.mp3,c.mp3' &&
          s2.updatedAtMs == 1,
      s2.tracks.join(','));
  check(
      '撤销排序 | 旧顺序自身有重复 → false 且不动',
      restoreTracksOrder(s2, ['a.mp3', 'a.mp3', 'c.mp3'], nowMs: 50) ==
              false &&
          s2.tracks.join(',') == 'a.mp3,x.mp3,c.mp3',
      s2.tracks.join(','));
  final s3 = LocalPlaylist(
      id: 's3',
      name: '大小写',
      tracks: ['A.mp3', 'b.mp3', 'C.mp3'],
      createdAtMs: 1,
      updatedAtMs: 1);
  applyVisibleOrder(s3, ['C.mp3', 'A.mp3', 'b.mp3'], nowMs: 10);
  final okCase =
      restoreTracksOrder(s3, ['a.mp3', 'B.mp3', 'c.mp3'], nowMs: 20);
  check(
      '撤销排序 | 大小写不同但同批 → 按原顺序且保留当前写法',
      okCase &&
          s3.tracks.join(',') == 'A.mp3,b.mp3,C.mp3' &&
          s3.updatedAtMs == 20,
      s3.tracks.join(','));

  // ---------------------------------------- 删除歌单存根 + 撤销（续62）
  final pa = LocalPlaylist(
      id: 'p-a', name: '甲', tracks: ['1.mp3'], createdAtMs: 1, updatedAtMs: 1);
  final pb = LocalPlaylist(
      id: 'p-b', name: '乙', tracks: ['2.mp3'], createdAtMs: 2, updatedAtMs: 2);
  final pc = LocalPlaylist(
      id: 'p-c', name: '丙', tracks: ['3.mp3'], createdAtMs: 3, updatedAtMs: 3);
  putSnapshot(pb, '2.mp3',
      const TrackSnapshot(sizeBytes: 22, durationMs: 222, title: '二'));
  final pitems = <LocalPlaylist>[pa, pb, pc];
  final pMiss = detachPlaylist(pitems, 'nope');
  check('删除存根 | 没有这张歌单 → null 且列表不动',
      pMiss == null && pitems.length == 3 && identical(pitems[1], pb));
  final pDet = detachPlaylist(pitems, 'p-b');
  check(
      '删除存根 | 带回原下标与整张歌单、其余顺序不变',
      pDet != null &&
          pDet.index == 1 &&
          identical(pDet.playlist, pb) &&
          pitems.length == 2 &&
          identical(pitems[0], pa) &&
          identical(pitems[1], pc),
      '$pDet');
  final pAtt = attachPlaylist(pitems, pDet!);
  check(
      '撤销删除 | 按原位置放回、同一对象原样回来（曲目与快照都在）',
      pAtt &&
          pitems.length == 3 &&
          identical(pitems[0], pa) &&
          identical(pitems[1], pb) &&
          identical(pitems[2], pc) &&
          pb.tracks.join(',') == '2.mp3' &&
          snapshotOf(pb, '2.mp3')?.durationMs == 222);
  final pAgain = attachPlaylist(pitems, pDet);
  check(
      '撤销删除 | 重复撤销（同 id 已在）→ false 不造重复',
      pAgain == false && pitems.length == 3 && identical(pitems[1], pb));
  final pitems2 = <LocalPlaylist>[pa, pb, pc];
  final pTail = detachPlaylist(pitems2, 'p-c')!;
  pitems2.removeAt(1);
  final pClamp = attachPlaylist(pitems2, pTail);
  check(
      '撤销删除 | 原下标超出当前长度时夹到末尾',
      pClamp &&
          pitems2.length == 2 &&
          identical(pitems2[0], pa) &&
          identical(pitems2[1], pc),
      pitems2.map((e) => e.id).join(','));
  final pitems3 = <LocalPlaylist>[pa, pb];
  final pFirst = detachPlaylist(pitems3, 'p-a')!;
  pitems3.removeAt(0);
  final pEmpty = attachPlaylist(pitems3, pFirst);
  check(
      '撤销删除 | 列表已空时也能放回（下标夹到 0）',
      pEmpty && pitems3.length == 1 && identical(pitems3[0], pa),
      pitems3.map((e) => e.id).join(','));

  // -------------------------------------------- 改名存根 + 撤销改名（续63）
  final rpl = LocalPlaylist(
      id: 'r-a',
      name: '旧名',
      tracks: ['x.mp3', 'y.mp3'],
      createdAtMs: 1,
      updatedAtMs: 1);
  final rSame = renamePlaylist(rpl, '  旧名  ', nowMs: 500);
  check(
      '改名 | 只有首尾空格不同 → 清洗后同名，null 且名字/时间戳不动',
      rSame == null && rpl.name == '旧名' && rpl.updatedAtMs == 1,
      '${rpl.name}/${rpl.updatedAtMs}');
  final rOk = renamePlaylist(rpl, '  夜跑  ', nowMs: 600);
  check(
      '改名 | 返回存根（原名 → 新名），名字 trim 后写入并推 updatedAtMs',
      rOk != null &&
          rOk.oldName == '旧名' &&
          rOk.newName == '夜跑' &&
          rOk.playlistId == 'r-a' &&
          rpl.name == '夜跑' &&
          rpl.updatedAtMs == 600,
      '${rOk?.oldName}->${rOk?.newName}');
  check(
      '改名 | 空白名与 create 同口径回落「新建歌单」',
      cleanPlaylistName('   ') == '新建歌单' &&
          cleanPlaylistName(' 夜跑 ') == '夜跑');
  final rBack = restorePlaylistName(rpl, rOk!, nowMs: 700);
  check(
      '撤销改名 | 名字仍是当时改成的那个 → 改回原名并推 updatedAtMs、曲目不动',
      rBack &&
          rpl.name == '旧名' &&
          rpl.updatedAtMs == 700 &&
          rpl.tracks.join(',') == 'x.mp3,y.mp3',
      '${rpl.name}/${rpl.updatedAtMs}');
  final rAgain = restorePlaylistName(rpl, rOk, nowMs: 800);
  check(
      '撤销改名 | 重复撤销（名字已是原名）→ false 不推时间戳',
      rAgain == false && rpl.name == '旧名' && rpl.updatedAtMs == 700);
  renamePlaylist(rpl, '又名', nowMs: 900);
  final rStale = restorePlaylistName(rpl, rOk, nowMs: 1000);
  check(
      '撤销改名 | 之后又改过名 → false 一字节不改（名字与时间戳都不动）',
      rStale == false && rpl.name == '又名' && rpl.updatedAtMs == 900,
      '${rpl.name}/${rpl.updatedAtMs}');

  // -------------------------------------------- 加入歌单明细 + 撤销添加（续64）
  final addp = LocalPlaylist(
      id: 'add-a',
      name: '加歌',
      tracks: ['a.mp3'],
      createdAtMs: 1,
      updatedAtMs: 1);
  final aAdded = addTracksDetailed(
      addp, ['A.MP3', 'b.mp3', '   ', 'B.mp3', ' c.mp3 '], nowMs: 50);
  check(
      '加歌明细 | 已存在/空串/同批重复都跳过，返回真加进去的那几条（trim 后写法）',
      aAdded.join(',') == 'b.mp3,c.mp3' &&
          addp.tracks.join(',') == 'a.mp3,b.mp3,c.mp3' &&
          addp.updatedAtMs == 50,
      aAdded.join(','));
  check('加歌明细 | addTracksTo 与 addTracksDetailed 同口径（条数一致）', () {
    final c1 = LocalPlaylist(
        id: 'add-b1', name: '副一', tracks: ['a.mp3'], createdAtMs: 1, updatedAtMs: 1);
    final c2 = LocalPlaylist(
        id: 'add-b2', name: '副二', tracks: ['a.mp3'], createdAtMs: 1, updatedAtMs: 1);
    const inPaths = ['A.MP3', 'b.mp3', 'B.mp3', 'c.mp3', ''];
    return addTracksTo(c1, inPaths) == addTracksDetailed(c2, inPaths).length &&
        c1.tracks.join(',') == 'a.mp3,b.mp3,c.mp3' &&
        c2.tracks.join(',') == 'a.mp3,b.mp3,c.mp3';
  }());
  final aNone = addTracksDetailed(addp, ['A.mp3', ' b.MP3 '], nowMs: 60);
  check(
      '加歌明细 | 全都在歌单里 → 空表且 updatedAtMs 不动',
      aNone.isEmpty && addp.tracks.length == 3 && addp.updatedAtMs == 50);
  final aBlank = addTracksDetailed(addp, ['', '   '], nowMs: 70);
  check(
      '加歌明细 | 只有空白 → 空表、歌单不动',
      aBlank.isEmpty && addp.tracks.length == 3 && addp.updatedAtMs == 50);
  final aRemoved = removePathsDetailed(addp, aAdded, nowMs: 80);
  check(
      '撤销添加 | 把 added 交回按路径移除 → 移出的就是那几条、歌单回到加之前',
      aRemoved.length == 2 &&
          aRemoved.map((e) => e.path).join(',') == 'b.mp3,c.mp3' &&
          addp.tracks.join(',') == 'a.mp3' &&
          addp.updatedAtMs == 80,
      addp.tracks.join(','));
  final addp2 = LocalPlaylist(
      id: 'add-c',
      name: '加歌二',
      tracks: ['x.mp3'],
      createdAtMs: 1,
      updatedAtMs: 1);
  final a2 = addTracksDetailed(addp2, ['y.mp3', 'z.mp3'], nowMs: 10);
  removePaths(addp2, ['y.mp3']); // 添加后用户先手动移除了其中一条
  final a2Back = removePathsDetailed(addp2, a2, nowMs: 20);
  check(
      '撤销添加 | 其中一条已被先移除 → 只移出仍在的那些，重复撤销空表',
      a2.join(',') == 'y.mp3,z.mp3' &&
          a2Back.map((e) => e.path).join(',') == 'z.mp3' &&
          addp2.tracks.join(',') == 'x.mp3' &&
          removePathsDetailed(addp2, a2).isEmpty,
      addp2.tracks.join(','));

  // -------------------------------------------- 新建存根与撤销新建（续65）
  final crp = LocalPlaylist(
      id: 'cr-a',
      name: '新建',
      tracks: ['a.mp3', 'b.mp3'],
      createdAtMs: 500,
      updatedAtMs: 500);
  final crStub = createdPlaylistOf(crp);
  check(
      '新建存根 | 记下 id/名字/条数/updatedAtMs',
      crStub.playlistId == 'cr-a' &&
          crStub.name == '新建' &&
          crStub.count == 2 &&
          crStub.updatedAtMs == 500);
  final crList = [
    LocalPlaylist(id: 'cr-x', name: '别的', createdAtMs: 1, updatedAtMs: 1),
    crp,
    LocalPlaylist(id: 'cr-y', name: '别的二', createdAtMs: 1, updatedAtMs: 1),
  ];
  check(
      '撤销新建 | 建完没再动过 → 整张摘掉、其余顺序不变',
      undoCreatedPlaylist(crList, crStub) == CreateUndoOutcome.undone &&
          crList.map((e) => e.id).join(',') == 'cr-x,cr-y');
  check(
      '撤销新建 | 已经摘过（再点一次）→ missing、列表不动',
      undoCreatedPlaylist(crList, crStub) == CreateUndoOutcome.missing &&
          crList.map((e) => e.id).join(',') == 'cr-x,cr-y');
  final crRn = LocalPlaylist(
      id: 'cr-b',
      name: '新建',
      tracks: ['a.mp3'],
      createdAtMs: 500,
      updatedAtMs: 500);
  final crRnStub = createdPlaylistOf(crRn);
  renamePlaylist(crRn, '改过', nowMs: 600);
  check(
      '撤销新建 | 期间改过名 → changed、歌单保留新名字',
      undoCreatedPlaylist([crRn], crRnStub) == CreateUndoOutcome.changed &&
          crRn.name == '改过' &&
          crRn.tracks.length == 1);
  final crAdd = LocalPlaylist(
      id: 'cr-c',
      name: '新建',
      tracks: ['a.mp3'],
      createdAtMs: 500,
      updatedAtMs: 500);
  final crAddStub = createdPlaylistOf(crAdd);
  addTracksDetailed(crAdd, ['b.mp3'], nowMs: 700);
  check(
      '撤销新建 | 期间加过歌 → changed、歌单保留新加的那首',
      undoCreatedPlaylist([crAdd], crAddStub) == CreateUndoOutcome.changed &&
          crAdd.tracks.join(',') == 'a.mp3,b.mp3');
  final crCnt = LocalPlaylist(
      id: 'cr-d', name: '新建', createdAtMs: 500, updatedAtMs: 500);
  final crCntStub = createdPlaylistOf(crCnt);
  crCnt.tracks.add('a.mp3'); // 同毫秒加减：updatedAtMs 没变，但条数对不上
  check(
      '撤销新建 | 条数对不上（updatedAtMs 没变）→ changed、不删',
      undoCreatedPlaylist([crCnt], crCntStub) == CreateUndoOutcome.changed &&
          crCnt.tracks.length == 1);

  // -------------------------------------------- 撤销新建后的详情页识别（续66）
  check('撤销新建记录 | 真撤回 → 记下被摘掉的那张 id',
      nextUndoneCreateId(CreateUndoOutcome.undone, 'cr-a') == 'cr-a');
  check('撤销新建记录 | 没撤成（changed / missing）→ 清空上一次的残留',
      nextUndoneCreateId(CreateUndoOutcome.changed, 'cr-a') == null &&
          nextUndoneCreateId(CreateUndoOutcome.missing, 'cr-a') == null);
  check('详情页退回 | 刚被撤销新建的正是本页这张 → 退',
      shouldLeaveMissingPlaylist('cr-a', 'cr-a'));
  check('详情页退回 | 被撤销新建的是别的歌单 → 不退',
      !shouldLeaveMissingPlaylist('cr-a', 'cr-b'));
  check('详情页退回 | 没有撤销记录 → 不退',
      !shouldLeaveMissingPlaylist(null, 'cr-a'));
  check('详情页退回 | 没有撤销记录且 id 为空 → 不退（null==null 不误判）',
      !shouldLeaveMissingPlaylist(null, ''));

  // ---------------------------------------------------------------- 落盘往返
  final f = LocalPlaylistFile(tmp.path);
  check('空文件读取为空列表', (await f.load()).isEmpty);

  final a = LocalPlaylist(
    id: 'pa',
    name: '夜航',
    tracks: ['C:\\Music\\1.flac', 'C:\\Music\\2.flac'],
    createdAtMs: 10,
    updatedAtMs: 20,
  );
  final b = LocalPlaylist(id: 'pb', name: '白噪音', createdAtMs: 30, updatedAtMs: 30);
  putSnapshot(a, 'C:\\Music\\1.flac',
      const TrackSnapshot(sizeBytes: 12345, durationMs: 61000, title: '一'));
  await f.save([a, b]);

  check('落盘文件存在', await f.file.exists());
  check('无 .tmp 残留', !await File('${f.file.path}.tmp').exists());

  final back = await f.load();
  check('往返歌单数', back.length == 2, '${back.length}');
  check('往返名称/顺序', back[0].name == '夜航' && back[1].name == '白噪音');
  check('往返曲目与时间戳',
      back[0].tracks.length == 2 && back[0].createdAtMs == 10 && back[0].updatedAtMs == 20);
  check('往返保留原始大小写', back[0].tracks[0] == 'C:\\Music\\1.flac');
  check('往返保留快照', back[0].snapshots.length == 1 &&
      snapshotOf(back[0], 'c:\\music\\1.flac')?.sizeBytes == 12345 &&
      snapshotOf(back[0], 'c:\\music\\1.flac')?.durationMs == 61000);
  check('落盘写的是 schema 3',
      jsonDecode(await f.file.readAsString())['schema'] == 3);

  // schema 1（老版本只有 tracks）必须能读，升级不能把歌单读没。
  await f.file.writeAsString(jsonEncode({
    'schema': 1,
    'playlists': [
      {'id': 'old', 'name': '旧版', 'tracks': ['C:\\old\\a.mp3']},
    ],
  }));
  final old = await f.load();
  check('schema 1 平滑读取', old.length == 1 && old[0].tracks.length == 1);
  check('schema 1 无快照不报错', old[0].snapshots.isEmpty);

  // 覆盖写：Windows 上 rename 不能覆盖，必须确认第二次 save 仍成功。
  b.name = '白噪音Ⅱ';
  await f.save([a, b]);
  final back2 = await f.load();
  check('二次 save 覆盖成功', back2.length == 2 && back2[1].name == '白噪音Ⅱ');

  // ---------------------------------------------------------------- 坏数据回落
  await f.file.writeAsString('{"schema":999,"playlists":[{"id":"x","name":"坏"}]}');
  check('schema 不符丢弃', (await f.load()).isEmpty);

  await f.file.writeAsString('not json at all');
  check('非 JSON 丢弃', (await f.load()).isEmpty);

  await f.file.writeAsString(jsonEncode({
    'schema': kPlaylistSchema,
    'playlists': [
      {'id': 'ok', 'name': '好的', 'tracks': ['p1', '', 3]},
      {'name': '缺 id'},
      'string-not-map',
    ],
  }));
  final mixed = await f.load();
  check('坏条目跳过、好条目保留', mixed.length == 1 && mixed[0].id == 'ok', '${mixed.length}');
  check('空串曲目被过滤', mixed[0].tracks.length == 2, mixed[0].tracks.join(','));

  await f.file.writeAsString(jsonEncode({
    'schema': kPlaylistSchema,
    'playlists': [
      {'id': 'noname', 'name': '', 'tracks': []},
    ],
  }));
  final nn = await f.load();
  check('空名字回落「未命名歌单」', nn.length == 1 && nn[0].name == '未命名歌单', nn.first.name);

  // 目录不存在时 save 自行创建。
  final deep = '${tmp.path}${Platform.pathSeparator}a${Platform.pathSeparator}b';
  final f2 = LocalPlaylistFile(deep);
  await f2.save([a]);
  check('目录不存在自动创建', await f2.file.exists());

  try {
    await tmp.delete(recursive: true);
  } catch (_) {}

  stdout.writeln(_fail == 0 ? '\nALL DONE' : '\n$_fail CHECK(S) FAILED');
  if (_fail != 0) exitCode = 1;
}
