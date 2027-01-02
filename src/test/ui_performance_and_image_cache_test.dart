import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:music/src/services/business_core.dart';
import 'package:music/src/state/monet_controller.dart';
import 'package:music/src/ui/source_image.dart';
import 'package:music/src/utils/cover_palette.dart';

String _repoFile(String relative) {
  // flutter test 的工作目录是 src/。
  return File(relative).readAsStringSync();
}

Future<Uint8List> _makeRedPng() async {
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder);
  canvas.drawRect(
    const Rect.fromLTWH(0, 0, 16, 16),
    Paint()..color = const Color(0xFFD32F2F),
  );
  final picture = recorder.endRecording();
  final image = await picture.toImage(16, 16);
  final data = await image.toByteData(format: ui.ImageByteFormat.png);
  image.dispose();
  picture.dispose();
  return data!.buffer.asUint8List();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SourceImageProvider.debugFetchOverride = null;
    SourceImageProvider.debugResetStats();
    SourceImageProvider.debugClearCache();
  });
  tearDown(() {
    SourceImageProvider.debugFetchOverride = null;
    SourceImageProvider.debugClearCache();
  });

  test('isLocalImagePath 只按地址形态判断，不触发任何同步文件系统调用', () {
    final src = _repoFile('lib/src/ui/source_image.dart');
    expect(src.contains('existsSync'), isFalse);
    expect(src.contains('File(u).exists'), isFalse);
    // 不存在的磁盘路径也直接按形态识别为本地，由 Image.errorBuilder 兜底。
    expect(isLocalImagePath(r'C:\definitely_not_exists_dir\cover.jpg'), isTrue);
    expect(isLocalImagePath('/definitely/not/exists/cover.png'), isTrue);
    expect(isLocalImagePath(r'\\server\share\cover.webp'), isTrue);
    expect(isLocalImagePath('cover.jpeg'), isTrue);
    expect(isLocalImagePath('https://example.com/a.jpg'), isFalse);
    expect(isLocalImagePath('http://example.com/a.jpg'), isFalse);
    expect(isLocalImagePath('//example.com/a.jpg'), isFalse);
    expect(isLocalImagePath('data:image/png;base64,AAAA'), isFalse);
    expect(isLocalImagePath(''), isFalse);
  });

  test('图片字节缓存按总字节 LRU 淘汰，命中刷新最近使用顺序', () async {
    SourceImageProvider.bytesCacheLimitBytes = 8;
    SourceImageProvider.debugFetchOverride = (url) async {
      return Uint8List.fromList(List<int>.filled(4, url.hashCode & 0xFF));
    };
    final a = await SourceImageProvider.loadBytes('https://img.test/a.jpg');
    final b = await SourceImageProvider.loadBytes('https://img.test/b.jpg');
    expect(a.length, 4);
    expect(b.length, 4);
    // 再命中 A：A 应刷新为最近使用，淘汰时应留下 A 而不是 B。
    final again = await SourceImageProvider.loadBytes('https://img.test/a.jpg');
    expect(identical(again, a), isTrue);
    expect(SourceImageProvider.debugCacheHits, 1);
    await SourceImageProvider.loadBytes('https://img.test/c.jpg');
    expect(SourceImageProvider.debugContainsCached('https://img.test/a.jpg'),
        isTrue);
    expect(SourceImageProvider.debugContainsCached('https://img.test/c.jpg'),
        isTrue);
    expect(SourceImageProvider.debugContainsCached('https://img.test/b.jpg'),
        isFalse);
    expect(SourceImageProvider.debugNetworkFetchCount, 3);
  });

  test('同一 URL 的显示、预取与取色共享进行中 Future，只下载一次', () async {
    final gate = Completer<Uint8List>();
    var calls = 0;
    SourceImageProvider.debugFetchOverride = (url) {
      calls++;
      return gate.future;
    };
    final f1 = SourceImageProvider.loadBytes('https://img.test/one.jpg');
    final f2 = SourceImageProvider.loadBytes('https://img.test/one.jpg');
    SourceImageProvider.prefetch('https://img.test/one.jpg');
    expect(identical(f1, f2), isTrue);
    expect(SourceImageProvider.debugInflightCount, 1);
    expect(calls, 1);
    gate.complete(Uint8List.fromList(<int>[1, 2, 3, 4]));
    final r1 = await f1;
    final r2 = await f2;
    expect(identical(r1, r2), isTrue);
    expect(SourceImageProvider.debugNetworkFetchCount, 1);
    expect(SourceImageProvider.debugInflightCount, 0);
    // 完成后再次读取直接命中字节缓存。
    final r3 = await SourceImageProvider.loadBytes('https://img.test/one.jpg');
    expect(identical(r1, r3), isTrue);
    expect(calls, 1);
    expect(SourceImageProvider.debugCacheHits, greaterThanOrEqualTo(1));
  });

  test('大量封面同时加载时下载并发受限，不会为每张图新建请求风暴', () async {
    var active = 0;
    var maxOverrideActive = 0;
    SourceImageProvider.debugFetchOverride = (url) async {
      active++;
      if (active > maxOverrideActive) maxOverrideActive = active;
      await Future<void>.delayed(const Duration(milliseconds: 15));
      active--;
      return Uint8List.fromList(<int>[1, 2, 3]);
    };
    final futures = <Future<Uint8List>>[];
    for (var i = 0; i < 30; i++) {
      futures.add(SourceImageProvider.loadBytes('https://img.test/s$i.jpg'));
    }
    await Future.wait(futures);
    expect(SourceImageProvider.debugNetworkFetchCount, 30);
    expect(maxOverrideActive, lessThanOrEqualTo(SourceImageProvider.downloadConcurrency));
    expect(SourceImageProvider.debugMaxActiveDownloads,
        lessThanOrEqualTo(SourceImageProvider.downloadConcurrency));
    expect(SourceImageProvider.debugCachedEntryCount, 30);
  });

  test('封面取色复用本地字节缓存，像素统计在常驻后台 worker 执行', () async {
    final dir = Directory.systemTemp.createTempSync('music_palette_test_');
    addTearDown(() {
      try {
        dir.deleteSync(recursive: true);
      } catch (_) {}
    });
    final file = File('${dir.path}${Platform.pathSeparator}red.png');
    file.writeAsBytesSync(await _makeRedPng());
    final c1 = await extractAccentFromCover(file.path);
    expect(c1, isNotNull);
    expect(c1!.r, greaterThan(c1.g));
    expect(SourceImageProvider.debugLocalReadCount, 1);
    // 二次取色命中同一份字节缓存，不再读盘。
    final c2 = await extractAccentFromCover(file.path);
    expect(c2, isNotNull);
    expect(SourceImageProvider.debugLocalReadCount, 1);
    final paletteSrc = _repoFile('lib/src/utils/cover_palette.dart');
    expect(paletteSrc.contains('SourceImageProvider.loadBytes'), isTrue);
    expect(paletteSrc.contains('NetworkRouter'), isFalse);
    expect(paletteSrc.contains('_PaletteWorker'), isTrue);
    expect(paletteSrc.contains("debugName: 'music-palette'"), isTrue);
  });

  test('图片组件交叉淡化期间不逐帧重建 ImageProvider 和 Image widget', () {
    final src = _repoFile('lib/src/ui/source_image.dart');
    expect(src.contains('child: current,'), isTrue);
    expect(src.contains('final previousWidget = _buildUrl(context, previous);'),
        isTrue);
    final animStart = src.indexOf('return AnimatedBuilder(');
    final animEnd = src.indexOf('\n  }\n}', animStart);
    final animBlock = src.substring(
      animStart,
      animEnd > animStart ? animEnd : src.length,
    );
    expect(animBlock.contains('_buildUrl'), isFalse);
    expect(animBlock.contains('Opacity'), isTrue);
  });

  test('网络路由与高频播放页路径不调用通用 BusinessCore 命令', () {
    final router = _repoFile('lib/src/services/network_router.dart');
    expect(router.contains('BusinessCore'), isFalse);
    expect(router.contains('_netCall'), isFalse);
    expect(router.contains('triggerDetection'), isTrue);

    final playerPage = _repoFile('lib/src/ui/player_page.dart');
    final tickStart = playerPage.indexOf('void _onPositionTick(Duration elapsed)');
    final tickEnd = playerPage.indexOf('@override', tickStart);
    final tickBlock = playerPage.substring(tickStart, tickEnd);
    expect(tickBlock.contains('BusinessCore'), isFalse);
    expect(tickBlock.contains('RustCore'), isFalse);
    expect(tickBlock.contains('estimate('), isTrue);

    final businessSrc = _repoFile('lib/src/services/business_core.dart');
    expect(businessSrc.contains('debugCommandCalls'), isTrue);
    expect(businessSrc.contains("core', 'snapshot'"), isTrue);
    expect(BusinessCore.instance.commandSummary, isNotNull);
  });

  test('莫奈主色量化与色差阈值避免微小变化触发整树主题重建', () {
    final c = const Color(0xFF1565C0);
    final q = MonetController.quantize(c);
    expect((q.r * 255).round() % 8, 0);
    expect(MonetController.colorDistance(c, c), 0);
    final near = const Color(0xFF1666C1);
    expect(MonetController.colorDistance(c, near),
        lessThan(MonetController.colorDistanceThreshold));
    expect(MonetController.applyDelay.inMilliseconds, greaterThanOrEqualTo(100));
    final monetSrc = _repoFile('lib/src/state/monet_controller.dart');
    expect(monetSrc.contains('extractAccentFromCover'), isTrue);
    expect(monetSrc.contains('addPostFrameCallback'), isTrue);
    expect(monetSrc.contains('_applyTimer'), isTrue);
    final settingsSrc = _repoFile('lib/src/services/app_settings.dart');
    expect(settingsSrc.contains('writeAsStringSync'), isFalse);
    expect(settingsSrc.contains('File('), isFalse);
  });
}
