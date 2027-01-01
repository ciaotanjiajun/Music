/// 本地歌词文件关联自检（续83，纯 Dart）。
///
/// 用法（在 src 目录）：`dart run tool\verify_lyric_file.dart`
library;

import 'dart:convert';
import 'dart:io';

import 'package:music/src/library/local_lyrics.dart';
import 'package:music/src/library/lyric_file.dart';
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

List<int> _b(String s) => utf8.encode(s);
List<int> _utf16le(String s) {
  final out = <int>[0xFF, 0xFE];
  for (final u in s.codeUnits) {
    out.add(u & 0xFF);
    out.add((u >> 8) & 0xFF);
  }
  return out;
}

List<int> _utf16be(String s) {
  final out = <int>[0xFE, 0xFF];
  for (final u in s.codeUnits) {
    out.add((u >> 8) & 0xFF);
    out.add(u & 0xFF);
  }
  return out;
}

Future<void> main() async {
  RustCore.ensureCoreAvailable();
  // 扩展名 / 路径
  _check('ext .lrc', lyricFileExtension(r'D:\Music\a.lrc') == '.lrc');
  _check('ext .LRC 小写归一', lyricFileExtension('/m/a.LRC') == '.lrc');
  _check('ext .txt', lyricFileExtension('a.txt') == '.txt');
  _check('ext 无扩展名', lyricFileExtension('a') == '');
  _check('ext 结尾点', lyricFileExtension('a.') == '');
  _check('ext 隐藏文件不算扩展名', lyricFileExtension('.lrc') == '');
  _check('ext mp3', lyricFileExtension('a.mp3') == '.mp3');
  _check('支持 .lrc', isSupportedLyricPath(r'C:\x\a.lrc'));
  _check('支持 .TXT', isSupportedLyricPath('/x/a.TXT'));
  _check('不支持 .mp3', !isSupportedLyricPath('a.mp3'));
  _check('不支持空路径', !isSupportedLyricPath(''));
  _check('文件名 Windows', lyricFileName(r'C:\Music\夜航\a.lrc') == 'a.lrc');
  _check('文件名 Unix', lyricFileName('/home/u/a.txt') == 'a.txt');
  _check('文件名 裸名', lyricFileName('a.lrc') == 'a.lrc');
  _check('文件名 空串', lyricFileName('   ') == '');
  _check('父目录 Windows', lyricParentDir(r'C:\Music\a.lrc') == r'C:\Music');
  _check('父目录 Unix', lyricParentDir('/m/a.lrc') == '/m');
  _check('父目录 裸名', lyricParentDir('a.lrc') == '');
  _check('父目录 根', lyricParentDir('/a.lrc') == '/');
  _check('同名 lrc Windows',
      sidecarLyricPath(r'D:\Music\02 - 夜航.flac') == r'D:\Music\02 - 夜航.lrc');
  _check('同名 lrc Unix', sidecarLyricPath('/m/a.mp3') == '/m/a.lrc');
  _check('同名 lrc 裸名', sidecarLyricPath('a.mp3') == 'a.lrc');
  _check('同名 lrc 无扩展名', sidecarLyricPath('song') == '');
  _check('同名 lrc 点开头', sidecarLyricPath('.hidden') == '');
  _check('同名 lrc 空路径', sidecarLyricPath('  ') == '');
  _check('同名 lrc 带点目录',
      sidecarLyricPath(r'D:\a.b\song.mp3') == r'D:\a.b\song.lrc');

  // 解码
  _check('解码空字节', decodeLyricBytes(const []) == '');
  _check('解码 UTF-8', decodeLyricBytes(_b('[00:01]你好')) == '[00:01]你好');
  _check('解码 UTF-8 BOM',
      decodeLyricBytes([0xEF, 0xBB, 0xBF, ..._b('歌词')]) == '歌词');
  _check('解码 UTF-16LE BOM', decodeLyricBytes(_utf16le('你好')) == '你好');
  _check('解码 UTF-16BE BOM', decodeLyricBytes(_utf16be('你好')) == '你好');
  _check('解码 UTF-16LE 奇数尾字节', decodeLyricBytes([0xFF, 0xFE, 0x60, 0x4F, 0x00]) == '你');
  _check('解码坏字节不抛异常', decodeLyricBytes([0xFF, 0x61, 0x62]).isNotEmpty);
  final malformed = decodeLyricBytes([0xE4, 0xBD]);
  _check('解码非 UTF-8 容错', malformed.isNotEmpty);

  // 文案
  for (final issue in LyricFileIssue.values) {
    _check('问题文案 ${issue.name}', lyricFileIssueMessage(issue).isNotEmpty);
  }
  _check('来源文案 custom', lyricOriginLabel(LyricOrigin.custom) == '自定义歌词文件');
  _check('来源文案 sidecar', lyricOriginLabel(LyricOrigin.sidecar) == '同名 .lrc');
  _check('来源文案 embedded', lyricOriginLabel(LyricOrigin.embedded) == '内嵌歌词');
  _check('来源文案 none', lyricOriginLabel(LyricOrigin.none) == '暂无歌词');

  // 读盘校验
  final dir = await Directory.systemTemp.createTemp('music_lyric_file_');
  try {
    final audio = '${dir.path}${Platform.pathSeparator}song.mp3';
    final goodLrc = File('${dir.path}${Platform.pathSeparator}good.lrc');
    await goodLrc.writeAsString('[00:01]第一句\n[00:03]第二句');
    final goodTxt = File('${dir.path}${Platform.pathSeparator}good.TXT');
    await goodTxt.writeAsString('第一句\n第二句');
    final utf16 = File('${dir.path}${Platform.pathSeparator}utf16.lrc');
    await utf16.writeAsBytes(_utf16le('[00:02]UTF16 歌词'));
    final badExt = File('${dir.path}${Platform.pathSeparator}notes.md');
    await badExt.writeAsString('歌词');
    final empty = File('${dir.path}${Platform.pathSeparator}empty.lrc');
    await empty.writeAsBytes(const []);
    final blank = File('${dir.path}${Platform.pathSeparator}blank.lrc');
    await blank.writeAsString('  \r\n\t  ');
    final big = File('${dir.path}${Platform.pathSeparator}big.lrc');
    await big.writeAsBytes(List<int>.filled(kLyricFileMaxBytes + 1, 0x61));
    final sub = Directory('${dir.path}${Platform.pathSeparator}dir.lrc');
    await sub.create();

    final rEmptyPath = await readLyricFile('   ');
    _check('读盘 空路径', rEmptyPath.issue == LyricFileIssue.emptyPath);
    final rUnsupported = await readLyricFile(badExt.path);
    _check('读盘 不支持扩展名', rUnsupported.issue == LyricFileIssue.unsupportedFormat);
    final rMissing = await readLyricFile(
        '${dir.path}${Platform.pathSeparator}missing.lrc');
    _check('读盘 文件不存在', rMissing.issue == LyricFileIssue.missingFile);
    final rDir = await readLyricFile(sub.path);
    _check('读盘 目录', rDir.issue == LyricFileIssue.isDirectory);
    final rZero = await readLyricFile(empty.path);
    _check('读盘 空文件', rZero.issue == LyricFileIssue.emptyFile);
    final rBlank = await readLyricFile(blank.path);
    _check('读盘 纯空白', rBlank.issue == LyricFileIssue.blankText);
    final rBig = await readLyricFile(big.path);
    _check('读盘 超限', rBig.issue == LyricFileIssue.tooLarge);
    _check('读盘 超限带尺寸', rBig.sizeBytes == kLyricFileMaxBytes + 1);
    final rGood = await readLyricFile(goodLrc.path);
    _check('读盘 正常 lrc', rGood.issue == LyricFileIssue.none && rGood.text.contains('第一句'));
    _check('读盘 正常带尺寸', rGood.sizeBytes == await goodLrc.length());
    final rTxt = await readLyricFile('  ${goodTxt.path}  ');
    _check('读盘 正常 txt 且 trim 路径',
        rTxt.issue == LyricFileIssue.none && rTxt.text.contains('第二句'));
    final rUtf16 = await readLyricFile(utf16.path);
    _check('读盘 UTF-16LE',
        rUtf16.issue == LyricFileIssue.none && rUtf16.text == '[00:02]UTF16 歌词');

    // 绑定映射
    _check('绑定 解码 null 空', decodeLyricBindings(null).isEmpty);
    _check('绑定 解码空串', decodeLyricBindings('   ').isEmpty);
    _check('绑定 解码坏 JSON', decodeLyricBindings('{oops').isEmpty);
    _check('绑定 解码数组', decodeLyricBindings('[]').isEmpty);
    final decoded = decodeLyricBindings(jsonEncode({
      ' $audio ': '  ${goodLrc.path} ',
      ' ': goodLrc.path,
      'b.mp3': '',
      'c.mp3': badExt.path,
      'd.mp3': 12,
      'e.mp3': goodTxt.path,
    }));
    _check('绑定 解码有效条数 2', decoded.length == 2, 'len=${decoded.length}');
    _check('绑定 解码 trim 键值', lyricPathForBinding(decoded, audio) == goodLrc.path);
    _check('绑定 查无返回空', lyricPathForBinding(decoded, 'none.mp3').isEmpty);
    _check('绑定 空音频返回空', lyricPathForBinding(decoded, '  ').isEmpty);
    _check('绑定 键 trim', lyricBindingKey('  a.mp3 ') == 'a.mp3');

    final base = <String, String>{'b.mp3': '/x/b.lrc', 'a.mp3': '/x/a.lrc'};
    final enc = encodeLyricBindings(base);
    _check('绑定 编码键排序', enc.indexOf('a.mp3') < enc.indexOf('b.mp3'));
    _check('绑定 编码可回读', decodeLyricBindings(enc)['a.mp3'] == '/x/a.lrc');
    _check('绑定 编码过滤不支持', !encodeLyricBindings({'a.mp3': 'x.md'}).contains('a.mp3'));
    _check('绑定 编码过滤空值', encodeLyricBindings({'a.mp3': '  '}) == '{}');
    final with1 = withLyricBinding(base, 'c.mp3', ' /x/c.txt ');
    _check('绑定 写入新键', lyricPathForBinding(with1, 'c.mp3') == '/x/c.txt');
    _check('绑定 写入不改原表', !base.containsKey('c.mp3'));
    final withBad = withLyricBinding(base, 'c.mp3', '/x/c.md');
    _check('绑定 写入拒绝不支持', lyricPathForBinding(withBad, 'c.mp3').isEmpty);
    _check('绑定 写入拒绝空音频', withLyricBinding(base, '  ', '/x/c.lrc').length == 2);
    _check('绑定 写入拒绝空歌词', withLyricBinding(base, 'c.mp3', '  ').length == 2);
    final without = withoutLyricBinding(base, 'a.mp3');
    _check('绑定 移除', !without.containsKey('a.mp3') && without.length == 1);
    _check('绑定 移除不改原表', base.length == 2);
    _check('绑定 移除不存在', withoutLyricBinding(base, 'z.mp3').length == 2);

    // LocalLyrics 优先级 / 回退 / inspect
    final audioBase = '${dir.path}${Platform.pathSeparator}track.mp3';
    final sidecar = File('${dir.path}${Platform.pathSeparator}track.lrc');
    await sidecar.writeAsString('[00:05]同名歌词');
    final custom = File('${dir.path}${Platform.pathSeparator}custom.lrc');
    await custom.writeAsString('[00:01]自定义歌词');
    final custom2 = File('${dir.path}${Platform.pathSeparator}custom2.txt');
    await custom2.writeAsString('另一份纯文本');

    LocalLyrics.clear();
    final viaSide = await LocalLyrics.load(audioBase);
    _check('LocalLyrics 默认读同名 lrc', viaSide.contains('同名歌词'));
    final viaCustom = await LocalLyrics.load(audioBase, customPath: custom.path);
    _check('LocalLyrics 自定义优先', viaCustom.contains('自定义歌词'));
    final viaMissing = await LocalLyrics.load(audioBase,
        customPath: '${dir.path}${Platform.pathSeparator}nope.lrc');
    _check('LocalLyrics 自定义丢失回退同名', viaMissing.contains('同名歌词'));
    final viaEmptyCustom =
        await LocalLyrics.load(audioBase, customPath: empty.path);
    _check('LocalLyrics 空自定义回退同名', viaEmptyCustom.contains('同名歌词'));
    final viaSwitch = await LocalLyrics.load(audioBase, customPath: custom2.path);
    _check('LocalLyrics 不同自定义路径不串缓存', viaSwitch.contains('另一份纯文本'));
    LocalLyrics.clear();

    final infoCustom = await LocalLyrics.inspect(audioBase, customPath: custom.path);
    _check('inspect 自定义来源', infoCustom.origin == LyricOrigin.custom);
    _check('inspect 自定义路径', infoCustom.path == custom.path);
    _check('inspect 自定义无问题', infoCustom.customIssue == null);
    _check('inspect 自定义有绑定', infoCustom.hasCustomBinding);
    final infoMissing = await LocalLyrics.inspect(audioBase,
        customPath: '${dir.path}${Platform.pathSeparator}nope.lrc');
    _check('inspect 自定义丢失回退同名', infoMissing.origin == LyricOrigin.sidecar);
    _check('inspect 丢失路径', infoMissing.path == sidecar.path);
    _check('inspect 保留绑定路径', infoMissing.customPath.endsWith('nope.lrc'));
    _check('inspect 丢失问题', infoMissing.customIssue == LyricFileIssue.missingFile);
    _check('inspect 丢失仍算绑定过', infoMissing.hasCustomBinding);
    final infoBadExt = await LocalLyrics.inspect(audioBase, customPath: badExt.path);
    _check('inspect 不支持扩展名',
        infoBadExt.customIssue == LyricFileIssue.unsupportedFormat);
    final infoBlank = await LocalLyrics.inspect(audioBase, customPath: blank.path);
    _check('inspect 空白自定义', infoBlank.customIssue == LyricFileIssue.blankText);

    final noSideAudio = '${dir.path}${Platform.pathSeparator}noside.mp3';
    final infoNone = await LocalLyrics.inspect(noSideAudio);
    _check('inspect 无任何歌词', infoNone.origin == LyricOrigin.none);
    _check('inspect 无来源无路径', infoNone.path.isEmpty);
    _check('inspect 无来源无绑定', !infoNone.hasCustomBinding);
    _check('inspect 无来源无问题', infoNone.customIssue == null);

    final blankSideAudio = '${dir.path}${Platform.pathSeparator}blanktrack.mp3';
    await File('${dir.path}${Platform.pathSeparator}blanktrack.lrc')
        .writeAsString('   \n');
    final infoBlankSide = await LocalLyrics.inspect(blankSideAudio);
    _check('inspect 空白同名 lrc 不算来源', infoBlankSide.origin == LyricOrigin.none);
  } finally {
    try {
      await dir.delete(recursive: true);
    } catch (_) {}
  }

  print('PASS_TOTAL=$_pass FAIL_TOTAL=$_fail');
  if (_fail > 0) exitCode = 1;
}