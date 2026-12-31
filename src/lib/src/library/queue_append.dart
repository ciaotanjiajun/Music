/// 播放队列的「添加到队列末尾」规则（续87）：**纯 Dart**。
///
/// 与 `movePicksNextView`（下一首播放）的区别：这里不打断正在播的，也不移动
/// 已在队列里的曲目，只把队列里还没有的曲目按给定顺序追加到末尾；重复项跳过。
/// 队列为空时，结果下标给 0（调用方据此从第一首开始播放）。
library;

import '../services/business_core.dart';

/// 一次「添加到队列末尾」的结果：新队列 + 当前下标 + 新增 / 跳过数量。
class QueueAppendView<T> {
  const QueueAppendView(
    this.items,
    this.index, {
    required this.added,
    required this.skipped,
  });

  final List<T> items;
  final int index;

  /// 实际追加到队尾的曲目数。
  final int added;

  /// 被跳过的曲目数：已在队列里的 + [picks] 内部重复的。
  final int skipped;

  bool get changed => added > 0;

  @override
  String toString() =>
      'QueueAppendView(index=$index, added=$added, skipped=$skipped, items=$items)';
}

/// 把 [picks] 追加到 [items] 末尾；已有 / 重复的曲目跳过。
///
/// - 不改入参；没有新增时原样返回 [items] 引用（便于调用方走 no-op 分支）；
/// - [same] 决定「是不是同一首」，纯函数不猜本地 / 在线身份口径；
/// - [items] 非空时 [index] 保持不变；[items] 为空时去重后的第一首下标为 0，
///   没有可加的曲目则 -1；
/// - [skipped] 包含已在队列里的 + [picks] 内部重复的。
QueueAppendView<T> appendQueueView<T>(
  List<T> items,
  int current,
  List<T> picks,
  bool Function(T a, T b) same,
) {
  if (picks.isEmpty) {
    return QueueAppendView(
      items,
      items.isEmpty ? -1 : current,
      added: 0,
      skipped: 0,
    );
  }
  final out = List<T>.of(items);
  var added = 0;
  var skipped = 0;
  for (final p in picks) {
    if (out.any((e) => same(e, p))) {
      skipped++;
      continue;
    }
    out.add(p);
    added++;
  }
  if (added == 0) {
    return QueueAppendView(
      items,
      items.isEmpty ? -1 : current,
      added: 0,
      skipped: skipped,
    );
  }
  return QueueAppendView(
    out,
    items.isEmpty ? 0 : current,
    added: added,
    skipped: skipped,
  );
}

/// 添加队列后的提示文案（纯字符串，便于自检；界面不各自拼一套）。
String queueAppendNotice({
  required int added,
  int skipped = 0,
  bool started = false,
}) {
  final env = BusinessCore.instance.command('playback', 'queueAppendNotice', {
    'added': added,
    'skipped': skipped,
    'started': started,
  });
  if (env['ok'] != true) {
    throw StateError('playback.queueAppendNotice 失败：${env['error']}');
  }
  return (env['result'] as Map)['text'] as String;
}