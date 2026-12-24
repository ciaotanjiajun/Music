// 2026-12-24 品牌图标一致性回归：
// 1. Linux/Flutter 静态应用图标 src/assets/app_icon.png 使用浅紫底 #EADDFF + 深藕荷音符 #625B71；
// 2. Windows app_icon.ico 与 Android legacy mipmap 使用同一份浅紫品牌母版；
// 3. Android 8–11 静态日间颜色同步为 #EADDFF / #625B71，Android 12+ 保留系统动态取色；
// 4. 不再出现旧深紫渐变主色 #7B5DE5。

import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';

const int _bg = 0xEADDFF;
const int _fg = 0x625B71;
const int _oldPurple = 0x7B5DE5;

Future<ui.Image> _decode(Uint8List bytes) async {
  final codec = await ui.instantiateImageCodec(bytes);
  final frame = await codec.getNextFrame();
  return frame.image;
}

/// 读取 ICO 中最大尺寸的 PNG 压缩条目（make_icon.ps1 输出均为 PNG 条目）。
Uint8List _largestIcoPng(Uint8List ico) {
  final bd = ByteData.sublistView(ico);
  expect(bd.getUint16(0, Endian.little), 0, reason: 'ICO reserved');
  expect(bd.getUint16(2, Endian.little), 1, reason: 'ICO type');
  final count = bd.getUint16(4, Endian.little);
  expect(count, 7, reason: 'ICO 应包含 16/24/32/48/64/128/256 七个尺寸');
  var bestWidth = -1;
  var bestOffset = 0;
  var bestSize = 0;
  for (var i = 0; i < count; i++) {
    final base = 6 + i * 16;
    var width = bd.getUint8(base);
    if (width == 0) width = 256;
    final size = bd.getUint32(base + 8, Endian.little);
    final offset = bd.getUint32(base + 12, Endian.little);
    if (width > bestWidth) {
      bestWidth = width;
      bestOffset = offset;
      bestSize = size;
    }
  }
  final blob = ico.sublist(bestOffset, bestOffset + bestSize);
  expect(blob.sublist(0, 4), [0x89, 0x50, 0x4E, 0x47],
      reason: 'ICO 最大条目应为 PNG 压缩');
  return blob;
}

Future<Map<int, int>> _opaqueColorCounts(Uint8List pngBytes) async {
  final image = await _decode(pngBytes);
  final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
  final counts = <int, int>{};
  for (var i = 0; i < data!.lengthInBytes; i += 4) {
    if (data.getUint8(i + 3) != 255) continue;
    final rgb =
        (data.getUint8(i) << 16) | (data.getUint8(i + 1) << 8) | data.getUint8(i + 2);
    counts[rgb] = (counts[rgb] ?? 0) + 1;
  }
  image.dispose();
  return counts;
}

/// 校验母版音符几何：单音符外接框、高宽比与中心位置，防止某端换成旧双音符图。
Future<void> _expectMasterNoteGeometry(Uint8List pngBytes) async {
  final image = await _decode(pngBytes);
  final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
  var minX = image.width, minY = image.height, maxX = -1, maxY = -1;
  for (var y = 0; y < image.height; y++) {
    for (var x = 0; x < image.width; x++) {
      final i = (y * image.width + x) * 4;
      final a = data!.getUint8(i + 3);
      final r = data.getUint8(i);
      final g = data.getUint8(i + 1);
      final b = data.getUint8(i + 2);
      if (a < 200 || r >= 180 || g >= 180 || b >= 190 || r + g + b >= 520) {
        continue;
      }
      if (x < minX) minX = x;
      if (y < minY) minY = y;
      if (x > maxX) maxX = x;
      if (y > maxY) maxY = y;
    }
  }
  expect(maxX, greaterThanOrEqualTo(0), reason: '母版缺少深藕荷音符图形');
  final w = maxX - minX + 1;
  final h = maxY - minY + 1;
  final aspect = w / h;
  final cx = (minX + maxX) / 2;
  final cy = (minY + maxY) / 2;
  expect(w, inInclusiveRange(500, 560), reason: '母版音符宽度异常：$w');
  expect(h, inInclusiveRange(550, 610), reason: '母版音符高度异常：$h');
  expect(aspect, inInclusiveRange(0.87, 0.96), reason: '母版音符高宽比异常：$aspect');
  expect(cx, inInclusiveRange(500, 524), reason: '母版音符中心 x 异常：$cx');
  expect(cy, inInclusiveRange(508, 532), reason: '母版音符中心 y 异常：$cy');
  image.dispose();
}

List<String> _attrValues(String xml, String attr) => RegExp('$attr="([^"]+)"')
    .allMatches(xml)
    .map((m) => m.group(1)!)
    .toList();

void _expectLightPurpleBrand(Map<int, int> counts, String label) {
  expect(counts.containsKey(_oldPurple), isFalse,
      reason: '$label 仍包含旧深紫渐变主色 #7B5DE5');
  expect(counts[_bg], greaterThan(0), reason: '$label 缺少浅紫底 #EADDFF');
  expect(counts[_fg], greaterThan(0), reason: '$label 缺少深藕荷音符 #625B71');
  final top = counts.entries.reduce((a, b) => a.value >= b.value ? a : b);
  expect(top.key, _bg, reason: '$label 主色应为 0x${top.key.toRadixString(16)}');
  expect(counts[_bg], greaterThan(counts[_fg]!), reason: '$label 底色面积应大于音符');
}

void main() {
  testWidgets('src/assets/app_icon.png 为 1024 浅紫圆角品牌图标，无旧深紫渐变',
      (tester) async {
    await tester.runAsync(() async {
      final bytes = File('assets/app_icon.png').readAsBytesSync();
      final image = await _decode(bytes);
      expect(image.width, 1024);
      expect(image.height, 1024);
      image.dispose();
      final counts = await _opaqueColorCounts(bytes);
      _expectLightPurpleBrand(counts, 'app_icon.png');
      await _expectMasterNoteGeometry(bytes);
    });
  });

  testWidgets('Windows app_icon.ico 主色与 app_icon.png 一致', (tester) async {
    await tester.runAsync(() async {
      for (final path in const [
        'windows/runner/resources/app_icon.ico',
      ]) {
        final ico = File(path).readAsBytesSync();
        final counts = await _opaqueColorCounts(_largestIcoPng(ico));
        _expectLightPurpleBrand(counts, path);
      }
    });
  });

  testWidgets('Android legacy 与圆形图标使用浅紫底和深藕荷音符', (tester) async {
    await tester.runAsync(() async {
      for (final d in const ['mdpi', 'hdpi', 'xhdpi', 'xxhdpi', 'xxxhdpi']) {
        for (final name in const ['ic_launcher.png', 'ic_launcher_round.png']) {
          final path = 'android/app/src/main/res/mipmap-$d/$name';
          final counts = await _opaqueColorCounts(File(path).readAsBytesSync());
          _expectLightPurpleBrand(counts, path);
        }
      }
    });
  });

  test('Android 8–11 静态日间颜色为 #EADDFF / #625B71，Android 12+ 保留动态取色', () {
    final staticColors =
        File('android/app/src/main/res/values/colors.xml').readAsStringSync();
    expect(staticColors.toUpperCase(), contains('#FFEADDFF'));
    expect(staticColors.toUpperCase(), contains('#FF625B71'));
    expect(staticColors.toUpperCase(), isNot(contains('#FF6750A4')));
    expect(staticColors.toUpperCase(), isNot(contains('#FFFFFFFF')));

    final dayV31 = File('android/app/src/main/res/values-v31/colors.xml')
        .readAsStringSync();
    expect(dayV31, contains('@android:color/system_accent1_100'));
    expect(dayV31, contains('@android:color/system_neutral2_700'));

    final nightV31 =
        File('android/app/src/main/res/values-night-v31/colors.xml')
            .readAsStringSync();
    expect(nightV31, contains('@android:color/system_neutral1_800'));
    expect(nightV31, contains('@android:color/system_accent1_100'));
  });

  test('Android 自适应前景/通知栏与母版音符几何一致，通知栏为纯白单色', () {
    final fg = File('android/app/src/main/res/drawable/ic_launcher_foreground.xml')
        .readAsStringSync();
    final stat = File('android/app/src/main/res/drawable/ic_stat_music.xml')
        .readAsStringSync();
    final fgPaths = _attrValues(fg, 'android:pathData');
    final statPaths = _attrValues(stat, 'android:pathData');
    expect(fgPaths.length, 3, reason: '自适应前景应包含符尾/符干/符头三段路径');
    expect(statPaths, fgPaths, reason: '通知栏图标必须复用自适应前景的同一套音符几何');

    final fgFills = _attrValues(fg, 'android:fillColor');
    expect(fgFills.length, 3);
    expect(fgFills.every((c) => c == '@color/ic_launcher_foreground'), isTrue,
        reason: '自适应前景颜色应引用 @color/ic_launcher_foreground');

    final statFills = _attrValues(stat, 'android:fillColor');
    expect(statFills.length, 3);
    expect(statFills.every((c) => c == '#FFFFFFFF'), isTrue,
        reason: '通知栏图标必须为纯白单色 alpha 图形：$statFills');
    expect(stat.contains('gradient') || stat.contains('strokeColor'), isFalse);
    expect(stat.contains('android:viewportWidth="24"'), isTrue);
    expect(stat.contains('android:viewportHeight="24"'), isTrue);

    final adaptive = File(
            'android/app/src/main/res/mipmap-anydpi-v26/ic_launcher.xml')
        .readAsStringSync();
    expect(adaptive, contains('@drawable/ic_launcher_foreground'));
    expect(adaptive, contains('<monochrome'));
    expect(adaptive, contains('@color/ic_launcher_background'));
  });

  test('Linux 托盘/窗口图标来源指向 assets/app_icon.png', () {
    final runner = File('linux/runner/my_application.cc').readAsStringSync();
    expect(runner, contains('"data", "flutter_assets", "assets"'));
    expect(runner, contains('"app_icon.png"'));
    // Linux 仓库内不保留另一份独立的旧应用图标 PNG。
    final extra = Directory('linux')
        .listSync(recursive: true, followLinks: false)
        .whereType<File>()
        .where((f) =>
            f.path.toLowerCase().endsWith('.png') &&
            !f.path.contains('${Platform.pathSeparator}ephemeral${Platform.pathSeparator}'))
        .toList();
    expect(extra, isEmpty, reason: 'Linux 不应内置额外 PNG 图标：${extra.map((e) => e.path).toList()}');
  });
}