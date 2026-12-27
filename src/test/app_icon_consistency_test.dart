// 2026-12-24 品牌图标一致性回归：
// 1. Linux/Flutter 静态应用图标 src/assets/app_icon.png 使用浅紫底 #EADDFF + 深藕荷音符 #625B71；
// 2. Windows app_icon.ico 与 Android legacy mipmap 使用同一份浅紫品牌母版；
// 3. Android 8–11 静态日间颜色同步为 #EADDFF / #625B71，Android 12+ 保留系统动态取色；
// 4. 不再出现旧深紫渐变主色 #7B5DE5。

import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:music/src/ui/brand_mark.dart';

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

/// 校验图标音符主体比例与视觉重心：最长边 48%–52%、着色面积重心回到画布
/// 水平中心 ±0.5%；外接框因光学校正允许并预期右偏（左留白约 30%、右约 24%），
/// 不得再按 bbox 回中；同时拒绝旧版 56.6% 比例回退。
Future<void> _expectNoteGeometry(Uint8List pngBytes, String label) async {
  final image = await _decode(pngBytes);
  final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
  final width = image.width;
  final height = image.height;
  var minX = width, minY = height, maxX = -1, maxY = -1;
  var weightSum = 0.0;
  var weightedX = 0.0;
  for (var y = 0; y < height; y++) {
    for (var x = 0; x < width; x++) {
      final i = (y * width + x) * 4;
      final a = data!.getUint8(i + 3);
      if (a < 200) continue;
      final r = data.getUint8(i);
      final g = data.getUint8(i + 1);
      final b = data.getUint8(i + 2);
      // 着色覆盖率按红通道从底色 #EADDFF(234) 到音符 #625B71(98) 线性估算，
      // 抗锯齿边缘按真实面积计入重心，避免只数深色像素的阈值量化误差。
      final coverage =
          ((234.0 - r) / (234.0 - 98.0)).clamp(0.0, 1.0) * (a / 255.0);
      if (coverage > 0) {
        weightSum += coverage;
        weightedX += coverage * x;
      }
      if (r >= 180 || g >= 180 || b >= 190 || r + g + b >= 520) {
        continue;
      }
      if (x < minX) minX = x;
      if (y < minY) minY = y;
      if (x > maxX) maxX = x;
      if (y > maxY) maxY = y;
    }
  }
  expect(maxX, greaterThanOrEqualTo(0), reason: '$label 缺少深藕荷音符图形');
  expect(weightSum, greaterThan(0), reason: '$label 缺少可计算重心的音符');
  final w = maxX - minX + 1;
  final h = maxY - minY + 1;
  final aspect = w / h;
  final longestRatio = math.max(w, h) / math.max(width, height);
  final bboxCenterX = (minX + maxX) / 2 / width;
  final bboxCenterY = (minY + maxY) / 2 / height;
  final centroidXRatio = weightedX / weightSum / width;
  final leftMargin = minX / width;
  final rightMargin = (width - 1 - maxX) / width;
  expect(longestRatio, inInclusiveRange(0.48, 0.52),
      reason: '$label 主体最长边应在 48%–52%：bbox=${w}x$h longest=$longestRatio');
  expect(longestRatio, lessThan(0.55),
      reason: '$label 不得回退旧版 56.6% 比例：longest=$longestRatio');
  expect(longestRatio, isNot(closeTo(0.566, 0.01)),
      reason: '$label 仍是旧版 56.6% 比例：longest=$longestRatio');
  expect(aspect, inInclusiveRange(0.87, 0.96),
      reason: '$label 音符宽高比异常：$aspect');
  // 光学校正后外接框故意右偏，不再要求 bbox 居中；左约 30%、右约 24% 留白是预期。
  expect(bboxCenterX, greaterThan(0.515),
      reason: '$label 外接框应保留光学校正的右偏，不得按 bbox 自动回中：$bboxCenterX');
  expect(bboxCenterX, lessThan(0.54),
      reason: '$label 外接框右偏超过 ±30px 光学校正范围：$bboxCenterX');
  expect(leftMargin, inInclusiveRange(0.285, 0.318),
      reason: '$label 左侧留白应约 30%：$leftMargin');
  expect(rightMargin, inInclusiveRange(0.230, 0.260),
      reason: '$label 右侧留白应约 24%–25%：$rightMargin');
  expect(leftMargin - rightMargin, greaterThan(0.040),
      reason: '$label 左右外接框留白应明显不对称以体现光学校正');
  expect(centroidXRatio, inInclusiveRange(0.495, 0.505),
      reason: '$label 着色面积重心 x 应回到画布中心 ±0.5%：$centroidXRatio');
  expect(bboxCenterY, inInclusiveRange(0.495, 0.505),
      reason: '$label 音符垂直外接框中心偏差应≤0.5%：$bboxCenterY');
  image.dispose();
}

/// 圆形蒙版预览约束：全部音符像素必须落在画布内切圆安全区内。
Future<void> _expectNoteInsideCircle(Uint8List pngBytes, String label) async {
  final image = await _decode(pngBytes);
  final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
  final width = image.width;
  final height = image.height;
  final radius = math.min(width, height) / 2;
  var outside = 0;
  for (var y = 0; y < height; y++) {
    for (var x = 0; x < width; x++) {
      final i = (y * width + x) * 4;
      final a = data!.getUint8(i + 3);
      final r = data.getUint8(i);
      final g = data.getUint8(i + 1);
      final b = data.getUint8(i + 2);
      if (a < 200 ||
          r >= 180 ||
          g >= 180 ||
          b >= 190 ||
          r + g + b >= 520) {
        continue;
      }
      final dx = x + 0.5 - width / 2;
      final dy = y + 0.5 - height / 2;
      if (dx * dx + dy * dy > radius * radius) outside++;
    }
  }
  expect(outside, 0, reason: '$label 有 $outside 个音符像素超出圆形蒙版安全区');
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
  testWidgets('src/assets/app_icon.png 为 1024 浅紫圆角品牌图标，最长边 48%–52%、着色重心居中且圆形蒙版安全',
      (tester) async {
    await tester.runAsync(() async {
      final bytes = File('assets/app_icon.png').readAsBytesSync();
      final image = await _decode(bytes);
      expect(image.width, 1024);
      expect(image.height, 1024);
      image.dispose();
      final counts = await _opaqueColorCounts(bytes);
      _expectLightPurpleBrand(counts, 'app_icon.png');
      await _expectNoteGeometry(bytes, 'app_icon.png');
      await _expectNoteInsideCircle(bytes, 'app_icon.png');
    });
  });

  testWidgets('Windows app_icon.ico 主色、比例、着色重心与圆形安全区同 app_icon.png 一致',
      (tester) async {
    await tester.runAsync(() async {
      for (final path in const [
        'windows/runner/resources/app_icon.ico',
      ]) {
        final ico = File(path).readAsBytesSync();
        final largest = _largestIcoPng(ico);
        final counts = await _opaqueColorCounts(largest);
        _expectLightPurpleBrand(counts, path);
        await _expectNoteGeometry(largest, path);
        await _expectNoteInsideCircle(largest, path);
      }
    });
  });

  testWidgets('Android legacy 与圆形图标使用浅紫底和深藕荷音符，最高密度保持统一比例与着色重心',
      (tester) async {
    await tester.runAsync(() async {
      for (final d in const ['mdpi', 'hdpi', 'xhdpi', 'xxhdpi', 'xxxhdpi']) {
        for (final name in const ['ic_launcher.png', 'ic_launcher_round.png']) {
          final path = 'android/app/src/main/res/mipmap-$d/$name';
          final bytes = File(path).readAsBytesSync();
          final counts = await _opaqueColorCounts(bytes);
          _expectLightPurpleBrand(counts, path);
          if (d == 'xxxhdpi') {
            await _expectNoteGeometry(bytes, path);
            await _expectNoteInsideCircle(bytes, path);
          }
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

  test('Android 自适应前景同步光学校正，通知栏保持原 24dp 满幅几何与纯白单色', () {
    final fg = File('android/app/src/main/res/drawable/ic_launcher_foreground.xml')
        .readAsStringSync();
    final stat = File('android/app/src/main/res/drawable/ic_stat_music.xml')
        .readAsStringSync();
    final fgPaths = _attrValues(fg, 'android:pathData');
    final statPaths = _attrValues(stat, 'android:pathData');
    expect(fgPaths.length, 3, reason: '自适应前景应包含符尾/符干/符头三段路径');
    expect(statPaths.length, 3, reason: '通知栏应保持符尾/符干/符头三段路径');
    const legacyPaths = [
      'M11.8359,4.4297 C15.8203,4.5469 18.8672,6.7734 19.2422,11.2266 C18.3516,8.8828 16.2422,7.3828 11.8359,7.1953 Z',
      'M11.8359,6.1875 A1.03125,1.03125 0 0 1 13.8984,6.1875 L13.8984,15.6094 A1.03125,1.03125 0 0 1 11.8359,15.6094 Z',
      'M9.4219,12.4688 A4.6875,3.7969 0 1 0 9.4219,20.0625 A4.6875,3.7969 0 1 0 9.4219,12.4688 Z',
    ];
    expect(statPaths, legacyPaths,
        reason: '通知栏小图标应保持原有 24dp 满幅清晰度，不套用桌面留白或光学校正');
    expect(fgPaths, isNot(legacyPaths),
        reason: '自适应前景必须同步 brandNoteOpticalOffsetX 的右移校正');
    expect(brandNoteOpticalOffsetX, 30.0);
    // 可见遮罩 72dp = 16/24 视口单位，0.53 组缩放后仍对应可见 1024 基准右移 30px。
    const fgShift = brandNoteOpticalOffsetX * 16 / 1024 / 0.53;
    expect(fg, contains('android:pivotX="${(402 * 24 / 1024 + fgShift).toStringAsFixed(4)}"'));
    for (final p in fgPaths) {
      expect(p, isNot(startsWith('M11.8359')), reason: '自适应前景仍是旧未校正路径：$p');
      expect(p, isNot(startsWith('M9.4219')), reason: '自适应前景仍是旧未校正路径：$p');
    }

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