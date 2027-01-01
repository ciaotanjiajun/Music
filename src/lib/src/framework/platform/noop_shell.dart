/// 无壳实现：仅给未知/不支持平台的兜底，不提供打开外部程序等平台命令。
///
/// 契约要求「缺能力必须安全降级」，所以这里全是安全默认值：
/// - [singleInstance] 恒为 true —— 缺壳层绝不能拦住用户启动；
/// - 媒体会话 / 托盘 / 浮层全部当作「没有」，返回 false 或空操作；
/// - 任何调用都不抛异常，业务侧因此不需要写 `Platform.isXxx` 分支。
///
/// 这个类不是「临时占位然后就不管了」，它是**移动端与 Linux 的真实起点**：
/// 后面接 MPRIS / NowPlaying / audio_service 时，新实现替换 `_create()` 里的分派，
/// 业务代码一行不改。
library;

import 'dart:typed_data';

import 'platform_shell.dart';

class NoopShell extends PlatformShell {
  @override
  String get id => 'none';

  @override
  bool get hasNativeCore => false;

  @override
  bool get hasMediaSession => false;

  @override
  bool get hasTray => false;

  @override
  bool get hasFloatLyric => false;

  @override
  bool get hasNativeFileDialog => false;

  @override
  bool get hasSystemIdle => false;

  @override
  bool singleInstance() => true;

  @override
  void start({bool closeToTray = true}) {}

  @override
  void setCloseToTray(bool v) {}

  @override
  bool trayAlive() => false;

  @override
  bool mainVisible() => true;

  @override
  void showMain() {}

  @override
  void setTip(String text) {}

  @override
  String? takeOpenPath() => null;

  @override
  bool mediaInit() => false;

  @override
  void mediaUpdate(String title, String artist, String album, int durationMs,
      [String coverUrl = '']) {}

  @override
  void mediaStatus(bool playing) {}

  @override
  void mediaPosition(int posMs, int durationMs) {}

  @override
  void mediaThumb(Uint8List bytes) {}

  @override
  int takeMediaAction() => 0;

  @override
  void mediaShutdown() {}

  @override
  bool floatStart({int x = -1, int y = -1, int w = 860, int h = 120}) => false;

  @override
  void floatUpdate(String main, String sub) {}

  @override
  void floatUpdateEx(String main, String sub, double progress,
      {bool wordTiming = true}) {}

  @override
  void floatSetPos(int x, int y) {}

  @override
  void floatStop() {}

  @override
  bool floatAlive() => false;

  @override
  void floatSetConfig({
    int fontSize = 22,
    int opacity = 100,
    bool showSub = true,
    bool onTop = true,
    int style = 1,
    int weight = 2,
    bool locked = false,
  }) {}

  @override
  Map<String, int>? floatGetConfig() => null;

  @override
  bool floatSetColors({required int base, required int hi, required int sub}) =>
      false;

  @override
  String? systemFontFace() => null;

  @override
  String? systemFontFile() => null;

  @override
  void quietA11y() {}

  @override
  Future<bool> openExternalUrl(String url) async => false;

  @override
  Future<bool> openDirectory(String path) async => false;
}
