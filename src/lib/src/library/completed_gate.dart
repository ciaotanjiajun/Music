/// 「曲末完成事件」该不该当真 —— 纯规则，不 import Flutter。
///
/// 背景（2026-12-14 取证）：连续快速切歌时，**上一首**的 `completed` 事件会穿透到
/// 当前的 `_onCompleted`，把刚点开的那首歌又跳走一格。原因是 `completed` 只是播放器
/// 对象上的一个事件，不带「哪个媒体」的标识；而 `setUrl` 是异步的，旧媒体的事件
/// 完全可能在换歌之后才到。
///
/// 第一版用「位置必须停在末尾」当必要条件，2026-12-15 实测被推翻：本机 media_kit
/// 后端在 eof 时把 position 归 0（日志 `completed ... pos=0 dur=30000`），于是真播完
/// 也被判成旧事件——多曲队列会卡在曲末不切歌。现在改成两条**否决**式判据：
///
/// 1. 起播后不足 [kCompletedMinElapsed] 就报完成 → 旧事件（真人点到曲末也快不过这）；
/// 2. 位置明确落在曲子中段（`0 < pos < dur - slack`）→ 旧事件；
///
/// 位置为 0 或落在末尾都放行：前者是本机后端的正常 eof 形态，后者是原生后端的形态。
library;

/// 对 `completed` 事件的处置结论。
enum CompletedVerdict {
  /// 真·播完，交给上层切歌。
  accept,

  /// 正在装载新媒体（`setUrl` ~ `play` 之间）：此时任何完成事件都不可信。
  loading,

  /// 无缝换手进行中：换手自己会处理切歌，别重复处理。
  handoffBusy,

  /// 起播后太短：旧媒体残留的完成事件。
  tooEarly,

  /// 位置明确落在中段：旧媒体残留的完成事件。
  notAtEnd,
}

extension CompletedVerdictX on CompletedVerdict {
  bool get accepts => this == CompletedVerdict.accept;
}

/// 末尾容差：播放器报的位置和时长常有几十毫秒到几百毫秒的偏差，
/// 500–600 ms 是实测能覆盖本机 mpv 后端的量级。
const Duration kCompletedSlack = Duration(milliseconds: 600);

/// 起播到这个完成事件至少该过去多久。本机旧事件是毫秒级到达；真人「拖到末尾」
/// 再快也要几百毫秒。400 ms 足够区分，又不会误伤 4 秒短曲的快速跳尾。
const Duration kCompletedMinElapsed = Duration(milliseconds: 400);

/// 判定一条 `completed` 事件是否可信。
///
/// - [loading]：控制器正在给播放器装新 URL；
/// - [handoffBusy]：无缝接续正在换手；
/// - [elapsed]：从「发出 play」到事件到达的时间；
/// - [position] / [duration]：事件到达那一刻播放器自报的状态；
/// - [slack] / [minElapsed]：可注入，便于自检压边界。
CompletedVerdict gateCompleted({
  required bool loading,
  required bool handoffBusy,
  required Duration elapsed,
  required Duration position,
  required Duration duration,
  Duration slack = kCompletedSlack,
  Duration minElapsed = kCompletedMinElapsed,
}) {
  if (loading) return CompletedVerdict.loading;
  if (handoffBusy) return CompletedVerdict.handoffBusy;
  if (elapsed < minElapsed) return CompletedVerdict.tooEarly;

  final pos = position.inMilliseconds;
  final dur = duration.inMilliseconds;

  // 只有在「时长已知、位置已前进、且明显没到末尾」时才否决。
  // pos == 0 不能否决：本机后端 eof 就报 0（见文件头）。
  if (dur > 0 && pos > 0 && pos < dur - slack.inMilliseconds) {
    return CompletedVerdict.notAtEnd;
  }
  return CompletedVerdict.accept;
}