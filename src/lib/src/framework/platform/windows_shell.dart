/// Windows 实现：SMTC 媒体会话 + 托盘 + Win32 歌词浮层，全部落在 Rust 核里
/// （`music_core.dll`），这里只做一层薄转接，**不加任何逻辑**。
///
/// 为什么不做逻辑：这些行为已经被 2026-12-13 的几轮实测钉住了（幂等初始化、
/// 状态差分、缩略图绕过防盗链），在 Dart 侧再加一层判断只会制造两份真相。
library;

import 'dart:io';
import 'dart:typed_data';

import '../../services/mv_header_relay.dart';
import '../../services/rust_core.dart';
import 'file_picker.dart';
import 'platform_shell.dart';

/// 这个平台能不能用 Rust 原生壳（当前只有 Windows 有 `music_core.dll`）。
bool get windowsShellSupported => Platform.isWindows;

class WindowsShell extends PlatformShell {
  @override
  String get id => 'windows';

  @override
  bool get hasNativeCore => RustCore.available;

  @override
  bool get hasMediaSession => RustCore.smtcAvailable;

  @override
  bool get hasTray => RustCore.shellAvailable;

  @override
  bool get hasFloatLyric => RustCore.floatLyricAvailable;

  // comdlg32 的 OpenFileNameW 是 Windows 独有；其它平台要原生对话框得有 GTK/Cocoa 实现。
  @override
  bool get hasNativeFileDialog => windowsShellSupported;

  @override
  bool get hasNativeDirectoryDialog => windowsShellSupported;

  @override
  Future<String?> pickDirectory({String? initial}) async {
    if (!windowsShellSupported) return null;
    return pickFolder(title: '选择文件夹');
  }

  @override
  Future<bool> openDirectory(String path) async {
    final dir = path.trim();
    if (dir.isEmpty) return false;
    try {
      if (!await Directory(dir).exists()) return false;
      await Process.start('explorer.exe', [dir],
          mode: ProcessStartMode.detached);
      return true;
    } catch (_) {
      return false;
    }
  }

  // 诊断能力标记：实际空闲读取由 Rust 核心完成，Dart 侧不调用 user32。
  @override
  bool get hasSystemIdle => windowsShellSupported;

  @override
  Future<bool> openMvVideo({
    required String url,
    required String title,
    Map<String, String> headers = const {},
  }) async {
    final target = url.trim();
    if (target.isEmpty) return false;
    var openUrl = target;
    if (headers.isNotEmpty) {
      // 系统默认播放器 / 浏览器没法给单个视频地址加 Referer、UA 等请求头：
      // 先经本机回环转发代理补头，再把本地地址交给系统打开。
      final local = await MvHeaderRelay.instance.wrap(target, headers);
      if (local == null) return false;
      openUrl = local;
    }
    try {
      await Process.start(
        'rundll32.exe',
        ['url.dll,FileProtocolHandler', openUrl],
        mode: ProcessStartMode.detached,
      );
      return true;
    } catch (_) {
      return false;
    }
  }

  @override
  bool singleInstance() => RustCore.shellSingleInstance();

  @override
  void start({bool closeToTray = true}) =>
      RustCore.shellStart(closeToTray: closeToTray);

  @override
  void setCloseToTray(bool v) => RustCore.shellSetCloseToTray(v);

  @override
  bool trayAlive() => RustCore.shellTrayAlive();

  @override
  bool mainVisible() => RustCore.shellMainVisible();

  @override
  void showMain() => RustCore.shellShowMain();

  @override
  void setTip(String text) => RustCore.shellSetTip(text);

  @override
  String? takeOpenPath() => RustCore.shellTakeOpenPath();

  @override
  bool mediaInit() => RustCore.smtcInit();

  @override
  void mediaUpdate(String title, String artist, String album, int durationMs,
          [String coverUrl = '']) =>
      RustCore.smtcUpdate(title, artist, album, durationMs, coverUrl);

  @override
  void mediaStatus(bool playing) => RustCore.smtcStatus(playing);

  @override
  void mediaPosition(int posMs, int durationMs) =>
      RustCore.smtcPosition(posMs, durationMs);

  @override
  void mediaThumb(Uint8List bytes) => RustCore.smtcSetThumb(bytes);

  @override
  int takeMediaAction() => RustCore.smtcTakeAction();

  @override
  void mediaShutdown() => RustCore.smtcShutdown();

  @override
  bool floatStart({int x = -1, int y = -1, int w = 860, int h = 120}) =>
      RustCore.floatLyricStart(x: x, y: y, w: w, h: h);

  @override
  void floatUpdate(String main, String sub) =>
      RustCore.floatLyricUpdate(main, sub);

  @override
  void floatUpdateEx(String main, String sub, double progress,
          {bool wordTiming = true}) =>
      RustCore.floatLyricUpdateEx(main, sub, progress, wordTiming: wordTiming);

  @override
  void floatSetPos(int x, int y) => RustCore.floatLyricSetPos(x, y);

  @override
  void floatStop() => RustCore.floatLyricStop();

  @override
  bool floatAlive() => RustCore.floatLyricAlive();

  @override
  void floatSetConfig({
    int fontSize = 22,
    int opacity = 100,
    bool showSub = true,
    bool onTop = true,
    int style = 1,
    int weight = 2,
    bool locked = false,
  }) =>
      RustCore.floatLyricSetConfig(
        fontSize: fontSize,
        opacity: opacity,
        showSub: showSub,
        onTop: onTop,
        style: style,
        weight: weight,
        locked: locked,
      );

  @override
  Map<String, int>? floatGetConfig() => RustCore.floatLyricGetConfig();

  @override
  bool floatSetColors({required int base, required int hi, required int sub}) =>
      RustCore.floatLyricSetColors(base: base, hi: hi, sub: sub);

  @override
  String? systemFontFace() => RustCore.winSystemFontFace();

  @override
  String? systemFontFile() => RustCore.winSystemFontFile();

  @override
  void quietA11y() => RustCore.winQuietA11y();
}
