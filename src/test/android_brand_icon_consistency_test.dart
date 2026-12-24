import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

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

  test('通知栏小图标复用启动器前景的同一套单音符路径坐标', () {
    final statPaths = _pathData(statMusic);
    final fgPaths = _pathData(foreground);
    expect(statPaths.length, 3, reason: '单音符由符尾、符干、符头三部分组成');
    expect(fgPaths.length, 3);
    for (final path in fgPaths) {
      expect(statPaths, contains(path),
          reason: 'ic_stat_music 必须复用 ic_launcher_foreground 的单音符路径');
    }
    expect(statMusic.contains('android:rotation="-22"'), isTrue);
    expect(statMusic.contains('android:pivotX="9.4219"'), isTrue);
    expect(statMusic.contains('android:pivotY="16.2656"'), isTrue);
  });

  test('通知栏小图标是 24dp 透明底纯 alpha 单色，无底色或渐变', () {
    expect(statMusic.contains('android:width="24dp"'), isTrue);
    expect(statMusic.contains('android:height="24dp"'), isTrue);
    expect(statMusic.contains('android:viewportWidth="24"'), isTrue);
    expect(statMusic.contains('android:viewportHeight="24"'), isTrue);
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