/// 本地曲库搜索语法（续84，纯 Dart，无 Flutter 依赖）。
///
/// 目标是把「几千首本地歌里找一张专辑 / 一个目录 / 一批无损」变成可组合的筛选，
/// 同时不破坏最普通的空格分词：
/// - 普通关键词：仍按空格拆词，每个词都要在标题 / 歌手 / 专辑 / 艺术家 / 文件名里命中；
/// - `字段:值`：只匹配该字段，支持中英文别名与全角冒号（`歌手：林火`）；
/// - 多个词之间是「并且」；前缀 `-` 表示排除这一条；
/// - 值里有空格时用英文双引号或中文弯引号包起来（`专辑:"夜航 精选"`）。
///
/// 只负责解析与匹配，不依赖曲库服务或界面；帮助面板的字段表与示例也放在这里，
/// 保证「文档里写的语法」和「实际解析的语法」永远来自同一份定义。
library;

import 'local_track.dart';

/// 可筛选的本地曲目字段。
enum LocalSearchField { artist, album, title, folder, genre, format, year }

/// 一条解析后的搜索条件。
class LocalSearchTerm {
  const LocalSearchTerm({
    this.field,
    required this.value,
    this.exclude = false,
  });

  /// 为 null 表示普通关键词（跨标题 / 歌手 / 专辑 / 艺术家 / 文件名匹配）。
  final LocalSearchField? field;

  /// 去掉首尾空白后的原始值（展示摘要时保留用户输入的大小写）。
  final String value;

  /// 是否排除命中这一条的结果。
  final bool exclude;

  String get lower => value.toLowerCase();

  /// 普通关键词（无字段限制）。
  bool get isFreeText => field == null;
}

/// 一次搜索输入解析后的结果。
class LocalSearchQuery {
  const LocalSearchQuery({required this.raw, required this.terms});

  final String raw;
  final List<LocalSearchTerm> terms;

  bool get isEmpty => terms.isEmpty;
  bool get isNotEmpty => terms.isNotEmpty;
  bool get hasFilters => terms.any((t) => t.field != null);
  bool get hasExclusions => terms.any((t) => t.exclude);

  /// 带字段的限制条件（不含普通关键词），摘要与界面提示用。
  List<LocalSearchTerm> get filters =>
      [for (final t in terms) if (t.field != null) t];

  int get filterCount => filters.length;
}

// ------------------------------------------------------------------ 字段字典

const Map<String, LocalSearchField> _fieldAliases = <String, LocalSearchField>{
  'artist': LocalSearchField.artist,
  '歌手': LocalSearchField.artist,
  '艺人': LocalSearchField.artist,
  'album': LocalSearchField.album,
  '专辑': LocalSearchField.album,
  'title': LocalSearchField.title,
  '标题': LocalSearchField.title,
  '歌名': LocalSearchField.title,
  '歌曲': LocalSearchField.title,
  'folder': LocalSearchField.folder,
  '目录': LocalSearchField.folder,
  '文件夹': LocalSearchField.folder,
  'genre': LocalSearchField.genre,
  '流派': LocalSearchField.genre,
  'format': LocalSearchField.format,
  '格式': LocalSearchField.format,
  'year': LocalSearchField.year,
  '年份': LocalSearchField.year,
};

/// 把字段别名（中英文、忽略大小写）解析成字段；不认识返回 null。
LocalSearchField? localSearchFieldOf(String raw) =>
    _fieldAliases[raw.trim().toLowerCase()];

/// 界面摘要里用的中文短名。
String localSearchFieldLabel(LocalSearchField field) => switch (field) {
      LocalSearchField.artist => '歌手',
      LocalSearchField.album => '专辑',
      LocalSearchField.title => '标题',
      LocalSearchField.folder => '文件夹',
      LocalSearchField.genre => '流派',
      LocalSearchField.format => '格式',
      LocalSearchField.year => '年份',
    };

/// 规范英文别名（示例与说明里使用）。
String localSearchFieldCanonical(LocalSearchField field) => switch (field) {
      LocalSearchField.artist => 'artist',
      LocalSearchField.album => 'album',
      LocalSearchField.title => 'title',
      LocalSearchField.folder => 'folder',
      LocalSearchField.genre => 'genre',
      LocalSearchField.format => 'format',
      LocalSearchField.year => 'year',
    };

/// 帮助面板「支持的字段」一行的数据。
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

/// 七个字段的说明（顺序固定，面板按这个顺序渲染）。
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

/// 帮助面板里「点一下填入」的示例。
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

/// 字段条件摘要：`歌手=林火 · -格式=mp3`；没有字段条件返回空串。
String localSearchFilterSummary(LocalSearchQuery query) {
  final parts = <String>[];
  for (final t in query.terms) {
    final field = t.field;
    if (field == null) continue;
    parts.add('${t.exclude ? '-' : ''}${localSearchFieldLabel(field)}=${t.value}');
  }
  return parts.join(' | ');
}

// ------------------------------------------------------------------ 解析

bool _isSpace(String c) => c.trim().isEmpty;

bool _isQuoteOpen(String c) => c == '"' || c == '“';
bool _isQuoteClose(String c, String open) =>
    c == '"' || c == '”' || (open == '"' && c == '"');

class _RawValue {
  const _RawValue(this.value, this.next);
  final String value;
  final int next;
}

/// 从 [start] 读一个值：以引号开头读到配对引号（支持 `\"` 与中文弯引号），
/// 否则一直读到下一个空白。未闭合的引号读到行尾，不让用户卡在「没反应」。
_RawValue _readValue(String raw, int start) {
  if (start >= raw.length) return _RawValue('', start);
  final first = raw[start];
  if (_isQuoteOpen(first)) {
    var i = start + 1;
    final b = StringBuffer();
    while (i < raw.length) {
      final c = raw[i];
      if (c == r'\' && i + 1 < raw.length) {
        final n = raw[i + 1];
        // 只把 \" / \” / \\ 当转义；Windows 路径里的 \M 原样保留。
        if (n == '"' || n == '”' || n == r'\') {
          b.write(n);
          i += 2;
          continue;
        }
        b.write(c);
        i++;
        continue;
      }
      if (_isQuoteClose(c, first)) {
        i++;
        break;
      }
      b.write(c);
      i++;
    }
    return _RawValue(b.toString().trim(), i);
  }
  var i = start;
  while (i < raw.length && !_isSpace(raw[i])) {
    i++;
  }
  return _RawValue(raw.substring(start, i).trim(), i);
}

/// 解析搜索输入。永不抛异常；空条件（如只输入 `歌手:`）会被忽略。
LocalSearchQuery parseLocalSearchQuery(String raw) {
  final terms = <LocalSearchTerm>[];
  var i = 0;
  while (i < raw.length) {
    while (i < raw.length && _isSpace(raw[i])) {
      i++;
    }
    if (i >= raw.length) break;

    var exclude = false;
    if (raw[i] == '-') {
      // 孤立减号（后面是空白或行尾）直接忽略：用户刚敲下排除符时不要清空结果。
      if (i + 1 >= raw.length || _isSpace(raw[i + 1])) {
        i++;
        continue;
      }
      exclude = true;
      i++;
    }

    final fieldStart = i;
    var j = i;
    while (j < raw.length &&
        !_isSpace(raw[j]) &&
        raw[j] != ':' &&
        raw[j] != '：' &&
        raw[j] != '"' &&
        raw[j] != '“') {
      j++;
    }
    if (j < raw.length && (raw[j] == ':' || raw[j] == '：')) {
      final field = localSearchFieldOf(raw.substring(fieldStart, j));
      if (field != null) {
        final read = _readValue(raw, j + 1);
        i = read.next;
        if (read.value.isNotEmpty) {
          terms.add(LocalSearchTerm(
            field: field,
            value: read.value,
            exclude: exclude,
          ));
        }
        continue;
      }
    }

    // 不是已知字段（普通词、URL、未知前缀）整段按普通关键词处理。
    final read = _readValue(raw, fieldStart);
    i = read.next;
    if (read.value.isNotEmpty) {
      terms.add(LocalSearchTerm(value: read.value, exclude: exclude));
    }
  }
  return LocalSearchQuery(raw: raw, terms: List<LocalSearchTerm>.unmodifiable(terms));
}

// ------------------------------------------------------------------ 匹配

bool _contains(String haystack, String needle) =>
    haystack.toLowerCase().contains(needle);

String _normalizePath(String s) => s.replaceAll(r'\', '/').toLowerCase();

bool _matchField(LocalTrack t, LocalSearchField field, String value) {
  final lower = value.toLowerCase();
  switch (field) {
    case LocalSearchField.artist:
      if (t.albumArtist.isNotEmpty && _contains(t.albumArtist, lower)) {
        return true;
      }
      for (final a in t.artists) {
        if (_contains(a, lower)) return true;
      }
      return false;
    case LocalSearchField.album:
      return _contains(t.album, lower);
    case LocalSearchField.title:
      return _contains(t.title, lower);
    case LocalSearchField.folder:
      return _normalizePath(t.folder).contains(_normalizePath(value));
    case LocalSearchField.genre:
      return _contains(t.genre, lower);
    case LocalSearchField.format:
      var want = lower.trim();
      if (want.startsWith('.')) want = want.substring(1);
      if (want.isEmpty) return false;
      var ext = t.extension.toLowerCase();
      if (ext.startsWith('.')) ext = ext.substring(1);
      return ext == want;
    case LocalSearchField.year:
      final wantYear = int.tryParse(lower.trim());
      if (wantYear == null || t.year <= 0) return false;
      return t.year == wantYear;
  }
}

bool _matchFreeText(LocalTrack t, String lower) {
  if (_contains(t.title, lower)) return true;
  if (_contains(t.album, lower)) return true;
  if (_contains(t.albumArtist, lower)) return true;
  if (_contains(t.fileName, lower)) return true;
  for (final a in t.artists) {
    if (_contains(a, lower)) return true;
  }
  return false;
}

/// 判断一张本地曲目是否满足解析后的查询。空查询匹配全部。
bool matchesLocalSearchQuery(LocalTrack track, LocalSearchQuery query) {
  for (final term in query.terms) {
    final field = term.field;
    final hit = field == null
        ? _matchFreeText(track, term.lower)
        : _matchField(track, field, term.value);
    if (term.exclude ? hit : !hit) return false;
  }
  return true;
}