/// 本地曲库搜索语法模型与 Rust 规则适配层。
/// 字段别名、引号解析、排除条件与跨字段匹配由 Rust `search` 唯一实现。
library;

import '../services/business_core.dart';
import 'local_track.dart';

Map<String, dynamic> _searchCall(String action, Map<String, dynamic> payload) {
  final env = BusinessCore.instance.command('search', action, payload);
  if (env['ok'] != true) {
    throw StateError('search.$action 失败：${env['error']}');
  }
  return Map<String, dynamic>.from(env['result'] as Map);
}

Map<String, dynamic> _trackJson(LocalTrack t) => {
      'title': t.title,
      'album': t.album,
      'albumArtist': t.albumArtist,
      'artists': t.artists,
      'fileName': t.fileName,
      'folder': t.folder,
      'genre': t.genre,
      'extension': t.extension,
      'year': t.year,
    };

enum LocalSearchField { artist, album, title, folder, genre, format, year }

class LocalSearchTerm {
  const LocalSearchTerm({
    this.field,
    required this.value,
    this.exclude = false,
  });

  final LocalSearchField? field;
  final String value;
  final bool exclude;

  String get lower => value.toLowerCase();
  bool get isFreeText => field == null;
}

class LocalSearchQuery {
  const LocalSearchQuery({required this.raw, required this.terms});
  final String raw;
  final List<LocalSearchTerm> terms;

  bool get isEmpty => terms.isEmpty;
  bool get isNotEmpty => terms.isNotEmpty;
  bool get hasFilters => terms.any((t) => t.field != null);
  bool get hasExclusions => terms.any((t) => t.exclude);
  List<LocalSearchTerm> get filters =>
      [for (final t in terms) if (t.field != null) t];
  int get filterCount => filters.length;
}

LocalSearchField? localSearchFieldOf(String raw) {
  final name = _searchCall('localSearchFieldOf', {'raw': raw})['field'];
  if (name == null) return null;
  return LocalSearchField.values.firstWhere((e) => e.name == name.toString());
}

String localSearchFieldLabel(LocalSearchField field) =>
    _searchCall('localSearchFieldLabel', {'field': field.name})['label']
        .toString();

String localSearchFieldCanonical(LocalSearchField field) => _searchCall(
        'localSearchFieldCanonical', {'field': field.name})['canonical']
    .toString();

class LocalSearchFieldDoc {
  const LocalSearchFieldDoc({
    required this.field,
    required this.aliases,
    required this.description,
  });

  final LocalSearchField field;
  final String aliases;
  final String description;
}

const List<LocalSearchFieldDoc> kLocalSearchFieldDocs = <LocalSearchFieldDoc>[
  LocalSearchFieldDoc(
    field: LocalSearchField.artist,
    aliases: 'artist / 艺人',
    description: '歌手或专辑艺术家',
  ),
  LocalSearchFieldDoc(
    field: LocalSearchField.album,
    aliases: 'album',
    description: '专辑名，含空格加引号',
  ),
  LocalSearchFieldDoc(
    field: LocalSearchField.title,
    aliases: 'title / 歌名 / 歌曲',
    description: '只看歌曲标题',
  ),
  LocalSearchFieldDoc(
    field: LocalSearchField.folder,
    aliases: 'folder / 目录',
    description: '路径片段，斜杠方向不限',
  ),
  LocalSearchFieldDoc(
    field: LocalSearchField.genre,
    aliases: 'genre',
    description: '标签里的流派',
  ),
  LocalSearchFieldDoc(
    field: LocalSearchField.format,
    aliases: 'format',
    description: '扩展名，如 flac / mp3',
  ),
  LocalSearchFieldDoc(
    field: LocalSearchField.year,
    aliases: 'year',
    description: '精确年份数字，如 2026',
  ),
];

class LocalSearchExample {
  const LocalSearchExample({required this.query, required this.note});
  final String query;
  final String note;
}

const List<LocalSearchExample> kLocalSearchExamples = <LocalSearchExample>[
  LocalSearchExample(query: '歌手:林火', note: '只看这位歌手的歌'),
  LocalSearchExample(
    query: '专辑:"夜航 精选"',
    note: '带空格的值用引号包起来',
  ),
  LocalSearchExample(
    query: '目录:D:/Music/夜航',
    note: '按文件夹路径筛选，斜杠方向不限',
  ),
  LocalSearchExample(query: '格式:flac 年份:2026', note: '多个条件同时满足'),
  LocalSearchExample(query: '歌手:林火 -格式:mp3', note: '减号排除不要的条件'),
  LocalSearchExample(query: '"夜航" 林火', note: '普通关键词仍按空格并列匹配'),
];

String localSearchFilterSummary(LocalSearchQuery query) => _searchCall(
      'localSearchFilterSummary', {'raw': query.raw})['summary'] as String;

LocalSearchQuery parseLocalSearchQuery(String raw) {
  final r = _searchCall('localSearchParse', {'raw': raw});
  final terms = <LocalSearchTerm>[];
  for (final m in (r['terms'] as List).cast<Map>()) {
    final fieldName = m['field']?.toString();
    LocalSearchField? field;
    if (fieldName != null) {
      field = LocalSearchField.values.firstWhere((e) => e.name == fieldName);
    }
    terms.add(LocalSearchTerm(
      field: field,
      value: m['value'].toString(),
      exclude: m['exclude'] == true,
    ));
  }
  return LocalSearchQuery(raw: raw, terms: List<LocalSearchTerm>.unmodifiable(terms));
}

bool matchesLocalSearchQuery(LocalTrack track, LocalSearchQuery query) =>
    _searchCall('localSearchMatch', {
      'raw': query.raw,
      'track': _trackJson(track),
    })['match'] == true;

/// 批量过滤：单次跨 FFI 返回命中下标，保持输入顺序。
List<int> filterLocalSearchTracks(String raw, List<LocalTrack> tracks) {
  final r = _searchCall('localSearchFilterTracks', {
    'raw': raw,
    'tracks': [for (final t in tracks) _trackJson(t)],
  });
  return [for (final e in r['indices'] as List) (e as num).toInt()];
}
