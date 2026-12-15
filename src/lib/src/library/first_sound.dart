/// 「命令发出」到「真的出声」的偏差测量 —— 纯规则，不 import Flutter。
///
/// 背景（2026-12-15 续39）：`play()` 的 Future 在原生后端要等曲末才 resolve，
/// 所以起播后的动作（淡入 / 媒体卡 / 界面刷新）已经改成「命令发出即执行」。
/// 但这留下一个新问题：**命令发出 ≠ 真的出声**，两者差多少只能量。
///
/// 做法：每次发 `play()` 记一个「待兑现」时间点；`playingStream` 第一次报
/// `true` 时兑现并给出差值。只兑现一次——同一首歌的暂停/恢复不该重复记首声。
library;

class FirstSoundProbe {
  /// 「命令已发出、等第一次 playing=true」的状态。
  bool _awaiting = false;

  /// 发出命令的时刻；[markIssued] 每次覆盖。
  DateTime? _issuedAt;

  /// 待兑现中（诊断/自检用）。
  bool get awaiting => _awaiting;

  /// 记录一次「刚发出 play 命令」。
  void markIssued(DateTime at) {
    _issuedAt = at;
    _awaiting = true;
  }

  /// 播放状态变化时调用。若这是「发出命令后的第一次 playing=true」，
  /// 返回命令到出声的间隔并清掉待兑现状态；其它情况返回 null。
  ///
  /// - `playing == false`（暂停/停止）不动待兑现状态：装载期间的短暂 false
  ///   不代表这次起播作废；
  /// - 时钟回拨导致负数时按 0 处理，不抛错。
  Duration? onPlaying(bool playing, DateTime now) {
    if (!playing || !_awaiting) return null;
    final at = _issuedAt;
    _awaiting = false;
    if (at == null) return null;
    final d = now.difference(at);
    return d.isNegative ? Duration.zero : d;
  }

  /// 放弃当前待兑现（清空队列 / 出错跳歌时用），避免把下一次播放算成这一次。
  void reset() {
    _awaiting = false;
    _issuedAt = null;
  }
}