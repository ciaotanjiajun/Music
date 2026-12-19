/// 本地曲目播放统计（S1.7）：**纯 Dart**，只算出「谁听过、听了几次、最后什么时候」。
///
/// 为什么单独一个文件、单独一份 JSON：
/// - `index.json` 的定位是「这个文件是什么」（标签、时长、封面、歌词有无），
///   每首歌每次播放都去改它，等于每听一首就重写一份几 MB 的索引；
/// - 统计是**用户数据**、会变、坏了大不了从零开始，和索引的生命周期不一样。
///   分开之后 `index.json` 的字段语义也不用被「掺了播放状态」污染。
///
/// 键的归一跟 [LocalTrack.key] 完全一致：**路径小写**。这样 Windows 上大小写
/// 抖动不会记成两首歌；代价是 Linux 上同目录的 `A.mp3` 与 `a.mp3` 会合并成一条——
/// 这种文件在真实曲库里几乎不存在，而「同一首被记两次」是更常见的痛点。
library;

/// 一首曲目的累计数据。三个标量，够用且不需要迁移。
class PlayStat {
  const PlayStat({this.count = 0, this.lastMs = 0, this.listenedMs = 0});

  /// 累计播放次数（「开始播」就算一次，不按听完折算）。
  final int count;

  /// 最后一次播放的毫秒时间戳；0 表示从没播过。
  final int lastMs;

  /// 累计**真正听了多久**（毫秒）。拖进度条、暂停、跳走都不计入——
  /// 口径见 [addListenedMs]：只累加「播放位置自然前进」的那部分。
  final int listenedMs;

  bool get isEmpty => count <= 0 && lastMs <= 0;

  Map<String, Object?> toJson() => {
        'c': count,
        't': lastMs,
        // `m` 为 0 时不写：老版本读到未知键会忽略，新版读到缺键按 0，两边都安全。
        if (listenedMs > 0) 'm': listenedMs,
      };

  static PlayStat? fromJson(Object? raw) {
    if (raw is! Map) return null;
    int intOf(Object? v) {
      // 手改过的文件经常把数字写成字符串（`"c": "7"`），能解析就认；
      // 解析不出来才当 0。负数一律归零。
      final n = v is num ? v.toInt() : int.tryParse(v?.toString().trim() ?? '') ?? 0;
      return n < 0 ? 0 : n;
    }

    final c = intOf(raw['c']);
    final t = intOf(raw['t']);
    final m = intOf(raw['m']);
    if (c == 0 && t == 0) return null; // 空条目：没听过就干脆别占位
    return PlayStat(count: c, lastMs: t, listenedMs: m);
  }
}

/// 路径（小写）→ 统计。
typedef PlayStats = Map<String, PlayStat>;

/// 某一天的收听打卡（续69 · 听歌打卡）。
///
/// 口径与 [PlayStat] 同源：`plays` = 当天「开始播」的次数（`markPlayed` 记），
/// `listenedMs` = 当天真正听了多久（`noteListened` 按 [kListenDeltaGuardMs] 口径累加）。
/// 只看当天有没有 `plays > 0` 就算「这天打过卡」，聆听时长不参与打卡判定。
class PlayDay {
  const PlayDay({this.plays = 0, this.listenedMs = 0});

  final int plays;
  final int listenedMs;

  bool get isEmpty => plays <= 0 && listenedMs <= 0;

  Map<String, Object?> toJson() => {
        if (plays > 0) 'p': plays,
        if (listenedMs > 0) 'm': listenedMs,
      };

  static PlayDay? fromJson(Object? raw) {
    if (raw is! Map) return null;
    int intOf(Object? v) {
      final n = v is num ? v.toInt() : int.tryParse(v?.toString().trim() ?? '') ?? 0;
      return n < 0 ? 0 : n;
    }

    var p = intOf(raw['p']);
    var m = intOf(raw['m']);
    if (p > kMaxPlayCount) p = kMaxPlayCount;
    if (m > kMaxListenedMs) m = kMaxListenedMs;
    if (p == 0 && m == 0) return null;
    return PlayDay(plays: p, listenedMs: m);
  }
}

/// 本地日期键 `yyyy-MM-dd` → 当天打卡。
typedef PlayDays = Map<String, PlayDay>;

/// 每日打卡默认只留最近这么多天（约 13 个月），避免文件无限膨胀。
const int kDefaultKeepDays = 400;

const int kPlayStatsSchema = 2;

/// 单曲累计时长上限（2^40 ms ≈ 34 年）：防止被改坏的文件把界面撑爆。
const int kMaxListenedMs = 1 << 40;

/// 次数上限：防止有人把文件改成天文数字后 UI 溢出（2^30 次足够人类用）。
const int kMaxPlayCount = 1 << 30;

/// 统计文件默认只留最近 [kDefaultKeep] 条，避免无限膨胀。
const int kDefaultKeep = 5000;

/// 与 `LocalTrack.key` 同口径：小写。空串原样返回，由调用方忽略。
String statKey(String path) => path.toLowerCase();

/// 记一次播放。**返回新表，不改入参**——调用方可以随便做快照/回滚。
///
/// 两条防抖规则都是为了「用户的机器会做一些奇怪的事」：
/// 1. `nowMs` 比已记录的还小（系统时间被调回、跨时区、NTP 校正）时**保留较大的那个**，
///    否则「最近播放」的排序会突然乱掉；
/// 2. 次数封顶 [kMaxPlayCount]。
PlayStats bump(PlayStats stats, String path, int nowMs) {
  final key = statKey(path.trim());
  if (key.isEmpty) return stats;
  final cur = stats[key] ?? const PlayStat();
  final last = nowMs > cur.lastMs ? nowMs : cur.lastMs;
  final count = cur.count >= kMaxPlayCount ? kMaxPlayCount : cur.count + 1;
  final out = PlayStats.from(stats);
  out[key] = PlayStat(count: count, lastMs: last);
  return out;
}

/// 累计「真正听了多久」：把一段位置前进加到某首曲目上。返回新表，不改入参。
///
/// 口径（调用方负责算 delta，这里只管记账）：
/// - `deltaMs <= 0`（暂停、进度条往回拖、切歌重置）→ 原表返回；
/// - 单次 delta 超过 [kListenDeltaGuardMs]（默认 2.5 秒）视为**跳转**而不是播放，
///   整段丢弃——否则往下一拖，一首歌就白送几十秒；
/// - 累计封顶 [kMaxListenedMs]；
/// - **不动 `count` / `lastMs`**：听歌不是「又播了一次」，也不该刷新「最近播放」顺序。
PlayStats addListenedMs(PlayStats stats, String path, int deltaMs) {
  if (deltaMs <= 0) return stats;
  final key = statKey(path.trim());
  if (key.isEmpty) return stats;
  final cur = stats[key];
  if (cur == null) return stats; // 没播过就没有账本：先 markPlayed，再记时长
  final add = deltaMs > kListenDeltaGuardMs ? kListenDeltaGuardMs : deltaMs;
  var next = cur.listenedMs + add;
  if (next > kMaxListenedMs) next = kMaxListenedMs;
  if (next < 0) next = 0;
  final out = PlayStats.from(stats);
  out[key] = PlayStat(
    count: cur.count,
    lastMs: cur.lastMs,
    listenedMs: next,
  );
  return out;
}

/// 单次最多认多少「播放中前进」的毫秒。播放器每秒回报一次，正常 delta≈1000；
/// 超过这个数说明是拖进度条/系统休眠恢复，不能算听。
const int kListenDeltaGuardMs = 2500;

/// 某首的累计收听毫秒（没有记录返回 0）。
int listenedOf(PlayStats stats, String path) =>
    stats[statKey(path.trim())]?.listenedMs ?? 0;

/// 全部曲目的累计收听毫秒。
int totalListenedMs(PlayStats stats) {
  var n = 0;
  for (final s in stats.values) {
    n += s.listenedMs;
  }
  return n;
}

/// 收听时长的口语化文案（「共听 12 分钟」里的那半句）。
///
/// 分档与 [relativePlayedAt] 一样刻意粗：用户要的是量级，不是秒表。
/// 0/负数返回空串，调用方据此决定「这句要不要出现」。
String formatListenTime(int ms) {
  if (ms <= 0) return '';
  final sec = ms ~/ 1000;
  if (sec < 60) return '不到 1 分钟';
  final min = sec ~/ 60;
  if (min < 60) return '$min 分钟';
  final hour = min ~/ 60;
  final restMin = min % 60;
  if (hour < 24) {
    return restMin == 0 ? '$hour 小时' : '$hour 小时 $restMin 分';
  }
  final day = hour ~/ 24;
  final restHour = hour % 24;
  return restHour == 0 ? '$day 天' : '$day 天 $restHour 小时';
}

/// 「共听 X」整句。0 返回空串（调用方据此决定这句要不要出现）。
///
/// 单拎出来是因为中文排版：`共听 12 分钟` 要空格，`共听不到 1 分钟` 不要——
/// 让每个调用点自己拼，早晚有一处漏掉。
String formatListenSummary(int ms) {
  final t = formatListenTime(ms);
  if (t.isEmpty) return '';
  return t.startsWith('不到') ? '共听$t' : '共听 $t';
}

/// 最近听过的路径（新的在前）。同毫秒按路径排序——否则每次刷新顺序会跳。
List<String> recentPaths(PlayStats stats, {int limit = 200}) {
  final list = stats.entries
      .where((e) => e.value.lastMs > 0 && e.value.count > 0)
      .toList()
    ..sort((a, b) {
      final byTime = b.value.lastMs.compareTo(a.value.lastMs);
      return byTime != 0 ? byTime : a.key.compareTo(b.key);
    });
  final take = limit >= 0 && list.length > limit ? list.sublist(0, limit) : list;
  return [for (final e in take) e.key];
}

/// 剪掉曲库里已经不存在的条目（文件被删/移走后重扫时调用）。
///
/// [keys] 必须是**已小写**的路径。返回新表。
PlayStats retain(PlayStats stats, Set<String> keys) {
  final out = <String, PlayStat>{};
  for (final e in stats.entries) {
    if (keys.contains(e.key)) out[e.key] = e.value;
  }
  return out;
}

/// 只留最近 [keep] 条（按 `lastMs` 倒序截断），其余丢弃。返回新表。
PlayStats trim(PlayStats stats, {int keep = kDefaultKeep}) {
  if (stats.length <= keep) return stats;
  final ordered = recentPaths(stats, limit: -1);
  final out = <String, PlayStat>{};
  for (final k in ordered.take(keep)) {
    final s = stats[k];
    if (s != null) out[k] = s;
  }
  return out;
}

/// 只保留「最近 [days] 天内听过」的条目。返回新表（原表不动）。
///
/// 判据只有 `lastMs`：`lastMs >= nowMs - days * 86400000`。两侧都是含端点的，
/// 「正好 7 天前」算在范围内——用户对「近 7 天」的心理预期是包含第 7 天。
///
/// [nowMs] 传 0 表示「用当前时间」；自检里必须显式传，否则用例会随运行时刻漂。
///
/// 时钟回拨（`lastMs` 在未来）也保留：那是「用户刚听完把系统时间调回去了」，
/// 记录不该凭空消失——与 [bump] 的处理口径一致。
PlayStats recentWithin(PlayStats stats, {int days = 7, int nowMs = 0}) {
  if (days <= 0) return const <String, PlayStat>{};
  final now = nowMs > 0 ? nowMs : DateTime.now().millisecondsSinceEpoch;
  final since = now - days * 86400000;
  final out = <String, PlayStat>{};
  for (final e in stats.entries) {
    if (e.value.lastMs >= since) out[e.key] = e.value;
  }
  return out;
}

/// 累计播放次数（页面上一句「累计播放 N 次」）。
int totalPlays(PlayStats stats) {
  var n = 0;
  for (final s in stats.values) {
    n += s.count;
  }
  return n;
}

String _two(int v) => v.toString().padLeft(2, '0');

String _dayKeyOfDate(DateTime t) =>
    '${t.year.toString().padLeft(4, '0')}-${_two(t.month)}-${_two(t.day)}';

/// 毫秒时间戳 → **本地**日期键 `yyyy-MM-dd`；`ms <= 0` 返回空串。
String dayKeyOf(int ms) {
  if (ms <= 0) return '';
  return _dayKeyOfDate(DateTime.fromMillisecondsSinceEpoch(ms));
}

/// 解析 `yyyy-MM-dd`；非法（格式不对、2 月 30 日这种会被 DateTime 归一）返回 null。
DateTime? _parseDayKey(String key) {
  if (!RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(key)) return null;
  final t = DateTime.tryParse(key);
  if (t == null) return null;
  if (_dayKeyOfDate(t) != key) return null;
  return t;
}

/// 记一次「开始播」到当天。**返回新表，不改入参**。
PlayDays bumpDay(PlayDays days, int nowMs) {
  final key = dayKeyOf(nowMs);
  if (key.isEmpty) return days;
  final cur = days[key] ?? const PlayDay();
  final plays = cur.plays >= kMaxPlayCount ? kMaxPlayCount : cur.plays + 1;
  final out = PlayDays.from(days);
  out[key] = PlayDay(plays: plays, listenedMs: cur.listenedMs);
  return out;
}

/// 把一段「真正听了多久」记到当天。**返回新表，不改入参**。
///
/// delta 口径与 [addListenedMs] 完全一致：`<= 0` 返回原表（`identical` 可判），
/// 超过 [kListenDeltaGuardMs] 封顶为守卫值（拖进度条不能白送时长）。
PlayDays addDayListened(PlayDays days, int nowMs, int deltaMs) {
  if (deltaMs <= 0) return days;
  final key = dayKeyOf(nowMs);
  if (key.isEmpty) return days;
  final cur = days[key] ?? const PlayDay();
  final add = deltaMs > kListenDeltaGuardMs ? kListenDeltaGuardMs : deltaMs;
  var next = cur.listenedMs + add;
  if (next > kMaxListenedMs) next = kMaxListenedMs;
  final out = PlayDays.from(days);
  out[key] = PlayDay(plays: cur.plays, listenedMs: next);
  return out;
}

/// 合并两份每日打卡（同一天取「次数较大、时长较大」，与 [mergeStats] 同口径）。
PlayDays mergeDays(PlayDays a, PlayDays b) {
  if (b.isEmpty) return a;
  if (a.isEmpty) return b;
  final out = PlayDays.from(a);
  for (final e in b.entries) {
    final cur = out[e.key];
    if (cur == null) {
      out[e.key] = e.value;
      continue;
    }
    out[e.key] = PlayDay(
      plays: cur.plays >= e.value.plays ? cur.plays : e.value.plays,
      listenedMs: cur.listenedMs >= e.value.listenedMs
          ? cur.listenedMs
          : e.value.listenedMs,
    );
  }
  return out;
}

/// 只留最近 [keepDays] 天（相对 [today] 含端点）的打卡。返回新表；无可删时返回原表。
///
/// - [today] 传空用当前本地日期；非法日期按当前日期算；
/// - 非法日期键直接丢弃；未来日期（时钟回拨）保留，与 [recentWithin] 一致；
/// - `keepDays <= 0` 返回空表。
/// - 用日历减法（`DateTime(y, m, d - n)`）而不是 `subtract(Duration(days:))`，
///   跨夏令时也不会差一小时。
PlayDays pruneDays(PlayDays days,
    {String today = '', int keepDays = kDefaultKeepDays}) {
  if (days.isEmpty) return days;
  if (keepDays <= 0) return const <String, PlayDay>{};
  final t = today.isNotEmpty ? _parseDayKey(today) : null;
  final anchor = t ?? DateTime.now();
  final cutoff =
      DateTime(anchor.year, anchor.month, anchor.day - (keepDays - 1));
  final out = <String, PlayDay>{};
  var changed = false;
  for (final e in days.entries) {
    final d = _parseDayKey(e.key);
    if (d == null || d.isBefore(cutoff)) {
      changed = true;
      continue;
    }
    out[e.key] = e.value;
  }
  return changed ? out : days;
}

/// 连续打卡天数：从今天往回数「plays > 0」的连续天数。
///
/// 今天还没听不算断签——从昨天开始数（当天还没过完）；昨天也没听才是 0。
/// 只累计 `listenedMs` 但 `plays == 0` 的日子不算打过卡。
int streakDays(PlayDays days, {String today = ''}) {
  if (days.isEmpty) return 0;
  final t = today.isNotEmpty ? _parseDayKey(today) : null;
  final anchor = t ?? DateTime.now();
  var cursor = DateTime(anchor.year, anchor.month, anchor.day);
  bool punched(DateTime d) => (days[_dayKeyOfDate(d)]?.plays ?? 0) > 0;
  if (!punched(cursor)) {
    cursor = DateTime(cursor.year, cursor.month, cursor.day - 1);
    if (!punched(cursor)) return 0;
  }
  var n = 0;
  while (punched(cursor)) {
    n++;
    cursor = DateTime(cursor.year, cursor.month, cursor.day - 1);
  }
  return n;
}

/// 「听歌打卡」整行文案（最近页签顶部）。没有任何每日记录返回空串。
///
/// 例：`听歌打卡 · 今日已听 3 首 · 共听 12 分钟 · 已连续打卡 5 天`
/// 今天还没听：`听歌打卡 · 今日还没听 · 已连续打卡 5 天`（昨天也没听则不带打卡段）。
String checkInLine(PlayDays days, {String today = ''}) {
  if (days.isEmpty) return '';
  final t = today.isNotEmpty ? _parseDayKey(today) : null;
  final key = t != null
      ? today
      : dayKeyOf(DateTime.now().millisecondsSinceEpoch);
  final d = days[key];
  final parts = <String>['听歌打卡'];
  if (d == null || d.plays <= 0) {
    parts.add('今日还没听');
  } else {
    parts.add('今日已听 ${d.plays} 首');
    if (d.listenedMs > 0) parts.add(formatListenSummary(d.listenedMs));
  }
  final streak = streakDays(days, today: key);
  if (streak > 0) parts.add('已连续打卡 $streak 天');
  return parts.join(' | ');
}

String _normPath(String p) => p.replaceAll(r'\', '/').toLowerCase();

bool _underRoot(String key, List<String> roots) {
  final k = _normPath(key);
  for (final r in roots) {
    final root = _normPath(r.trim());
    if (root.isEmpty) continue;
    if (k == root) return true;
    if (k.startsWith(root.endsWith('/') ? root : '$root/')) return true;
  }
  return false;
}

/// 扫描后剪枝：**只**丢掉「在本次扫描范围内、但已经不在曲库里的」条目。
///
/// 不能一律按「不在曲库就删」——那样用户拔一次移动硬盘、或者临时把某个根
/// 从设置里去掉，几千首的播放次数就全没了，而且找不回来。
///
/// 所以判据是三条同时成立才删：
/// 1. 不在 [knownKeys] 里（本次扫描没扫到）；
/// 2. 路径落在 [roots] 之一底下（说明这次确实扫过那一片）；
/// 3. （`roots` 只应包含本次真实扫过的根，由调用方保证。）
///
/// 大小写与分隔符差异都归一后再比。返回新表。
PlayStats retainScanned(
  PlayStats stats,
  Set<String> knownKeys,
  List<String> roots,
) {
  final out = <String, PlayStat>{};
  for (final e in stats.entries) {
    if (knownKeys.contains(e.key) || !_underRoot(e.key, roots)) {
      out[e.key] = e.value;
    }
  }
  return out;
}

/// 合并两份统计（同一首取「次数较大、时间较大」）。
///
/// 时长也按「取较大」合并：两次 `ensureLoaded` 之间内存里已经累计的秒数
/// 可能比磁盘多，取大不会丢历史；代价是理论上会少算那几秒重叠——
/// 比「重复累加导致翻倍」安全得多。
///
/// 用途：统计文件还没读完就有人点了播放——内存里已经记了一笔，
/// 磁盘上还有历史，两边不能互相覆盖。
PlayStats mergeStats(PlayStats a, PlayStats b) {
  if (b.isEmpty) return a;
  if (a.isEmpty) return b;
  final out = PlayStats.from(a);
  for (final e in b.entries) {
    final cur = out[e.key];
    if (cur == null) {
      out[e.key] = e.value;
      continue;
    }
    out[e.key] = PlayStat(
      count: cur.count >= e.value.count ? cur.count : e.value.count,
      lastMs: cur.lastMs >= e.value.lastMs ? cur.lastMs : e.value.lastMs,
      listenedMs: cur.listenedMs >= e.value.listenedMs
          ? cur.listenedMs
          : e.value.listenedMs,
    );
  }
  return out;
}

/// 播放时间的口语化文案（`最近播放 今天 21:12`）。[nowMs] 传 0 表示用当前时间。
///
/// 分档刻意窄：用户看「最近播放」只想知道「是不是刚听的」，
/// 精确到秒没有意义，跨天之后按天粗化反而更好读。
String relativePlayedAt(int ms, {int nowMs = 0}) {
  if (ms <= 0) return '';
  final now = nowMs > 0 ? nowMs : DateTime.now().millisecondsSinceEpoch;
  final t = DateTime.fromMillisecondsSinceEpoch(ms);
  final n = DateTime.fromMillisecondsSinceEpoch(now);
  final diff = now - ms;

  String two(int v) => v.toString().padLeft(2, '0');
  String hm() => '${two(t.hour)}:${two(t.minute)}';

  if (diff < 0) return hm(); // 时钟回拨：不显示「-3 分钟前」
  if (diff < 60 * 1000) return '刚刚';
  if (diff < 60 * 60 * 1000) return '${diff ~/ 60000} 分钟前';

  final dayDiff = DateTime(n.year, n.month, n.day)
      .difference(DateTime(t.year, t.month, t.day))
      .inDays;
  if (dayDiff <= 0) return '今天 ${hm()}';
  if (dayDiff == 1) return '昨天 ${hm()}';
  if (dayDiff < 7) return '${dayDiff} 天前';
  return '${t.year}-${two(t.month)}-${two(t.day)}';
}

/// 解析 `play_stats.json`。任何脏数据都只丢那一条，不整体失败。
PlayStats statsFromJson(Object? raw) {
  final out = <String, PlayStat>{};
  if (raw is! Map) return out;
  final body = raw['stats'];
  if (body is! Map) return out;
  for (final e in body.entries) {
    final key = statKey(e.key.toString());
    if (key.isEmpty) continue;
    final s = PlayStat.fromJson(e.value);
    if (s == null || s.isEmpty) continue;
    out[key] = s;
  }
  return out;
}

/// 解析 `days` 段（`play_stats.json` 的 `days`）。缺省/脏数据 → 空表；
/// 日期键非法或单条脏只丢那条，不整体失败（与 [statsFromJson] 同口径）。
PlayDays daysFromJson(Object? raw) {
  final out = <String, PlayDay>{};
  if (raw is! Map) return out;
  final body = raw['days'];
  if (body is! Map) return out;
  for (final e in body.entries) {
    final key = e.key.toString();
    if (_parseDayKey(key) == null) continue;
    final d = PlayDay.fromJson(e.value);
    if (d == null || d.isEmpty) continue;
    out[key] = d;
  }
  return out;
}

Map<String, Object?> statsToJson(PlayStats stats, {PlayDays days = const {}}) => {
      'schema': kPlayStatsSchema,
      'stats': {
        for (final e in stats.entries) e.key: e.value.toJson(),
      },
      // `days` 为空不写：老版本读到未知键会忽略，但没必要多占一行。
      if (days.isNotEmpty)
        'days': {
          for (final e in days.entries) e.key: e.value.toJson(),
        },
    };