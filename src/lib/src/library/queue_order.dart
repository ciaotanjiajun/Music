/// 播放队列的下标算术（S1.11）：**纯 Dart**，只回答「重排/移除之后，
/// 『正在播放的那一首』跑到第几位了」。
///
/// 为什么单拎出来：这段算术一旦算错，表现是「删掉一首之后界面高亮错了歌，
/// 但播放还在继续」——最难查的一类缺陷，因为声音是对的、只是位置标错。
/// 提成纯函数后才能拿边界（删当前/删前面/删最后一首/拖到首尾/拖到自己身上）
/// 一条条摆出来验。
///
/// 约定：`index` 是当前曲目在队列里的下标，队列为空时用 -1。
/// 重排的 `to` 一律按**已移除后的插入位**给（见 [indexAfterMove]）。
library;

/// 把 [from] 挪到 [to] 之后，当前曲目（[current]）的新下标。
///
/// [to] 的口径与 Flutter `ReorderableListView.onReorder` 的 `newIndex`
/// **不一致**：那边给的 `newIndex` 是「移除前」的插入位，调用方要先
/// `if (oldIndex < newIndex) newIndex -= 1`。这里只接受**调整后**的值，
/// 免得两套口径在函数里再纠缠一次。
int indexAfterMove(int current, int from, int to) {
  if (current < 0 || from < 0 || to < 0) return current;
  if (from == to) return current;
  if (current == from) return to;
  // 先「抽出」：[from] 之后的元素整体左移一位。
  var c = current > from ? current - 1 : current;
  // 再「插入」：[to] 及其之后的元素整体右移一位。
  if (c >= to) c += 1;
  return c;
}

/// 从队列里删掉 [at] 之后，当前曲目（[current]）的新下标。
///
/// 语义：删的是当前曲 → 下标**原地不动**，那个位置现在站着下一首
/// （调用方据此决定「要不要重新起播」）；删的是当前曲且它是最后一首 →
/// 落到新的末位。删完队列为空返回 -1。
int indexAfterRemove(int current, int at, int lengthBefore) {
  if (lengthBefore <= 0) return -1;
  if (at < 0 || at >= lengthBefore) return current;
  final after = lengthBefore - 1;
  if (after <= 0) return -1;
  var c = current;
  if (current < 0) return 0;
  if (at < current) {
    c--;
  } else if (at == current) {
    // 原地接住下一首；如果删的是最后一首，只能落到新的末位。
    // 下面的夹紧会把它压到 after-1。
  }
  if (c > after - 1) c = after - 1;
  if (c < 0) c = 0;
  return c;
}

/// 把一次协调好的 (队列, 下标) 当成值来传，便于自检里断言。
class QueueView<T> {
  const QueueView(this.items, this.index);

  final List<T> items;
  final int index;

  @override
  String toString() => 'QueueView(index=$index, items=$items)';
}

/// 纯值版本的重排：不改入参，返回新列表。
QueueView<T> moveQueueView<T>(List<T> items, int current, int from, int to) {
  if (items.isEmpty) return QueueView(const [], -1);
  if (from < 0 || from >= items.length) return QueueView(items, current);
  if (to < 0 || to >= items.length) return QueueView(items, current);
  final out = List<T>.of(items);
  final moved = out.removeAt(from);
  out.insert(to, moved);
  return QueueView(out, indexAfterMove(current, from, to));
}

/// 纯值版本的移除：不改入参，返回新列表。
QueueView<T> removeQueueView<T>(List<T> items, int current, int at) {
  if (items.isEmpty) return QueueView(const [], -1);
  if (at < 0 || at >= items.length) return QueueView(items, current);
  final out = List<T>.of(items)..removeAt(at);
  return QueueView(out, indexAfterRemove(current, at, items.length));
}

/// 「下一首播放」：把 [picks] 挪到当前曲目之后，其余顺序不变。
///
/// 语义（与主流播放器一致）：
/// - 已经在队列里的歌是**移动**而不是复制，队列里不会出现两份；
/// - 多选时按 [picks] 给的顺序依次排在当前曲后面；
/// - [picks] 里包含当前正在播的那首时，跳过它（不能把正在播的挪到它自己后面）；
/// - 队列为空时，[picks] 直接成为队列，下标 0（调用方据此开始播放）。
///
/// [same] 由调用方给：在线曲看 id、本地曲还要看路径，纯函数不猜相等口径。
QueueView<T> movePicksNextView<T>(
  List<T> items,
  int current,
  List<T> picks,
  bool Function(T a, T b) same,
) {
  if (picks.isEmpty) return QueueView(items, current);
  if (items.isEmpty) {
    final seed = <T>[];
    for (final p in picks) {
      if (!seed.any((e) => same(e, p))) seed.add(p);
    }
    return QueueView(seed, seed.isEmpty ? -1 : 0);
  }
  if (current < 0 || current >= items.length) return QueueView(items, current);

  // 去重后的目标（保持给定顺序）。
  final wanted = <T>[];
  for (final p in picks) {
    if (!wanted.any((e) => same(e, p))) wanted.add(p);
  }
  final currentItem = items[current];
  final movable = <T>[
    for (final p in wanted)
      if (!same(p, currentItem)) p,
  ];
  if (movable.isEmpty) return QueueView(items, current);

  final out = List<T>.of(items);
  // 逐个抽出（用 same 找位置，下标每次重算，避免依赖旧下标）。
  for (final p in movable) {
    final at = out.indexWhere((e) => same(e, p));
    if (at >= 0) out.removeAt(at);
  }
  // 抽出后当前曲的位置。
  var cur = out.indexWhere((e) => same(e, currentItem));
  if (cur < 0) cur = 0; // 理论上不会发生：当前曲不在 movable 里
  final insertAt = (cur + 1).clamp(0, out.length);
  out.insertAll(insertAt, movable);
  return QueueView(out, cur);
}
