import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';

import 'package:music/src/ui/brand_mark.dart';

/// 解析 SVG/VectorDrawable pathData 中的数字序列，用于比较几何来源。
List<String> _pathData(String xml) {
  final out = <String>[];
  final re = RegExp(r'android:pathData="([^"]+)"');
  for (final m in re.allMatches(xml)) {
    out.add(m.group(1)!.replaceAll(RegExp(r'\s+'), ' ').trim());
  }
  return out;
}

String _read(String relativeToPackageRoot) {
  final file = File(relativeToPackageRoot);
  if (!file.existsSync()) {
    throw StateError('缺少文件 $relativeToPackageRoot');
  }
  return file.readAsStringSync();
}

void main() {
  late String statMusic;
  late String foreground;
  late String brandMark;

  setUpAll(() {
    statMusic = _read('android/app/src/main/res/drawable/ic_stat_music.xml');
    foreground =
        _read('android/app/src/main/res/drawable/ic_launcher_foreground.xml');
    brandMark = _read('lib/src/ui/brand_mark.dart');
  });

  test('通知栏小图标保持原 24dp 满幅路径，自适应前景同步光学校正', () {
    final statPaths = _pathData(statMusic);
    final fgPaths = _pathData(foreground);
    const legacyPaths = [
      'M11.8359,4.4297 C15.8203,4.5469 18.8672,6.7734 19.2422,11.2266 C18.3516,8.8828 16.2422,7.3828 11.8359,7.1953 Z',
      'M11.8359,6.1875 A1.03125,1.03125 0 0 1 13.8984,6.1875 L13.8984,15.6094 A1.03125,1.03125 0 0 1 11.8359,15.6094 Z',
      'M9.4219,12.4688 A4.6875,3.7969 0 1 0 9.4219,20.0625 A4.6875,3.7969 0 1 0 9.4219,12.4688 Z',
    ];
    expect(statPaths, legacyPaths,
        reason: '通知栏小图标保持原 24dp 满幅几何，不套用桌面留白或光学校正');
    expect(fgPaths.length, 3, reason: '单音符由符尾、符干、符头三部分组成');
    for (final path in fgPaths) {
      expect(statPaths, isNot(contains(path)),
          reason: '自适应前景必须同步光学校正，不能与未校正的通知栏路径相同');
      expect(path.startsWith('M11.8359'), isFalse);
      expect(path.startsWith('M9.4219'), isFalse);
    }
    expect(statMusic.contains('android:rotation="-22"'), isTrue);
    expect(statMusic.contains('android:pivotX="9.4219"'), isTrue);
    expect(statMusic.contains('android:pivotY="16.2656"'), isTrue);

    // 自适应前景可见遮罩 72dp 对应 16/24 视口单位，组缩放 0.53 前需要放大位移。
    const fgShift = brandNoteOpticalOffsetX * 16 / 1024 / 0.53;
    expect(foreground,
        contains('android:pivotX="${(402 * 24 / 1024 + fgShift).toStringAsFixed(4)}"'));
    expect(foreground, contains('android:pivotY="16.2656"'));
    expect(foreground.contains('android:pivotX="9.4219"'), isFalse,
        reason: '自适应前景不能保留未做光学校正的旧符头 pivot');
  });

  test('Android 自适应前景缩放 0.53 保持三段 pathData 并同步光学校正；通知栏保持 24dp 原比例', () {
    final fgScales = RegExp(r'android:scale[XY]="([^"]+)"')
        .allMatches(foreground)
        .map((m) => m.group(1)!)
        .toList();
    expect(fgScales, ['0.53', '0.53']);
    expect(foreground, contains('android:pivotX="12"'));
    expect(foreground, contains('android:pivotY="12"'));
    expect(foreground.contains('0.60'), isFalse,
        reason: '自适应前景不得回退旧版 0.60 缩放');
    expect(statMusic.contains('android:scale'), isFalse,
        reason: '通知栏图标继续使用 24dp 原比例，不套用桌面图标的大留白缩放');
    // 桌面图标光学校正（可见 1024 基准右移 30px）已换算到自适应前景 24 视口坐标。
    expect(foreground, contains('M12.7204,4.4297'));
    expect(foreground,
        contains('M12.7204,6.1875 A1.03125,1.03125 0 0 1 14.7829,6.1875'));
    expect(foreground,
        contains('M10.3063,12.4688 A4.6875,3.7969 0 1 0 10.3063,20.0625 A4.6875,3.7969 0 1 0 10.3063,12.4688 Z'));
    expect(foreground.contains('M11.8359,4.4297'), isFalse);
    expect(foreground.contains('M9.4219,12.4688'), isFalse);
    // 通知栏与播控小图标保持原 24dp 满幅清晰度，不套用桌面图标光学校正或缩放。
    expect(statMusic, contains('M11.8359,4.4297'));
    expect(statMusic, contains('M9.4219,12.4688'));
  });

  test('BrandMark 音符比例 0.76，外接框保留光学校正右偏，圆形变体不重新居中', () {
    expect(brandNoteScale, 0.76);
    expect(brandNoteOpticalOffsetX, 30.0);
    expect(brandMark, contains('const double brandNoteScale = 0.76;'));
    expect(brandMark,
        contains('const double brandNoteOpticalOffsetX = 30.0;'));
    expect(brandMark.contains('0.86'), isFalse,
        reason: 'BrandMark 不得回退旧版 0.86 音符比例');

    final bounds = brandNotePath(1024).getBounds();
    final longest = math.max(bounds.width, bounds.height) / 1024;
    expect(longest, inInclusiveRange(0.48, 0.52),
        reason: 'BrandMark 音符主体最长边应在 48%–52%：$longest');
    expect(longest, lessThan(0.55),
        reason: 'BrandMark 不得回退旧版 56.6% 比例：$longest');
    expect(longest, isNot(closeTo(0.566, 0.01)));
    expect(bounds.width / bounds.height, inInclusiveRange(0.87, 0.96));
    // 光学校正使外接框右移，不能再要求 bbox 中心在 0.5；着色重心仍由下方栅格测试校验。
    expect(bounds.center.dx / 1024, greaterThan(0.515));
    expect(bounds.center.dx / 1024, lessThan(0.54));
    expect(bounds.center.dx, greaterThan(525));

    final circleBounds = brandCircleNotePath(1024).getBounds();
    expect(circleBounds.left, closeTo(bounds.left, 1e-3));
    expect(circleBounds.top, closeTo(bounds.top, 1e-3));
    expect(circleBounds.right, closeTo(bounds.right, 1e-3));
    expect(circleBounds.bottom, closeTo(bounds.bottom, 1e-3));
    expect(circleBounds.center.dx / 1024, greaterThan(0.515),
        reason: 'brandCircleNotePath 不得按 bbox 重新居中抵消右移');
    expect(brandMark.contains('s / 2 - bounds.center.dx'), isFalse,
        reason: 'brandCircleNotePath 不得再按外接框中心回中');
    expect(brandMark.contains('Path brandCircleNotePath(double s) => brandNotePath(s);'),
        isTrue);
  });

  Future<Map<String, double>> rasterStats(ui.Path path) async {
    const size = 1024;
    final recorder = ui.PictureRecorder();
    final canvas = ui.Canvas(recorder);
    canvas.drawPath(path, ui.Paint()..color = const ui.Color(0xFFFFFFFF));
    final image = await recorder.endRecording().toImage(size, size);
    final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
    var weightSum = 0.0;
    var weightedX = 0.0;
    var outside = 0;
    const radius = size / 2.0;
    for (var y = 0; y < size; y++) {
      for (var x = 0; x < size; x++) {
        final alpha = data!.getUint8((y * size + x) * 4 + 3);
        if (alpha == 0) continue;
        final coverage = alpha / 255.0;
        weightSum += coverage;
        weightedX += coverage * x;
        final dx = x + 0.5 - radius;
        final dy = y + 0.5 - radius;
        if (dx * dx + dy * dy > radius * radius) outside++;
      }
    }
    image.dispose();
    return {
      'centroidX': weightedX / weightSum / size,
      'outside': outside.toDouble(),
    };
  }

  testWidgets('BrandMark 方形与圆形路径着色面积重心回到中心 ±0.5% 且不超出圆形安全区',
      (tester) async {
    await tester.runAsync(() async {
      for (final entry in {
        'square': brandNotePath(1024),
        'circle': brandCircleNotePath(1024),
      }.entries) {
        final stats = await rasterStats(entry.value);
        expect(stats['centroidX'], inInclusiveRange(0.495, 0.505),
            reason: '${entry.key} BrandMark 着色面积重心应回到水平中心 ±0.5%：${stats['centroidX']}');
        expect(stats['outside'], 0,
            reason: '${entry.key} BrandMark 音符不应超出圆形蒙版安全区');
      }
    });
  });

  test('通知栏小图标是 24dp 透明底纯 alpha 单色，无底色或渐变', () {
    expect(statMusic.contains('android:width="24dp"'), isTrue);
    expect(statMusic.contains('android:height="24dp"'), isTrue);
    expect(statMusic.contains('android:viewportWidth="24"'), isTrue);
    expect(statMusic.contains('android:viewportHeight="24"'), isTrue);
    expect(statMusic.contains('android:scale'), isFalse);
    final fills = RegExp(r'android:fillColor="([^"]+)"')
        .allMatches(statMusic)
        .map((m) => m.group(1)!)
        .toSet();
    expect(fills, {'#FFFFFFFF'},
        reason: '通知图标只能有纯白 alpha 填充，由系统媒体卡片自行着色');
    expect(statMusic.contains('<gradient'), isFalse);
    expect(statMusic.contains('android:fillAlpha'), isFalse);
    // 24dp 画布内单音符外接框约 x 4.7..19.3 / y 3.9..20.1，位于 2dp 安全区内。
    final statPaths = _pathData(statMusic);
    for (final m in RegExp(r'([0-9]+(?:\.[0-9]+)?),([0-9]+(?:\.[0-9]+)?)')
        .allMatches(statPaths.join(' '))) {
      final x = double.parse(m.group(1)!);
      final y = double.parse(m.group(2)!);
      // 数值同时包含少量圆弧半径（最小 1.03125），统一落在画布安全边距内。
      expect(x, inInclusiveRange(1.0, 22.0), reason: '路径 x=$x 超出 24dp 安全区');
      expect(y, inInclusiveRange(1.0, 22.0), reason: '路径 y=$y 超出 24dp 安全区');
    }
  });

  test('已删除旧双音符路径与「极光音符」描述', () {
    for (final legacy in const [
      'M8.953,6.445',
      'M16.641,4.805',
      'M8.953,6.141',
      '极光音符',
      '双符干',
    ]) {
      expect(statMusic.contains(legacy), isFalse,
          reason: 'ic_stat_music 仍含旧双音符内容：$legacy');
    }
    expect(statMusic.contains('单音符'), isTrue);
    expect(foreground.contains('双符干'), isTrue,
        reason: '启动器前景注释仅用来说明「去掉双符干」的历史背景');
    // 全局检查 Android 资源与 Dart UI 中不再有旧双音符坐标。
    for (final dir in const ['android/app/src/main/res', 'lib']) {
      final hits = <String>[];
      for (final entity in Directory(dir).listSync(recursive: true)) {
        if (entity is! File) continue;
        if (!RegExp(r'\.(xml|dart)$').hasMatch(entity.path)) continue;
        final text = entity.readAsStringSync();
        for (final legacy in const [
          '8.953,6.445',
          '16.641,4.805',
          '8.953,6.141',
          '极光音符',
        ]) {
          if (text.contains(legacy)) hits.add('${entity.path}: $legacy');
        }
      }
      expect(hits, isEmpty, reason: '旧双音符资源残留：$hits');
    }
  });

  test('BrandMark 符头第二段 cubicTo 顺序正确，无左下角回折尖刺', () {
    final expected = RegExp(
      r'kxy\(-kappa \* rx, ry\)\.dx,\s*'
      r'kxy\(-kappa \* rx, ry\)\.dy,\s*'
      r'kxy\(-rx, kappa \* ry\)\.dx,\s*'
      r'kxy\(-rx, kappa \* ry\)\.dy,\s*'
      r'kx\(-rx\)\.dx,\s*'
      r'kx\(-rx\)\.dy',
    );
    expect(brandMark, matches(expected),
        reason: '符头第二段必须依次为控制点1、控制点2、终点');
    expect(
        brandMark.contains(
            'kx(-rx).dx,\n        kx(-rx).dy, kxy(-rx, kappa * ry)'),
        isFalse,
        reason: '旧参数顺序会把终点写成控制点并造成尖角');
  });

  test('BrandMark 符干与旗面/符头共用 p() 缩放坐标且顶部收进旗面', () {
    expect(brandMark, contains('final stemTopLeft = p(505, 220);'));
    expect(brandMark, contains('final stemBottomRight = p(593, 710);'));
    expect(brandMark, contains('Radius.circular(44 * k * brandNoteScale)'));
    expect(brandMark.contains('505 * k + dx * k'), isFalse,
        reason: '符干不能绕过 p() 直接乘 k');
    // 符干顶部不能高于旗面顶部（p(505,189)），底边与左右边沿用 p() 同一中心。
    expect(brandMark.contains('p(505, 220)'), isTrue);
    expect(brandMark.contains('p(593, 710)'), isTrue);
  });

  test('Android 矢量关键节点与 BrandMark 修正后的几何一致，通知栏保持满幅原坐标', () {
    // 通知栏 / 播控 24dp 小图标保持原 24dp 满幅坐标与清晰度。
    expect(statMusic,
        contains('M11.8359,6.1875 A1.03125,1.03125 0 0 1 13.8984,6.1875'));
    expect(statMusic,
        contains('L13.8984,15.6094 A1.03125,1.03125 0 0 1 11.8359,15.6094 Z'));
    expect(statMusic, contains('11.8359,4.4297'));
    expect(statMusic, contains('19.2422,11.2266'));
    expect(statMusic, contains('android:pivotX="9.4219"'));
    expect(statMusic, contains('android:rotation="-22"'));

    // 自适应前景保留同一几何，并按共享常量同步光学校正（可见 1024 基准右移 30px）。
    const fgShift = brandNoteOpticalOffsetX * 16 / 1024 / 0.53;
    expect(foreground, contains('M12.7204,6.1875 A1.03125,1.03125 0 0 1 14.7829,6.1875'));
    expect(foreground, contains('L14.7829,15.6094 A1.03125,1.03125 0 0 1 12.7204,15.6094 Z'));
    expect(foreground.contains('10.8047'), isFalse,
        reason: '旧 Android 符干左缘多出 44 半径偏移，比 BrandMark 宽且偏左');
    expect(foreground.contains('11.8359,3.9609'), isFalse,
        reason: '仍是旧符干顶部坐标，会露出圆帽');
    expect(foreground, contains('12.7204,4.4297'));
    expect(foreground, contains('20.1266,11.2266'));
    expect(foreground,
        contains('android:pivotX="${(402 * 24 / 1024 + fgShift).toStringAsFixed(4)}"'));
    expect(foreground, contains('android:rotation="-22"'));
    expect(foreground.contains('11.8359,4.4297'), isFalse);
    expect(foreground.contains('android:pivotX="9.4219"'), isFalse);

    final launcher =
        _read('android/app/src/main/res/mipmap-anydpi-v26/ic_launcher.xml');
    final round = _read(
        'android/app/src/main/res/mipmap-anydpi-v26/ic_launcher_round.xml');
    expect(launcher, contains('<monochrome android:drawable="@drawable/ic_launcher_foreground" />'));
    expect(round, contains('<monochrome android:drawable="@drawable/ic_launcher_foreground" />'));
  });

  test('应用内品牌位置不再使用 Icons.music_note 或静态 app_icon.png 冒充 logo', () {
    final hits = <String>[];
    for (final entity in Directory('lib/src/ui').listSync(recursive: true)) {
      if (entity is! File || !entity.path.endsWith('.dart')) continue;
      final text = entity.readAsStringSync();
      for (final forbidden in const [
        'Icons.music_note',
        'Icons.music_note_rounded',
        "Image.asset('assets/app_icon.png')",
        'Image.asset("assets/app_icon.png")',
      ]) {
        if (text.contains(forbidden)) hits.add('${entity.path}: $forbidden');
      }
    }
    expect(hits, isEmpty, reason: '品牌占位/logo 必须统一使用 BrandMark 或 BrandMarkMono：$hits');
  });

  test('BrandMark 默认保持圆角方形，仅设置页音乐行使用 38dp 圆形变体', () {
    const defaultMark = BrandMark();
    expect(defaultMark.shape, BrandMarkShape.square);
    expect(defaultMark.square, isTrue);
    const circleMark = BrandMark.circle(size: 38);
    expect(circleMark.shape, BrandMarkShape.circle);
    expect(circleMark.square, isFalse);
    expect(circleMark.size, 38);
    expect(brandMark, contains('const BrandMark.circle'));
    expect(brandMark, contains('BrandMarkShape.circle'));
    expect(brandMark, contains('drawOval'));
    expect(brandMark, contains('scheme.surfaceContainerHighest'),
        reason: '圆形 BrandMark 圆底必须与同页 SettingsIconBox 使用同一主题 token');
    expect(brandMark, contains('scheme.primaryContainer'),
        reason: '默认方形 BrandMark 继续保留原品牌底色');
    expect(brandMark, contains('scheme.onPrimaryContainer'),
        reason: '默认方形 BrandMark 继续保留原品牌音符色');
    expect(brandMark, contains('this.background'));
    expect(brandMark, contains('this.foreground'));

    final settings = File('lib/src/ui/settings_page.dart').readAsStringSync();
    expect(settings, contains('BrandMark.circle(size: 38)'));
    expect(settings.contains('primaryContainer'), isFalse,
        reason: '设置页圆形 BrandMark 不得退回 primaryContainer 品牌底色');
    expect(settings.contains('onPrimaryContainer'), isFalse,
        reason: '设置页圆形 BrandMark 不得退回 onPrimaryContainer 音符色');
    expect(settings.contains('SettingsIconBox(Icons.music_note_rounded)'), isFalse,
        reason: '关于与更新音乐行不得退回通用 Material 音符图标');
    expect(RegExp(r'Icons\.music_note').hasMatch(settings), isFalse,
        reason: '设置页不得使用 Icons.music_note 系列通用音符替代品牌标识');

    final circleUses = <String>[];
    for (final entity in Directory('lib/src/ui').listSync(recursive: true)) {
      if (entity is! File || !entity.path.endsWith('.dart')) continue;
      if (entity.path.endsWith('brand_mark.dart')) continue;
      final text = entity.readAsStringSync();
      if (text.contains('BrandMark.circle') ||
          text.contains('BrandMarkShape.circle')) {
        circleUses.add(entity.path.replaceAll('\\', '/'));
      }
    }
    expect(circleUses, ['lib/src/ui/settings_page.dart'],
        reason: '圆形 BrandMark 只允许设置页音乐行使用，登录页/空封面等现有用法保持默认圆角方形');
    expect(RegExp(r'Color\(0x').hasMatch(brandMark), isFalse,
        reason: 'BrandMark 颜色必须继续走主题 token，不写死 hex');
  });

  test('圆形 BrandMark 复用同一光学校正路径，在 38dp 圆内不溢出', () {
    final rawBounds = brandNotePath(38).getBounds();
    final bounds = brandCircleNotePath(38).getBounds();
    expect(bounds.center.dx, closeTo(rawBounds.center.dx, 1e-5));
    expect(bounds.center.dy, closeTo(rawBounds.center.dy, 1e-5));
    // 旧实现会把移位后的路径重新按 bbox 居中回 19dp；这里必须保留右移后的外接框位置。
    expect(bounds.center.dx, greaterThan(19.5),
        reason: '圆形 BrandMark 必须保留光学校正的右移，不得按 bbox 重新居中');
    expect(bounds.center.dx, lessThan(20.2));
    expect(bounds.width, closeTo(rawBounds.width, 1e-5));
    expect(bounds.height, closeTo(rawBounds.height, 1e-5));
    expect(bounds.width, lessThan(38));
    expect(bounds.height, lessThan(38));
    final corners = [
      bounds.topLeft,
      bounds.topRight,
      bounds.bottomLeft,
      bounds.bottomRight,
    ];
    for (final c in corners) {
      expect((c - const Offset(19, 19)).distance, lessThan(19),
          reason: '音符外接框四角必须在以画布中心 (19,19) 为圆心的 38dp 圆形底座内，避免被裁切');
    }
    expect(brandMark, contains('brandCircleNotePath'));
  });

  test('BrandMarkMono 与品牌单音符几何同源，所有通知图标保持单色', () {
    expect(brandMark.contains('class BrandMarkMono'), isTrue);
    expect(brandMark.contains('brandNotePath(s)'), isTrue);
    expect(brandMark.contains('addRRect'), isTrue, reason: '符干为圆角竖条');
    expect(brandMark.contains('-22'), isTrue, reason: '符头 -22° 倾斜');
    // 播放控制小图标统一 24dp、纯白单色，无渐变。
    final dir = Directory('android/app/src/main/res/drawable');
    final statIcons = dir
        .listSync()
        .whereType<File>()
        .where((f) => f.path.split(Platform.pathSeparator).last.startsWith('ic_stat_'))
        .toList();
    expect(statIcons.length, greaterThanOrEqualTo(5));
    for (final icon in statIcons) {
      final xml = icon.readAsStringSync();
      expect(xml.contains('android:width="24dp"'), isTrue, reason: icon.path);
      expect(xml.contains('android:fillColor="#FFFFFFFF"'), isTrue,
          reason: icon.path);
      expect(xml.contains('<gradient'), isFalse, reason: icon.path);
    }
  });
}