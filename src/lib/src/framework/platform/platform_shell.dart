/// 平台壳层契约（S2）：把「桌面/移动系统的外壳能力」从业务代码里摘出去。
///
/// 为什么要有这一层：现在 SMTC（Windows 媒体会话）、托盘、悬浮歌词、单实例转发
/// 全是一套 Rust FFI，直接散在 `PlayerController` / `main` / `FloatLyricService`
/// 里。这些能力**每个平台都不一样**（Windows 是 SMTC + 托盘，Linux 是 MPRIS +
/// StatusNotifier，Android 是 MediaSession + 通知栏），
/// 只要业务代码还在直连 FFI，跨平台就只能靠改业务代码。
///
/// 契约的设计口径：
/// 1. **只描述意图，不描述实现**——`mediaUpdate` 不叫 `smtcUpdate`；
///    浮层也不叫 float lyric window，但为了少改调用点，名字保持现状。
/// 2. **缺能力必须安全降级**：任何平台上调用任何方法都不能抛异常，
///    「没有媒体会话」就返回 false / 空操作，业务侧不写 `if (Platform.isXxx)`。
/// 3. **单一入口**：`PlatformShell.instance` 是全局唯一取法。
library;

import 'dart:async';
import 'dart:typed_data';

import 'android_shell.dart';
import 'linux_shell.dart';
import 'noop_shell.dart';
import 'windows_shell.dart';

/// Android 系统均衡器（`android.media.audiofx.Equalizer`）一次应用的结果。
class SystemEqualizerResult {
  const SystemEqualizerResult({
    required this.ok,
    this.error,
    this.sessionId,
    this.nativeBandCount,
    this.minMb,
    this.maxMb,
    this.bandLevels = const <int>[],
    this.detail,
  });

  final bool ok;
  final String? error;
  final int? sessionId;
  final int? nativeBandCount;
  final int? minMb;
  final int? maxMb;
  final List<int> bandLevels;
  final String? detail;

  factory SystemEqualizerResult.failed(String error, {String? detail}) =>
      SystemEqualizerResult(ok: false, error: error, detail: detail);
}

abstract class PlatformShell {
  /// 选一个实现。Windows 走 Rust 原生壳，Linux 走 MPRIS 壳，Android 走 Kotlin
  /// MethodChannel 壳；仅未知平台回退 [NoopShell]（不支持状态）。
  static PlatformShell? _instance;

  static PlatformShell get instance => _instance ??= _create();

  static PlatformShell _create() {
    if (windowsShellSupported) return WindowsShell();
    if (androidShellSupported) return AndroidShell();
    if (linuxShellSupported) return LinuxShell();
    return NoopShell();
  }

  /// 仅供自检/测试替换实现，生产代码不要调用。
  static void debugOverride(PlatformShell? shell) => _instance = shell;

  /// 实现标识（日志与诊断用）：`windows` / `none`。
  String get id;

  /// 原生核是否装载成功（不是「平台是不是 Windows」）。
  bool get hasNativeCore;

  /// 是否有可用的系统媒体会话（SMTC / MPRIS / NowPlaying / 通知栏）。
  bool get hasMediaSession;

  /// 是否有托盘/状态栏图标。
  bool get hasTray;

  /// 是否有能力画歌词浮层。
  bool get hasFloatLyric;

  /// 是否有**原生文件选择 / 另存为对话框**。
  ///
  /// 没有时界面不能直接调 [pickFile] 然后「什么都不发生」——那些入口要么隐藏，
  /// 要么改用「手动输入路径」对话框（ui/path_prompt.dart）。
  bool get hasNativeFileDialog;

  /// 是否有系统级**目录选择器**（Android 的 SAF 文件管理器选文件夹）。
  /// 为 true 时「扫描目录」直接打开系统文件管理器；为 false 时保留手动输入路径。
  bool get hasNativeDirectoryDialog => false;

  /// 是否有**原生单文件选择器**（用于导入 `.js` 插件脚本，Android 走 SAF
  /// ACTION_OPEN_DOCUMENT，桌面走文件对话框）。
  bool get hasPluginFilePicker => false;

  /// 弹出系统文件选择器读取一个插件脚本文本，返回 `{name, content}`；取消返回 null。
  Future<Map<String, String>?> pickPluginFile() async => null;

  /// 打开系统目录选择器，返回可扫描的本地路径；取消或失败返回 null。
  Future<String?> pickDirectory({String? initial}) async => null;

  /// 在系统文件管理器里打开指定目录；成功启动返回 true。
  Future<bool> openDirectory(String path) async => false;

  /// Android 11+ 是否已授予「所有文件访问权限」；其它平台恒为 true。
  Future<bool> hasAllFilesAccess() async => true;

  /// 申请「所有文件访问权限」（Android 跳系统设置页等待返回）；返回是否已授权。
  Future<bool> requestAllFilesAccess() async => false;

  /// 用系统默认浏览器打开外部链接（Android 走 ACTION_VIEW）。
  Future<bool> openExternalUrl(String url) async => false;

  /// 播放 MV 视频。Android 走原生全屏播放器（`headers` 随视频请求带给 CDN）；
  /// 桌面端交给系统默认播放器，带 headers 时由宿主本机回环转发补上请求头。
  Future<bool> openMvVideo({
    required String url,
    required String title,
    Map<String, String> headers = const {},
  }) async =>
      false;

  /// 调起系统 APK 安装器。返回 `started` / `permission` / `missing` / `failed`。
  Future<String?> installApk(String path) async => 'failed';

  /// 诊断能力标记：本平台是否具备系统级空闲时长来源。
  ///
  /// 睡眠定时已全部迁入 Rust 核心：Windows 由 Rust 直接读取
  /// `user32!GetLastInputInfo`，Android / Linux 由 Flutter 上报输入事件，
  /// Dart 不再通过 FFI 读取 user32，此字段仅用于媒体诊断页展示。
  bool get hasSystemIdle;

  /// 是否支持通过麦克风监听睡眠声音（智能关闭用）。
  ///
  /// 目前只有 Android 原生壳提供；桌面端退回系统空闲时长判定。
  bool get hasSleepSound => false;

  /// 申请麦克风权限并开始睡眠声音监测。权限被拒或启动失败返回 false。
  Future<bool> startSleepSound() async => false;

  /// 停止睡眠声音监测并释放麦克风。
  Future<void> stopSleepSound() async {}

  /// 取最近一次声音响度（0..1）；还没有采样时返回 null。
  double? takeSleepSoundLevel() => null;

  // ---------------------------------------------------------------- 进程与窗口

  /// 单实例判定。返回 true 表示「我是唯一实例，继续启动」；
  /// 返回 false 表示已有实例在跑（实现方负责把它置前并转发待打开文件），本进程应退出。
  ///
  /// **任何情况下都不能因为壳层缺失而返回 false**，否则用户双击打不开程序。
  bool singleInstance();

  /// 装上托盘、把主窗的关闭行为改成「隐藏到托盘」。
  void start({bool closeToTray = true});

  void setCloseToTray(bool v);

  bool trayAlive();

  bool mainVisible();

  void showMain();

  /// 托盘悬浮提示（一般写「歌名 - 歌手」）。
  void setTip(String text);

  /// 取走别的实例转发来的待打开文件路径（没有则 null）。
  String? takeOpenPath();

  /// 原生事件通道：Android 的媒体键动作由 Kotlin 即时推送，主线程不再轮询。
  /// 桌面端默认不产生事件，仍由主线程低频读取 [takeMediaAction]。
  Stream<int> get mediaActions => const Stream<int>.empty();

  /// 原生事件通道：Android 收到新的待打开音频时推送一次唤醒，随后调用
  /// [takeOpenPaths] 原子取走路径；桌面端默认不产生事件。
  Stream<void> get openPathsReady => const Stream<void>.empty();

  /// 取走一批待打开文件路径。桌面端默认兼容旧的 [takeOpenPath] 单路径接口，
  /// Android 端一次拉取系统打开 / 分享缓冲的全部音频路径。
  Future<List<String>> takeOpenPaths() async {
    final p = takeOpenPath();
    return p == null ? const <String>[] : <String>[p];
  }

  /// 取走外部打开失败时的简短用户提示；默认没有。
  List<String> takeOpenErrors() => const <String>[];

  // ---------------------------------------------------------------- 系统均衡器

  /// 是否有原生系统均衡器。目前只有 Android 通过 Equalizer 实现；
  /// Windows / Linux 走 mpv `af` 滤镜，不经过这里。
  bool get hasSystemEqualizer => false;

  /// 把开关与 10 段增益应用到指定音频 session 的系统均衡器。
  /// 失败时返回 `ok=false` 与可直接展示的简短原因，绝不抛异常。
  Future<SystemEqualizerResult> applySystemEqualizer({
    required int sessionId,
    required bool enabled,
    required List<int> gains,
    required List<int> frequencies,
  }) async =>
      SystemEqualizerResult.failed('当前设备不支持系统均衡器');

  /// 释放当前绑定的系统均衡器（退出播放器 / Activity 销毁时）。
  Future<void> releaseSystemEqualizer() async {}

  // ---------------------------------------------------------------- 媒体会话

  bool mediaInit();

  void mediaUpdate(String title, String artist, String album, int durationMs,
      [String coverUrl = '']);

  void mediaStatus(bool playing);

  void mediaPosition(int posMs, int durationMs);

  void mediaThumb(Uint8List bytes);

  /// 取一个待处理的系统媒体键动作：
  /// 0 无 / 1 切换 / 2 播放 / 3 暂停 / 4 下一首 / 5 上一首 / 6 停止 / 7 快进 / 8 快退
  /// / 9 跳转（位置用 [takeMediaSeekMs] 取）。
  int takeMediaAction();

  /// 与 [takeMediaAction] 的 9 号动作配套：取走待跳转到的毫秒位置。
  int takeMediaSeekMs() => 0;

  void mediaShutdown();

  // ---------------------------------------------------------------- 歌词浮层

  bool floatStart({int x = -1, int y = -1, int w = 860, int h = 120});

  void floatUpdate(String main, String sub);

  /// [progress] 为当前行逐词进度 0..1；[wordTiming] 为 false 表示没有逐词
  /// 时间，原生必须整句高亮，不能按 [progress] 做局部渐变填充。
  void floatUpdateEx(String main, String sub, double progress,
      {bool wordTiming = true});

  void floatSetPos(int x, int y);

  void floatStop();

  bool floatAlive();

  void floatSetConfig({
    int fontSize = 22,
    int opacity = 100,
    bool showSub = true,
    bool onTop = true,
    int style = 1,
    int weight = 2,
    bool locked = false,
  });

  Map<String, int>? floatGetConfig();

  bool floatSetColors({required int base, required int hi, required int sub});

  /// 打开浮层前确保系统权限（Android 的「显示在其他应用上层」）。
  /// 桌面端默认无需额外权限，直接返回 true；缺能力时上层已由
  /// [hasFloatLyric] 拦截，不会走到这里。
  Future<bool> floatEnsurePermission() async => true;

  // ---------------------------------------------------------------- 平台细节

  /// 系统 UI 字体名（Windows 是 Segoe UI / Microsoft YaHei UI 一条链）。
  String? systemFontFace();

  /// 系统 UI 字体文件绝对路径（把字体装进引擎字体族时用）。
  String? systemFontFile();

  /// 抑制平台无障碍栈对主窗的探询（Windows 上是规避引擎 use-after-free 的补丁）。
  void quietA11y();
}
