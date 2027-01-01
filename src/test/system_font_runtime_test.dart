import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:music/src/framework/platform/noop_shell.dart';
import 'package:music/src/framework/platform/platform_shell.dart';
import 'package:music/src/framework/platform/system_font_runtime.dart';
import 'package:music/src/ui/theme.dart';

class _FontShell extends NoopShell {
  _FontShell({this.face, this.file});

  String? face;
  String? file;
  int faceCalls = 0;
  int fileCalls = 0;

  @override
  String? systemFontFace() {
    faceCalls++;
    return face;
  }

  @override
  String? systemFontFile() {
    fileCalls++;
    return file;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SystemFontRuntime.instance.debugResetForTest();
    PlatformShell.debugOverride(NoopShell());
  });

  tearDown(() {
    SystemFontRuntime.instance.debugResetForTest();
    PlatformShell.debugOverride(null);
  });

  test('标准字体 msyh.ttc 且系统字体名为 Microsoft YaHei UI 时主字体族为真实族名', () async {
    final shell = _FontShell(
      face: 'Microsoft YaHei UI',
      file: r'C:\Windows\Fonts\msyh.ttc',
    );
    var aliasLoads = 0;
    final result = await SystemFontRuntime.instance.resolveForStartup(
      shell: shell,
      os: 'windows',
      aliasLoader: (_) async {
        aliasLoads++;
        return true;
      },
    );

    expect(aliasLoads, 0, reason: '标准字体文件不允许装入 WinSysFont 别名');
    expect(result.fontFamily, 'Microsoft YaHei UI');
    expect(result.fontFamily, isNot(kWinSysFontFamily));
    expect(result.loadedCustomAlias, isFalse);
    expect(result.fontFamilyFallback, isNot(contains(kWinSysFontFamily)));
    expect(result.fontFamilyFallback, isNot(contains('Microsoft YaHei UI')));
    expect(result.systemFontFace, 'Microsoft YaHei UI');
    expect(result.fontFile, contains('msyh.ttc'));
    expect(result.logLine, contains('fontFamily=Microsoft YaHei UI'));
    expect(result.logLine, contains('winSysFontLoaded=false'));
  });

  test('标准字体文件按真实族名映射，系统字体名非空时优先', () {
    expect(
      resolveSystemFont(os: 'windows', fontFile: r'C:\Windows\Fonts\segoeui.ttf')
          .fontFamily,
      'Segoe UI',
    );
    expect(
      resolveSystemFont(os: 'windows', fontFile: r'C:\Windows\Fonts\msyh.ttc')
          .fontFamily,
      'Microsoft YaHei UI',
    );
    expect(
      resolveSystemFont(os: 'windows', fontFile: r'C:\Windows\Fonts\simhei.ttf')
          .fontFamily,
      'SimHei',
    );
    expect(
      resolveSystemFont(os: 'windows', fontFile: r'C:\Windows\Fonts\simsun.ttc')
          .fontFamily,
      'SimSun',
    );
    expect(
      resolveSystemFont(os: 'windows', fontFile: r'C:\Windows\Fonts\deng.ttf')
          .fontFamily,
      'DengXian',
    );
    expect(
      resolveSystemFont(
        os: 'windows',
        face: 'Microsoft YaHei UI',
        fontFile: r'C:\Windows\Fonts\msyh.ttc',
      ).fontFamily,
      'Microsoft YaHei UI',
    );
  });

  test('自定义字体文件加载成功时最终主字体族才允许为 WinSysFont', () async {
    final tmp = Directory.systemTemp.createTempSync('music-font-');
    addTearDown(() {
      if (tmp.existsSync()) tmp.deleteSync(recursive: true);
    });
    final custom = File('${tmp.path}${Platform.pathSeparator}custom_system.ttf')
      ..writeAsBytesSync(const [0, 1, 2, 3]);
    final shell = _FontShell(
      face: 'Custom System Face',
      file: custom.path,
    );
    var loadedPath = '';
    final result = await SystemFontRuntime.instance.resolveForStartup(
      shell: shell,
      os: 'windows',
      aliasLoader: (path) async {
        loadedPath = path;
        return true;
      },
    );

    expect(loadedPath, custom.path);
    expect(result.loadedCustomAlias, isTrue);
    expect(result.fontFamily, kWinSysFontFamily);
    expect(result.realSystemFamily, 'Custom System Face');
    expect(result.fontFamilyFallback, isNot(contains(kWinSysFontFamily)));
    expect(result.fontFamilyFallback, contains('Custom System Face'));
    expect(result.logLine, contains('winSysFontLoaded=true'));
  });

  test('自定义字体文件加载失败回退真实系统字体名，绝不使用未注册 WinSysFont', () async {
    final tmp = Directory.systemTemp.createTempSync('music-font-');
    addTearDown(() {
      if (tmp.existsSync()) tmp.deleteSync(recursive: true);
    });
    final custom = File('${tmp.path}${Platform.pathSeparator}broken_system.ttf')
      ..writeAsBytesSync(const [1, 2, 3]);
    final shell = _FontShell(
      face: 'Microsoft YaHei UI',
      file: custom.path,
    );
    final result = await SystemFontRuntime.instance.resolveForStartup(
      shell: shell,
      os: 'windows',
      aliasLoader: (_) async {
        throw StateError('FontLoader failed');
      },
    );

    expect(result.loadedCustomAlias, isFalse);
    expect(result.fontFamily, 'Microsoft YaHei UI');
    expect(result.fontFamily, isNot(kWinSysFontFamily));
    expect(result.fontFamilyFallback, isNot(contains(kWinSysFontFamily)));

    final resultFalse = await SystemFontRuntime.instance.resolveForStartup(
      shell: shell,
      os: 'windows',
      aliasLoader: (_) async => false,
    );
    expect(resultFalse.fontFamily, 'Microsoft YaHei UI');
    expect(resultFalse.loadedCustomAlias, isFalse);
  });

  test('ThemeData 全套字阶显式应用最终字体族，缓存不重复探测 FFI', () async {
    final shell = _FontShell(
      face: 'Microsoft YaHei UI',
      file: r'C:\Windows\Fonts\msyh.ttc',
    );
    PlatformShell.debugOverride(shell);
    final result = await SystemFontRuntime.instance.resolveForStartup(
      shell: shell,
      os: 'windows',
    );
    expect(shell.faceCalls, 1);
    expect(shell.fileCalls, 1);

    final light1 = AppTheme.light();
    final light2 = AppTheme.light();
    final dark1 = AppTheme.dark();
    final dark2 = AppTheme.dark();
    expect(identical(light1, light2), isTrue);
    expect(identical(dark1, dark2), isTrue);
    // 主题只读取进程级解析结果，重建 / 双主题构建不再探测 FFI。
    expect(shell.faceCalls, 1);
    expect(shell.fileCalls, 1);

    for (final theme in [light1, dark1]) {
      for (final style in [
        theme.textTheme.bodyMedium,
        theme.textTheme.titleLarge,
        theme.textTheme.labelLarge,
        theme.textTheme.bodySmall,
      ]) {
        expect(style, isNotNull);
        expect(style!.fontFamily, result.fontFamily);
        expect(style.fontFamily, 'Microsoft YaHei UI');
        expect(style.fontFamily, isNot('Roboto'));
        expect(style.fontFamily, isNot(kWinSysFontFamily));
      }
      expect(theme.textTheme.bodyMedium?.fontFamilyFallback,
          isNot(contains(kWinSysFontFamily)));
      expect(theme.appBarTheme.titleTextStyle?.fontFamily,
          'Microsoft YaHei UI');
    }

    // 重新解析（模拟 _loadSystemFont 在主题曾构建后刷新）后主题必须拿到新字体族。
    shell.face = 'SimHei';
    shell.file = r'C:\Windows\Fonts\simhei.ttf';
    await SystemFontRuntime.instance.resolveForStartup(shell: shell, os: 'windows');
    final refreshed = AppTheme.light();
    expect(refreshed.textTheme.bodyMedium?.fontFamily, 'SimHei');
    expect(identical(light1, refreshed), isFalse);
  });
}
