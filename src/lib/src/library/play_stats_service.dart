/// 播放统计服务（S1.7）：把 [play_stats.dart] 的纯函数接到运行期状态上。
///
/// 口径：
/// - 落盘位置由 [bindDir] 注入（曲库目录，`LibraryService.dir`）。**不 import
///   `library_service.dart`**：曲库那边需要「扫完顺手剪枝」，这里是单向依赖，
///   避免两个单例互相引用绕成一团。
/// - **写入合并**：连听十首也只写一次（1.2 s 静默后落盘），每首一次 IO 会让
///   机械盘上的播放起手明显发涩；
/// - 原子写：临时文件 → 改名，中途断电不会留下半截 JSON；
/// - 读坏了就当没听过（`statsFromJson` 逐条容错，不整体失败）。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'play_stats.dart';

/// 写盘防抖：最后一次记账后这么多毫秒内没有新记账就落盘。
const int kStatsFlushDebounceMs = 1200;

/// 最长不落盘时间（续69）：连续播放时 `noteListened` 每秒都会重置防抖计时器，
/// 旧实现没有上限——一整首歌听完也不会落盘（24 秒冒烟实测 `play_stats.json`
/// 纹丝不动）。到期强制 flush；也是「听歌打卡」今日次数/时长能存下来的前提。
const int kStatsMaxFlushDelayMs = 6000;

class PlayStatsService extends ChangeNotifier {
  PlayStatsService._();

  static final PlayStatsService instance = PlayStatsService._();

  PlayStats _stats = <String, PlayStat>{};
  PlayDays _days = <String, PlayDay>{};
  bool _loaded = false;
  Timer? _flushTimer;
  bool _dirty = false;
  /// 本轮脏数据第一次写入的时刻（毫秒）；0 表示当前没有待落盘数据。
  int _dirtyAtMs = 0;
  String? _dir;

  bool get loaded => _loaded;

  /// 数据目录（`<root>\library`）。由 [bindDir] 注入；未注入前不读不写。
  String? get dir => _dir;

  /// 只读快照：调用方不要原地改它（纯函数都返回新表）。
  PlayStats get stats => _stats;

  /// 每日打卡快照（`yyyy-MM-dd` → [PlayDay]）；只读，纯函数返回新表。
  PlayDays get days => _days;

  File? get file => _dir == null ? null : File(_join(_dir!, 'play_stats.json'));

  /// 绑定曲库目录。重复调用同一个值无副作用。
  void bindDir(String dir) {
    final next = dir.trim();
    if (next.isEmpty || next == _dir) return;
    _dir = next;
    // 换目录等于换了数据源：已加载的旧数据作废，等下一次 ensureLoaded 重读。
    if (_loaded) {
      _loaded = false;
      _stats = <String, PlayStat>{};
      _days = <String, PlayDay>{};
    }
  }

  Future<void> ensureLoaded() async {
    if (_loaded) return;
    final f = file;
    if (f == null) return; // 还没 bind：什么都不做，等绑上来再读
    _loaded = true;
    PlayStats disk = <String, PlayStat>{};
    PlayDays diskDays = <String, PlayDay>{};
    try {
      if (await f.exists()) {
        final raw = jsonDecode(await f.readAsString());
        disk = statsFromJson(raw);
        diskDays = daysFromJson(raw);
      }
    } catch (_) {
      disk = <String, PlayStat>{};
      diskDays = <String, PlayDay>{};
    }
    // 读盘期间可能已经记了一笔（markPlayed），取并集而不是覆盖。
    _stats = mergeStats(_stats, disk);
    _days = mergeDays(_days, diskDays);
    notifyListeners();
  }

  PlayStat statOf(String path) => _stats[statKey(path)] ?? const PlayStat();

  int countOf(String path) => statOf(path).count;

  int lastPlayedOf(String path) => statOf(path).lastMs;

  /// 某首累计听了多少毫秒（没有记录返回 0）。
  int listenedOf(String path) => statOf(path).listenedMs;

  /// 记一段「真正听了多久」（播放位置自然前进的那部分）。
  ///
  /// **不 notifyListeners**：播放器每秒都会调一次，每秒重建「最近」列表既贵又会让
  /// 列表里的相对时间闪。界面上那行「· 共听 X」由 30 秒的 `PeriodicRebuild`
  /// 和切歌等自然重建带出来，够用。
  void noteListened(String path, int deltaMs) {
    final key = statKey(path.trim());
    if (key.isEmpty || deltaMs <= 0) return;
    final next = addListenedMs(_stats, key, deltaMs);
    if (identical(next, _stats)) return; // 没播过 / 被守卫丢掉：不写盘
    _stats = next;
    // 续69：同一段聆听时长也记到当天打卡（同守卫、同封顶口径）。
    _days = addDayListened(
        _days, DateTime.now().millisecondsSinceEpoch, deltaMs);
    _dirty = true;
    _scheduleFlush();
  }

  /// 记一次播放。界面不需要 await——它只负责让列表排序跟着变。
  ///
  /// [nowMs] 只给自检用；生产走 `DateTime.now()`。
  void markPlayed(String path, {int? nowMs}) {
    final key = statKey(path.trim());
    if (key.isEmpty) return;
    final now = nowMs ?? DateTime.now().millisecondsSinceEpoch;
    _stats = bump(_stats, key, now);
    // 续69：当天打卡次数跟着 +1；超过保留天数就剪掉最老的。
    _days = pruneDays(bumpDay(_days, now));
    _dirty = true;
    // 曲库可能有几千首，统计表跟着长；超过上限就按最近截断。
    if (_stats.length > kDefaultKeep * 2) {
      _stats = trim(_stats);
    }
    // 续69：每次开始播都通知——最近页签的「听歌打卡 · 今日已听 N 首」要跟着变，
    // 不再只限「新歌第一次出现」才重建。
    notifyListeners();
    _scheduleFlush();
  }

  /// 防抖 + 最长等待（见 [kStatsMaxFlushDelayMs]）：连续记账时计时器按 1.2 s
  /// 防抖不断顺延，但最迟 6 s 一定落一次盘。
  void _scheduleFlush() {
    final now = DateTime.now().millisecondsSinceEpoch;
    if (_dirtyAtMs == 0) _dirtyAtMs = now;
    final waited = now - _dirtyAtMs;
    _flushTimer?.cancel();
    if (waited >= kStatsMaxFlushDelayMs) {
      unawaited(flush());
      return;
    }
    final remain = kStatsMaxFlushDelayMs - waited;
    final delay =
        remain < kStatsFlushDebounceMs ? remain : kStatsFlushDebounceMs;
    _flushTimer = Timer(Duration(milliseconds: delay), () {
      unawaited(flush());
    });
  }

  /// 清空全部播放记录（界面上要二次确认后再调）。
  Future<void> clear() async {
    if (_stats.isEmpty && _days.isEmpty) {
      _flushTimer?.cancel();
      _dirtyAtMs = 0;
      return;
    }
    _stats = <String, PlayStat>{};
    _days = <String, PlayDay>{};
    _dirty = true;
    await flush();
    notifyListeners();
  }
  /// 扫描后调用：把「这次扫过、但已经不在曲库」的条目剪掉。返回剪掉的条数。
  ///
  /// [roots] 必须是**本次真实扫过的根**——外置盘没插时那个根不该出现在里面，
  /// 否则整盘几百首的播放次数会被当成「文件已删除」清空（`retainScanned` 的判据）。
  Future<int> pruneToScanned(Iterable<String> knownPaths, List<String> roots) async {
    await ensureLoaded();
    if (_dir == null || roots.isEmpty) return 0;
    final keys = <String>{for (final p in knownPaths) statKey(p)};
    final before = _stats.length;
    final next = retainScanned(_stats, keys, roots);
    if (next.length == before) return 0;
    _stats = next;
    _dirty = true;
    await flush();
    notifyListeners();
    return before - next.length;
  }

  /// 删除本地文件后清掉对应播放记录，避免「最近」和统计里留下已不存在的曲目。
  Future<int> forgetPaths(Iterable<String> paths) async {
    await ensureLoaded();
    final keys = <String>{
      for (final p in paths)
        if (statKey(p.trim()).isNotEmpty) statKey(p.trim()),
    };
    if (keys.isEmpty) return 0;
    final before = _stats.length;
    final next = Map<String, PlayStat>.from(_stats)
      ..removeWhere((k, _) => keys.contains(k));
    if (next.length == before) return 0;
    _stats = next;
    _dirty = true;
    await flush();
    notifyListeners();
    return before - next.length;
  }

  /// 立刻落盘（退出前、或自检里手动调）。
  Future<void> flush() async {
    _flushTimer?.cancel();
    if (!_dirty) {
      _dirtyAtMs = 0;
      return;
    }
    final f = file;
    if (f == null || !_loaded) return; // 没读完就写 = 把历史覆盖成半份
    _dirty = false;
    _dirtyAtMs = 0;
    try {
      final d = Directory(_dir!);
      if (!await d.exists()) await d.create(recursive: true);
      final tmp = File(_join(_dir!, 'play_stats.json.tmp'));
      await tmp.writeAsString(jsonEncode(statsToJson(_stats, days: _days)),
          flush: true);
      if (await f.exists()) {
        try {
          await f.delete();
        } catch (_) {}
      }
      await tmp.rename(f.path);
    } catch (_) {
      // 写失败不该影响播放：统计是「有了更好」，不是「没有就不行」。
      _dirty = true;
      if (_dirtyAtMs == 0) _dirtyAtMs = DateTime.now().millisecondsSinceEpoch;
    }
  }

  String _join(String a, String b) {
    if (a.isEmpty) return b;
    final sep = Platform.pathSeparator;
    return a.endsWith(sep) ? '$a$b' : '$a$sep$b';
  }
}
