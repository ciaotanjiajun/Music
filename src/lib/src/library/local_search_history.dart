// 本地搜索历史纯规则（续85，纯 Dart，不 import Flutter）。
//
// 本地曲库搜索历史保存在 `music.json` 的 `app_local_search_history`（JSON 字符串，
// 由 `AppSettings` 经 `ProfileStore` 读写）。这里只管「怎么清洗 / 去重 / 置前 /
// 截断 / 编解码」，不碰磁盘也不碰界面，方便纯 Dart 自检。
//
// 规则：
// - 每条只做 trim；空串丢弃；不改变搜索词内部空格（搜索语法里引号内的空格有意义）。
// - 去重按大小写不敏感比较（`Flac` 与 `flac` 视为同一条），保留最新写法。
// - 最近使用的排最前；最多保留 [kLocalSearchHistoryMax] 条，超出丢最老的。
// - 解码对坏 JSON / 非数组 / 非字符串元素 / 超长列表一律容错，不抛异常。

import 'dart:convert';

/// 本地搜索历史最多保留的条数。
const int kLocalSearchHistoryMax = 12;

String _clean(String raw) => raw.trim();

/// 规范化任意字符串集合：trim、丢空串、大小写不敏感去重、截断到上限。
///
/// 返回的总是新列表，不修改入参。
List<String> normalizeLocalSearchHistory(Iterable<String> raw) {
  final out = <String>[];
  final seen = <String>{};
  for (final item in raw) {
    final s = _clean(item);
    if (s.isEmpty) continue;
    if (!seen.add(s.toLowerCase())) continue;
    out.add(s);
    if (out.length >= kLocalSearchHistoryMax) break;
  }
  return out;
}

/// 解码存储值：接受 JSON 字符串（`ProfileStore.getString` 的形态）或已经是 List 的值。
///
/// 坏 JSON、非数组、null 一律返回空列表；数组里只收字符串元素，其余跳过。
List<String> decodeLocalSearchHistory(Object? raw) {
  Object? decoded = raw;
  if (raw is String) {
    if (raw.trim().isEmpty) return const <String>[];
    try {
      decoded = jsonDecode(raw);
    } catch (_) {
      return const <String>[];
    }
  }
  if (decoded is! List) return const <String>[];
  final out = <String>[];
  final seen = <String>{};
  for (final item in decoded) {
    if (item is! String) continue;
    final s = _clean(item);
    if (s.isEmpty) continue;
    if (!seen.add(s.toLowerCase())) continue;
    out.add(s);
    if (out.length >= kLocalSearchHistoryMax) break;
  }
  return out;
}

/// 编码为存入 `ProfileStore` 的 JSON 字符串（先规范化再编码）。
String encodeLocalSearchHistory(Iterable<String> items) =>
    jsonEncode(normalizeLocalSearchHistory(items));

/// 记录一次搜索：清洗后的查询置顶；已存在（忽略大小写）则移走旧条目只留一条；
/// 空查询不改列表（只返回规范化副本）；超出上限从尾部丢最老的。
List<String> addLocalSearchHistory(Iterable<String> items, String query) {
  final base = normalizeLocalSearchHistory(items);
  final q = _clean(query);
  if (q.isEmpty) return base;
  final key = q.toLowerCase();
  final out = <String>[q];
  for (final e in base) {
    if (e.toLowerCase() == key) continue;
    out.add(e);
    if (out.length >= kLocalSearchHistoryMax) break;
  }
  return out;
}

/// 删除一条历史（大小写不敏感、同样先 trim）；找不到时返回规范化副本，不改入参。
List<String> removeLocalSearchHistory(Iterable<String> items, String query) {
  final base = normalizeLocalSearchHistory(items);
  final key = _clean(query).toLowerCase();
  if (key.isEmpty) return base;
  return <String>[
    for (final e in base)
      if (e.toLowerCase() != key) e,
  ];
}