/// 播放统计服务：统计表内存态由 Rust 增量持有，UI 线程只做轻量 C ABI 更新；
/// 写盘由常驻后台 worker 合并并原子替换，不在 UI isolate 同步重写整张统计表。
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../services/rust_scalar.dart';
import '../services/tracking_worker.dart';
import 'play_stats.dart';

/// 写盘防抖：最后一次记账后这么多毫秒内没有新记账就落盘。
const int kStatsFlushDebounceMs = 1200;

/// 最长不落盘时间：连续播放时 `noteListened` 每秒都会重置防抖计时器，
/// 到期强制 flush；也是「听歌打卡」今日次数/时长能存下来的前提。
const int kStatsMaxFlushDelayMs = 6000;

class PlayStatsService extends ChangeNotifier {
  PlayStatsService._();

  static final PlayStatsService instance = PlayStatsService._();

  PlayStats _stats = <String, PlayStat>{};
  PlayDays _days = <String, PlayDay>{};
  bool _loaded = false;
  Timer? _flushTimer;
  bool _dirty = false;
  int _dirtyAtMs = 0;
  String? _dir;
  Future<void>? _inFlightFlush;

  bool get loaded => _loaded;
  String? get dir => _dir;
  PlayStats get stats => _stats;
  PlayDays get days => _days;

  void bindDir(String dir) {
    final next = dir.trim();
    if (next.isEmpty || next == _dir) return;
    _dir = next;
    if (_loaded) {
      _loaded = false;
      _stats = <String, PlayStat>{};
      _days = <String, PlayDay>{};
      try {
        RustTracking.statsReset();
      } catch (_) {}
    }
  }

  static ({PlayStats stats, PlayDays days}) _parseSnapshot(String raw) {
    final stats = <String, PlayStat>{};
    final days = <String, PlayDay>{};
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return (stats: stats, days: days);
      final rawStats = decoded['stats'];
      if (rawStats is Map) {
        for (final e in rawStats.entries) {
          final m = e.value;
          if (m is! Map) continue;
          stats[e.key.toString()] = PlayStat(
            count: (m['c'] as num?)?.toInt() ?? 0,
            lastMs: (m['t'] as num?)?.toInt() ?? 0,
            listenedMs: (m['m'] as num?)?.toInt() ?? 0,
          );
        }
      }
      final rawDays = decoded['days'];
      if (rawDays is Map) {
        for (final e in rawDays.entries) {
          final m = e.value;
          if (m is! Map) continue;
          days[e.key.toString()] = PlayDay(
            plays: (m['p'] as num?)?.toInt() ?? 0,
            listenedMs: (m['m'] as num?)?.toInt() ?? 0,
          );
        }
      }
    } catch (_) {}
    return (stats: stats, days: days);
  }

  void _syncFromNative() {
    try {
      final parsed = _parseSnapshot(RustTracking.statsSnapshotJson());
      _stats = parsed.stats;
      _days = parsed.days;
    } catch (_) {}
  }

  Future<void> ensureLoaded() async {
    if (_loaded) return;
    final dir = _dir;
    if (dir == null) return;
    _loaded = true;
    try {
      final raw = await TrackingWorker.instance.loadStats(dir);
      if (_dir != dir) return;
      final parsed = _parseSnapshot(raw);
      _stats = parsed.stats;
      _days = parsed.days;
    } catch (_) {
      _stats = <String, PlayStat>{};
      _days = <String, PlayDay>{};
    }
    notifyListeners();
  }

  PlayStat statOf(String path) => _stats[statKey(path)] ?? const PlayStat();
  int countOf(String path) => statOf(path).count;
  int lastPlayedOf(String path) => statOf(path).lastMs;
  int listenedOf(String path) => statOf(path).listenedMs;

  static int _offsetMinutes(int ms) =>
      DateTime.fromMillisecondsSinceEpoch(ms).timeZoneOffset.inMinutes;

  /// 应用 Rust 返回的增量听歌时长结果（供高频进度上报共享一次 FFI 调用）。
  void applyNativeListened({
    required String path,
    required int newTrackMs,
    required int dayListenedMs,
    required String dayKey,
  }) {
    if (newTrackMs < 0) return;
    final key = statKey(path.trim());
    if (key.isEmpty) return;
    final cur = _stats[key] ?? const PlayStat();
    _stats = Map<String, PlayStat>.of(_stats)
      ..[key] = PlayStat(
          count: cur.count, lastMs: cur.lastMs, listenedMs: newTrackMs);
    if (dayKey.isNotEmpty) {
      final day = _days[dayKey] ?? const PlayDay();
      _days = Map<String, PlayDay>.of(_days)
        ..[dayKey] = PlayDay(plays: day.plays, listenedMs: dayListenedMs);
    }
    _dirty = true;
    _scheduleFlush();
  }

  /// 记一段「真正听了多久」。不 notifyListeners，避免每秒重建列表。
  void noteListened(String path, int deltaMs, {int? nowMs}) {
    final trimmed = path.trim();
    final key = statKey(trimmed);
    if (key.isEmpty || deltaMs <= 0) return;
    final now = nowMs ?? DateTime.now().millisecondsSinceEpoch;
    final List<Object> r;
    try {
      r = RustTracking.noteListened(trimmed, deltaMs, now, _offsetMinutes(now));
    } catch (_) {
      return;
    }
    final newTrack = r[0] as int;
    if (newTrack < 0) return;
    applyNativeListened(
      path: trimmed,
      newTrackMs: newTrack,
      dayListenedMs: r[1] as int,
      dayKey: r[2].toString(),
    );
  }

  /// 记一次播放。界面不需要 await，它只负责让列表排序跟着变。
  void markPlayed(String path, {int? nowMs}) {
    final trimmed = path.trim();
    final key = statKey(trimmed);
    if (key.isEmpty) return;
    final now = nowMs ?? DateTime.now().millisecondsSinceEpoch;
    final List<Object> r;
    try {
      r = RustTracking.markPlayed(trimmed, now, _offsetMinutes(now));
    } catch (_) {
      return;
    }
    final plays = r[0] as int;
    if (plays == 0) return;
    final lastMs = r[1] as int;
    final dayPlays = r[2] as int;
    final dayListened = r[3] as int;
    final pruned = r[4] as int;
    final dayKey = r[5].toString();
    final nextStats = Map<String, PlayStat>.of(_stats)
      ..[key] = PlayStat(count: plays, lastMs: lastMs, listenedMs: _stats[key]?.listenedMs ?? 0);
    _stats = nextStats;
    if (dayKey.isNotEmpty) {
      _days = Map<String, PlayDay>.of(_days)
        ..[dayKey] = PlayDay(plays: dayPlays, listenedMs: dayListened);
    }
    if (pruned != 0) _syncFromNative();
    _dirty = true;
    notifyListeners();
    _scheduleFlush();
  }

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

  Future<void> clear() async {
    if (_stats.isEmpty && _days.isEmpty) {
      _flushTimer?.cancel();
      _dirtyAtMs = 0;
      return;
    }
    try {
      RustTracking.statsClear();
    } catch (_) {}
    _stats = <String, PlayStat>{};
    _days = <String, PlayDay>{};
    _dirty = true;
    await flush();
    notifyListeners();
  }

  Future<int> pruneToScanned(Iterable<String> knownPaths, List<String> roots) async {
    await ensureLoaded();
    if (_dir == null || roots.isEmpty) return 0;
    final keys = <String>{for (final p in knownPaths) statKey(p)};
    final before = _stats.length;
    int removed = 0;
    try {
      removed = RustTracking.statsPruneScanned(keys, roots);
    } catch (_) {
      return 0;
    }
    if (removed <= 0) return 0;
    _syncFromNative();
    _dirty = true;
    await flush();
    notifyListeners();
    return before - _stats.length;
  }

  Future<int> forgetPaths(Iterable<String> paths) async {
    await ensureLoaded();
    final trimmed = <String>[
      for (final p in paths)
        if (statKey(p.trim()).isNotEmpty) p.trim(),
    ];
    if (trimmed.isEmpty) return 0;
    final before = _stats.length;
    int removed = 0;
    try {
      removed = RustTracking.statsForget(trimmed);
    } catch (_) {
      return 0;
    }
    if (removed <= 0) return 0;
    final keys = {for (final p in trimmed) statKey(p)};
    _stats = Map<String, PlayStat>.of(_stats)..removeWhere((k, _) => keys.contains(k));
    _dirty = true;
    await flush();
    notifyListeners();
    return before - _stats.length;
  }

  /// 立刻提交后台落盘；UI 线程不等待磁盘操作。
  Future<void> flush() async {
    _flushTimer?.cancel();
    final dir = _dir;
    if (!_dirty) {
      _dirtyAtMs = 0;
      return;
    }
    if (dir == null || !_loaded) return;
    final existing = _inFlightFlush;
    if (existing != null) {
      await existing;
      if (!_dirty) return;
    }
    final future = () async {
      _dirty = false;
      _dirtyAtMs = 0;
      try {
        final ok = await TrackingWorker.instance.flushStats(dir);
        if (!ok) {
          _dirty = true;
          _dirtyAtMs = DateTime.now().millisecondsSinceEpoch;
        }
      } catch (_) {
        _dirty = true;
        if (_dirtyAtMs == 0) {
          _dirtyAtMs = DateTime.now().millisecondsSinceEpoch;
        }
      }
    }();
    _inFlightFlush = future;
    try {
      await future;
    } finally {
      if (identical(_inFlightFlush, future)) _inFlightFlush = null;
    }
  }
}
