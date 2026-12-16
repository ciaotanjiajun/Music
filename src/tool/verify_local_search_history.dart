/// 本地搜索历史纯规则自检（续85，纯 Dart）。
///
/// 用法（在 src 目录）：`dart run tool\verify_local_search_history.dart`
library;

import 'dart:convert';

import 'package:music/src/library/local_search.dart';
import 'package:music/src/library/local_search_history.dart';

int _pass = 0;
int _fail = 0;

void _check(String name, bool ok, [String detail = '']) {
  if (ok) {
    _pass++;
    print('PASS $name');
  } else {
    _fail++;
    print('FAIL $name${detail.isEmpty ? '' : ' :: $detail'}');
  }
}

bool _eq(List<String> a, List<String> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

void main() {
  // ------------------------------------------------------------ 常量
  _check('上限为 12', kLocalSearchHistoryMax == 12);

  // ------------------------------------------------------------ normalize
  _check('normalize 空列表', _eq(normalizeLocalSearchHistory(const []), const []));
  _check(
      'normalize 逐条 trim 并保留顺序',
      _eq(normalizeLocalSearchHistory(const ['  a ', 'b  ', '\tc']),
          const ['a', 'b', 'c']));
  _check(
      'normalize 丢弃空串与纯空白',
      _eq(normalizeLocalSearchHistory(const ['', '   ', 'a', '\t', '\n']),
          const ['a']));
  _check(
      'normalize 大小写不敏感去重保留先出现写法',
      _eq(normalizeLocalSearchHistory(const ['Flac', 'flac', 'FLAC', 'flaC']),
          const ['Flac']));
  _check(
      'normalize 去重不影响其它条目顺序',
      _eq(normalizeLocalSearchHistory(const ['b', 'a', 'B', 'c']),
          const ['b', 'a', 'c']));
  final many = [for (var i = 0; i < 20; i++) 'q$i'];
  final capped = normalizeLocalSearchHistory(many);
  _check('normalize 截断到上限', capped.length == kLocalSearchHistoryMax);
  _check('normalize 截断保留最前面的', capped.first == 'q0' && capped.last == 'q11');
  final orig = ['  x ', 'y', 'X'];
  final norm = normalizeLocalSearchHistory(orig);
  _check('normalize 不修改入参', orig.length == 3 && orig[0] == '  x ');
  _check('normalize 返回新列表', norm.first == 'x' && norm[1] == 'y' && norm.length == 2);
  _check(
      'normalize 保留引号内空格与原样大小写',
      _eq(normalizeLocalSearchHistory(const [' 专辑:"夜航 精选" ']),
          const ['专辑:"夜航 精选"']));
  _check(
      'normalize 保留 Windows 路径反斜杠',
      _eq(normalizeLocalSearchHistory(const [r' 文件夹:D:\Music\夜航 ']),
          const [r'文件夹:D:\Music\夜航']));
  _check(
      'normalize 保留全角冒号',
      _eq(normalizeLocalSearchHistory(const ['歌手：林火']), const ['歌手：林火']));

  // ------------------------------------------------------------ decode
  _check('decode null -> 空', _eq(decodeLocalSearchHistory(null), const []));
  _check('decode 空串 -> 空', _eq(decodeLocalSearchHistory(''), const []));
  _check('decode 纯空白串 -> 空', _eq(decodeLocalSearchHistory('   '), const []));
  _check('decode 坏 JSON -> 空', _eq(decodeLocalSearchHistory('{oops'), const []));
  _check('decode JSON 对象 -> 空', _eq(decodeLocalSearchHistory('{"a":1}'), const []));
  _check('decode JSON 数字 -> 空', _eq(decodeLocalSearchHistory('42'), const []));
  _check(
      'decode JSON 字符串（不是数组） -> 空',
      _eq(decodeLocalSearchHistory('"flac"'), const []));
  _check('decode JSON null -> 空', _eq(decodeLocalSearchHistory('null'), const []));
  _check('decode 空数组 -> 空', _eq(decodeLocalSearchHistory('[]'), const []));
  _check(
      'decode 正常数组',
      _eq(decodeLocalSearchHistory('["歌手:林火","格式:flac"]'),
          const ['歌手:林火', '格式:flac']));
  _check(
      'decode 跳过非字符串元素',
      _eq(
          decodeLocalSearchHistory(
              '[1, "a", true, null, {"x":1}, ["y"], "b"]'),
          const ['a', 'b']));
  _check(
      'decode 逐条 trim 并丢空串',
      _eq(decodeLocalSearchHistory('["  a ", "", "   ", "b"]'),
          const ['a', 'b']));
  _check(
      'decode 大小写不敏感去重',
      _eq(decodeLocalSearchHistory('["Flac","flac","MP3"]'),
          const ['Flac', 'MP3']));
  final longJson = jsonEncode([for (var i = 0; i < 16; i++) 'h$i']);
  final longDecoded = decodeLocalSearchHistory(longJson);
  _check('decode 截断到上限', longDecoded.length == kLocalSearchHistoryMax);
  _check('decode 截断保留最前面的', longDecoded.first == 'h0' && longDecoded.last == 'h11');
  _check(
      'decode 也接受已是 List 的值',
      _eq(decodeLocalSearchHistory(<Object?>['a', 2, 'b']), const ['a', 'b']));
  _check(
      'decode 接受 List<String>',
      _eq(decodeLocalSearchHistory(<String>['格式:flac', '年份:2026']),
          const ['格式:flac', '年份:2026']));
  _check(
      'decode 保留引号内空格与反斜杠',
      _eq(
          decodeLocalSearchHistory(
              jsonEncode([r'专辑:"夜航 精选" -文件夹:D:\Music'])),
          const [r'专辑:"夜航 精选" -文件夹:D:\Music']));

  // ------------------------------------------------------------ encode
  _check('encode 空列表 -> []', encodeLocalSearchHistory(const []) == '[]');
  _check(
      'encode 前先规范化',
      encodeLocalSearchHistory(const [' a ', '', 'A', 'b']) ==
          jsonEncode(['a', 'b']));
  final round = decodeLocalSearchHistory(encodeLocalSearchHistory(
      const [' 歌手:林火 ', '格式:flac', '格式:FLAC', '', r'文件夹:D:\Music']));
  _check(
      'encode -> decode 往返',
      _eq(round, const ['歌手:林火', '格式:flac', r'文件夹:D:\Music']),
      round.toString());
  final enc = encodeLocalSearchHistory(const ['专辑:"夜航 精选"']);
  _check('encode 是合法 JSON 数组', jsonDecode(enc) is List);
  _check('encode 不转义中文', enc.contains('夜航'));

  // ------------------------------------------------------------ add
  _check('add 到空列表', _eq(addLocalSearchHistory(const [], '歌手:林火'), const ['歌手:林火']));
  _check(
      'add 新词置顶',
      _eq(addLocalSearchHistory(const ['a', 'b'], 'c'), const ['c', 'a', 'b']));
  _check(
      'add 已存在词移走旧位置并置顶',
      _eq(addLocalSearchHistory(const ['a', 'b', 'c'], 'b'), const ['b', 'a', 'c']));
  _check(
      'add 尾部已存在词置顶',
      _eq(addLocalSearchHistory(const ['a', 'b', 'c'], 'c'), const ['c', 'a', 'b']));
  _check(
      'add 大小写不敏感判重并保留新写法',
      _eq(addLocalSearchHistory(const ['Flac', 'a'], 'flac'), const ['flac', 'a']));
  _check(
      'add trim 后记录',
      _eq(addLocalSearchHistory(const ['a'], '  b  '), const ['b', 'a']));
  _check('add 空串不改列表', _eq(addLocalSearchHistory(const ['a', 'B'], ''), const ['a', 'B']));
  _check('add 纯空白不改列表', _eq(addLocalSearchHistory(const ['a'], '   '), const ['a']));
  _check('add 空串也先规范化', _eq(addLocalSearchHistory(const ['a', 'A', ' b '], ' '), const ['a', 'b']));
  final beforeAdd = ['b', 'a'];
  final afterAdd = addLocalSearchHistory(beforeAdd, 'c');
  _check('add 不修改入参', beforeAdd.length == 2 && beforeAdd[0] == 'b');
  _check('add 返回新列表', afterAdd.length == 3 && afterAdd[0] == 'c');
  final filled = [for (var i = 0; i < kLocalSearchHistoryMax; i++) 'old$i'];
  final addedFull = addLocalSearchHistory(filled, 'new');
  _check('add 满上限仍保持上限', addedFull.length == kLocalSearchHistoryMax);
  _check('add 满上限新词在第一', addedFull.first == 'new');
  _check('add 满上限丢最老', !addedFull.contains('old${kLocalSearchHistoryMax - 1}'));
  _check('add 满上限保留次新', addedFull.last == 'old${kLocalSearchHistoryMax - 2}');
  _check(
      'add 重复满上限不缩短',
      addLocalSearchHistory(addedFull, 'new').length == kLocalSearchHistoryMax);
  final pathAdded = addLocalSearchHistory(const [], r'文件夹:D:\Music\夜航');
  _check('add 保留 Windows 路径反斜杠', pathAdded.single == r'文件夹:D:\Music\夜航');
  final quotedAdded = addLocalSearchHistory(const [], '专辑:"夜航 精选" -格式:mp3');
  _check('add 保留引号与排除条件', quotedAdded.single == '专辑:"夜航 精选" -格式:mp3');
  final fullColonAdded = addLocalSearchHistory(const [], '歌手：林火');
  _check('add 保留全角冒号', fullColonAdded.single == '歌手：林火');
  _check(
      'add 只保留一条重复项',
      addLocalSearchHistory(const ['x', 'y', 'z'], 'Y').where((e) => e.toLowerCase() == 'y').length == 1);

  // ------------------------------------------------------------ remove
  _check('remove 命中一条', _eq(removeLocalSearchHistory(const ['a', 'b', 'c'], 'b'), const ['a', 'c']));
  _check('remove 首条', _eq(removeLocalSearchHistory(const ['a', 'b'], 'a'), const ['b']));
  _check('remove 尾条', _eq(removeLocalSearchHistory(const ['a', 'b'], 'b'), const ['a']));
  _check('remove 找不到不改顺序', _eq(removeLocalSearchHistory(const ['a', 'b'], 'c'), const ['a', 'b']));
  _check('remove 大小写不敏感', _eq(removeLocalSearchHistory(const ['Flac', 'a'], 'flac'), const ['a']));
  _check('remove 查询先 trim', _eq(removeLocalSearchHistory(const ['a', 'b'], '  a  '), const ['b']));
  _check('remove 空查询返回规范化副本', _eq(removeLocalSearchHistory(const ['a', 'A', ' b '], ' '), const ['a', 'b']));
  _check('remove 空列表', _eq(removeLocalSearchHistory(const [], 'a'), const []));
  final beforeRemove = ['a', 'b'];
  removeLocalSearchHistory(beforeRemove, 'a');
  _check('remove 不修改入参', beforeRemove.length == 2 && beforeRemove[0] == 'a');
  _check(
      'remove 先规范化再删（重复项一起消失）',
      _eq(removeLocalSearchHistory(const ['X', 'x', 'y'], 'x'), const ['y']));
  _check(
      'remove 删除含反斜杠词条',
      _eq(removeLocalSearchHistory(const [r'文件夹:D:\Music', 'a'], r'文件夹:D:\Music'),
          const ['a']));
  _check('remove 只剩一条时清空', _eq(removeLocalSearchHistory(const ['a'], 'a'), const []));

  // ------------------------------------------------------------ 与搜索语法示例联动
  var i = 0;
  for (final example in kLocalSearchExamples) {
    i++;
    final q = example.query;
    final decoded = decodeLocalSearchHistory(encodeLocalSearchHistory([q]));
    _check('示例 $i 编解码往返保持原样', decoded.length == 1 && decoded.single == q,
        decoded.toString());
    final added = addLocalSearchHistory(const ['旧词'], q);
    _check('示例 $i 可置顶记入历史', added.length == 2 && added.first == q, added.toString());
  }

  // ------------------------------------------------------------ 汇总
  print('PASS_TOTAL=$_pass FAIL_TOTAL=$_fail');
  if (_fail > 0) {
    throw StateError('verify_local_search_history: $_fail 项失败');
  }
}