/// 主导航插件排序规则。
///
/// 本地入口固定在最前、设置固定在最末；中间插件入口按：
/// 1. 插件 id 首字母（忽略大小写）字母序；
/// 2. 首字母相同，按插件显示名称字数从少到多；
/// 3. 仍相同，按显示名称与完整 id 字典序，保证顺序稳定。
int comparePluginNavOrder({
  required String idA,
  required String nameA,
  required String idB,
  required String nameB,
}) {
  final a = idA.trim().toLowerCase();
  final b = idB.trim().toLowerCase();
  final fa = a.isEmpty ? '' : a.substring(0, 1);
  final fb = b.isEmpty ? '' : b.substring(0, 1);
  final byFirst = fa.compareTo(fb);
  if (byFirst != 0) return byFirst;
  final byLen = nameA.runes.length.compareTo(nameB.runes.length);
  if (byLen != 0) return byLen;
  final byName = nameA.compareTo(nameB);
  if (byName != 0) return byName;
  return idA.compareTo(idB);
}

List<T> sortPluginNavOrder<T>(
  Iterable<T> items, {
  required String Function(T) idOf,
  required String Function(T) nameOf,
}) {
  final list = items.toList();
  list.sort((x, y) => comparePluginNavOrder(
        idA: idOf(x),
        nameA: nameOf(x),
        idB: idOf(y),
        nameB: nameOf(y),
      ));
  return list;
}
