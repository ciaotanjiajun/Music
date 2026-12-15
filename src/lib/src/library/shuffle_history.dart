/// 随机播放的历史（S1.12）：**纯 Dart**，只回答「上一首是哪一首」。
///
/// 为什么需要它：随机模式下 `previous()` 以前直接调 `_shuffleOther()`——
/// 也就是「上一首 = 再随便抽一首」。用户听到的是「往回退」，实际是「又跳了一次」，
/// 想回头找刚才那首歌永远找不到。所有正经播放器（foobar / SPlayer / Spotify）
/// 的随机都有历史栈，往回是**真的往回**。
///
/// 语义按「浏览器前进后退」建模：
/// - [record]：开始播放一首 → 追加到游标之后；游标不在末尾时先截断 redo 分支；
/// - [back]：退回上一首并移动游标；到头返回 null（调用方自己决定退化行为）；
/// - [forward]：把刚退回的那首再放回去；没有 redo 分支返回 null。
///
/// 只存**下标**，不存歌曲：队列结构一变（删除/重排/清空）下标就失效，
/// 调用方应 [reset]（保留当前曲）或 [clear]。这是刻意的——宁可从零开始，
/// 也不要拿着错位的下标去播一首不相干的歌。
library;

class PlayHistory {
  PlayHistory({this.maxDepth = 64}) : assert(maxDepth > 1);

  /// 最多记住多少首（超出从头丢）。
  final int maxDepth;

  final List<int> _entries = <int>[];
  int _cursor = -1;

  /// 已记录的首数（含被 back 跳过、仍可通过 forward 回去的）。
  int get depth => _entries.length;

  /// 游标位置：-1 表示还没有任何记录。
  int get cursor => _cursor;

  /// 能不能往回。
  bool get canBack => _cursor > 0;

  /// 能不能往前（redo 分支存在）。
  bool get canForward => _cursor >= 0 && _cursor < _entries.length - 1;

  /// 只读快照，自检用。
  List<int> get entries => List.unmodifiable(_entries);

  /// 游标上那首的下标；没有记录返回 null。
  int? get current =>
      _cursor >= 0 && _cursor < _entries.length ? _entries[_cursor] : null;

  /// redo 分支上的下一首（**只看不动**）：预载要知道「真下一首」是谁，
  /// 但它不播放，所以不能调 [forward] 把游标挪走。
  int? get forwardEntry => canForward ? _entries[_cursor + 1] : null;

  /// 记录「开始播放 [index]」。
  ///
  /// 同一首重复调用（切歌流程里 playAt 与自动接续都会走到）不会重复入栈；
  /// 游标停在中间时（用户先 back 过），新的播放会**截断 redo 分支**——
  /// 与浏览器输入新地址后「前进」失效是同一个道理。
  void record(int index) {
    if (index < 0) return;
    if (_cursor >= 0 && _cursor < _entries.length && _entries[_cursor] == index) {
      return;
    }
    if (_cursor >= 0 && _cursor < _entries.length - 1) {
      _entries.removeRange(_cursor + 1, _entries.length);
    }
    _entries.add(index);
    while (_entries.length > maxDepth) {
      _entries.removeAt(0);
    }
    _cursor = _entries.length - 1;
  }

  /// 退回上一首，返回它的下标；已在最前（或没有记录）返回 null。
  int? back() {
    if (!canBack) return null;
    _cursor--;
    return _entries[_cursor];
  }

  /// 前进到刚才用 [back] 跳过的那首；没有 redo 分支返回 null。
  int? forward() {
    if (!canForward) return null;
    _cursor++;
    return _entries[_cursor];
  }

  /// 清空历史；给了 [seed] 就以它作为唯一的起点。
  void reset([int? seed]) {
    _entries.clear();
    _cursor = -1;
    if (seed != null && seed >= 0) record(seed);
  }

  void clear() => reset();
}
