import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:music/src/framework/platform/noop_shell.dart';
import 'package:music/src/framework/platform/platform_facts.dart';
import 'package:music/src/framework/platform/platform_shell.dart';
import 'package:music/src/ui/theme.dart';

String _repoFile(String relative) {
  final file = File(relative);
  if (file.existsSync()) return file.readAsStringSync();
  return File('../$relative').readAsStringSync();
}

class _CountingShell extends NoopShell {
  int faceCalls = 0;
  int fileCalls = 0;

  @override
  String? systemFontFace() {
    faceCalls++;
    return 'FakeSystemFont';
  }

  @override
  String? systemFontFile() {
    fileCalls++;
    return null;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  tearDown(() {
    PlatformShell.debugOverride(null);
  });

  test('PlatformFacts.current 返回进程级单例，静态缓存不随实例失效', () {
    final a = PlatformFacts.current();
    final b = PlatformFacts.current();
    expect(identical(a, b), isTrue);

    final f1 = PlatformFacts(
      os: 'linux',
      env: const <String, String>{'HOME': '/home/u'},
      pathSeparator: '/',
    );
    final f2 = PlatformFacts(
      os: 'linux',
      env: const <String, String>{'HOME': '/home/u'},
      pathSeparator: '/',
    );
    expect(identical(f1, f2), isFalse);
    expect(f1.pathSeparator, f2.pathSeparator);

    final source = _repoFile('lib/src/framework/platform/platform_facts.dart');
    expect(source.contains('static PlatformFacts? _currentInstance'), isTrue);
    expect(source.contains('final existing = _currentInstance'), isTrue);
    expect(source.contains('_staticInfoCache'), isTrue);
    expect(source.contains('_staticBaseCache'), isTrue);

    // UI 构建中禁止直接读取 PlatformFacts.current()。
    final plugins = _repoFile('lib/src/ui/plugins_page.dart');
    expect(
      plugins.contains('final isDesktop = PlatformFacts.current().isDesktop'),
      isFalse,
    );
    expect(plugins.contains('AppDensity.of(context).isDesktop'), isTrue);
    final uiDir = Directory('lib/src/ui');
    for (final entry in uiDir.listSync(recursive: true).whereType<File>()) {
      if (!entry.path.endsWith('.dart')) continue;
      final src = entry.readAsStringSync();
      for (final line in src.split('\n')) {
        if (!line.contains('PlatformFacts.current()')) continue;
        // UI 仅允许在点击/导出等事件回调中懒读取，不允许出现在 build / 布局。
        expect(
          line.contains('Widget build('),
          isFalse,
          reason: '${entry.path} 的 build 中不应读取平台事实',
        );
      }
    }
  });

  test('AppTheme 同参数复用 ThemeData 且系统字体只探测一次', () {
    final shell = _CountingShell();
    PlatformShell.debugOverride(shell);
    const accent = Color(0xFF8B5CF6);
    final light1 = AppTheme.light(accent: accent);
    final light2 = AppTheme.light(accent: accent);
    final dark1 = AppTheme.dark(accent: accent);
    final dark2 = AppTheme.dark(accent: accent);
    expect(identical(light1, light2), isTrue);
    expect(identical(dark1, dark2), isTrue);
    expect(identical(light1, dark1), isFalse);
    expect(shell.faceCalls, 1);
    expect(shell.fileCalls, 1);

    final other = AppTheme.light(accent: const Color(0xFF10B981));
    expect(identical(light1, other), isFalse);

    final source = _repoFile('lib/src/ui/theme.dart');
    expect(source.contains('_themeCache'), isTrue);
    expect(source.contains('_fontProbes'), isTrue);
    expect(source.contains('ColorScheme.fromSeed'), isTrue);
  });

  test('ProfileStore 内存快照读写并后台落盘，getter 不再走同步 FFI', () {
    final source = _repoFile('lib/src/services/profile_store.dart');
    expect(source.contains('final LinkedHashMap<String, Object?> _cache'), isTrue);
    expect(source.contains('String? getString(String key)'), isTrue);
    expect(source.contains('Isolate.run(() => _persistBatchInIsolate(batch))'),
        isTrue);
    final getterStart = source.indexOf('String? getString(String key)');
    final setterStart = source.indexOf('Future<void> _set(String key');
    final getterBlock = source.substring(getterStart, setterStart);
    expect(getterBlock.contains('BusinessCore'), isFalse);
    expect(getterBlock.contains('RustCore'), isFalse);
  });

  test('主入口无常驻轮询，托盘标题变化才跨 FFI，播放器音量刷新不高于 20Hz', () {
    final mainSource = _repoFile('lib/main.dart');
    expect(mainSource.contains('Timer.periodic'), isFalse);
    expect(mainSource.contains('takeMediaAction'), isFalse);
    expect(mainSource.contains('mediaActions.listen(handleMediaAction)'), isTrue);
    expect(mainSource.contains('openPathsReady'), isTrue);
    expect(mainSource.contains('lastTrayTip'), isTrue);
    expect(mainSource.contains("if (tip != lastTrayTip)"), isTrue);
    expect(mainSource.contains('context.select<MonetController, Color?>'), isTrue);

    final playerSource = _repoFile('lib/src/state/player_controller.dart');
    expect(playerSource.contains('Duration(milliseconds: 16)'), isFalse);
    expect(
      playerSource.contains('_kVolumeRampPeriod = Duration(milliseconds: 50)'),
      isTrue,
    );
    // 音量渐变三个定时器都在完成后 cancel，不允许空闲常转。
    expect(RegExp(r't\.cancel\(\)').allMatches(playerSource).length,
        greaterThanOrEqualTo(5));

    final http = _repoFile('lib/src/services/rust_http.dart');
    expect(http.contains('Timer.periodic'), isFalse);
    expect(http.contains('Duration(milliseconds: 8)'), isFalse);
    expect(http.contains('httpWaitEvents'), isTrue);
  });

  test('UI 高频路径与 Rust FFI 解耦：质量标签、均衡器、封面、MV 可用性', () {
    for (final path in <String>[
      'lib/src/utils/quality_labels.dart',
      'lib/src/library/equalizer.dart',
      'lib/src/services/cover_resolver.dart',
      'lib/src/state/mv_availability.dart',
    ]) {
      final source = _repoFile(path);
      expect(source.contains('BusinessCore.instance.command'), isFalse,
          reason: '$path 不应同步调用 BusinessCore');
      expect(source.contains('RustCore.coreCommand'), isFalse,
          reason: '$path 不应同步调用 RustCore');
    }
    final playerPage = _repoFile('lib/src/ui/player_page.dart');
    expect(playerPage.contains('RepaintBoundary'), isTrue);
    final rustIo = _repoFile('lib/src/services/rust_platform_io.dart');
    // 本地图片读取改用真正的异步 File.readAsBytes，不再每个文件启动 Isolate.run。
    expect(rustIo.contains('Isolate.run(() => _readFileBytesInIsolate'), isFalse);
    expect(rustIo.contains('File(trimmed).readAsBytes()'), isTrue);
    expect(rustIo.contains('Isolate.run(() => _appendLogsInIsolate'), isTrue);
    final lrc = _repoFile('lib/src/utils/lrc_parser.dart');
    expect(lrc.contains("_lyricsCall('parseLyrics'"), isTrue);
    final lyric = _repoFile('lib/src/state/lyric_controller.dart');
    expect(lyric.contains('LrcParser.parseLyrics('), isTrue);
    expect(lyric.contains('parseLyricsAsync'), isFalse);
  });
}
