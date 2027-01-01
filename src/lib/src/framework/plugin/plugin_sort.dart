import 'plugin_pinyin_data.dart';

/// 插件 / 音源列表统一排序比较器。
///
/// 排序口径（稳定顺序）：
/// 1. 只按显示名称排序，不再因 running / starting / ready / failed / stopped
///    等运行状态变化而重排，避免并行启动或状态切换时列表位置跳动；
/// 2. 全部插件统一按显示名称首字母 A-Z 排序：中文名称取拼音首字母，
///    英文名称取首字母并忽略大小写，不再按中英文分组；当前五个官方插件顺序即：
///    哔哩哔哩 B → 酷狗音乐 K → QQ音乐 Q → 网易云音乐 W → YouTube Music Y；
/// 3. 首字母相同，按显示名称字数从少到多、名称字典序、插件 id 字典序排序，
///    保证顺序稳定。
///
/// `runningA` / `runningB` 保留参数仅为兼容既有调用方，不再参与比较。
int comparePluginDisplayOrder({
  required bool runningA,
  required String idA,
  required String nameA,
  required bool runningB,
  required String idB,
  required String nameB,
}) {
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