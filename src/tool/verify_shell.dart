/// 平台壳层契约自检（纯 Dart，`dart run tool/verify_shell.dart`）。
///
/// 校验的不是「Windows 上的 SMTC 好不好用」，而是**契约本身**：
/// 1. 没有原生壳的平台（[NoopShell]）必须全部安全降级——不抛异常、不误报能力、
///    单实例判定必须是 true（否则用户在新平台双击打不开程序）；
/// 2. 每个方法都可调用一次，返回类型合法；
/// 3. `PlatformShell.instance` 的分派在这台机器上是 `windows`。
///
/// 为什么用纯 Dart 而不是 `flutter test`：本工程的测试通路只有 `dart run tool/*`，
/// 而壳层刻意不依赖 Flutter（`rust_core` 只吃 `dart:ffi` + `package:ffi`），
/// 所以这里能直接跑，不需要引擎。
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:music/src/framework/platform/font_stack.dart';
import 'package:music/src/framework/platform/noop_shell.dart';
import 'package:music/src/framework/platform/platform_facts.dart';
import 'package:music/src/framework/platform/platform_shell.dart';

int _fail = 0;

void check(String name, bool ok, [String extra = '']) {
  if (ok) {
    stdout.writeln('PASS  $name${extra.isEmpty ? '' : '  ($extra)'}');
  } else {
    _fail++;
    stdout.writeln('FAIL  $name${extra.isEmpty ? '' : '  ($extra)'}');
  }
}

Future<void> main() async {
  final s = NoopShell();

  check('noop.id', s.id == 'none', s.id);
  check('noop.hasNativeCore=false', s.hasNativeCore == false);
  check('noop.hasMediaSession=false', s.hasMediaSession == false);
  check('noop.hasTray=false', s.hasTray == false);
  check('noop.hasFloatLyric=false', s.hasFloatLyric == false);

  // 单实例必须放行——这是「双击能打开程序」的底线。
  check('noop.singleInstance=true', s.singleInstance() == true);
  check('noop.mainVisible=true', s.mainVisible() == true);

  // 逐个调一遍：任何异常都算违约。
  try {
    s.start(closeToTray: true);
    s.setCloseToTray(false);
    s.showMain();
    s.setTip('测试 - 歌手');
    s.quietA11y();
    check('noop.lifecycle.no-throw', true);

    check('noop.trayAlive=false', s.trayAlive() == false);
    check('noop.takeOpenPath=null', s.takeOpenPath() == null);

    check('noop.mediaInit=false', s.mediaInit() == false);
    s.mediaUpdate('标题', '歌手', '专辑', 180000, '');
    s.mediaStatus(true);
    s.mediaPosition(1000, 180000);
    s.mediaThumb(Uint8List.fromList(const [1, 2, 3]));
    check('noop.takeMediaAction=0', s.takeMediaAction() == 0);
    s.mediaShutdown();
    check('noop.media.no-throw', true);

    check('noop.floatStart=false', s.floatStart() == false);
    s.floatUpdate('主', '副');
    s.floatUpdateEx('主', '副', 0.5);
    s.floatSetPos(10, 20);
    s.floatStop();
    check('noop.floatAlive=false', s.floatAlive() == false);
    s.floatSetConfig(fontSize: 18, opacity: 80);
    check('noop.floatGetConfig=null', s.floatGetConfig() == null);
    check(
        'noop.floatSetColors=false',
        s.floatSetColors(base: 0, hi: 1, sub: 2) == false);
    check('noop.float.no-throw', true);

    check('noop.systemFontFace=null', s.systemFontFace() == null);
    check('noop.systemFontFile=null', s.systemFontFile() == null);
  } catch (e, st) {
    _fail++;
    stdout.writeln('FAIL  noop.throw  $e\n$st');
  }

  // ------------------------------------------------------- 平台事实层（S2.3）
  //
  // 这台机器只有 Windows，macOS / Linux / Android 的分支永远跑不到——
  // 所以用假 OS + 假环境变量把规则直接跑一遍。测的是「路径与库文件名的口径」，
  // 不是「那台机器上功能好不好用」。
  PlatformFacts mk(String os, Map<String, String> env,
          {String sep = '/', bool Function(String)? exists}) =>
      PlatformFacts(
          os: os, env: env, pathSeparator: sep, directoryExists: exists);

  final win = mk('windows', {
    'USERPROFILE': r'C:\Users\A',
    'LOCALAPPDATA': r'C:\Users\A\AppData\Local',
    'APPDATA': r'C:\Users\A\AppData\Roaming',
  }, sep: r'\');

  check('facts.win.exeSuffix', win.exeSuffix == '.exe', win.exeSuffix);
  check('facts.win.libName', win.nativeLibFileName == 'music_core.dll',
      win.nativeLibFileName);
  check('facts.win.home', win.homeDir == r'C:\Users\A', win.homeDir);
  check('facts.win.dataRoot', win.dataRoot('音乐') == r'C:\Users\A\AppData\Local\音乐',
      win.dataRoot('音乐'));
  // Windows 环境变量大小写不敏感：LOCALAPPDATA / localappdata 都要认。
  check('facts.win.env.caseInsensitive',
      win.envValue('localappdata') == r'C:\Users\A\AppData\Local');
  check('facts.win.env.missing=null', win.envValue('不存在的变量') == null);

  // LOCALAPPDATA 缺失 → 退回 %USERPROFILE%\AppData\Local\<folder>
  final winNoLocal = mk('windows', {'USERPROFILE': r'C:\Users\A'}, sep: r'\');
  check('facts.win.dataRoot.fallback',
      winNoLocal.dataRoot('音乐') == r'C:\Users\A\AppData\Local\音乐',
      winNoLocal.dataRoot('音乐'));
  // HOMEDRIVE + HOMEPATH 组合
  check('facts.win.home.envSplit',
      mk('windows', {'HOMEDRIVE': 'D:', 'HOMEPATH': r'\B'}, sep: r'\').homeDir ==
          r'D:\B');

  // 只保留真实存在的目录，且 Windows 大小写不敏感去重。
  final winRoots = mk('windows', {'USERPROFILE': r'C:\Users\A'}, sep: r'\', exists: (p) {
    final k = p.toLowerCase();
    return k == r'c:\users\a\music' || k == r'd:\歌曲';
  }).defaultMusicRoots();
  check('facts.win.roots.filtered',
      winRoots.length == 2 && winRoots[0] == r'C:\Users\A\Music',
      winRoots.join('|'));
  check('facts.win.roots.driveScan', winRoots[1] == r'D:\歌曲', winRoots.join('|'));

  final mac = mk('macos', {'HOME': '/Users/a'});
  check('facts.mac.libName', mac.nativeLibFileName == 'libmusic_core.dylib',
      mac.nativeLibFileName);
  check('facts.mac.exeSuffix.empty', mac.exeSuffix.isEmpty);
  check('facts.mac.dataRoot',
      mac.dataRoot('音乐') == '/Users/a/Library/Application Support/音乐',
      mac.dataRoot('音乐'));
  check('facts.mac.roots', mac.defaultMusicRoots().join('|') == '/Users/a/Music|/Users/a/音乐',
      mac.defaultMusicRoots().join('|'));
  check('facts.mac.roots.noDrives',
      mac.defaultMusicRoots().every((p) => !p.contains(r'\')), '');

  final lin = mk('linux', {'HOME': '/home/a'});
  check('facts.linux.libName', lin.nativeLibFileName == 'libmusic_core.so',
      lin.nativeLibFileName);
  check('facts.linux.dataRoot', lin.dataRoot('音乐') == '/home/a/.local/share/音乐',
      lin.dataRoot('音乐'));
  final linXdg = mk('linux', {
    'HOME': '/home/a',
    'XDG_DATA_HOME': '/xdg/data',
    'XDG_MUSIC_DIR': '/mnt/music',
  });
  check('facts.linux.dataRoot.xdg', linXdg.dataRoot('音乐') == '/xdg/data/音乐',
      linXdg.dataRoot('音乐'));
  check('facts.linux.roots.xdgFirst',
      linXdg.defaultMusicRoots().first == '/mnt/music',
      linXdg.defaultMusicRoots().join('|'));
  check('facts.linux.roots.caseSensitive',
      lin.defaultMusicRoots().join('|') == '/home/a/Music|/home/a/音乐',
      lin.defaultMusicRoots().join('|'));

  final and = mk('android', {});
  check('facts.android.libName', and.nativeLibFileName == 'libmusic_core.so',
      and.nativeLibFileName);
  check('facts.android.dataRoot.empty', and.dataRoot('音乐').isEmpty);
  check('facts.android.roots.standard',
      and.defaultMusicRoots().join('|') ==
          '/storage/emulated/0/Music|/storage/emulated/0/音乐',
      and.defaultMusicRoots().join('|'));
  final andExt = mk('android', {
    'EXTERNAL_STORAGE': '/storage/1A2B',
    'HOME': '/data/user/0/app',
  }, exists: (p) =>
      p == '/storage/1A2B/Music' || p == '/data/user/0/app/音乐');
  check('facts.android.roots.externalAndHomeFiltered',
      andExt.defaultMusicRoots().join('|') ==
          '/storage/1A2B/Music|/data/user/0/app/音乐',
      andExt.defaultMusicRoots().join('|'));
  check('facts.android.roots.noDownload',
      andExt.defaultMusicRoots().every((p) => !p.contains('Download')));
  final andEmu = mk('android', {}, exists: (p) => p == '/storage/emulated/0/Music');
  check('facts.android.roots.existsFiltered',
      andEmu.defaultMusicRoots().join('|') == '/storage/emulated/0/Music',
      andEmu.defaultMusicRoots().join('|'));
  check('facts.android.isMobile', and.isMobile && !and.isDesktop);
  final andAlias = mk('android', {
    'EXTERNAL_STORAGE': '/sdcard',
  }, exists: (p) => p.toLowerCase() == '/storage/emulated/0/music');
  check('facts.android.roots.aliasDeduped',
      andAlias.defaultMusicRoots().join('|') == '/storage/emulated/0/Music',
      andAlias.defaultMusicRoots().join('|'));
  check('facts.android.alias.canonical',
      canonicalAndroidStoragePath('/sdcard/music/a.mp3') ==
          '/storage/emulated/0/music/a.mp3');
  check('facts.android.alias.selfPrimary',
      canonicalAndroidStoragePath('/storage/self/primary/Music//a.flac') ==
          '/storage/emulated/0/Music/a.flac');
  final ios = mk('ios', {
    'HOME': '/var/mobile/Containers/Data/Application/X',
  });
  check('facts.ios.libName', ios.nativeLibFileName == 'libmusic_core.dylib');
  check('facts.ios.isMobile', ios.isMobile);
  check('facts.ios.roots', ios.defaultMusicRoots().join('|') ==
      '/var/mobile/Containers/Data/Application/X/Documents/Music|'
          '/var/mobile/Containers/Data/Application/X/Documents/音乐|'
          '/var/mobile/Containers/Data/Application/X/Library/Mobile Documents/com~apple~CloudDocs/Music',
      ios.defaultMusicRoots().join('|'));
  final iosFiltered = mk('ios', {'HOME': '/h'},
      exists: (p) => p == '/h/Documents/Music');
  check('facts.ios.roots.existsFiltered',
      iosFiltered.defaultMusicRoots().join('|') == '/h/Documents/Music',
      iosFiltered.defaultMusicRoots().join('|'));

  // 打开目录的命令：三个平台三种写法，别再写死 explorer.exe。
  check('facts.win.openDir', win.openDirCommand(r'C:\x').join('|') == r'explorer.exe|C:\x',
      win.openDirCommand(r'C:\x').join('|'));
  check('facts.mac.openDir', mac.openDirCommand('/x').join('|') == 'open|/x');
  check('facts.linux.openDir', lin.openDirCommand('/x').join('|') == 'xdg-open|/x');

  // 杀残留进程 / 解压：S2.3 第三批把它们从 plugin_host 里的 if 搬到这里。
  check('facts.win.kill', win.killByNameCommand('netease_source.exe')!.join('|') ==
      'taskkill|/F|/T|/IM|netease_source.exe',
      win.killByNameCommand('x')!.join('|'));
  check('facts.mac.kill', mac.killByNameCommand('netease_source')!.join('|') ==
      'pkill|-f|netease_source');
  check('facts.linux.kill', lin.killByNameCommand('netease_source')!.join('|') ==
      'pkill|-f|netease_source');
  check('facts.android.kill.none', and.killByNameCommand('x') == null);
  check('facts.kill.emptyName', win.killByNameCommand('') == null);

  final winUnzip = win.unzipCommand(r'C:\t\a.zip', r'C:\t\out')!;
  final winUnzipRoot = mk('windows', {'SystemRoot': r'D:\Win'})
      .unzipCommand(r'C:\t\a.zip', r'C:\t\out')!;
  check(
      'facts.win.unzip.powershell',
      winUnzip.first ==
              r'C:\Windows\System32\WindowsPowerShell\v1.0\powershell.exe' &&
          winUnzipRoot.first ==
              r'D:\Win\System32\WindowsPowerShell\v1.0\powershell.exe',
      '${winUnzip.first} | ${winUnzipRoot.first}');
  check('facts.win.unzip.expandArchive',
      winUnzip.last.contains(r'Expand-Archive -LiteralPath "C:\t\a.zip"') &&
          winUnzip.last.contains(r'-DestinationPath "C:\t\out"') &&
          winUnzip.last.endsWith('-Force'),
      winUnzip.last);
  check('facts.linux.unzip.unzipBin',
      lin.unzipCommand('/t/a.zip', '/t/out')!.join('|') == 'unzip|-oq|/t/a.zip|-d|/t/out');
  check('facts.mac.unzip.unzipBin',
      mac.unzipCommand('/t/a.zip', '/t/out')!.join('|') == 'unzip|-oq|/t/a.zip|-d|/t/out');
  check('facts.android.unzip.none', and.unzipCommand('/t/a.zip', '/t/out') == null);
  check('facts.unzip.quoteRejected',
      win.unzipCommand('C:\\t\\a"b.zip', r'C:\t\out') == null);
  check('facts.unzip.emptyRejected', win.unzipCommand('', r'C:\t\out') == null);

  // 字体链：非 Windows 的回退链里不许出现 Windows 字体名（S2.3 第三批）。
  final winFonts = systemFontFallbackFor('windows', face: 'HarmonyOS Sans SC');
  check('font.win.firstIsFace', winFonts.first == 'HarmonyOS Sans SC', winFonts.join('|'));
  check('font.win.dedup',
      winFonts.where((f) => f == 'Microsoft YaHei UI').length == 1, winFonts.join('|'));
  check('font.win.faceNull.ok',
      systemFontFallbackFor('windows').first == 'Microsoft YaHei UI');
  check('font.linux.noWindowsFace',
      !systemFontFallbackFor('linux').any((f) => f.toLowerCase().contains('yahei')));
  check('font.mac.noWindowsFace',
      !systemFontFallbackFor('macos').any((f) => f.toLowerCase().contains('yahei')));
  check('font.linux.cjkFirst', systemFontFallbackFor('linux').first == 'Noto Sans CJK SC');
  check('font.family.win', systemFontFamilyFor('windows') == 'WinSysFont');
  check('font.family.mac', systemFontFamilyFor('macos') == 'PingFang SC');
  check('font.family.linux', systemFontFamilyFor('linux') == 'Noto Sans');
  check('font.family.customKey',
      systemFontFamilyFor('linux', windowsFamily: 'X') == 'Noto Sans');

  // 真实机器上的回归护栏：dataRoot 必须与旧公式逐字符一致，否则用户升级后
  // 会「设置全丢」（其实是换了个目录）。
  final real = PlatformFacts.current();
  if (Platform.isWindows) {
    final legacy = '${Platform.environment['LOCALAPPDATA']}\\音乐';
    check('facts.current.dataRoot==legacy', real.dataRoot('音乐') == legacy,
        real.dataRoot('音乐'));
    check('facts.current.libName', real.nativeLibFileName == 'music_core.dll');
  }
  check('facts.current.os', real.os == Platform.operatingSystem, real.os);

  // ------------------------------------------------------- 壳层分派

  // 分派：本机（Windows）应当是 windows 实现；其它平台至少不能崩。
  final p = PlatformShell.instance;
  stdout.writeln('INFO  os=${Platform.operatingSystem} shell=${p.id}');
  if (Platform.isWindows) {
    check('dispatch.windows', p.id == 'windows', p.id);
  } else {
    check('dispatch.noop-off-windows', p.id == 'none', p.id);
  }

  // 能力位 `hasNativeFileDialog`（S2.3 第二批）：只有 Windows 实现为 true，
  // 其它实现必须是 false —— 否则 UI 会去调不存在的 comdlg32。
  check('cap.fileDialog.noop', s.hasNativeFileDialog == false, '${s.hasNativeFileDialog}');
  if (Platform.isWindows) {
    check('cap.fileDialog.real.windows', p.hasNativeFileDialog,
        '${p.hasNativeFileDialog}');
  }
  // 能力位 `hasSystemIdle`（S2.3 第三批）：Windows 才有 user32!GetLastInputInfo。
  check('cap.systemIdle.noop', s.hasSystemIdle == false, '${s.hasSystemIdle}');
  if (Platform.isWindows) {
    check('cap.systemIdle.real.windows', p.hasSystemIdle, '${p.hasSystemIdle}');
  }

  // debugOverride 生效且可还原。
  PlatformShell.debugOverride(s);
  check('override.applied', identical(PlatformShell.instance, s));
  PlatformShell.debugOverride(null);

  stdout.writeln(_fail == 0 ? '\nALL DONE' : '\n$_fail CHECK(S) FAILED');
  if (_fail != 0) exitCode = 1;
}
