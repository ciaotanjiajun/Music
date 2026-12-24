import 'plugin_sort.dart';

/// 主导航插件排序规则（兼容旧调用入口）。
///
/// 与设置页插件列表、顶部音源菜单、底部音源列表共用
/// [comparePluginDisplayOrder] 同一比较器；这里默认传入的条目全部处于
/// 可用状态，因此按显示名称首字母与稳定兜底规则排序。
int comparePluginNavOrder({
  required String idA,
  required String nameA,
  required String idB,
  required String nameB,
}) {
  return comparePluginDisplayOrder(
    runningA: true,
    idA: idA,
    nameA: nameA,
    runningB: true,
    idB: idB,
    nameB: nameB,
  );
}

List<T> sortPluginNavOrder<T>(
  Iterable<T> items, {
  required String Function(T) idOf,
  required String Function(T) nameOf,
}) {
  return sortPluginDisplayOrder(
    items,
    runningOf: (_) => true,
    idOf: idOf,
    nameOf: nameOf,
  );
}