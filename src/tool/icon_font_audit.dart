// 图标字体审计：源码里用到的 `Icons.*` 是否都在随包的字体子集里。
//
// 为什么需要它：`flutter_assets` 的 MaterialIcons 是树摇产物，缺码位时界面上
// **不报错、不画方框，只是那块地方空着**（2026-12-14 两次踩到：账号块的云朵图标、
// 本地曲库空态的大图标）。肉眼看截图才发现，等于把检查成本摊给了每次发版。
//
// 做法：读 TrueType/OpenType 的 `cmap`（format 4 与 format 12）拿到字体覆盖的码位，
// 再从 Flutter SDK 的 `icons.dart` 里取「图标名 → 码位」（这是唯一权威口径，
// `codepoints` 那张表要靠 `_baseline` 猜后缀，容易猜错），最后对源码里的
// `Icons.<name>` 逐个核对。
//
// 用法：
//   cd src
//   dart run tool\icon_font_audit.dart                 # 默认审 程序\data\flutter_assets\fonts\...
//   dart run tool\icon_font_audit.dart --font <otf> [--lib <目录>] [--icons <icons.dart>]
// 退出码 0 = 全覆盖；1 = 有缺失或文件读不到。

import 'dart:io';
import 'dart:typed_data';

/// cmap 里所有能映射到非 0 glyph 的码位。
Set<int> parseCmap(ByteData bytes) {
  if (bytes.lengthInBytes < 12) throw const FormatException('文件太小，不像 sfnt 字体');
  final numTables = _u16(bytes, 4);
  int? cmapOffset;
  for (var i = 0; i < numTables; i++) {
    final rec = 12 + i * 16;
    if (rec + 16 > bytes.lengthInBytes) break;
    final tag = String.fromCharCodes([
      bytes.getUint8(rec),
      bytes.getUint8(rec + 1),
      bytes.getUint8(rec + 2),
      bytes.getUint8(rec + 3),
    ]);
    if (tag == 'cmap') {
      cmapOffset = bytes.getUint32(rec + 8);
      break;
    }
  }
  if (cmapOffset == null) throw const FormatException('没有 cmap 表');
  final cmapBase = cmapOffset;

  final nSub = _u16(bytes, cmapBase + 2);
  final subs = <(int, int, int)>[];
  for (var i = 0; i < nSub; i++) {
    final rec = cmapBase + 4 + i * 8;
    subs.add((
      _u16(bytes, rec),
      _u16(bytes, rec + 2),
      cmapBase + bytes.getUint32(rec + 4),
    ));
  }
  // 优先 Unicode 全字符集（3/10、0/*），其次 BMP（3/1）。
  subs.sort((a, b) {
    int rank((int, int, int) t) {
      final (p, e, _) = t;
      if (p == 3 && e == 10) return 0;
      if (p == 0) return 1;
      if (p == 3 && e == 1) return 2;
      return 3;
    }

    return rank(a).compareTo(rank(b));
  });

  final out = <int>{};
  for (final (_, _, off) in subs) {
    if (off + 4 > bytes.lengthInBytes) continue;
    final format = _u16(bytes, off);
    if (format == 12) {
      _readFormat12(bytes, off, out);
    } else if (format == 4) {
      _readFormat4(bytes, off, out);
    }
  }
  if (out.isEmpty) throw const FormatException('cmap 里没读到任何码位');
  return out;
}

int _u16(ByteData b, int o) => b.getUint16(o);

void _readFormat12(ByteData b, int off, Set<int> out) {
  final nGroups = b.getUint32(off + 12);
  for (var g = 0; g < nGroups; g++) {
    final rec = off + 16 + g * 12;
    if (rec + 12 > b.lengthInBytes) break;
    final start = b.getUint32(rec);
    final end = b.getUint32(rec + 4);
    final startGlyph = b.getUint32(rec + 8);
    if (end - start > 0x20000) continue; // 坏数据，跳过
    for (var cp = start; cp <= end; cp++) {
      if (startGlyph + (cp - start) != 0) out.add(cp);
    }
  }
}

void _readFormat4(ByteData b, int off, Set<int> out) {
  final segCountX2 = _u16(b, off + 6);
  final segCount = segCountX2 ~/ 2;
  final endBase = off + 14;
  final startBase = endBase + segCountX2 + 2; // 跳过 reservedPad
  final deltaBase = startBase + segCountX2;
  final rangeBase = deltaBase + segCountX2;
  for (var s = 0; s < segCount; s++) {
    final end = _u16(b, endBase + s * 2);
    final start = _u16(b, startBase + s * 2);
    final delta = b.getInt16(deltaBase + s * 2);
    final rangeOff = _u16(b, rangeBase + s * 2);
    if (start > end) continue;
    for (var cp = start; cp <= end; cp++) {
      int glyph;
      if (rangeOff == 0) {
        glyph = (cp + delta) & 0xffff;
      } else {
        final idx = rangeBase + s * 2 + rangeOff + (cp - start) * 2;
        if (idx + 2 > b.lengthInBytes) continue;
        glyph = _u16(b, idx);
        if (glyph != 0) glyph = (glyph + delta) & 0xffff;
      }
      if (glyph != 0) out.add(cp);
    }
  }
}

/// 从 Flutter 的 `icons.dart` 里取「图标名 → 码位」。
Map<String, int> parseIconsDart(String source) {
  final out = <String, int>{};
  final re = RegExp(
    r'static\s+const\s+IconData\s+([A-Za-z0-9_]+)\s*=\s*IconData\(\s*0x([0-9a-fA-F]+)',
  );
  for (final m in re.allMatches(source)) {
    out[m.group(1)!] = int.parse(m.group(2)!, radix: 16);
  }
  return out;
}

/// Flutter Material 组件内部隐式使用、不会以 `Icons.xxx` 出现在业务源码里的图标。
/// 少这些不会让代码报错，但运行时会画空白（例如 AppBar 默认返回键、PopupMenuButton
/// 默认的 more 图标）。`_setup\make_icon_font.ps1` 的 `$extra` 必须与这里保持同步。
const List<String> sdkImplicitIconNames = <String>[
  'notifications_active_rounded',
  'arrow_back', 'arrow_back_ios_new_rounded', 'arrow_back_ios', 'arrow_back_rounded',
  'arrow_forward', 'arrow_forward_ios', 'arrow_drop_down', 'arrow_drop_up',
  'more_vert', 'more_horiz', 'more_vert_rounded', 'more_horiz_rounded',
  'close', 'menu', 'done', 'check', 'cancel', 'clear', 'expand_more',
  'chevron_left', 'chevron_right', 'drag_handle', 'edit', 'favorite',
  'search', 'share', 'ios_share', 'add_circle', 'person', 'question_mark',
  'support', 'keyboard_outlined', 'skip_next', 'skip_previous', 'delete', 'refresh',
];

/// 源码里出现的图标名（去重）；含 [sdkImplicitIconNames]。
Set<String> usedIconNames(String libDir) {
  final names = <String>{...sdkImplicitIconNames};
  final re = RegExp(r'Icons\.([a-z0-9_]+)');
  final dir = Directory(libDir);
  if (!dir.existsSync()) throw StateError('找不到源码目录：$libDir');
  for (final f in dir.listSync(recursive: true).whereType<File>()) {
    if (!f.path.endsWith('.dart')) continue;
    final text = f.readAsStringSync();
    for (final m in re.allMatches(text)) {
      names.add(m.group(1)!);
    }
  }
  return names;
}

/// 返回「用到了但字体里没有」的图标名（空集 = 全覆盖）。
List<String> audit({
  required Set<int> fontCodePoints,
  required Set<String> usedNames,
  required Map<String, int> iconsByName,
}) {
  final missing = <String>[];
  for (final n in usedNames.toList()..sort()) {
    final cp = iconsByName[n];
    if (cp == null) {
      missing.add('$n（icons.dart 里没有这个名字）');
      continue;
    }
    if (!fontCodePoints.contains(cp)) {
      missing.add('$n（0x${cp.toRadixString(16)}）');
    }
  }
  return missing;
}

String? _defaultFlutterRoot() {
  final env = Platform.environment['FLUTTER_ROOT'];
  return env == null || env.isEmpty ? null : env;
}

void main(List<String> args) {
  String? font;
  String? iconsDart;
  var libDir = 'lib';

  for (var i = 0; i < args.length; i++) {
    switch (args[i]) {
      case '--font':
        font = args[++i];
      case '--lib':
        libDir = args[++i];
      case '--icons':
        iconsDart = args[++i];
      default:
        stderr.writeln('未知参数：${args[i]}');
        exit(2);
    }
  }

  final root = _defaultFlutterRoot();
  if (root == null) {
    stderr.writeln('请设置 FLUTTER_ROOT 环境变量后重试');
    exit(2);
  }
  final sep = Platform.pathSeparator;
  iconsDart ??=
      '$root${sep}packages${sep}flutter${sep}lib${sep}src${sep}material${sep}icons.dart';
  font ??=
      '$root${sep}bin${sep}cache${sep}artifacts${sep}material_fonts${sep}materialicons-regular.otf';

  final fontFile = File(font);
  if (!fontFile.existsSync()) {
    stderr.writeln('找不到字体：${fontFile.absolute.path}');
    exit(2);
  }
  final iconsFile = File(iconsDart);
  if (!iconsFile.existsSync()) {
    stderr.writeln('找不到 icons.dart：${iconsDart}');
    exit(2);
  }

  final cmap = parseCmap(ByteData.sublistView(fontFile.readAsBytesSync()));
  final icons = parseIconsDart(iconsFile.readAsStringSync());
  final used = usedIconNames(libDir);
  final missing = audit(
    fontCodePoints: cmap,
    usedNames: used,
    iconsByName: icons,
  );

  final size = fontFile.lengthSync();
  stdout.writeln('字体：${fontFile.path}  ${size} B  码位 ${cmap.length} 个');
  stdout.writeln('源码：${used.length} 个图标名（icons.dart 共 ${icons.length} 个）');

  if (missing.isEmpty) {
    stdout.writeln('PASS  用到的图标全部在字体里');
    exit(0);
  }
  stdout.writeln('FAIL  ${missing.length} 个图标缺码位，界面会是空白：');
  for (final m in missing) {
    stdout.writeln('  - $m');
  }
  stdout.writeln('修法：_setup\\make_icon_font.ps1 重生成字体（或用 -Deploy 覆盖部署点）。');
  exit(1);
}