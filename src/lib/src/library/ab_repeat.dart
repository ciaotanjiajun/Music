/// A-B 循环（片段复读）：起点/终点校验、回跳判定与展示文案（纯 Dart，可被自检直接 import）。
///
/// 口径：A 点为片段起点、B 点为终点；两点都在当前曲目时间轴内，且至少间隔
/// [kAbRepeatMinGapMs]（1 秒），避免 0 长度片段造成反复 seek 死循环。
library;

/// A、B 两点最小间隔（毫秒）。
const int kAbRepeatMinGapMs = 1000;

/// 回跳防抖窗口（毫秒）：seek 生效前位置流可能还会继续吐出 >= B 的旧位置。
const int kAbRepeatLoopGuardMs = 350;

/// 在 [posMs] 处设置 A 点，返回夹取后的 A 点毫秒；曲目不足 1 秒返回 null。
///
/// 位置靠近结尾时会夹到「结尾前 1 秒」，保证还留得出至少 1 秒的 B 点空间。
int? abStartAt(int posMs, int durationMs) {
  if (durationMs < kAbRepeatMinGapMs) return null;
  final p = posMs.clamp(0, durationMs).toInt();
  final maxA = durationMs - kAbRepeatMinGapMs;
  return p > maxA ? maxA : p;
}

/// 在 [posMs] 处设置 B 点；A 无效或与 A 间隔不足 1 秒返回 null。
int? abEndAt(int aMs, int posMs, int durationMs) {
  if (aMs < 0 || durationMs <= 0) return null;
  final p = posMs.clamp(0, durationMs).toInt();
  if (p - aMs < kAbRepeatMinGapMs) return null;
  return p;
}

/// 当前位置是否该从 B 回跳到 A。
///
/// [nowMs] / [lastLoopMs] 用同一个单调时钟（控制器里是 [Stopwatch]），
/// 两次回跳至少间隔 [kAbRepeatLoopGuardMs]，防止 seek 生效前位置流重复触发。
bool abLoopDue({
  required int? aMs,
  required int? bMs,
  required int posMs,
  required int nowMs,
  required int lastLoopMs,
  int guardMs = kAbRepeatLoopGuardMs,
}) {
  if (aMs == null || bMs == null) return false;
  if (posMs < bMs) return false;
  return nowMs - lastLoopMs >= guardMs;
}

/// 用户手动拖动进度条到片段外时是否应自动解除 A-B 循环。
///
/// 只设了 A（未成环）或没有 A 时不动；成环后落在 [A, B) 内保留，其余解除。
bool abShouldClearOnSeek(int? aMs, int? bMs, int posMs) {
  if (aMs == null || bMs == null) return false;
  return posMs < aMs || posMs >= bMs;
}

/// 毫秒转 `m:ss`（满 1 小时转 `h:mm:ss`；负数按 0）。
String formatAbTime(int ms) {
  final total = ms < 0 ? 0 : ms ~/ 1000;
  final h = total ~/ 3600;
  final m = (total % 3600) ~/ 60;
  final s = total % 60;
  final ss = s.toString().padLeft(2, '0');
  if (h > 0) return '$h:${m.toString().padLeft(2, '0')}:$ss';
  return '$m:$ss';
}

/// 片段状态文案：
/// - 未设置 → `未设置片段`
/// - 只设 A → `A 0:12 · 等待设置 B 点`
/// - 已设 A/B → `A 0:12 → B 0:25（13.0 秒）`
String abSummary(int? aMs, int? bMs) {
  if (aMs == null) return '未设置片段';
  if (bMs == null) return 'A ${formatAbTime(aMs)} | 等待设置 B 点';
  final sec = ((bMs - aMs) / 1000).toStringAsFixed(1);
  return 'A ${formatAbTime(aMs)} → B ${formatAbTime(bMs)} | $sec 秒';
}