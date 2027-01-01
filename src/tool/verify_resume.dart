/// 断点续播纯函数自检（`dart run tool/verify_resume.dart`）。
///
/// 只测 `library/resume_point.dart`（不 import flutter，能在纯 Dart VM 跑）：
/// 判据、夹紧、展示文案、JSON 容错。服务层的节流/原子写靠真机端到端验
/// （见交接文档 E.26）。
library;

import 'package:music/src/library/resume_point.dart';
import 'package:music/src/services/rust_core.dart';

int _fail = 0;
int _pass = 0;

void check(String name, bool ok, [String extra = '']) {
  if (ok) {
    _pass++;
    print('PASS  $name${extra.isEmpty ? '' : '  ($extra)'}');
  } else {
    _fail++;
    print('FAIL  $name${extra.isEmpty ? '' : '  ($extra)'}');
  }
}

void main() {
  RustCore.ensureCoreAvailable();
  // ------------------------------------------------------------ clampPos
  check('clamp.negative', clampPos(-5, 1000) == 0);
  check('clamp.overEnd', clampPos(1200, 1000) == 1000);
  check('clamp.mid', clampPos(500, 1000) == 500);
  check('clamp.unknownDur', clampPos(999999, 0) == 999999);

  // ------------------------------------------------------- makeResumePoint
  check('make.emptyPath.null', makeResumePoint(path: '   ', posMs: 5000) == null);
  final made = makeResumePoint(
      path: '  C:\\a.wav ', posMs: 1200, durMs: 6000, title: ' 歌 ', artist: ' 人 ');
  check('make.trimPath', made!.path == r'C:\a.wav', made.path);
  check('make.clampsPos', made.posMs == 1200);
  check('make.trimMeta', made.title == '歌' && made.artist == '人');
  check('make.negativeDur.zero',
      makeResumePoint(path: 'x', posMs: 1, durMs: -3)!.durMs == 0);

  // ------------------------------------------------------- worthResuming
  ResumePoint p(int pos, [int dur = 0]) =>
      ResumePoint(path: r'C:\Music\a.wav', posMs: pos, durMs: dur);
  check('worth.tooEarly', !worthResuming(p(1999, 240000)));
  check('worth.edge2s', worthResuming(p(2000, 240000)));
  check('worth.emptyPath', !worthResuming(const ResumePoint(path: ' ', posMs: 9000)));
  check('worth.unknownDur', worthResuming(p(3000)));
  check('worth.long.fileMid', worthResuming(p(120000, 240000)));
  check('worth.long.nearEnd', !worthResuming(p(238000, 240000)));
  // 短文件：尾巴按 10% 算（6 秒 → 0.6 秒），否则「听到 4 秒」会被当成听完。
  check('worth.short.4of6', worthResuming(p(4000, 6000)), 'dur/10 尾巴');
  check('worth.short.5.6of6', !worthResuming(p(5600, 6000)));

  // ----------------------------------------------------------------- 展示
  const q = ResumePoint(
      path: r'C:\Music\夜航.wav',
      posMs: 185000,
      durMs: 245000,
      title: '夜航',
      artist: '林火');
  check('label.titleArtist', q.label == '夜航 | 林火', q.label);
  check('clock.posOnly',
      const ResumePoint(path: 'x', posMs: 65000).clock == '01:05');
  check('clock.withDur', q.clock == '03:05 / 04:05', q.clock);
  check('label.noTitle.usesFileName',
      const ResumePoint(path: r'C:\Music\a - b.wav', posMs: 1).label == 'a - b.wav');
  check('label.emptyArtist', const ResumePoint(path: 'x', posMs: 1, title: '歌').label == '歌');
  check('clock.negative.safe',
      const ResumePoint(path: 'x', posMs: -1000).clock == '00:00');

  // ------------------------------------------------------------- JSON 往返
  final json = resumeToJson(q);
  final back = resumeFromJson(json);
  check('json.roundtrip',
      back != null && back.path == q.path && back.posMs == q.posMs && back.durMs == q.durMs);
  check('json.schema', json['schema'] == kResumePointSchema,
      '单条记录写 2；文件外层的 3 由 resumeListToJson 负责');
  // 手工改过文件：数字写成字符串也认。
  final dirty = resumeFromJson({
    'schema': 1,
    'path': r'D:\m\a.flac',
    'pos': '12345',
    'dur': '300000',
    'title': 'a',
    'artist': 'b',
  });
  check('json.stringNumbers', dirty != null && dirty.posMs == 12345, '${dirty?.posMs}');
  check('json.futureSchema.rejected',
      resumeFromJson({'schema': 99, 'path': r'x', 'pos': 5000}) == null);
  check('json.missingPath.rejected', resumeFromJson({'schema': 1, 'pos': 5000}) == null);
  check('json.pathNotString.rejected',
      resumeFromJson({'schema': 1, 'path': 5, 'pos': 5000}) == null);
  check('json.notMap.rejected', resumeFromJson(['x']) == null);
  check('json.null.rejected', resumeFromJson(null) == null);
  check('json.durNegative.clamped',
      resumeFromJson({'schema': 1, 'path': 'x', 'pos': 100, 'dur': -9})!.durMs == 0);
  check('json.posOverDur.clamped',
      resumeFromJson({'schema': 1, 'path': 'x', 'pos': 999, 'dur': 100})!.posMs == 100);

  // ------------------------------------------------------------ 队列（schema 2）
  final three = makeResumePoint(
    path: r'C:\M\b.wav',
    posMs: 6000,
    durMs: 120000,
    queuePaths: [r'C:\M\a.wav', r'C:\M\b.wav', r'C:\M\c.wav'],
    queueIndex: 1,
  );
  check('queue.kept', three!.queuePaths.length == 3 && three.queueIndex == 1);
  check('queue.text', three.queueText == ' | 第 2/3 首', three.queueText);
  check('queue.single.noText',
      makeResumePoint(path: 'a', posMs: 3000)!.queueText == '');
  // 下标给错：以「当前曲目在队列里的位置」为准，而不是盲信传入值。
  final fixed = makeResumePoint(
    path: r'C:\M\c.wav',
    posMs: 3000,
    queuePaths: [r'C:\M\a.wav', r'C:\M\b.wav', r'C:\M\c.wav'],
    queueIndex: 0,
  );
  check('queue.indexFromPath', fixed!.queueIndex == 2, '${fixed.queueIndex}');
  // 当前曲目不在队列里：队列不可信，整队丢弃（只留单曲）。
  final orphan = makeResumePoint(
    path: r'C:\M\x.wav',
    posMs: 3000,
    queuePaths: [r'C:\M\a.wav', r'C:\M\b.wav'],
    queueIndex: 0,
  );
  check('queue.orphan.dropped', orphan!.queuePaths.isEmpty, '${orphan.queuePaths}');
  // 空串条目剔掉；只剩一首等于没有队列。
  final cleaned = makeResumePoint(
    path: 'a.wav',
    posMs: 3000,
    queuePaths: [' ', 'a.wav', ''],
    queueIndex: 1,
  );
  check('queue.emptyEntries.trimmed', cleaned!.queuePaths.isEmpty);

  // JSON：schema 2 写队列，读回来一致；schema 1 老文件没有队列也能读。
  final qJson = resumeToJson(three);
  check('queue.json.schema2', qJson['schema'] == 2);
  final qBack = resumeFromJson(qJson);
  check('queue.json.roundtrip',
      qBack!.queuePaths.length == 3 && qBack.queueIndex == 1);
  final legacy = resumeFromJson({
    'schema': 1,
    'path': r'D:\m\old.mp3',
    'pos': 9000,
    'dur': 200000,
  });
  check('queue.json.schema1.compat',
      legacy != null && legacy.queuePaths.isEmpty && legacy.posMs == 9000);
  final badQueue = resumeFromJson({
    'schema': 2,
    'path': 'b.wav',
    'pos': 9000,
    'queue': {'paths': ['a.wav', 5, 'b.wav', ''], 'i': '1'},
  });
  check('queue.json.dirtyEntriesRejected',
      badQueue != null &&
          badQueue.queuePaths.length == 2 &&
          badQueue.queueIndex == 1,
      '${badQueue?.queuePaths}');

  // resumableQueue：注入 exists，脱开文件系统测。
  final rq = resumableQueue(three, exists: (_) => true);
  check('resumeQueue.allExist',
      rq != null && rq.paths.length == 3 && rq.index == 1);
  check('resumeQueue.missing.one',
      resumableQueue(three, exists: (p) => p != r'C:\M\c.wav') == null);
  final single = makeResumePoint(path: r'C:\M\a.wav', posMs: 5000)!;
  final rs = resumableQueue(single, exists: (_) => true);
  check('resumeQueue.single', rs != null && rs.paths.length == 1 && rs.index == 0);
  check('resumeQueue.singleMissing', resumableQueue(single, exists: (_) => false) == null);
  // 下标越界要夹回来，别让 playQueue 拿到非法起点。
  final outOfRange = ResumePoint(
    path: r'C:\M\a.wav',
    posMs: 5000,
    queuePaths: const [r'C:\M\a.wav', r'C:\M\b.wav'],
    queueIndex: 9,
  );
  check('resumeQueue.indexClamped',
      resumableQueue(outOfRange, exists: (_) => true)!.index == 1);

  // ------------------------------------------------- 多条候选（S1.14）
  // 身份键：队列签名优先，其次路径；大小写不敏感。
  final album1 = makeResumePoint(
    path: r'C:\M\B.wav',
    posMs: 3000,
    durMs: 9000,
    queuePaths: const [r'C:\M\A.wav', r'C:\M\B.wav', r'C:\M\C.wav'],
    queueIndex: 1,
  )!;
  check('key.queueSignature',
      candidateKey(album1) ==
          'q:${r'c:\m\a.wav'}\u0000${r'c:\m\b.wav'}\u0000${r'c:\m\c.wav'}',
      candidateKey(album1));
  final album1b = makeResumePoint(
    path: r'C:\M\c.wav',
    posMs: 7000,
    durMs: 9000,
    queuePaths: const [r'C:\m\a.wav', r'C:\m\b.wav', r'C:\M\C.WAV'],
    queueIndex: 2,
  )!;
  check('key.queueSignature.caseInsensitive',
      candidateKey(album1) == candidateKey(album1b));
  check('key.singlePath',
      candidateKey(single) == 'p:${r'c:\m\a.wav'}');

  // upsert：同键替换 + 挪到最前；位置随之更新。
  var list = <ResumePoint>[];
  list = upsertCandidate(list, album1);
  check('upsert.first',
      list.length == 1 && candidateKey(list.first) == candidateKey(album1));
  list = upsertCandidate(list, album1b);
  check('upsert.replaceSameKey', list.length == 1 && list.first.posMs == 7000);
  check('upsert.notDuplicated', list.length == 1, '${list.length}');

  // 不同键累加，最近的在最前。
  final single2 = makeResumePoint(path: r'C:\M\x.wav', posMs: 4000)!;
  list = upsertCandidate(list, single2);
  check('upsert.accumulate', list.length == 2);
  check('upsert.newestFirst',
      candidateKey(list.first) == candidateKey(single2));
  check('upsert.previousKept',
      list.any((p) => candidateKey(p) == candidateKey(album1)));

  // 上限：第 6 条进来，丢掉最老的那条。
  for (var i = 0; i < 6; i++) {
    list = upsertCandidate(list, makeResumePoint(path: 'C:\\n$i.wav', posMs: 3000)!);
  }
  check('upsert.cap', list.length == kMaxResumeCandidates, '${list.length}');
  check('upsert.capDropsOldest',
      !list.any((p) => candidateKey(p) == candidateKey(album1)));
  check('upsert.newestStillFirst',
      candidateKey(list.first) == candidateKey(makeResumePoint(path: r'C:\n5.wav', posMs: 1)!));

  // removeCandidate：只去掉一条。
  list = upsertCandidate(const <ResumePoint>[], album1);
  list = upsertCandidate(list, single2);
  final removed = removeCandidate(list, single);
  check('removeCandidate.byKey', removed.length == 2, '${removed.length}');
  check('removeCandidate.missing.sameLen',
      removeCandidate(list, makeResumePoint(path: r'C:\zzz.wav', posMs: 1)!).length == list.length);

  // resumableCandidates：判据在这里一次过滤干净。
  final tooShort = makeResumePoint(path: r'C:\M\s.wav', posMs: 500)!;
  final nearlyDone = makeResumePoint(path: r'C:\M\e.wav', posMs: 8900, durMs: 9000)!;
  final gone = makeResumePoint(path: r'C:\M\gone.wav', posMs: 5000)!;
  final good = makeResumePoint(path: r'C:\M\ok.wav', posMs: 5000, durMs: 9000)!;
  final mixed = resumableCandidates(
    [tooShort, nearlyDone, gone, good],
    exists: (p) => p != r'C:\M\gone.wav',
  );
  check('resumable.filtered',
      mixed.length == 1 && candidateKey(mixed.first) == candidateKey(good),
      '${mixed.length}');

  // 列表 JSON：往返 + 老格式兼容 + 坏数据不抛。
  final listJson = resumeListToJson([album1, single2]);
  check('listJson.schema', listJson['schema'] == kResumeSchema);
  check('listJson.pointsLen', (listJson['points'] as List).length == 2);
  final round = resumeListFromJson(listJson);
  check('listJson.roundTrip', round.length == 2);
  check('listJson.roundTrip.key',
      candidateKey(round.first) == candidateKey(album1));
  check('listJson.pointSchemaIs2',
      ((listJson['points'] as List).first as Map)['schema'] == 2,
      '单条仍是 schema 2，老的 resumeFromJson 仍能吃');

  // 老文件（schema 2 单条）读成一条候选。
  final legacyList = resumeListFromJson({
    'schema': 2,
    'path': r'C:\M\old.wav',
    'pos': 4000,
  });
  check('legacy.readAsOne', legacyList.length == 1);
  check('legacy.path', legacyList.first.path == r'C:\M\old.wav');
  // 手写的 schema 1（没有队列）。
  final legacy1 = resumeListFromJson({'path': r'C:\M\v1.wav', 'pos': 3000});
  check('legacy.noSchema', legacy1.length == 1);
  // 坏数据：不是 Map / points 不是 List / 一条都不合法。
  check('bad.notMap', resumeListFromJson('nope').isEmpty);
  check('bad.pointsNotList',
      resumeListFromJson({'schema': 3, 'points': 'x'}).isEmpty);
  check('bad.allInvalid',
      resumeListFromJson({
        'schema': 3,
        'points': [
          {'pos': 1},
          {'path': '  '},
        ],
      }).isEmpty);
  check('bad.partialKeepsValid', resumeListFromJson({
    'schema': 3,
    'points': [
      {'path': r'C:\M\p.wav', 'pos': 3000},
      {'pos': 1},
    ],
  }).length == 1);
  // 未知 schema：不硬读。
  check('bad.unknownSchema',
      resumeListFromJson({'schema': 99, 'points': []}).isEmpty);

  // ------------------------------------------- resumeSavedLabel（S1.15）
  // 复用 relativePlayedAt 的分档；没时间戳一律空串（界面据此不显示这半句）。
  final now = DateTime(2026, 12, 14, 16, 0).millisecondsSinceEpoch;
  int ago(Duration d) => now - d.inMilliseconds;
  check('label.noStamp.empty', resumeSavedLabel(0, nowMs: now) == '');
  check('label.negative.empty', resumeSavedLabel(-5, nowMs: now) == '');
  check('label.justNow', resumeSavedLabel(ago(const Duration(seconds: 20)), nowMs: now) == '刚刚');
  check('label.minutes',
      resumeSavedLabel(ago(const Duration(minutes: 3)), nowMs: now) == '3 分钟前');
  check('label.today',
      resumeSavedLabel(ago(const Duration(hours: 2)), nowMs: now) == '今天 14:00');
  check('label.yesterday',
      resumeSavedLabel(ago(const Duration(hours: 26)), nowMs: now) == '昨天 14:00');
  check('label.days',
      resumeSavedLabel(ago(const Duration(days: 3)), nowMs: now) == '3 天前');
  check('label.date',
      resumeSavedLabel(ago(const Duration(days: 40)), nowMs: now) == '2026-11-04');
  // 时钟回拨：不显示「-3 分钟前」，退回具体时刻。
  check('label.clockBack',
      resumeSavedLabel(now + 60000, nowMs: now) == '16:01');

  // ---------------------------------- resumableCandidates 排序（S1.15）
  // 卡片拿 first 当「上次那条」，顺序必须由 savedAtMs 决定，不能信文件顺序。
  final tagA = makeResumePoint(
      path: r'C:\M\a.wav', posMs: 5000, durMs: 9000, savedAtMs: ago(const Duration(minutes: 30)))!;
  final tagB = makeResumePoint(
      path: r'C:\M\b.wav', posMs: 5000, durMs: 9000, savedAtMs: ago(const Duration(minutes: 5)))!;
  final tagC = makeResumePoint(
      path: r'C:\M\c.wav', posMs: 5000, durMs: 9000, savedAtMs: ago(const Duration(hours: 30)))!;
  final sorted = resumableCandidates([tagA, tagB, tagC], exists: (_) => true);
  check('order.newestFirst',
      sorted.length == 3 && sorted[0].path == r'C:\M\b.wav' &&
          sorted[1].path == r'C:\M\a.wav' && sorted[2].path == r'C:\M\c.wav',
      sorted.map((e) => e.path.split(r'\').last).join(','));
  // 没有时间戳的排后面，组内保持原序。
  final noStamp1 = makeResumePoint(path: r'C:\M\n1.wav', posMs: 5000)!;
  final noStamp2 = makeResumePoint(path: r'C:\M\n2.wav', posMs: 5000)!;
  final mixedOrder =
      resumableCandidates([noStamp1, tagA, noStamp2], exists: (_) => true);
  check('order.stampBeforeNoStamp',
      mixedOrder.length == 3 &&
          mixedOrder[0].path == r'C:\M\a.wav' &&
          mixedOrder[1].path == r'C:\M\n1.wav' &&
          mixedOrder[2].path == r'C:\M\n2.wav',
      mixedOrder.map((e) => e.path.split(r'\').last).join(','));
  // 时间相同：稳定（保持传入顺序）。
  final same1 = makeResumePoint(path: r'C:\M\s1.wav', posMs: 5000, savedAtMs: now)!;
  final same2 = makeResumePoint(path: r'C:\M\s2.wav', posMs: 5000, savedAtMs: now)!;
  final same = resumableCandidates([same1, same2], exists: (_) => true);
  check('order.sameTimeStable',
      same.length == 2 && same[0].path == r'C:\M\s1.wav' && same[1].path == r'C:\M\s2.wav');
  // 排序不改变过滤结果：坏的照旧被剔除。
  check('order.stillFilters',
      resumableCandidates([tooShort, tagB], exists: (_) => true).length == 1);
  check('order.singleStays',
      resumableCandidates([tagA], exists: (_) => true).single.path == r'C:\M\a.wav');

  print(_fail == 0 ? '\nALL DONE  PASS=$_pass' : '\n$_fail CHECK(S) FAILED');
}
