/// 「下一首会是谁」——纯规则（S1.13），不 import Flutter，自检可直跑。
///
/// 为什么要单拎出来：播放页以前只说得出「正在放什么」，用户按「下一首」
/// 之前完全不知道会跳到哪。可这个答案跟播放模式强耦合——
/// 顺序模式是下一条、单曲循环还是它自己、随机模式在没按过「上一首」时
/// **根本就是未知的**（真的没有"下一首"这个概念，只有一个随机抽签）。
///
/// 所以这里的产物不是「一个下标」，而是**一个带语义的预告**：
/// 能确定才给下标，不能确定就老实说「随机」。UI 文案由调用点拼，
/// 因为名字来自曲目、语言属于界面的责任。
library;

import 'play_mode.dart';

enum NextKind {
  /// 没有下一首（空队列 / 只有一首且非单曲循环 / 队列播到头且是自动模式）。
  none,

  /// 确定的一首（顺序下一条、随机模式下 redo 分支里的那一首）。
  track,

  /// 单曲循环：下一首就是当前这首（点一下等于重播）。
  repeatCurrent,

  /// 顺序模式且已到末位，而且**是自动接续**（放完就停，不再绕回开头）。
  /// 手动按「下一首」不是这个语义——那会绕回第一首（见 [track]）。
  endOfQueue,

  /// 随机模式下还没抽签（没有 redo 分支）：下一个是谁真的不知道。
  unknown,
}

class NextPreview {
  const NextPreview(this.kind, [this.index = -1]);

  final NextKind kind;

  /// 目标下标；[NextKind.none] / [NextKind.unknown] / [NextKind.endOfQueue] 时为 -1。
  final int index;

  bool get hasIndex => index >= 0;

  bool get tappable =>
      kind == NextKind.track ||
      kind == NextKind.repeatCurrent ||
      kind == NextKind.unknown;

  @override
  String toString() => 'NextPreview($kind, $index)';
}

/// 算「下一首预告」。口径必须与 `PlayerController._nextIndex` 一致：
/// - 单曲循环 → [NextKind.repeatCurrent]（下标是当前曲）；
/// - 随机 → 有 redo 分支就有确定答案（[NextKind.track]），否则 [NextKind.unknown]；
/// - 顺序 → 下一条；末位时**自动接续**为 [NextKind.endOfQueue]，**手动切歌**绕回第 0 首。
///
/// [auto] 默认 true（当作「这首歌放完会自动去哪」）；播放页按「下一首」是手动，
/// 传 false 才能和按钮的真实行为对上。
NextPreview previewNext({
  required int index,
  required int queueLength,
  required PlayMode mode,
  int? redoIndex,
  bool auto = true,
}) {
  // 没有队列、没有当前曲：什么都不预告。
  if (queueLength <= 0 || index < 0 || index >= queueLength) {
    return const NextPreview(NextKind.none);
  }
  // 只有一首：单曲循环会重播；其余模式「下一首」按下去等于原地不动（next() 会早退）。
  if (queueLength == 1) {
    return mode == PlayMode.loopOne
        ? NextPreview(NextKind.repeatCurrent, index)
        : const NextPreview(NextKind.none);
  }
  switch (mode) {
    case PlayMode.loopOne:
      return NextPreview(NextKind.repeatCurrent, index);
    case PlayMode.shuffle:
      final r = redoIndex;
      if (r != null && r >= 0 && r < queueLength && r != index) {
        return NextPreview(NextKind.track, r);
      }
      return const NextPreview(NextKind.unknown);
    case PlayMode.sequence:
      final next = index + 1;
      if (next < queueLength) return NextPreview(NextKind.track, next);
      return auto
          ? const NextPreview(NextKind.endOfQueue)
          : const NextPreview(NextKind.track, 0);
  }
}
