/// 「清除已播」的纯规则（续89）：**纯 Dart**，不 import Flutter。
///
/// 播放队列前面已经播过的曲目越积越多时，一键把当前曲之前的都剪掉，
/// 只留「当前正在播 + 后面待播」；当前曲下标随之变成 0。
/// 剪枝不能误伤当前曲或后续顺序，所以单独提出来逐条验。
library;

/// 剪掉已播前缀后的结果：`items` 是新列表，`index` 是新的当前下标。
class QueueTrimView<T> {
  const QueueTrimView({
    required this.items,
    required this.index,
    required this.removed,
    required this.changed,
  });

  final List<T> items;
  final int index;

  /// 被剪掉的已播曲目数量（下标 0 .. current-1）。
  final int removed;
  final bool changed;

  @override
  String toString() =>
      'QueueTrimView(index=$index, removed=$removed, items=$items)';
}

/// 把 [current] 之前已经播过的曲目剪掉，保留 [current] 及之后。
///
/// - 队列为空 / 没有有效当前曲（`current <= 0` 或越界）：不修改，原样返回
///   `items` 引用、原 `index`、`removed = 0`、`changed = false`；
/// - `current > 0` 且有效：返回从 `current` 开始的新列表，`index = 0`，
///   `removed = current`、`changed = true`。绝不修改入参。
QueueTrimView<T> trimPlayedQueueView<T>(List<T> items, int current) {
  if (items.isEmpty || current <= 0 || current >= items.length) {
    return QueueTrimView<T>(
      items: items,
      index: current,
      removed: 0,
      changed: false,
    );
  }
  return QueueTrimView<T>(
    items: List<T>.of(items.sublist(current)),
    index: 0,
    removed: current,
    changed: true,
  );
}

String queueTrimmedNotice(int removed) {
  final n = removed < 0 ? 0 : removed;
  return '已清除 $n 首已播曲目';
}
