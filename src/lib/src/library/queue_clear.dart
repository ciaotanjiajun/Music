/// 「清空播放队列」的撤销规则（续88）：**纯 Dart**，不 import Flutter。
///
/// 清空是不可逆的破坏动作（队列顺序、当前曲下标都会丢），所以清空前先拍一张
/// 不可变快照；用户点「撤销」时只有当队列仍然为空才允许恢复——如果这段时间
/// 用户已经往队列里加了新歌，绝不能拿旧快照把新队列盖掉。
library;

/// 清空前的队列快照：曲目顺序与当时正在播的下标。
///
/// [items] 是独立拷贝且不可修改，之后对原队列的增删不会影响快照。
class QueueClearSnapshot<T> {
  const QueueClearSnapshot({required this.items, required this.index});

  final List<T> items;
  final int index;

  @override
  String toString() => 'QueueClearSnapshot(index=$index, items=$items)';
}

/// 拍快照；队列为空返回 null（没有任何东西可撤销）。
QueueClearSnapshot<T>? captureQueueClear<T>(List<T> items, int index) {
  if (items.isEmpty) return null;
  final safe = index < 0
      ? 0
      : (index >= items.length ? items.length - 1 : index);
  return QueueClearSnapshot(
    items: List<T>.unmodifiable(items),
    index: safe,
  );
}

/// 恢复清空的结果：恢复成功给新列表与下标，被挡下则原样返回当前队列引用。
class QueueRestoreView<T> {
  const QueueRestoreView({
    required this.items,
    required this.index,
    required this.restored,
    required this.message,
  });

  final List<T> items;
  final int index;
  final bool restored;
  final String message;

  @override
  String toString() =>
      'QueueRestoreView(restored=$restored, index=$index, items=$items)';
}

/// 撤销清空：只有当前队列为空时，才把 [snapshot] 里的曲目按原顺序恢复。
///
/// - [snapshot] 为 null 或为空：不恢复，提示「没有可恢复的播放队列」；
/// - 当前队列非空：不覆盖新队列，原样返回 [currentItems] / [currentIndex]，
///   提示「队列已有内容，未撤销清空」；
/// - 当前队列为空：返回独立拷贝的新列表与快照下标（越界时夹紧），
///   提示「已恢复播放队列（N 首）」。绝不修改任何入参。
QueueRestoreView<T> restoreClearedQueueView<T>(
  QueueClearSnapshot<T>? snapshot,
  List<T> currentItems,
  int currentIndex,
) {
  if (snapshot == null || snapshot.items.isEmpty) {
    return QueueRestoreView<T>(
      items: currentItems,
      index: currentIndex,
      restored: false,
      message: noQueueToRestoreNotice,
    );
  }
  if (currentItems.isNotEmpty) {
    return QueueRestoreView<T>(
      items: currentItems,
      index: currentIndex,
      restored: false,
      message: queueRestoreBlockedNotice,
    );
  }
  final safe = snapshot.index < 0
      ? 0
      : (snapshot.index >= snapshot.items.length
          ? snapshot.items.length - 1
          : snapshot.index);
  return QueueRestoreView<T>(
    items: List<T>.of(snapshot.items),
    index: safe,
    restored: true,
    message: queueRestoredNotice(snapshot.items.length),
  );
}

const String noQueueToRestoreNotice = '没有可恢复的播放队列';
const String queueRestoreBlockedNotice = '队列已有内容，未撤销清空';

String queueClearedNotice(int count) {
  final n = count < 0 ? 0 : count;
  return '已清空播放队列 | $n 首';
}

String queueRestoredNotice(int count) {
  final n = count < 0 ? 0 : count;
  return '已恢复播放队列 | $n 首';
}