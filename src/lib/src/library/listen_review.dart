/// 「本周回顾」的聚合规则（S1.7 第四批）：**纯 Dart**，只做分组和排序。
///
/// 为什么不在页面里 `fold`：分组口径（同一首歌多艺术家怎么算、空专辑算不算、
/// 并列怎么排）是会被反复问的规则，写成纯函数才能拿假数据把边界跑干净——
/// 页面里那点 `Map` 拼装是改一次错一次的地方。
///
/// 口径：
/// - 时间一律用 `listenedMs`（续25 才开始记），**没有时长的老记录不参与排名**，
///   否则「听了 3 次但一秒没记」的歌会把真正在听的挤下去；
/// - 多艺术家按**整串**归组（`林火/雾岛` 是一组），不做拆分：拆开就得决定
///   「合作曲的时长算给谁」，那是猜；
/// - 空艺术家 / 空专辑**跳过**（宁可不显示，也不要出现一栏「未知」）；
/// - 排序：时长降序 → 次数降序 → 名字升序（保证同数据每次刷新顺序一致）。
library;

/// 参与聚合的一条记录（由页面从「统计 ∩ 曲库」拼出来）。
class ListenEntry {
  const ListenEntry({
    required this.path,
    required this.artist,
    required this.album,
    required this.listenedMs,
    required this.plays,
    required this.lastMs,
  });

  final String path;
  final String artist;
  final String album;
  final int listenedMs;
  final int plays;
  final int lastMs;
}

/// 聚合结果的一行。
class ListenGroup {
  const ListenGroup({
    required this.name,
    required this.listenedMs,
    required this.plays,
    required this.trackCount,
  });

  final String name;
  final int listenedMs;

  /// 组内次数合计。
  final int plays;

  /// 组内曲目数（去重后的条目个数）。
  final int trackCount;

  bool get isEmpty => listenedMs <= 0 && plays <= 0;
}

/// 按 [field] 分组并取前 [limit] 名。`field` 返回空串的条目直接跳过。
///
/// [minListenedMs] 是**组级**门槛（默认 0）：先把同一组的时长加起来，再决定这组
/// 要不要出现。不能按单曲过滤——一首 30 秒的短曲也是真在听，按条过滤会把
/// 它从「林火 7 分钟」里悄悄扣掉，用户对不上账。
List<ListenGroup> topGroups(
  Iterable<ListenEntry> entries, {
  required String Function(ListenEntry e) field,
  int limit = 3,
  int minListenedMs = 0,
}) {
  if (limit <= 0) return const [];
  final time = <String, int>{};
  final plays = <String, int>{};
  final tracks = <String, int>{};
  for (final e in entries) {
    final name = field(e).trim();
    if (name.isEmpty) continue;
    if (e.listenedMs <= 0) continue;
    time[name] = (time[name] ?? 0) + e.listenedMs;
    plays[name] = (plays[name] ?? 0) + e.plays;
    tracks[name] = (tracks[name] ?? 0) + 1;
  }
  final names = time.keys.where((n) => time[n]! >= minListenedMs).toList()
    ..sort((a, b) {
      final byTime = time[b]!.compareTo(time[a]!);
      if (byTime != 0) return byTime;
      final byPlays = (plays[b] ?? 0).compareTo(plays[a] ?? 0);
      if (byPlays != 0) return byPlays;
      return a.toLowerCase().compareTo(b.toLowerCase());
    });
  final take = names.length > limit ? names.sublist(0, limit) : names;
  return [
    for (final n in take)
      ListenGroup(
        name: n,
        listenedMs: time[n]!,
        plays: plays[n] ?? 0,
        trackCount: tracks[n] ?? 0,
      ),
  ];
}

/// 艺术家榜。
List<ListenGroup> topArtists(
  Iterable<ListenEntry> entries, {
  int limit = 3,
  int minListenedMs = 0,
}) =>
    topGroups(entries, field: (e) => e.artist, limit: limit, minListenedMs: minListenedMs);

/// 专辑榜。
List<ListenGroup> topAlbums(
  Iterable<ListenEntry> entries, {
  int limit = 3,
  int minListenedMs = 0,
}) =>
    topGroups(entries, field: (e) => e.album, limit: limit, minListenedMs: minListenedMs);

/// 只保留 [days] 天内听过的条目（与 `recentWithin` 同口径：`lastMs >= since`，
/// 端点包含、时钟回拨保留）。`nowMs = 0` 用当前时间。
List<ListenEntry> entriesWithin(
  Iterable<ListenEntry> entries, {
  int days = 7,
  int nowMs = 0,
}) {
  if (days <= 0) return const [];
  final now = nowMs > 0 ? nowMs : DateTime.now().millisecondsSinceEpoch;
  final since = now - days * 86400000;
  return [for (final e in entries) if (e.lastMs >= since) e];
}

/// 合计收听毫秒（回顾页头「本周共听 X」）。
int sumListened(Iterable<ListenEntry> entries) {
  var n = 0;
  for (final e in entries) {
    if (e.listenedMs > 0) n += e.listenedMs;
  }
  return n;
}
