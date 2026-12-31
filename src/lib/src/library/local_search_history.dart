// 本地搜索历史规则适配层：清洗、去重、置前、截断与编解码由 Rust `storage` 唯一实现。
library;

import '../services/business_core.dart';

const int kLocalSearchHistoryMax = 12;

Map<String, dynamic> _call(String action, Map<String, dynamic> payload) {
  final env = BusinessCore.instance.command('storage', action, payload);
  if (env['ok'] != true) {
    throw StateError('storage.$action 失败：${env['error']}');
  }
  return Map<String, dynamic>.from(env['result'] as Map);
}

List<String> _list(dynamic raw) => (raw as List).cast<String>();

List<String> normalizeLocalSearchHistory(Iterable<String> raw) =>
    _list(_call('searchHistoryNormalize', {'items': raw.toList()})['items']);

List<String> decodeLocalSearchHistory(Object? raw) =>
    _list(_call('searchHistoryDecode', {'raw': raw})['items']);

String encodeLocalSearchHistory(Iterable<String> items) =>
    _call('searchHistoryEncode', {'items': items.toList()})['encoded']
        as String;

List<String> addLocalSearchHistory(Iterable<String> items, String query) =>
    _list(_call('searchHistoryAdd', {
      'items': items.toList(),
      'query': query,
    })['items']);

List<String> removeLocalSearchHistory(Iterable<String> items, String query) =>
    _list(_call('searchHistoryRemove', {
      'items': items.toList(),
      'query': query,
    })['items']);
