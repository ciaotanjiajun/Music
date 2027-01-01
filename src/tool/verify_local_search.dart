/// 本地曲库搜索语法自检（续84，纯 Dart）。
///
/// 用法（在 src 目录）：`dart run tool\verify_local_search.dart`
library;

import 'package:music/src/library/local_search.dart';
import 'package:music/src/library/local_track.dart';
import 'package:music/src/services/rust_core.dart';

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

LocalSearchQuery _p(String raw) => parseLocalSearchQuery(raw);
bool _m(String raw, LocalTrack t) => matchesLocalSearchQuery(t, _p(raw));

const LocalTrack _night = LocalTrack(
  path: r'D:\Music\夜航\01 - 夜航.flac',
  title: '夜航',
  artists: ['林火'],
  album: '夜航 精选',
  albumArtist: '林火乐队',
  genre: '民谣',
  year: 2026,
);
const LocalTrack _rain = LocalTrack(
  path: '/home/u/Music/Rain/02 - 雨落.MP3',
  title: '雨落',
  artists: ['阿青', 'Lin'],
  album: '雨季',
  genre: '流行',
  year: 2025,
);
const LocalTrack _sea = LocalTrack(
  path: '/m/sea.FLAC',
  title: '海',
  artists: ['别人'],
  album: '海',
  genre: '民谣',
  year: 2026,
);
const LocalTrack _rock = LocalTrack(
  path: r'D:\Music\Other\x.WAV',
  title: 'Other',
  artists: ['Someone'],
  album: '',
  genre: 'Rock',
  year: 0,
);
const LocalTrack _noExt = LocalTrack(
  path: r'C:\NoExt\song',
  title: '无扩展',
  artists: [],
);

void main() {
  RustCore.ensureCoreAvailable();
  // ------------------------------------------------------------ 字段字典
  _check('字段 artist', localSearchFieldOf('artist') == LocalSearchField.artist);
  _check('字段 ARTIST 大写', localSearchFieldOf(' ARTIST ') == LocalSearchField.artist);
  _check('字段 歌手', localSearchFieldOf('歌手') == LocalSearchField.artist);
  _check('字段 艺人', localSearchFieldOf('艺人') == LocalSearchField.artist);
  _check('字段 album', localSearchFieldOf('album') == LocalSearchField.album);
  _check('字段 专辑', localSearchFieldOf('专辑') == LocalSearchField.album);
  _check('字段 title', localSearchFieldOf('title') == LocalSearchField.title);
  _check('字段 标题', localSearchFieldOf('标题') == LocalSearchField.title);
  _check('字段 歌名', localSearchFieldOf('歌名') == LocalSearchField.title);
  _check('字段 歌曲', localSearchFieldOf('歌曲') == LocalSearchField.title);
  _check('字段 folder', localSearchFieldOf('folder') == LocalSearchField.folder);
  _check('字段 目录', localSearchFieldOf('目录') == LocalSearchField.folder);
  _check('字段 文件夹', localSearchFieldOf('文件夹') == LocalSearchField.folder);
  _check('字段 genre', localSearchFieldOf('genre') == LocalSearchField.genre);
  _check('字段 流派', localSearchFieldOf('流派') == LocalSearchField.genre);
  _check('字段 format', localSearchFieldOf('format') == LocalSearchField.format);
  _check('字段 格式', localSearchFieldOf('格式') == LocalSearchField.format);
  _check('字段 year', localSearchFieldOf('year') == LocalSearchField.year);
  _check('字段 年份', localSearchFieldOf('年份') == LocalSearchField.year);
  _check('字段 未知', localSearchFieldOf('foo') == null);
  _check('字段 空串', localSearchFieldOf('  ') == null);

  _check('中文名 artist', localSearchFieldLabel(LocalSearchField.artist) == '歌手');
  _check('中文名 album', localSearchFieldLabel(LocalSearchField.album) == '专辑');
  _check('中文名 title', localSearchFieldLabel(LocalSearchField.title) == '标题');
  _check('中文名 folder', localSearchFieldLabel(LocalSearchField.folder) == '文件夹');
  _check('中文名 genre', localSearchFieldLabel(LocalSearchField.genre) == '流派');
  _check('中文名 format', localSearchFieldLabel(LocalSearchField.format) == '格式');
  _check('中文名 year', localSearchFieldLabel(LocalSearchField.year) == '年份');
  _check('规范名 artist', localSearchFieldCanonical(LocalSearchField.artist) == 'artist');
  _check('规范名 album', localSearchFieldCanonical(LocalSearchField.album) == 'album');
  _check('规范名 title', localSearchFieldCanonical(LocalSearchField.title) == 'title');
  _check('规范名 folder', localSearchFieldCanonical(LocalSearchField.folder) == 'folder');
  _check('规范名 genre', localSearchFieldCanonical(LocalSearchField.genre) == 'genre');
  _check('规范名 format', localSearchFieldCanonical(LocalSearchField.format) == 'format');
  _check('规范名 year', localSearchFieldCanonical(LocalSearchField.year) == 'year');

  // ------------------------------------------------------------ 帮助文档
  _check('字段文档 7 项', kLocalSearchFieldDocs.length == 7);
  _check('字段文档覆盖全字段',
      kLocalSearchFieldDocs.map((e) => e.field).toSet().length == 7);
  _check('字段文档顺序固定',
      kLocalSearchFieldDocs.first.field == LocalSearchField.artist &&
          kLocalSearchFieldDocs.last.field == LocalSearchField.year);
  _check('字段文档别名非空',
      kLocalSearchFieldDocs.every((e) => e.aliases.trim().isNotEmpty));
  _check('字段文档说明非空',
      kLocalSearchFieldDocs.every((e) => e.description.trim().isNotEmpty));
  _check('字段文档别名可解析',
      kLocalSearchFieldDocs.every((e) =>
          e.aliases.split('/').every((a) => localSearchFieldOf(a) == e.field)));
  _check('示例 6 条', kLocalSearchExamples.length == 6);
  _check('示例说明非空',
      kLocalSearchExamples.every((e) => e.note.trim().isNotEmpty));
  _check('示例查询可解析且命中样例',
      kLocalSearchExamples.every((e) => _m(e.query, _night)),
      kLocalSearchExamples.map((e) => '${e.query}:${_m(e.query, _night)}').join('; '));

  // ------------------------------------------------------------ 解析：基础
  _check('空输入 isEmpty', _p('').isEmpty);
  _check('空输入非 hasFilters', !_p('').hasFilters);
  _check('空白输入 isEmpty', _p('   \t\n ').isEmpty);
  _check('全角空格输入 isEmpty', _p('\u3000\u3000').isEmpty);
  final plain = _p('夜航 林火');
  _check('普通词 2 条', plain.terms.length == 2);
  _check('普通词无字段', plain.terms.every((t) => t.field == null));
  _check('普通词保留原大小写', _p('Night FLAC').terms.map((t) => t.value).join('|') == 'Night|FLAC');
  _check('普通词 lower', plain.terms.first.lower == '夜航');
  _check('普通词非过滤', !plain.hasFilters);
  _check('普通词非排除', !plain.hasExclusions);
  _check('raw 保留原输入', _p('  歌手:林火  ').raw == '  歌手:林火  ');

  final oneField = _p('歌手:林火');
  _check('字段单条', oneField.terms.length == 1);
  _check('字段类型', oneField.terms.first.field == LocalSearchField.artist);
  _check('字段值', oneField.terms.first.value == '林火');
  _check('字段 hasFilters', oneField.hasFilters);
  _check('字段非排除', !oneField.hasExclusions);
  _check('字段 filters 长度', oneField.filterCount == 1);
  _check('字段 全角冒号', _p('歌手：林火').terms.first.field == LocalSearchField.artist);
  _check('字段 全角冒号值', _p('歌手：林火').terms.first.value == '林火');
  _check('字段 大小写无关', _p('FORMAT:FLAC').terms.first.field == LocalSearchField.format);
  _check('字段 值大小写保留', _p('FORMAT:FLAC').terms.first.value == 'FLAC');
  _check('字段前空白', _p('  专辑:夜航').terms.first.value == '夜航');
  _check('字段间全角空格', _p('歌手:林火\u3000格式:flac').terms.length == 2);
  _check('字段后空白', _p('  格式:flac   ').terms.first.value == 'flac');
  _check('空字段值忽略', _p('歌手:').isEmpty);
  _check('空字段值后跟条件', _p('歌手: 格式:flac').terms.length == 1 &&
      _p('歌手: 格式:flac').terms.first.field == LocalSearchField.format);
  _check('空引号字段忽略', _p('歌手:""').isEmpty);
  _check('空中文引号字段忽略', _p('歌手:“”').isEmpty);
  _check('空引号后跟条件', _p('歌手:"" 格式:flac').terms.length == 1);
  _check('孤立减号忽略', _p('-').isEmpty);
  _check('孤立减号加空格忽略', _p('-   歌手:林火').terms.length == 1 &&
      !_p('-   歌手:林火').terms.first.exclude);
  _check('减号后字段排除', _p('-歌手:林火').terms.first.exclude);
  _check('减号后字段类型', _p('-歌手:林火').terms.first.field == LocalSearchField.artist);
  _check('减号后字段值', _p('-歌手:林火').terms.first.value == '林火');
  _check('减号后普通词排除', _p('-林火').terms.first.exclude &&
      _p('-林火').terms.first.field == null);
  _check('双星减号', _p('--foo').terms.first.exclude &&
      _p('--foo').terms.first.value == '-foo');
  _check('hasExclusions', _p('歌手:林火 -格式:mp3').hasExclusions);

  // ------------------------------------------------------------ 解析：引号与特殊字符
  final quoted = _p('专辑:"夜航 精选"');
  _check('引号值含空格', quoted.terms.first.value == '夜航 精选');
  _check('引号字段正确', quoted.terms.first.field == LocalSearchField.album);
  _check('中文弯引号', _p('专辑:“夜航 精选”').terms.first.value == '夜航 精选');
  _check('中文开引号英文闭引号', _p('专辑:“夜航 精选"').terms.first.value == '夜航 精选');
  _check('英文开引号中文闭引号', _p('专辑:"夜航 精选”').terms.first.value == '夜航 精选');
  _check('转义双引号', _p(r'标题:"夜\"航"').terms.first.value == '夜"航');
  _check('Windows 路径反斜杠保留',
      _p(r'文件夹:"D:\Music\夜航"').terms.first.value == r'D:\Music\夜航');
  _check('转义反斜杠', _p(r'文件夹:"D:\\Music"').terms.first.value == r'D:\Music');
  _check('紧邻引号后跟词', _p('专辑:"夜航" 林火').terms.map((t) => t.value).join('|') == '夜航|林火');
  _check('未闭合引号读到行尾', _p('专辑:"夜航 精选').terms.first.value == '夜航 精选');
  _check('普通词引号', _p('"夜航 精选"').terms.first.value == '夜航 精选');
  _check('普通词引号无字段', _p('"夜航 精选"').terms.first.field == null);
  _check('中文引号普通词', _p('“夜航 精选”').terms.first.value == '夜航 精选');
  _check('排除引号普通词', _p('-"夜 航"').terms.first.exclude &&
      _p('-"夜 航"').terms.first.value == '夜 航');
  _check('排除中文引号普通词', _p('-“夜 航”').terms.first.exclude &&
      _p('-“夜 航”').terms.first.value == '夜 航');
  _check('未知字段按普通词', _p('foo:bar').terms.first.field == null &&
      _p('foo:bar').terms.first.value == 'foo:bar');
  _check('URL 按普通词', _p('http://x.test/a').terms.first.field == null &&
      _p('http://x.test/a').terms.first.value == 'http://x.test/a');
  _check('多条件混合', _p('歌手:林火 专辑:"夜航 精选" -格式:mp3').terms.length == 3);
  _check('多条件混合第一个', _p('歌手:林火 专辑:"夜航 精选" -格式:mp3').terms[0].field == LocalSearchField.artist);
  _check('多条件混合第二个', _p('歌手:林火 专辑:"夜航 精选" -格式:mp3').terms[1].value == '夜航 精选');
  _check('多条件混合第三个排除', _p('歌手:林火 专辑:"夜航 精选" -格式:mp3').terms[2].exclude &&
      _p('歌手:林火 专辑:"夜航 精选" -格式:mp3').terms[2].field == LocalSearchField.format);
  _check('等号不是字段', _p('歌手=林火').terms.first.field == null);
  _check('冒号在值里保留', _p('标题:a:b').terms.first.value == 'a:b');

  // ------------------------------------------------------------ 摘要
  _check('摘要 空', localSearchFilterSummary(_p('')) == '');
  _check('摘要 普通词为空', localSearchFilterSummary(_p('夜航 林火')) == '');
  _check('摘要 单字段', localSearchFilterSummary(_p('歌手:林火')) == '歌手=林火');
  _check('摘要 多字段', localSearchFilterSummary(_p('歌手:林火 专辑:"夜航 精选"')) ==
      '歌手=林火 | 专辑=夜航 精选');
  _check('摘要 排除', localSearchFilterSummary(_p('歌手:林火 -格式:MP3')) ==
      '歌手=林火 | -格式=MP3');
  _check('摘要 不含普通词', localSearchFilterSummary(_p('夜航 歌手:林火')) == '歌手=林火');
  _check('摘要 全角冒号', localSearchFilterSummary(_p('流派：民谣')) == '流派=民谣');

  // ------------------------------------------------------------ 匹配：普通词
  _check('空查询命中夜航', _m('', _night));
  _check('空查询命中雨落', _m('   ', _rain));
  _check('匹配标题', _m('夜航', _night));
  _check('匹配歌手', _m('林火', _night));
  _check('匹配专辑', _m('雨季', _rain));
  _check('匹配专辑艺术家', _m('林火乐队', _night));
  _check('匹配次位歌手', _m('阿青', _rain));
  _check('匹配文件名', _m('02 - 雨落', _rain));
  _check('普通词大小写无关', _m('lin', _rain));
  _check('普通词大写', _m('LIN', _rain));
  _check('普通词 AND 命中', _m('夜航 林火', _night));
  _check('普通词 AND 未命中', !_m('夜航 阿青', _night));
  _check('普通词不搜流派', !_m('民谣', _night));
  _check('普通词不搜目录', !_m('Music', _night));
  _check('普通词也搜文件名扩展名', _m('flac', _night));
  _check('普通词无结果', !_m('不存在的词', _night));
  _check('排除普通词 命中被排除', !_m('-林火', _night));
  _check('排除普通词 未命中保留', _m('-林火', _rain));
  _check('排除普通词+普通词', _m('-林火 雨季', _rain));
  _check('排除普通词+普通词 被排除', !_m('-雨落 阿青', _rain));
  _check('排除文件名词', !_m('-02 - 雨落', _rain));

  // ------------------------------------------------------------ 匹配：字段
  _check('歌手 主歌手', _m('歌手:林火', _night));
  _check('歌手 次位歌手', _m('歌手:Lin', _rain));
  _check('歌手 大小写', _m('歌手:lin', _rain));
  _check('歌手 专辑艺术家', _m('歌手:林火乐队', _night));
  _check('歌手 片段', _m('歌手:乐队', _night));
  _check('歌手 未命中', !_m('歌手:民谣', _night));
  _check('歌手 不存在', !_m('歌手:没人', _night));
  _check('歌手 全角冒号', _m('歌手：林火', _night));
  _check('专辑 片段', _m('专辑:夜航', _night));
  _check('专辑 引号空格', _m('专辑:"夜航 精选"', _night));
  _check('专辑 中文引号', _m('专辑：“夜航 精选”', _night));
  _check('专辑 未命中标题词', !_m('专辑:雨落', _night));
  _check('专辑 未命中轨道', !_m('专辑:夜航', _rain));
  _check('标题 命中', _m('标题:夜航', _night));
  _check('标题 不搜专辑', !_m('标题:精选', _night));
  _check('标题 不搜歌手', !_m('标题:林火', _night));
  _check('标题 雨落', _m('标题:雨落', _rain));
  _check('标题 空扩展曲', _m('标题:无扩展', _noExt));
  _check('文件夹 片段 Windows', _m('文件夹:夜航', _night));
  _check('文件夹 Windows 正斜杠', _m(r'文件夹:D:/Music/夜航', _night));
  _check('文件夹 Windows 正反斜杠混用', _m(r'目录:d:\music/夜航', _night));
  _check('文件夹 大小写无关', _m('folder:MUSIC', _night));
  _check('文件夹 Unix', _m('目录:/home/u/music', _rain));
  _check('文件夹 Unix 尾段', _m('目录:Rain', _rain));
  _check('文件夹 未命中', !_m('目录:夜航', _rain));
  _check('文件夹 不搜文件名', !_m('文件夹:01 - 夜航', _night));
  _check('文件夹 引号 Windows 路径', _m(r'文件夹:"D:\Music\夜航"', _night));
  _check('流派 命中', _m('流派:民谣', _night));
  _check('流派 片段命中', _m('流派:流', _rain));
  _check('流派 片段未命中', !_m('流派:流', _night));
  _check('流派 大小写', _m('流派:rock', _rock));
  _check('流派 未命中', !_m('流派:爵士', _night));
  _check('格式 flac', _m('格式:flac', _night));
  _check('格式 FLAC 大写值', _m('格式:FLAC', _night));
  _check('格式 .flac 带点', _m('格式:.flac', _night));
  _check('格式 .FLAC 大写带点', _m('格式:.FLAC', _night));
  _check('格式 flac 不命中 mp3', !_m('格式:flac', _rain));
  _check('格式 mp3 命中大写扩展', _m('格式:mp3', _rain));
  _check('格式 MP3 大写', _m('格式:MP3', _rain));
  _check('格式 wav 命中', _m('格式:wav', _rock));
  _check('格式 片段不命中', !_m('格式:mp', _rain));
  _check('格式 无扩展不命中', !_m('格式:mp3', _noExt));
  _check('格式 空字段忽略后按全部',
      _m('格式: 夜航', _night) && !_m('格式: 夜航', _rain));
  _check('年份 2026', _m('年份:2026', _night));
  _check('年份 英文别名', _m('year:2026', _sea));
  _check('年份 2025', _m('年份:2025', _rain));
  _check('年份 2025 不命中 2026', !_m('年份:2025', _night));
  _check('年份 未知 0 不命中', !_m('年份:0', _rock));
  _check('年份 非数字不命中', !_m('年份:abc', _night));
  _check('年份 小数不命中', !_m('年份:2026.0', _night));
  _check('年份 多条件矛盾', !_m('年份:2026 年份:2025', _night));

  // ------------------------------------------------------------ 匹配：组合
  _check('组合 歌手+格式', _m('歌手:林火 格式:flac', _night));
  _check('组合 歌手+格式 不命中',
      !_m('歌手:林火 格式:flac', _rain));
  _check('组合 同字段 AND', _m('歌手:林火 歌手:乐队', _night));
  _check('组合 同字段 AND 不命中', !_m('歌手:林火 歌手:阿青', _night));
  _check('组合 排除格式保留同歌手', _m('歌手:林火 -格式:mp3', _night));
  _check('组合 排除格式不保留未命中歌手', !_m('歌手:林火 -格式:mp3', _sea));
  _check('组合 排除歌手+格式 flac', _m('-歌手:林火 格式:flac', _sea));
  _check('组合 排除歌手+格式 不命中', !_m('-歌手:林火 格式:flac', _night));
  _check('组合 排除歌手 保留其他', _m('-歌手:林火', _sea));
  _check('组合 排除歌手 排除命中', !_m('-歌手:林火', _night));
  _check('组合 普通词+字段', _m('夜航 格式:flac', _night));
  _check('组合 普通词+字段 不命中', !_m('夜航 格式:flac', _sea));
  _check('组合 字段+排除普通词', _m('格式:flac -夜航', _sea));
  _check('组合 字段+排除普通词 不命中', !_m('格式:flac -夜航', _night));
  _check('组合 年份+流派', _m('年份:2026 流派:民谣', _sea));
  _check('组合 年份+流派 不命中', !_m('年份:2026 流派:民谣', _rain));
  _check('组合 文件夹+年份', _m(r'文件夹:D:\Music 年份:2026', _night));
  _check('组合 文件夹+年份 不命中', !_m(r'文件夹:D:\Music 年份:2026', _sea));
  _check('组合 标题+排除歌手', _m('标题:夜航 -歌手:别人', _night));
  _check('组合 多词排除', !_m('歌手:林火 -格式:flac -年份:2025', _night));
  _check('组合 三字段', _m('歌手:林火 专辑:"夜航 精选" 年份:2026', _night));

  // ------------------------------------------------------------ 汇总
  print('PASS_TOTAL=$_pass FAIL_TOTAL=$_fail');
  if (_fail > 0) {
    throw StateError('verify_local_search: $_fail 项失败');
  }
}