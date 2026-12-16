/// 本地曲库批量多选规则（续86，纯 Dart，无 Flutter 依赖）。
///
/// 只描述「选了哪些路径、当前是否在多选模式」以及选中集合与当前可见列表的
/// 交集/顺序；不碰界面、不碰播放器，也不把选择状态持久化——切换页签、搜索词
/// 或文件夹时就退出多选，避免「已选 20 首但屏幕上一首没勾」的错位感。
library;

import 'local_track.dart';

/// 单个路径的选择键：统一小写（与 [LocalTrack.key] 同口径，不分平台）。
String localSelectionKeyOf(String path) => path.toLowerCase();

/// 归一化一组路径为选择键（小写、丢空、保序去重，不修改入参）。
List<String> normalizeLocalSelectionKeys(Iterable<String> raw) {
  final out = <String>[];
  final seen = <String>{};
  for (final p in raw) {
    final k = localSelectionKeyOf(p);
    if (k.isEmpty) continue;
    if (seen.add(k)) out.add(k);
  }
  return out;
}

/// 不可变的本地曲库多选状态。
class LocalSelection {
  const LocalSelection({
    this.active = false,
    this.keys = const <String>{},
  });

  /// 退出多选的空闲状态。
  static const LocalSelection idle = LocalSelection();

  /// 是否处于多选模式（进入后即使暂时 0 首选中，也保留底部操作条）。
  final bool active;

  /// 选中的路径键（小写、去重；不可直接修改）。
  final Set<String> keys;

  /// 进入多选模式，不改变已有选择（用于「多选」入口）。
  LocalSelection enter() => active ? this : const LocalSelection(active: true);

  /// 退出多选模式并清空选择。
  LocalSelection exit() => idle;

  /// 清空选择但保留多选模式（底部「全选」仍可继续用）。
  LocalSelection clearSelected() =>
      active && keys.isEmpty
          ? this
          : (active ? const LocalSelection(active: true) : idle);

  /// 单曲切换选中态；空路径忽略。首次切换会自动进入多选模式。
  LocalSelection toggle(LocalTrack track) {
    final key = track.key;
    if (key.isEmpty) return this;
    final next = Set<String>.of(keys);
    if (!next.remove(key)) next.add(key);
    return LocalSelection(active: true, keys: Set<String>.unmodifiable(next));
  }

  /// 是否选中某首曲目（按路径小写比较）。
  bool isSelected(LocalTrack track) => keys.contains(track.key);

  /// 当前可见列表里选中的唯一路径数（忽略已不在可见列表里的旧键）。
  int countIn(List<LocalTrack> visible) {
    if (keys.isEmpty || visible.isEmpty) return 0;
    final seen = <String>{};
    var n = 0;
    for (final t in visible) {
      final k = t.key;
      if (k.isEmpty || !keys.contains(k)) continue;
      if (seen.add(k)) n++;
    }
    return n;
  }

  /// 当前可见列表是否已全部选中；空列表一律返回 false。
  bool allSelected(List<LocalTrack> visible) {
    if (visible.isEmpty || keys.isEmpty) return false;
    var any = false;
    final seen = <String>{};
    for (final t in visible) {
      final k = t.key;
      if (k.isEmpty || !seen.add(k)) continue;
      any = true;
      if (!keys.contains(k)) return false;
    }
    return any;
  }

  /// 把 [visible] 里全部曲目加入选择（保留已有的其它键）。
  LocalSelection selectAll(List<LocalTrack> visible) {
    final next = Set<String>.of(keys);
    for (final t in visible) {
      final k = t.key;
      if (k.isNotEmpty) next.add(k);
    }
    if (next.length == keys.length && active) return this;
    return LocalSelection(active: true, keys: Set<String>.unmodifiable(next));
  }

  /// 「全选 / 取消全选」切换：已全选则只移除当前可见的键，否则补齐当前可见。
  LocalSelection toggleAll(List<LocalTrack> visible) {
    if (visible.isEmpty) return active ? this : const LocalSelection(active: true);
    if (allSelected(visible)) {
      final next = Set<String>.of(keys);
      for (final t in visible) {
        next.remove(t.key);
      }
      return LocalSelection(
          active: true, keys: Set<String>.unmodifiable(next));
    }
    return selectAll(visible);
  }

  /// 按当前可见列表顺序解析出选中的曲目（去重；不在可见列表里的旧键忽略）。
  List<LocalTrack> resolve(List<LocalTrack> visible) {
    final out = <LocalTrack>[];
    if (keys.isEmpty || visible.isEmpty) return out;
    final seen = <String>{};
    for (final t in visible) {
      final k = t.key;
      if (k.isEmpty || !keys.contains(k)) continue;
      if (seen.add(k)) out.add(t);
    }
    return out;
  }

  /// 只保留仍在 [visible] 里的键（曲库重扫 / 曲目被删时用）；不活跃原样返回。
  LocalSelection retainOnly(List<LocalTrack> visible) {
    if (!active || keys.isEmpty) return this;
    final keep = <String>{
      for (final t in visible)
        if (t.key.isNotEmpty) t.key,
    };
    final next = <String>{};
    for (final k in keys) {
      if (keep.contains(k)) next.add(k);
    }
    if (next.length == keys.length) return this;
    return LocalSelection(active: true, keys: Set<String>.unmodifiable(next));
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is LocalSelection &&
          active == other.active &&
          keys.length == other.keys.length &&
          keys.every(other.keys.contains);

  @override
  int get hashCode => Object.hash(active, Object.hashAllUnordered(keys));

  @override
  String toString() => 'LocalSelection(active: $active, count: ${keys.length})';
}