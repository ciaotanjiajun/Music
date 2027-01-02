/// 播放位置热路径：单次轻量 C ABI 同时增量更新续播点与播放统计。
library;

import '../services/rust_scalar.dart';
import 'play_stats_service.dart';
import 'resume_service.dart';

class PlaybackTracking {
  PlaybackTracking._();

  static void note({
    required String path,
    required int posMs,
    required int durMs,
    required String title,
    required String artist,
    int? nowMs,
    required List<String> queuePaths,
    required int queueIndex,
    required int listenDeltaMs,
  }) {
    final trimmed = path.trim();
    if (trimmed.isEmpty) return;
    final now = nowMs ?? DateTime.now().millisecondsSinceEpoch;
    final offset = DateTime.fromMillisecondsSinceEpoch(now).timeZoneOffset.inMinutes;
    final List<Object> r;
    try {
      r = RustTracking.position(
        path: trimmed,
        posMs: posMs,
        durMs: durMs,
        title: title,
        artist: artist,
        nowMs: now,
        queuePaths: queuePaths,
        queueIndex: queueIndex,
        listenDeltaMs: listenDeltaMs,
        offsetMinutes: offset,
      );
    } catch (_) {
      return;
    }
    if (r.length < 7) return;
    final clampedPos = r[0] as int;
    final switched = (r[1] as int) != 0;
    final resumeValid = (r[2] as int) != 0;
    if (resumeValid) {
      ResumeService.instance.notePositionApplied(
        path: trimmed,
        clampedPosMs: clampedPos,
        durMs: durMs,
        title: title,
        artist: artist,
        savedAtMs: now,
        switched: switched,
        valid: true,
      );
    }
    final statsAccepted = (r[3] as int) != 0;
    if (statsAccepted) {
      PlayStatsService.instance.applyNativeListened(
        path: trimmed,
        newTrackMs: r[4] as int,
        dayListenedMs: r[5] as int,
        dayKey: r[6].toString(),
      );
    }
  }
}
