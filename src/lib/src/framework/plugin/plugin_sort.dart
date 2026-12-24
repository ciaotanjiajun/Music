import 'plugin_pinyin_data.dart';

/// 插件 / 音源列表统一排序比较器。
///
/// 排序口径：
/// 1. 运行中（ready 且已启用）的插件整体排在未运行、已停用、异常插件之前；
/// 2. 同状态组内，中文名称按拼音首字母排在前面，英文名称按 A-Z（忽略大小写）
///    排在后面；当前五个官方插件顺序即：
///    哔哩哔哩 B → 酷狗音乐 K → 网易云音乐 W → QQ音乐 Q → YouTube Music Y；
/// 3. 首字母相同，按显示名称字数从少到多、名称字典序、插件 id 字典序排序，
///    保证顺序稳定。
int comparePluginDisplayOrder({
  required bool runningA,
  required String idA,
  required String nameA,
  required bool runningB,
  required String idB,
  required String nameB,
}) {
  if (runningA != runningB) return runningA ? -1 : 1;

  final kindA = _pluginNameKind(nameA);
  final kindB = _pluginNameKind(nameB);
  if (kindA != kindB) return kindA.compareTo(kindB);

  final initialA = pluginDisplayInitial(nameA, idA);
  final initialB = pluginDisplayInitial(nameB, idB);
  final byInitial = initialA.compareTo(initialB);
  if (byInitial != 0) return byInitial;

  final trimmedA = nameA.trim();
  final trimmedB = nameB.trim();
  final byLength = trimmedA.runes.length.compareTo(trimmedB.runes.length);
  if (byLength != 0) return byLength;

  final lowerNameA = trimmedA.toLowerCase();
  final lowerNameB = trimmedB.toLowerCase();
  final byNameInsensitive = lowerNameA.compareTo(lowerNameB);
  if (byNameInsensitive != 0) return byNameInsensitive;
  final byName = trimmedA.compareTo(trimmedB);
  if (byName != 0) return byName;

  final lowerIdA = idA.trim().toLowerCase();
  final lowerIdB = idB.trim().toLowerCase();
  final byIdInsensitive = lowerIdA.compareTo(lowerIdB);
  if (byIdInsensitive != 0) return byIdInsensitive;
  return idA.trim().compareTo(idB.trim());
}

/// 插件显示名称排序使用的首字母（大写字母）。
///
/// 英文取首个字母并忽略大小写；中文取拼音首字母；取不到时回退插件 id 首字母。
String pluginDisplayInitial(String name, String id) {
  final trimmed = name.trim();
  if (trimmed.isNotEmpty) {
    final unit = trimmed.codeUnitAt(0);
    if (_isAsciiLetter(unit)) {
      return String.fromCharCode(unit).toUpperCase();
    }
    final pinyin = _hanziInitial(unit);
    if (pinyin != null) return pinyin;
  }
  return _idInitial(id);
}

List<T> sortPluginDisplayOrder<T>(
  Iterable<T> items, {
  required bool Function(T) runningOf,
  required String Function(T) idOf,
  required String Function(T) nameOf,
}) {
  final list = items.toList();
  list.sort((a, b) => comparePluginDisplayOrder(
        runningA: runningOf(a),
        idA: idOf(a),
        nameA: nameOf(a),
        runningB: runningOf(b),
        idB: idOf(b),
        nameB: nameOf(b),
      ));
  return list;
}

/// 0 = 中文名称，1 = 以英文字母开头的名称，2 = 其它名称。
int _pluginNameKind(String name) {
  final trimmed = name.trim();
  if (trimmed.isEmpty) return 2;
  final unit = trimmed.codeUnitAt(0);
  if (_isHanzi(unit)) return 0;
  if (_isAsciiLetter(unit)) return 1;
  return 2;
}

bool _isAsciiLetter(int unit) =>
    (unit >= 0x41 && unit <= 0x5A) || (unit >= 0x61 && unit <= 0x7A);

bool _isHanzi(int unit) => unit >= 0x4E00 && unit <= 0x9FFF;

String? _hanziInitial(int unit) {
  if (!_isHanzi(unit)) return null;
  var low = 0;
  var high = pluginPinyinChars.length - 1;
  while (low <= high) {
    final mid = (low + high) >> 1;
    final midUnit = pluginPinyinChars.codeUnitAt(mid);
    if (midUnit == unit) return pluginPinyinInitials[mid];
    if (midUnit < unit) {
      low = mid + 1;
    } else {
      high = mid - 1;
    }
  }
  return null;
}

String _idInitial(String id) {
  final trimmed = id.trim();
  if (trimmed.isEmpty) return '';
  final unit = trimmed.codeUnitAt(0);
  if (_isAsciiLetter(unit)) {
    return String.fromCharCode(unit).toUpperCase();
  }
  return trimmed.substring(0, 1).toUpperCase();
}