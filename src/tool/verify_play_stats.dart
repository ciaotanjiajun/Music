/// 播放统计自检（纯 Dart）：`dart run tool/verify_play_stats.dart`。
///
/// 这些规则错了不会崩，但会让「最近播放」的排序在用户眼里发疯——
/// 所以每条防抖规则都单独断言一遍。
library;

import 'dart:io';

import 'package:music/src/library/listen_review.dart';
import 'package:music/src/library/play_stats.dart';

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
  const t0 = 1700000000000;

  // ---------------------------------------------------------------- bump
  var s = <String, PlayStat>{};
  s = bump(s, r'C:\Music\a.mp3', t0);
  check('bump.new.count=1', s[statKey(r'C:\Music\a.mp3')]!.count == 1);
  check('bump.new.last=t0', s[statKey(r'C:\Music\a.mp3')]!.lastMs == t0);

  final once = s;
  s = bump(s, r'C:\Music\a.mp3', t0 + 1000);
  check('bump.again.count=2', s[statKey(r'C:\Music\a.mp3')]!.count == 2);
  check('bump.again.last=t0+1000', s[statKey(r'C:\Music\a.mp3')]!.lastMs == t0 + 1000);

  // 系统时间被调回去：次数照加，但时间戳必须留住较大的那个，
  // 否则「最近播放」里刚听的歌会跑到后面去。
  s = bump(s, r'C:\Music\a.mp3', t0 - 60000);
  check('bump.clockBack.count=3', s[statKey(r'C:\Music\a.mp3')]!.count == 3);
  check('bump.clockBack.keepMax', s[statKey(r'C:\Music\a.mp3')]!.lastMs == t0 + 1000,
      '${s[statKey(r'C:\Music\a.mp3')]!.lastMs}');

  // 纯函数：不改入参
  check('bump.pure.inputUntouched', once[statKey(r'C:\Music\a.mp3')]!.count == 1);

  // 空路径：什么都不加
  final before = s.length;
  s = bump(s, '   ', t0);
  check('bump.emptyPath.ignored', s.length == before);

  // 大小写归一：同一个文件不同写法只能算一首
  var c = <String, PlayStat>{};
  c = bump(c, r'C:\Music\A.mp3', t0);
  c = bump(c, r'c:\music\a.mp3', t0 + 5);
  check('bump.caseInsensitive.one', c.length == 1, 'len=${c.length}');
  check('bump.caseInsensitive.count=2',
      c[statKey(r'C:\Music\A.mp3')]!.count == 2);

  // 次数封顶
  var big = <String, PlayStat>{
    'k': PlayStat(count: kMaxPlayCount, lastMs: t0),
  };
  big = bump(big, 'k', t0 + 1);
  check('bump.countCap', big['k']!.count == kMaxPlayCount, '${big['k']!.count}');

  // ---------------------------------------------------------------- recent
  var r = <String, PlayStat>{};
  r = bump(r, 'a.mp3', t0);
  r = bump(r, 'b.mp3', t0 + 3000);
  r = bump(r, 'c.mp3', t0 + 1000);
  r['never.mp3'] = const PlayStat(count: 0, lastMs: 0);
  final recent = recentPaths(r);
  check('recent.order', recent.join(',') == 'b.mp3,c.mp3,a.mp3', recent.join(','));
  check('recent.excludeZero', !recent.contains('never.mp3'));
  check('recent.limit1', recentPaths(r, limit: 1).join(',') == 'b.mp3');
  check('recent.limitAll', recentPaths(r, limit: -1).length == 3);

  // 同毫秒：按路径稳定排序，别让列表每次刷新都跳
  var tie = <String, PlayStat>{};
  tie = bump(tie, 'z.mp3', t0);
  tie = bump(tie, 'm.mp3', t0);
  check('recent.tieStable', recentPaths(tie).join(',') == 'm.mp3,z.mp3',
      recentPaths(tie).join(','));

  // ---------------------------------------------------------------- retain / trim
  var keep = <String, PlayStat>{
    'a.mp3': const PlayStat(count: 1, lastMs: t0),
    'b.mp3': const PlayStat(count: 1, lastMs: t0),
    'gone.mp3': const PlayStat(count: 3, lastMs: t0),
  };
  final kept = retain(keep, {'a.mp3', 'b.mp3'});
  check('retain.dropsGone', kept.length == 2 && !kept.containsKey('gone.mp3'));
  check('retain.pure.inputUntouched', keep.length == 3);

  var many = <String, PlayStat>{};
  for (var i = 0; i < 10; i++) {
    many['t$i.mp3'] = PlayStat(count: 1, lastMs: t0 + i * 1000);
  }
  final trimmed = trim(many, keep: 3);
  check('trim.keepsMostRecent',
      trimmed.length == 3 && trimmed.containsKey('t9.mp3') && !trimmed.containsKey('t0.mp3'),
      trimmed.keys.join(','));
  check('trim.noopWhenSmall', trim(many, keep: 50).length == 10);

  check('totalPlays', totalPlays(keep) == 5, '${totalPlays(keep)}');

  // ---------------------------------------------------------------- recentWithin
  // 「最近」页签的 7 天筛选：判据只有 lastMs，端点包含（正好 7 天前算在里面）。
  const day = 86400000;
  final scope = <String, PlayStat>{
    'now.mp3': const PlayStat(count: 2, lastMs: t0),
    'just7.mp3': PlayStat(count: 1, lastMs: t0 - 7 * day),      // 端点 → 留
    'just8.mp3': PlayStat(count: 1, lastMs: t0 - 8 * day),      // 差一天 → 去
    'future.mp3': PlayStat(count: 1, lastMs: t0 + 3 * day),     // 时钟回拨 → 留
    'never.mp3': const PlayStat(count: 0, lastMs: 0),           // 没听过 → 去
  };
  final week = recentWithin(scope, days: 7, nowMs: t0);
  check('recentWithin.keepsNow', week.containsKey('now.mp3'));
  check('recentWithin.edge7Kept', week.containsKey('just7.mp3'), week.keys.join(','));
  check('recentWithin.drops8', !week.containsKey('just8.mp3'));
  check('recentWithin.clockBackKept', week.containsKey('future.mp3'));
  check('recentWithin.dropsNeverPlayed', !week.containsKey('never.mp3'));
  check('recentWithin.pure.inputUntouched', scope.length == 5);
  check('recentWithin.days0.empty', recentWithin(scope, days: 0, nowMs: t0).isEmpty);
  // 不传 nowMs 时用当前时间：远端历史（1970 年代）必然被筛掉，但不会崩。
  check('recentWithin.defaultNow',
      recentWithin({'old.mp3': const PlayStat(count: 1, lastMs: 1000)}).isEmpty);

  // 扫描后剪枝（retainScanned）：判据是「在扫描根底下 + 本次没扫到」才删。
  // 这条规则错了会一次性清掉用户几千首的播放次数，比不剪枝严重得多。
  const root = r'D:\Music';
  final scanned = <String, PlayStat>{
    r'd:\music\a.mp3': const PlayStat(count: 2, lastMs: t0),      // 扫到了
    r'D:\Music\gone.mp3': const PlayStat(count: 9, lastMs: t0),    // 根底下、没扫到 → 删
    r'E:\Podcast\x.mp3': const PlayStat(count: 4, lastMs: t0),     // 根外面（盘没插）→ 留
    r'D:\Music2\y.mp3': const PlayStat(count: 1, lastMs: t0),      // 前缀像但不是同一个根 → 留
  };
  final pruned = retainScanned(scanned, {r'd:\music\a.mp3'}, [root]);
  check('retainScanned.dropsGoneInRoot', !pruned.containsKey(r'D:\Music\gone.mp3'),
      pruned.keys.join('|'));
  check('retainScanned.keepsScanned', pruned.containsKey(r'd:\music\a.mp3'));
  check('retainScanned.keepsOutsideRoot', pruned.containsKey(r'E:\Podcast\x.mp3'));
  check('retainScanned.keepsSimilarPrefix',
      pruned.containsKey(r'D:\Music2\y.mp3'));
  check('retainScanned.caseInsensitive',
      retainScanned({r'd:\MUSIC\z.mp3': const PlayStat(count: 1, lastMs: t0)},
              const <String>{}, [root])
          .isEmpty);
  check('retainScanned.pure.inputUntouched', scanned.length == 4);

  // 统计文件没读完就有人点了播放：两边合并，不能互相覆盖
  final merged = mergeStats(
    {'a.mp3': const PlayStat(count: 1, lastMs: t0)},           // 内存里刚记的
    {'a.mp3': const PlayStat(count: 5, lastMs: t0 + 9), 'b.mp3': const PlayStat(count: 2, lastMs: t0)},
  );
  check('mergeStats.maxCount', merged['a.mp3']!.count == 5, '${merged['a.mp3']!.count}');
  check('mergeStats.maxTime', merged['a.mp3']!.lastMs == t0 + 9);
  check('mergeStats.unionKeys', merged.length == 2);
  check('mergeStats.emptyOther', mergeStats({'a.mp3': const PlayStat(count: 1)}, {}).length == 1);

  // ---------------------------------------------------------------- JSON
  final raw = statsToJson(kept);
  check('json.schema', (raw['schema'] as num).toInt() == kPlayStatsSchema);
  final back = statsFromJson(raw);
  check('json.roundtrip.length', back.length == 2);
  check('json.roundtrip.fields',
      back['a.mp3']!.count == 1 && back['a.mp3']!.lastMs == t0);

  // 脏数据：整体不是 Map / 缺字段 / 负值 / 空条目，只丢坏的那条
  check('json.garbage.empty', statsFromJson('nope').isEmpty);
  check('json.garbage.noStats', statsFromJson({'schema': 1}).isEmpty);
  final dirty = statsFromJson({
    'schema': 1,
    'stats': {
      'ok.mp3': {'c': 2, 't': t0},
      'neg.mp3': {'c': -5, 't': -1},
      'bad.mp3': 'x',
      'zero.mp3': {'c': 0, 't': 0},
      'loud.mp3': {'c': '7', 't': t0},
    },
  });
  check('json.dirty.keepsValid',
      dirty.containsKey('ok.mp3') && dirty.length == 2, dirty.keys.join(','));
  check('json.dirty.numericString', dirty['loud.mp3']?.count == 7,
      '${dirty['loud.mp3']?.count}');
  check('json.dirty.rejectsNegative', !dirty.containsKey('neg.mp3'));
  check('json.dirty.rejectsEmpty', !dirty.containsKey('zero.mp3'));

  // 大表跑一遍：不 O(n²)，结果也不漏
  var bulk = <String, PlayStat>{};
  for (var i = 0; i < 3000; i++) {
    bulk = bump(bulk, 'p$i.mp3', t0 + i);
  }
  check('bulk.3000', bulk.length == 3000 && totalPlays(bulk) == 3000);
  // 口语化时间（最近播放里显示「今天 21:12」这类）
  final nowLocal = DateTime(2026, 12, 13, 21, 30).millisecondsSinceEpoch;
  final at = DateTime(2026, 12, 13, 9, 12).millisecondsSinceEpoch;
  check('relative.zero', relativePlayedAt(0, nowMs: nowLocal) == '');
  check('relative.justNow',
      relativePlayedAt(nowLocal - 20 * 1000, nowMs: nowLocal) == '刚刚');
  check('relative.minutes',
      relativePlayedAt(nowLocal - 15 * 60000, nowMs: nowLocal) == '15 分钟前',
      relativePlayedAt(nowLocal - 15 * 60000, nowMs: nowLocal));
  check('relative.today', relativePlayedAt(at, nowMs: nowLocal) == '今天 09:12',
      relativePlayedAt(at, nowMs: nowLocal));
  check('relative.yesterday',
      relativePlayedAt(DateTime(2026, 12, 12, 9, 5).millisecondsSinceEpoch,
              nowMs: nowLocal) == '昨天 09:05');
  check('relative.days',
      relativePlayedAt(DateTime(2026, 12, 10, 9, 5).millisecondsSinceEpoch,
              nowMs: nowLocal) == '3 天前');
  check('relative.oldDate',
      relativePlayedAt(DateTime(2026, 11, 2, 9, 5).millisecondsSinceEpoch,
              nowMs: nowLocal) == '2026-11-02');
  check('relative.clockBack',
      relativePlayedAt(nowLocal + 5 * 60000, nowMs: nowLocal) == '21:35',
      relativePlayedAt(nowLocal + 5 * 60000, nowMs: nowLocal));


  // ------------------------------------------------- 听了多久（schema 2）
  var listen = bump(<String, PlayStat>{}, 'a.mp3', t0);
  listen = addListenedMs(listen, 'a.mp3', 1000);
  listen = addListenedMs(listen, 'a.mp3', 1000);
  check('listen.accumulates', listenedOf(listen, 'a.mp3') == 2000,
      '${listenedOf(listen, 'a.mp3')}');
  check('listen.sameKeyCase', listenedOf(listen, 'A.MP3') == 2000);
  check('listen.countUnchanged', listen['a.mp3']!.count == 1);
  check('listen.lastUnchanged', listen['a.mp3']!.lastMs == t0);
  // 守卫：拖进度条（delta 超大）只认到 2.5 秒；负数/零一律不计。
  final jump = addListenedMs(listen, 'a.mp3', 60000);
  check('listen.jumpCapped',
      listenedOf(jump, 'a.mp3') == 2000 + kListenDeltaGuardMs,
      '${listenedOf(jump, 'a.mp3')}');
  check('listen.negativeIgnored',
      identical(addListenedMs(listen, 'a.mp3', -500), listen));
  check('listen.zeroIgnored', identical(addListenedMs(listen, 'a.mp3', 0), listen));
  // 没播过的歌不记账：先 markPlayed 再记时长，顺序不能反。
  check('listen.unknownPathNoop',
      identical(addListenedMs(listen, 'ghost.mp3', 1000), listen));
  check('listen.emptyPathNoop', identical(addListenedMs(listen, '  ', 1000), listen));
  final nearCap = <String, PlayStat>{
    'cap.mp3': const PlayStat(count: 1, lastMs: t0, listenedMs: kMaxListenedMs - 1000),
  };
  check('listen.cap',
      listenedOf(addListenedMs(nearCap, 'cap.mp3', 5000), 'cap.mp3') ==
          kMaxListenedMs);
  check('listen.total', totalListenedMs(listen) == 2000);

  // 合并：时长取较大（重复累加会让数字翻倍，比少算几秒更糟）
  final merged2 = mergeStats(
    {'a.mp3': const PlayStat(count: 1, lastMs: t0, listenedMs: 9000)},
    {'a.mp3': const PlayStat(count: 3, lastMs: t0, listenedMs: 4000)},
  );
  check('listen.merge.max', merged2['a.mp3']!.listenedMs == 9000);
  check('listen.merge.countKept', merged2['a.mp3']!.count == 3);

  // JSON：`m` 只在 >0 时写；老文件没有 `m` 也能读成 0
  final w = statsToJson(listen);
  final aJson = (w['stats'] as Map)['a.mp3'] as Map;
  check('listen.json.written', (aJson['m'] as num).toInt() == 2000, '$aJson');
  final noM = statsToJson(bump(<String, PlayStat>{}, 'b.mp3', t0));
  check('listen.json.omitted',
      !(((noM['stats'] as Map)['b.mp3'] as Map).containsKey('m')));
  final back2 = statsFromJson(w);
  check('listen.json.roundtrip', listenedOf(back2, 'a.mp3') == 2000);
  final legacy2 = statsFromJson({
    'schema': 1,
    'stats': {
      'old.mp3': {'c': 4, 't': t0},
    },
  });
  check('listen.json.legacyNoM', legacy2['old.mp3']!.listenedMs == 0);
  check('listen.json.schemaIs2', kPlayStatsSchema == 2);

  // 文案分档
  check('fmt.zero', formatListenTime(0) == '');
  check('fmt.negative', formatListenTime(-1) == '');
  check('fmt.subMinute', formatListenTime(45 * 1000) == '不到 1 分钟');
  check('fmt.minutes', formatListenTime(12 * 60 * 1000) == '12 分钟');
  check('fmt.hourExact', formatListenTime(3600 * 1000) == '1 小时');
  check('fmt.hourMinutes', formatListenTime((3 * 3600 + 25 * 60) * 1000) == '3 小时 25 分');
  check('fmt.dayExact', formatListenTime(48 * 3600 * 1000) == '2 天');
  check('fmt.dayHours', formatListenTime((50 * 3600) * 1000) == '2 天 2 小时');
  // 整句连接：中文排版「共听 12 分钟」有空格、「共听不到 1 分钟」没有。
  check('fmt.summary.empty', formatListenSummary(0) == '');
  check('fmt.summary.subMinute', formatListenSummary(30 * 1000) == '共听不到 1 分钟',
      formatListenSummary(30 * 1000));
  check('fmt.summary.minutes', formatListenSummary(12 * 60 * 1000) == '共听 12 分钟');
  check('fmt.summary.hours', formatListenSummary(3 * 3600 * 1000) == '共听 3 小时');

  // ------------------------------------------- 本周回顾（S1.7 第四批）聚合
  ListenEntry e(String artist, String album, int ms, {int plays = 1, int last = 0}) =>
      ListenEntry(
        path: '$artist/$album/$ms',
        artist: artist,
        album: album,
        listenedMs: ms,
        plays: plays,
        lastMs: last,
      );
  final reviewWk = <ListenEntry>[
    e('林火', '夜航', 180000, plays: 3, last: t0),
    e('林火', '周一早晨', 90000, plays: 2, last: t0),
    e('雾岛', '白噪音', 150000, plays: 1, last: t0),
    e('专辑甲', '专辑甲', 30000, plays: 5, last: t0),
    e('', '', 600000, plays: 9, last: t0), // 空名：整条跳过
    e('沉默', '无时长', 0, plays: 7, last: t0), // 没记时长：不参与排名
  ];
  final artists = topArtists(reviewWk);
  check('review.artist.order',
      artists.map((g) => g.name).join(',') == '林火,雾岛,专辑甲',
      artists.map((g) => g.name).join(','));
  check('review.artist.sum', artists.first.listenedMs == 270000,
      '${artists.first.listenedMs}');
  check('review.artist.plays', artists.first.plays == 5);
  check('review.artist.tracks', artists.first.trackCount == 2);
  check('review.artist.limit', topArtists(reviewWk, limit: 1).length == 1);
  check('review.artist.limitZero', topArtists(reviewWk, limit: 0).isEmpty);
  check('review.artist.minFilter',
      topArtists(reviewWk, minListenedMs: 60000).every((g) => g.listenedMs >= 60000) &&
          topArtists(reviewWk, minListenedMs: 60000).length == 2);
  check('review.artist.minDropsShort',
      topArtists(reviewWk, minListenedMs: 120000).map((g) => g.name).join(',') == '林火,雾岛',
      topArtists(reviewWk, minListenedMs: 120000).map((g) => g.name).join(','));
  final albums = topAlbums(reviewWk, limit: 5);
  check('review.album.order',
      albums.map((g) => g.name).join(',') == '夜航,白噪音,周一早晨,专辑甲',
      albums.map((g) => g.name).join(','));
  check('review.album.skipZero', !albums.any((g) => g.name == '无时长'));
  // 并列：时长相同看次数，再相同看名字（保证每次刷新顺序一致）
  final tieWk = [
    e('乙', 'x', 60000, plays: 1),
    e('甲', 'x', 60000, plays: 1),
    e('丙', 'x', 60000, plays: 4),
  ];
  check('review.tie.playsFirst',
      topArtists(tieWk).map((g) => g.name).join(',') == '丙,乙,甲',
      topArtists(tieWk).map((g) => g.name).join(','));
  // 7 天窗口：端点包含、时钟回拨保留、days<=0 空
  final now7 = DateTime(2026, 12, 14, 12).millisecondsSinceEpoch;
  final windowed = entriesWithin([
    e('甲', 'a', 1000, last: now7),
    e('乙', 'b', 1000, last: now7 - 7 * 86400000),
    e('丙', 'c', 1000, last: now7 - 7 * 86400000 - 1),
    e('丁', 'd', 1000, last: now7 + 60000),
  ], nowMs: now7);
  check('review.window.endpoints',
      windowed.map((x) => x.artist).join(',') == '甲,乙,丁',
      windowed.map((x) => x.artist).join(','));
  check('review.window.daysZero', entriesWithin(reviewWk, days: 0, nowMs: now7).isEmpty);
  check('review.sum', sumListened(reviewWk) == 1050000, '${sumListened(reviewWk)}');
  check('review.sum.skipsZero', sumListened([e('甲', 'a', 0), e('乙', 'b', 2000)]) == 2000);

  stdout.writeln(_fail == 0 ? '\nALL DONE' : '\nFAILED $_fail');
  if (_fail != 0) exitCode = 1;
}