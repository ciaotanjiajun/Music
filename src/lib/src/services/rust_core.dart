import 'dart:convert';
import 'dart:ffi';
import 'dart:io' show Directory, Platform, stderr;
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

typedef _WeapiEncryptNative = Int32 Function(
    Pointer<Utf8> json,
    Pointer<Utf8> paramsOut,
    IntPtr paramsCap,
    Pointer<Utf8> secOut,
    IntPtr secCap);
typedef _WeapiEncryptDart = int Function(Pointer<Utf8> json,
    Pointer<Utf8> paramsOut, int paramsCap, Pointer<Utf8> secOut, int secCap);

typedef _FloatStartNative = Int32 Function(Int32, Int32, Int32, Int32);
typedef _FloatStartDart = int Function(int, int, int, int);
typedef _FloatUpdateNative = Int32 Function(Pointer<Utf8>, Pointer<Utf8>);
typedef _FloatUpdateDart = int Function(Pointer<Utf8>, Pointer<Utf8>);
typedef _FloatPosNative = Int32 Function(Int32, Int32);
typedef _FloatPosDart = int Function(int, int);
typedef _FloatVoidNative = Int32 Function();
typedef _FloatVoidDart = int Function();
typedef _FloatUpdateExNative = Int32 Function(
    Pointer<Utf8>, Pointer<Utf8>, Float);
typedef _FloatUpdateExDart = int Function(Pointer<Utf8>, Pointer<Utf8>, double);
typedef _FloatSetConfigNative = Int32 Function(
    Int32, Int32, Int32, Int32, Int32, Int32, Int32);
typedef _FloatSetConfigDart = int Function(int, int, int, int, int, int, int);
typedef _FloatGetConfigNative = Int32 Function(
    Pointer<Int32>,
    Pointer<Int32>,
    Pointer<Int32>,
    Pointer<Int32>,
    Pointer<Int32>,
    Pointer<Int32>,
    Pointer<Int32>,
    Pointer<Int32>,
    Pointer<Int32>);
typedef _FloatGetConfigDart = int Function(
    Pointer<Int32>,
    Pointer<Int32>,
    Pointer<Int32>,
    Pointer<Int32>,
    Pointer<Int32>,
    Pointer<Int32>,
    Pointer<Int32>,
    Pointer<Int32>,
    Pointer<Int32>);
typedef _FloatSetColorsNative = Int32 Function(Int32, Int32, Int32);
typedef _FloatSetColorsDart = int Function(int, int, int);

typedef _SmtcInitNative = Int32 Function(IntPtr);
typedef _SmtcInitDart = int Function(int);
typedef _SmtcUpdateNative = Int32 Function(
    Pointer<Utf8>, Pointer<Utf8>, Pointer<Utf8>, Int64, Pointer<Utf8>);
typedef _SmtcUpdateDart = int Function(
    Pointer<Utf8>, Pointer<Utf8>, Pointer<Utf8>, int, Pointer<Utf8>);
typedef _SmtcStatusNative = Int32 Function(Int32);
typedef _SmtcStatusDart = int Function(int);
typedef _SmtcPosNative = Int32 Function(Int64, Int64);
typedef _SmtcPosDart = int Function(int, int);
typedef _SmtcSetThumbNative = Int32 Function(Pointer<Uint8>, IntPtr);
typedef _SmtcSetThumbDart = int Function(Pointer<Uint8>, int);
typedef _SmtcVoidNative = Int32 Function();
typedef _SmtcVoidDart = int Function();
typedef _WinQuietA11yNative = Int32 Function();
typedef _WinQuietA11yDart = int Function();
typedef _WinFontNameNative = IntPtr Function(Pointer<Uint8>, IntPtr);
typedef _WinFontNameDart = int Function(Pointer<Uint8>, int);
typedef _AudioAnalyzeNative = Int32 Function(Pointer<Utf8>, Pointer<Utf8>, IntPtr);
typedef _AudioAnalyzeDart = int Function(Pointer<Utf8>, Pointer<Utf8>, int);
typedef _SleepTimerCommandNative = Pointer<Utf8> Function(Pointer<Utf8>);
typedef _SleepTimerCommandDart = Pointer<Utf8> Function(Pointer<Utf8>);
typedef _SleepTimerSnapshotNative = Pointer<Utf8> Function();
typedef _SleepTimerSnapshotDart = Pointer<Utf8> Function();
typedef _SleepTimerFreeNative = Void Function(Pointer<Utf8>);
typedef _SleepTimerFreeDart = void Function(Pointer<Utf8>);
typedef _CoreCommandNative = Pointer<Utf8> Function(Pointer<Utf8>);
typedef _CoreCommandDart = Pointer<Utf8> Function(Pointer<Utf8>);
typedef _CoreSnapshotNative = Pointer<Utf8> Function();
typedef _CoreSnapshotDart = Pointer<Utf8> Function();
typedef _CoreFreeNative = Void Function(Pointer<Utf8>);
typedef _CoreFreeDart = void Function(Pointer<Utf8>);
typedef _HttpWaitEventsNative = Pointer<Utf8> Function(Uint32);
typedef _HttpWaitEventsDart = Pointer<Utf8> Function(int);

// 桌面壳层（单实例 / 托盘 / 关闭到托盘）
typedef _ShellI32Native = Int32 Function(Int32);
typedef _ShellI32Dart = int Function(int);
typedef _ShellVoidNative = Int32 Function();
typedef _ShellVoidDart = int Function();
typedef _ShellBufNative = Int32 Function(Pointer<Uint8>, IntPtr);
typedef _ShellBufDart = int Function(Pointer<Uint8>, int);
typedef _SmtcDiagNative = Int32 Function(Pointer<Int32>);
typedef _SmtcDiagDart = int Function(Pointer<Int32>);
typedef _SmtcHwndNative = IntPtr Function();
typedef _SmtcHwndDart = int Function();

/// Rust 核心库（music_core）封装。
///
/// 普通辅助能力（weapi / 托盘 / SMTC 等）加载失败时返回 null，由调用方按平台能力
/// 安全降级；睡眠定时是强制能力：三端安装包必须携带带 `sleep_timer_command`、
/// `sleep_timer_snapshot` 与 `sleep_timer_free_string` 符号的 `music_core`，
/// 缺失时明确抛错并在启动自检记录日志，禁止退回 Dart 状态机。
class RustCore {
  static _WeapiEncryptDart? _weapiEncrypt;
  static _FloatStartDart? _floatStart;
  static _FloatUpdateDart? _floatUpdate;
  static _FloatPosDart? _floatSetPos;
  static _FloatVoidDart? _floatStop;
  static _FloatVoidDart? _floatAlive;
  static _FloatUpdateExDart? _floatUpdateEx;
  static _FloatSetConfigDart? _floatSetConfig;
  static _FloatGetConfigDart? _floatGetConfig;
  static _FloatSetColorsDart? _floatSetColors;
  static _SmtcInitDart? _smtcInit;
  static _SmtcUpdateDart? _smtcUpdate;
  static _SmtcStatusDart? _smtcStatus;
  static _SmtcPosDart? _smtcPosition;
  static _SmtcSetThumbDart? _smtcSetThumb;
  static _SmtcVoidDart? _smtcShutdown;
  static _WinQuietA11yDart? _winQuietA11y;
  static _ShellVoidDart? _shellSingle;
  static _ShellI32Dart? _shellStart;
  static _ShellI32Dart? _shellSetCloseToTray;
  static _ShellVoidDart? _shellTrayAlive;
  static _ShellVoidDart? _shellMainVisible;
  static _ShellVoidDart? _shellShowMain;
  static _ShellBufDart? _shellSetTip;
  static _ShellBufDart? _shellTakeOpenPath;
  static _ShellVoidDart? _smtcTakeAction;
  static _ShellI32Dart? _shellWaitEvents;
  static _SmtcDiagDart? _smtcDiag;
  static _SmtcHwndDart? _smtcDiagHwnd;
  static _ShellBufDart? _smtcLogPath;
  static bool _shellOk = false;
  static _WinFontNameDart? _winFontFace;
  static _WinFontNameDart? _winFontFile;
  static _AudioAnalyzeDart? _audioAnalyze;
  static _SleepTimerCommandDart? _sleepTimerCommand;
  static _SleepTimerSnapshotDart? _sleepTimerSnapshot;
  static _SleepTimerFreeDart? _sleepTimerFree;
  static _CoreCommandDart? _coreCommand;
  static _CoreSnapshotDart? _coreSnapshot;
  static _CoreFreeDart? _coreFree;
  static _HttpWaitEventsDart? _httpWaitEvents;
  static String? _loadError;
  static bool _tried = false;
  static String? _sysFontFace;

  static const List<String> sleepTimerSymbols = [
    'sleep_timer_command',
    'sleep_timer_snapshot',
    'sleep_timer_free_string',
  ];

  static const List<String> coreSymbols = [
    'music_core_command',
    'music_core_snapshot',
    'music_core_free_string',
    'http_wait_events',
    'shell_wait_events',
  ];

  static bool get coreAvailable {
    _ensure();
    return _coreCommand != null &&
        _coreSnapshot != null &&
        _coreFree != null &&
        _httpWaitEvents != null &&
        _shellWaitEvents != null &&
        _sleepTimerCommand != null &&
        _sleepTimerSnapshot != null &&
        _sleepTimerFree != null;
  }

  /// 启动自检：统一业务核心与睡眠定时符号缺一不可，缺失直接致命失败。
  static void ensureCoreAvailable() {
    _ensure();
    if (coreAvailable) return;
    final missing = <String>[
      if (_coreCommand == null) 'music_core_command',
      if (_coreSnapshot == null) 'music_core_snapshot',
      if (_coreFree == null) 'music_core_free_string',
      if (_httpWaitEvents == null) 'http_wait_events',
      if (_shellWaitEvents == null) 'shell_wait_events',
      if (_sleepTimerCommand == null) 'sleep_timer_command',
      if (_sleepTimerSnapshot == null) 'sleep_timer_snapshot',
      if (_sleepTimerFree == null) 'sleep_timer_free_string',
    ];
    final reason = _loadError ?? '未找到符号: ${missing.join(", ")}';
    final message = '[music_core] FATAL Rust 业务核心 FFI 不可用：$reason';
    stderr.writeln(message);
    throw StateError(message);
  }

  static Map<String, dynamic> _decodeCoreJson(Pointer<Utf8> out, String symbol) {
    if (out == nullptr) throw StateError('[music_core] $symbol 返回空指针');
    final raw = out.toDartString();
    if (raw.isEmpty) throw StateError('[music_core] $symbol 返回空字符串');
    final decoded = jsonDecode(raw);
    if (decoded is! Map) {
      throw StateError('[music_core] $symbol 返回非 JSON 对象：$raw');
    }
    return Map<String, dynamic>.from(decoded);
  }

  /// 统一业务命令入口：module/action/payload JSON -> Rust 快照与结果。
  /// 不提供任何 Dart 兜底，符号缺失或返回非法 JSON 一律抛 [StateError]。
  static Map<String, dynamic> coreCommand(
      String module, String action, [Map<String, dynamic>? payload]) {
    _ensure();
    final fn = _coreCommand;
    final free = _coreFree;
    if (fn == null || free == null || _coreSnapshot == null) {
      throw StateError('[music_core] Rust 业务核心 FFI 不可用：'
          '${_loadError ?? coreSymbols.join(", ")}');
    }
    final ptr = jsonEncode({
      'module': module,
      'action': action,
      'payload': payload ?? const <String, dynamic>{},
    }).toNativeUtf8();
    Pointer<Utf8> out = nullptr;
    try {
      out = fn(ptr);
      return _decodeCoreJson(out, 'music_core_command');
    } finally {
      if (out != nullptr) free(out);
      malloc.free(ptr);
    }
  }

  /// 读取统一业务快照与待执行效果队列。
  static Map<String, dynamic> coreSnapshot() {
    _ensure();
    final fn = _coreSnapshot;
    final free = _coreFree;
    if (fn == null || free == null || _coreCommand == null) {
      throw StateError('[music_core] Rust 业务核心 FFI 不可用：'
          '${_loadError ?? coreSymbols.join(", ")}');
    }
    Pointer<Utf8> out = nullptr;
    try {
      out = fn();
      return _decodeCoreJson(out, 'music_core_snapshot');
    } finally {
      if (out != nullptr) free(out);
    }
  }

  /// 释放由其它 JSON 导出 C ABI（如续播/统计内存态）返回的字符串。
  static void freeNativeString(Pointer<Utf8> ptr) {
    _ensure();
    if (ptr != nullptr) _coreFree?.call(ptr);
  }

  /// 阻塞等待 Rust HTTP 运行时事件，只允许在后台 isolate 调用。
  ///
  /// 返回 `{completed:[...], progress:[...]}`；等待在 Rust Condvar 上完成，
  /// 不占用 UI isolate，也不持有统一业务核心锁。
  static Map<String, dynamic> httpWaitEvents(int timeoutMs) {
    _ensure();
    final fn = _httpWaitEvents;
    final free = _coreFree;
    if (fn == null || free == null) {
      throw StateError('[music_core] http_wait_events FFI 不可用：'
          '${_loadError ?? coreSymbols.join(", ")}');
    }
    Pointer<Utf8> out = nullptr;
    try {
      out = fn(timeoutMs.clamp(1, 60000));
      return _decodeCoreJson(out, 'http_wait_events');
    } finally {
      if (out != nullptr) free(out);
    }
  }

  static bool get available {
    _ensure();
    return _weapiEncrypt != null;
  }

  /// 睡眠定时 Rust FFI 是否完整可用（三个符号都必须存在）。
  static bool get sleepTimerAvailable {
    _ensure();
    return _sleepTimerCommand != null &&
        _sleepTimerSnapshot != null &&
        _sleepTimerFree != null;
  }

  /// 启动自检：缺少原生核心库或睡眠定时符号时明确失败并输出诊断。
  static void ensureSleepTimerAvailable() {
    _ensure();
    if (sleepTimerAvailable) return;
    final reason = _loadError ?? '未找到符号: ${sleepTimerSymbols.join(", ")}';
    final message = '[sleep_timer] FATAL music_core FFI 不可用：$reason';
    stderr.writeln(message);
    throw StateError(message);
  }

  static Map<String, dynamic> _decodeSleepTimerSnapshot(
      Pointer<Utf8> out, String symbol) {
    if (out == nullptr) {
      throw StateError('[sleep_timer] $symbol 返回空指针');
    }
    final raw = out.toDartString();
    if (raw.isEmpty) {
      throw StateError('[sleep_timer] $symbol 返回空字符串');
    }
    final decoded = jsonDecode(raw);
    if (decoded is! Map) {
      throw StateError('[sleep_timer] 快照不是 JSON 对象：$raw');
    }
    return Map<String, dynamic>.from(decoded);
  }

  /// 睡眠定时统一命令入口：发送命令 JSON，返回 Rust 快照 Map。
  ///
  /// 时间基准完全由 Rust 内部定时线程与系统时钟提供，Dart 不传时间戳也不自行
  /// 递减倒计时。符号缺失、返回空指针或非法 JSON 都抛 [StateError]，绝不回退
  /// Dart 逻辑。
  static Map<String, dynamic> sleepTimerCommand(Map<String, dynamic> command) {
    _ensure();
    final fn = _sleepTimerCommand;
    final free = _sleepTimerFree;
    if (fn == null || free == null || _sleepTimerSnapshot == null) {
      final reason = _loadError ?? '未找到符号: ${sleepTimerSymbols.join(", ")}';
      throw StateError('[sleep_timer] music_core FFI 不可用：$reason');
    }
    final commandPtr = jsonEncode(command).toNativeUtf8();
    Pointer<Utf8> out = nullptr;
    try {
      out = fn(commandPtr);
      return _decodeSleepTimerSnapshot(out, 'sleep_timer_command');
    } finally {
      if (out != nullptr) free(out);
      malloc.free(commandPtr);
    }
  }

  /// 读取 Rust 睡眠定时最新快照（并取走 Rust 产生的待执行效果列表）。
  static Map<String, dynamic> sleepTimerSnapshot() {
    _ensure();
    final fn = _sleepTimerSnapshot;
    final free = _sleepTimerFree;
    if (fn == null || free == null || _sleepTimerCommand == null) {
      final reason = _loadError ?? '未找到符号: ${sleepTimerSymbols.join(", ")}';
      throw StateError('[sleep_timer] music_core FFI 不可用：$reason');
    }
    Pointer<Utf8> out = nullptr;
    try {
      out = fn();
      return _decodeSleepTimerSnapshot(out, 'sleep_timer_snapshot');
    } finally {
      if (out != nullptr) free(out);
    }
  }

  /// 悬浮歌词窗是否可用（Windows + 新版核心库）。
  static bool get floatLyricAvailable {
    _ensure();
    return _floatStart != null;
  }

  static DynamicLibrary? _scalarLib;

  /// 高频标量/追踪 C ABI 所在的动态库；仅在原生核心可用时非空。
  static DynamicLibrary? get nativeLibrary {
    _ensure();
    return _scalarLib;
  }

  static void _ensure() {
    if (_tried) return;
    _tried = true;
    try {
      _scalarLib = _open();
    } catch (_) {
      _scalarLib = null;
    }
    try {
      final lib = _open();
      _weapiEncrypt =
          lib.lookupFunction<_WeapiEncryptNative, _WeapiEncryptDart>(
              'weapi_encrypt');
    } catch (_) {
      _weapiEncrypt = null;
    }
    try {
      final lib = _open();
      _floatStart = lib.lookupFunction<_FloatStartNative, _FloatStartDart>(
          'float_lyric_start');
      _floatUpdate = lib.lookupFunction<_FloatUpdateNative, _FloatUpdateDart>(
          'float_lyric_update');
      _floatSetPos = lib.lookupFunction<_FloatPosNative, _FloatPosDart>(
          'float_lyric_set_pos');
      _floatStop = lib
          .lookupFunction<_FloatVoidNative, _FloatVoidDart>('float_lyric_stop');
      _floatAlive = lib.lookupFunction<_FloatVoidNative, _FloatVoidDart>(
          'float_lyric_alive');
    } catch (_) {
      _floatStart = null;
    }
    // 逐个独立查找：任何一个符号缺失都不得连累其它（尤其 update_ex 是卡拉OK进度的关键，
    // 若被 set_colors 的异常连带置空，歌词就会整行一个颜色、唱到的不上色）。
    try {
      final lib = _open();
      _floatUpdateEx =
          lib.lookupFunction<_FloatUpdateExNative, _FloatUpdateExDart>(
              'float_lyric_update_ex');
    } catch (_) {
      _floatUpdateEx = null;
    }
    try {
      final lib = _open();
      _floatSetConfig =
          lib.lookupFunction<_FloatSetConfigNative, _FloatSetConfigDart>(
              'float_lyric_set_config');
    } catch (_) {
      _floatSetConfig = null;
    }
    try {
      final lib = _open();
      _floatGetConfig =
          lib.lookupFunction<_FloatGetConfigNative, _FloatGetConfigDart>(
              'float_lyric_get_config');
    } catch (_) {
      _floatGetConfig = null;
    }
    try {
      final lib = _open();
      _floatSetColors =
          lib.lookupFunction<_FloatSetColorsNative, _FloatSetColorsDart>(
              'float_lyric_set_colors');
    } catch (_) {
      _floatSetColors = null;
    }
    try {
      final lib = _open();
      _smtcInit =
          lib.lookupFunction<_SmtcInitNative, _SmtcInitDart>('smtc_init');
      _smtcUpdate =
          lib.lookupFunction<_SmtcUpdateNative, _SmtcUpdateDart>('smtc_update');
      _smtcStatus =
          lib.lookupFunction<_SmtcStatusNative, _SmtcStatusDart>('smtc_status');
      _smtcPosition =
          lib.lookupFunction<_SmtcPosNative, _SmtcPosDart>('smtc_position');
      _smtcShutdown =
          lib.lookupFunction<_SmtcVoidNative, _SmtcVoidDart>('smtc_shutdown');
    } catch (_) {
      _smtcInit = null;
    }
    try {
      final lib = _open();
      _smtcSetThumb =
          lib.lookupFunction<_SmtcSetThumbNative, _SmtcSetThumbDart>(
              'smtc_set_thumb');
    } catch (_) {
      _smtcSetThumb = null;
    }
    try {
      final lib = _open();
      _winQuietA11y =
          lib.lookupFunction<_WinQuietA11yNative, _WinQuietA11yDart>(
              'win_quiet_a11y');
    } catch (_) {
      _winQuietA11y = null;
    }
    try {
      final lib = _open();
      _winFontFace = lib.lookupFunction<_WinFontNameNative, _WinFontNameDart>(
          'win_system_font_face');
      _winFontFile = lib.lookupFunction<_WinFontNameNative, _WinFontNameDart>(
          'win_system_font_file');
    } catch (_) {
      _winFontFace = null;
      _winFontFile = null;
    }
    try {
      final lib = _open();
      _shellSingle = lib.lookupFunction<_ShellVoidNative, _ShellVoidDart>(
          'shell_single_instance');
      _shellStart =
          lib.lookupFunction<_ShellI32Native, _ShellI32Dart>('shell_start');
      _shellSetCloseToTray = lib.lookupFunction<_ShellI32Native, _ShellI32Dart>(
          'shell_set_close_to_tray');
      _shellTrayAlive = lib
          .lookupFunction<_ShellVoidNative, _ShellVoidDart>('shell_tray_alive');
      _shellMainVisible = lib.lookupFunction<_ShellVoidNative, _ShellVoidDart>(
          'shell_main_visible');
      _shellShowMain = lib
          .lookupFunction<_ShellVoidNative, _ShellVoidDart>('shell_show_main');
      _shellSetTip =
          lib.lookupFunction<_ShellBufNative, _ShellBufDart>('shell_set_tip');
      _shellTakeOpenPath = lib.lookupFunction<_ShellBufNative, _ShellBufDart>(
          'shell_take_open_path');
      _shellOk = true;
    } catch (_) {
      _shellOk = false;
    }
    try {
      final lib = _open();
      _shellWaitEvents = lib
          .lookupFunction<_ShellI32Native, _ShellI32Dart>('shell_wait_events');
    } catch (_) {
      _shellWaitEvents = null;
    }
    try {
      final lib = _open();
      _smtcTakeAction = lib
          .lookupFunction<_ShellVoidNative, _ShellVoidDart>('smtc_take_action');
      _smtcDiagHwnd =
          lib.lookupFunction<_SmtcHwndNative, _SmtcHwndDart>('smtc_diag_hwnd');
      _smtcLogPath =
          lib.lookupFunction<_ShellBufNative, _ShellBufDart>('smtc_log_path');
      _smtcDiag =
          lib.lookupFunction<_SmtcDiagNative, _SmtcDiagDart>('smtc_diag');
    } catch (_) {
      _smtcTakeAction = null;
      _smtcDiag = null;
    }
    try {
      final lib = _open();
      _audioAnalyze =
          lib.lookupFunction<_AudioAnalyzeNative, _AudioAnalyzeDart>(
              'audio_analyze_loudness');
    } catch (_) {
      _audioAnalyze = null;
    }
    try {
      final lib = _open();
      _sleepTimerCommand =
          lib.lookupFunction<_SleepTimerCommandNative, _SleepTimerCommandDart>(
              'sleep_timer_command');
      _sleepTimerSnapshot =
          lib.lookupFunction<_SleepTimerSnapshotNative,
              _SleepTimerSnapshotDart>('sleep_timer_snapshot');
      _sleepTimerFree =
          lib.lookupFunction<_SleepTimerFreeNative, _SleepTimerFreeDart>(
              'sleep_timer_free_string');
    } catch (_) {
      _sleepTimerCommand = null;
      _sleepTimerSnapshot = null;
      _sleepTimerFree = null;
    }
    try {
      final lib = _open();
      _coreCommand =
          lib.lookupFunction<_CoreCommandNative, _CoreCommandDart>(
              'music_core_command');
      _coreSnapshot =
          lib.lookupFunction<_CoreSnapshotNative, _CoreSnapshotDart>(
              'music_core_snapshot');
      _coreFree = lib.lookupFunction<_CoreFreeNative, _CoreFreeDart>(
          'music_core_free_string');
      _httpWaitEvents =
          lib.lookupFunction<_HttpWaitEventsNative, _HttpWaitEventsDart>(
              'http_wait_events');
    } catch (_) {
      _coreCommand = null;
      _coreSnapshot = null;
      _coreFree = null;
      _httpWaitEvents = null;
    }
  }

  /// 本地音频响度分析（Rust EBU R128）。库不可用或调用失败返回 null；
  /// 分析失败返回 `ok=false` 的 JSON Map，由调用方按 unsupported 处理。
  static Map<String, dynamic>? audioAnalyzeLoudness(String path) {
    _ensure();
    final fn = _audioAnalyze;
    if (fn == null) return null;
    final pathPtr = path.toNativeUtf8();
    final out = calloc<Uint8>(65536);
    try {
      final rc = fn(
          pathPtr.cast<Utf8>(), out.cast<Utf8>(), 65536);
      if (rc != 0) return null;
      final raw = out.cast<Utf8>().toDartString();
      if (raw.isEmpty) return null;
      final decoded = jsonDecode(raw);
      return decoded is Map ? Map<String, dynamic>.from(decoded) : null;
    } catch (_) {
      return null;
    } finally {
      malloc.free(pathPtr);
      calloc.free(out);
    }
  }

  static DynamicLibrary _open() {
    // 仅支持 Windows `music_core.dll` 与 Linux/Android `libmusic_core.so`。
    // 加载前的系统桥接：此时 Rust 尚未打开，不能反向调用 platform 命令。
    final String name;
    if (Platform.isWindows) {
      name = 'music_core.dll';
    } else if (Platform.isLinux || Platform.isAndroid) {
      name = 'libmusic_core.so';
    } else {
      throw UnsupportedError(
          'unsupported platform: ${Platform.operatingSystem}');
    }
    final candidates = <String>[name];
    // 开发/测试环境：flutter test 常从 src/ 运行，cargo build 产物位于
    // src/rust/target/release/<lib>；仅作为未安装时的开发回退，打包环境仍优先按
    // 标准加载路径查找，并在缺失时由启动自检明确失败。
    final sep = Platform.pathSeparator;
    try {
      candidates.add('${Directory.current.path}${sep}rust${sep}target${sep}release$sep$name');
      if (Platform.isWindows) {
        candidates.add(
            '${Directory.current.path}${sep}..${sep}程序$sep$name');
      }
    } catch (_) {}
    Object? lastError;
    for (final candidate in candidates) {
      try {
        return DynamicLibrary.open(candidate);
      } catch (e) {
        lastError = e;
      }
    }
    _loadError = '$name 加载失败: $lastError';
    throw lastError ?? StateError('无法加载 $name');
  }

  /// weapi 加密；库不可用或调用失败返回 null。
  static Map<String, String>? weapiEncrypt(Map<String, dynamic> payload) {
    _ensure();
    final fn = _weapiEncrypt;
    if (fn == null) return null;
    final jsonPtr = jsonEncode(payload).toNativeUtf8();
    final paramsPtr = calloc<Uint8>(65536);
    final secPtr = calloc<Uint8>(512);
    try {
      final rc = fn(jsonPtr.cast<Utf8>(), paramsPtr.cast<Utf8>(), 65536,
          secPtr.cast<Utf8>(), 512);
      if (rc != 0) return null;
      final params = paramsPtr.cast<Utf8>().toDartString();
      final encSecKey = secPtr.cast<Utf8>().toDartString();
      if (params.isEmpty || encSecKey.isEmpty) return null;
      return {'params': params, 'encSecKey': encSecKey};
    } catch (_) {
      return null;
    } finally {
      malloc.free(jsonPtr);
      calloc.free(paramsPtr);
      calloc.free(secPtr);
    }
  }

  // ---------------------------------------------------------------- 悬浮歌词窗

  /// 创建悬浮歌词窗；x/y 负值表示水平居中、屏幕上方。
  static bool floatLyricStart(
      {int x = -1, int y = -1, int w = 860, int h = 120}) {
    _ensure();
    final fn = _floatStart;
    if (fn == null) return false;
    try {
      return fn(x, y, w, h) == 0;
    } catch (_) {
      return false;
    }
  }

  /// 更新悬浮歌词文本。
  static void floatLyricUpdate(String main, String sub) {
    _ensure();
    final fn = _floatUpdate;
    if (fn == null) return;
    final m = main.toNativeUtf8();
    final s = sub.toNativeUtf8();
    try {
      fn(m.cast<Utf8>(), s.cast<Utf8>());
    } catch (_) {
    } finally {
      malloc.free(m);
      malloc.free(s);
    }
  }

  /// 更新悬浮歌词文本（含逐字进度 0..1；无逐词时间时按 1.0 整句高亮）。
  static void floatLyricUpdateEx(String main, String sub, double progress,
      {bool wordTiming = true}) {
    _ensure();
    final fn = _floatUpdateEx;
    if (fn == null) {
      floatLyricUpdate(main, sub);
      return;
    }
    final m = main.toNativeUtf8();
    final s = sub.toNativeUtf8();
    try {
      fn(m.cast<Utf8>(), s.cast<Utf8>(),
          wordTiming ? progress.clamp(0.0, 1.0) : 1.0);
    } catch (_) {
    } finally {
      malloc.free(m);
      malloc.free(s);
    }
  }

  /// 配置悬浮歌词窗：字号 / 透明度(10-100) / 显示译文 / 置顶 / 样式(0单行 1双行 2大字) / 粗细(0-4) / 锁定（鼠标穿透）。
  static void floatLyricSetConfig({
    int fontSize = 22,
    int opacity = 100,
    bool showSub = true,
    bool onTop = true,
    int style = 1,
    int weight = 2,
    bool locked = false,
  }) {
    _ensure();
    final fn = _floatSetConfig;
    if (fn == null) return;
    try {
      fn(fontSize, opacity, showSub ? 1 : 0, onTop ? 1 : 0, style, weight,
          locked ? 1 : 0);
    } catch (_) {}
  }

  /// 读回原生悬浮窗当前配置（含悬停工具条在原生侧改掉的值）+ 窗口位置。
  /// 窗口未开时返回 null（配置无从读起，pos 也无意义）。
  static Map<String, int>? floatLyricGetConfig() {
    _ensure();
    final fn = _floatGetConfig;
    if (fn == null) return null;
    final p = calloc<Int32>(9);
    try {
      final alive =
          fn(p, p + 1, p + 2, p + 3, p + 4, p + 5, p + 6, p + 7, p + 8);
      if (alive != 1) return null;
      return {
        'fontSize': p[0],
        'opacity': p[1],
        'showSub': p[2],
        'onTop': p[3],
        'style': p[4],
        'weight': p[5],
        'locked': p[6],
        'x': p[7],
        'y': p[8],
      };
    } catch (_) {
      return null;
    } finally {
      calloc.free(p);
    }
  }

  /// Windows 系统当前字体族名（与悬浮歌词同源）。失败返回 null。
  static String? winSystemFontFace() {
    _ensure();
    if (_sysFontFace != null) return _sysFontFace;
    final s = _winFontName(_winFontFace, 256);
    _sysFontFace = s;
    return s;
  }

  /// Windows 系统当前字体文件完整路径（用于把字体装进引擎字体族）。失败返回 null。
  static String? winSystemFontFile() {
    _ensure();
    return _winFontName(_winFontFile, 1024);
  }

  static String? _winFontName(_WinFontNameDart? fn, int cap) {
    if (fn == null) return null;
    final p = calloc<Uint8>(cap);
    try {
      final n = fn(p, cap);
      if (n <= 0) return null;
      final s = utf8.decode(p.asTypedList(n)).trim();
      return s.isEmpty ? null : s;
    } catch (_) {
      return null;
    } finally {
      calloc.free(p);
    }
  }

  /// 同步悬浮歌词配色（与播放页歌词一致）：base=未唱、hi=已唱高亮、sub=译文。
  /// 返回是否真正写入成功（库未就绪/符号缺失时返回 false，供调用方重试）。
  static bool floatLyricSetColors({
    required int base,
    required int hi,
    required int sub,
  }) {
    _ensure();
    final fn = _floatSetColors;
    if (fn == null) return false;
    try {
      fn(base, hi, sub);
      return true;
    } catch (_) {
      return false;
    }
  }

  static void floatLyricSetPos(int x, int y) {
    _ensure();
    try {
      _floatSetPos?.call(x, y);
    } catch (_) {}
  }

  static void floatLyricStop() {
    _ensure();
    try {
      _floatStop?.call();
    } catch (_) {}
  }

  static bool floatLyricAlive() {
    _ensure();
    try {
      return _floatAlive?.call() == 1;
    } catch (_) {
      return false;
    }
  }

  // ---------------------------------------------------------------- SMTC 媒体会话

  /// SMTC 媒体会话是否可用（Windows + 新版核心库）。
  static bool get smtcAvailable {
    _ensure();
    return _smtcInit != null;
  }

  /// 启用媒体会话（hwnd=0：由 Rust 侧查找主窗）。返回 true 表示会话已就绪。
  static bool smtcInit() {
    _ensure();
    try {
      return _smtcInit?.call(0) == 0;
    } catch (_) {
      return false;
    }
  }

  /// 上报曲目元数据。
  static void smtcUpdate(
      String title, String artist, String album, int durationMs,
      [String coverUrl = '']) {
    _ensure();
    final fn = _smtcUpdate;
    if (fn == null) return;
    final t = title.toNativeUtf8();
    final a = artist.toNativeUtf8();
    final al = album.toNativeUtf8();
    final cu = coverUrl.toNativeUtf8();
    try {
      fn(t.cast<Utf8>(), a.cast<Utf8>(), al.cast<Utf8>(), durationMs,
          cu.cast<Utf8>());
    } catch (_) {
    } finally {
      malloc.free(t);
      malloc.free(a);
      malloc.free(al);
      malloc.free(cu);
    }
  }

  /// 上报播放状态（true=播放）。
  static void smtcStatus(bool playing) {
    _ensure();
    try {
      _smtcStatus?.call(playing ? 1 : 0);
    } catch (_) {}
  }

  /// 上报播放进度（毫秒）。
  static void smtcPosition(int posMs, int durationMs) {
    _ensure();
    try {
      _smtcPosition?.call(posMs, durationMs);
    } catch (_) {}
  }

  /// 上报封面缩略图字节（绕过 CDN Referer 防盗链）。
  static void smtcSetThumb(Uint8List bytes) {
    _ensure();
    final fn = _smtcSetThumb;
    if (fn == null || bytes.isEmpty) return;
    final ptr = malloc<Uint8>(bytes.length);
    ptr.asTypedList(bytes.length).setAll(0, bytes);
    try {
      fn(ptr, bytes.length);
    } catch (_) {
    } finally {
      malloc.free(ptr);
    }
  }

  static void smtcShutdown() {
    _ensure();
    try {
      _smtcShutdown?.call();
    } catch (_) {}
  }

  /// 抑制 Flutter 主窗的 UIA 无障碍提供器（规避引擎 use-after-free 崩溃）。
  /// 幂等；应在启动早期、任何窗口交互前调用一次。
  static void winQuietA11y() {
    _ensure();
    try {
      _winQuietA11y?.call();
    } catch (_) {}
  }

  // ---------------------------------------------------------------- 桌面壳层

  /// 桌面壳层（单实例 / 托盘 / 关闭到托盘）是否可用。
  static bool get shellAvailable {
    _ensure();
    return _shellOk;
  }

  /// 单实例判定。
  /// 返回 true：本进程是唯一实例，继续启动；
  /// 返回 false：已有实例在运行（Rust 已把它的窗口置前，并把本次命令行的音频
  /// 文件转发过去），本进程应当立即退出。
  /// 库不可用时返回 true，绝不因为壳层缺失而拦住用户启动。
  static bool shellSingleInstance() {
    _ensure();
    try {
      return _shellSingle?.call() == 1;
    } catch (_) {
      return true;
    }
  }

  /// 启动托盘与主窗子类化（幂等）。[closeToTray] 为真时关闭窗口只隐藏，音乐继续播。
  static void shellStart({bool closeToTray = true}) {
    _ensure();
    try {
      _shellStart?.call(closeToTray ? 1 : 0);
    } catch (_) {}
  }

  static void shellSetCloseToTray(bool v) {
    _ensure();
    try {
      _shellSetCloseToTray?.call(v ? 1 : 0);
    } catch (_) {}
  }

  static bool shellTrayAlive() {
    _ensure();
    try {
      return _shellTrayAlive?.call() == 1;
    } catch (_) {
      return false;
    }
  }

  static bool shellMainVisible() {
    _ensure();
    try {
      return _shellMainVisible?.call() == 1;
    } catch (_) {
      return true;
    }
  }

  static void shellShowMain() {
    _ensure();
    try {
      _shellShowMain?.call();
    } catch (_) {}
  }

  /// 更新托盘悬浮提示（一般写「歌名 - 歌手」）。
  static void shellSetTip(String text) {
    _ensure();
    final fn = _shellSetTip;
    if (fn == null || text.isEmpty) return;
    final bytes =
        utf8.encode(text.length > 100 ? text.substring(0, 100) : text);
    final p = malloc<Uint8>(bytes.length + 1);
    try {
      p.asTypedList(bytes.length).setAll(0, bytes);
      p[bytes.length] = 0;
      fn(p, bytes.length);
    } catch (_) {
    } finally {
      malloc.free(p);
    }
  }

  /// 取走第二个实例转发来的待打开文件路径（无则 null）。
  static String? shellTakeOpenPath() {
    _ensure();
    final fn = _shellTakeOpenPath;
    if (fn == null) return null;
    final p = calloc<Uint8>(2048);
    try {
      final n = fn(p, 2048);
      if (n <= 0) return null;
      final s = utf8.decode(p.asTypedList(n)).trim();
      return s.isEmpty ? null : s;
    } catch (_) {
      return null;
    } finally {
      calloc.free(p);
    }
  }

  /// 取走一个待处理的媒体键动作：0 无 / 1 切换 / 2 播放 / 3 暂停 /
  /// 4 下一首 / 5 上一首 / 6 停止 / 7 快进 / 8 快退。
  static int smtcTakeAction() {
    _ensure();
    try {
      return _smtcTakeAction?.call() ?? 0;
    } catch (_) {
      return 0;
    }
  }

  /// 阻塞等待桌面壳层事件（媒体键动作码 1..9 / 100 待打开文件 / 0 超时）。
  /// 仅由后台 isolate 调用，空闲时阻塞在 Rust Condvar 上，不唤醒 UI isolate。
  static int shellWaitEvents(int timeoutMs) {
    _ensure();
    try {
      return _shellWaitEvents?.call(timeoutMs) ?? 0;
    } catch (_) {
      return 0;
    }
  }

  /// 媒体会话诊断快照。
  static Map<String, int> smtcDiag() {
    _ensure();
    final fn = _smtcDiag;
    if (fn == null) return const {};
    final p = calloc<Int32>(5);
    try {
      if (fn(p) != 0) return const {};
      return {
        'ready': p[0],
        'lastHr': p[1],
        'ok': p[2],
        'fail': p[3],
        'buttons': p[4],
      };
    } catch (_) {
      return const {};
    } finally {
      calloc.free(p);
    }
  }

  /// 媒体会话绑定的主窗口句柄（0 = 未绑定）。
  static int smtcDiagHwnd() {
    _ensure();
    try {
      return _smtcDiagHwnd?.call() ?? 0;
    } catch (_) {
      return 0;
    }
  }

  /// 媒体会话诊断日志（smtc.log）的绝对路径。
  static String? smtcLogPath() {
    _ensure();
    final fn = _smtcLogPath;
    if (fn == null) return null;
    final p = calloc<Uint8>(1024);
    try {
      final n = fn(p, 1024);
      if (n <= 0) return null;
      final s = utf8.decode(p.asTypedList(n)).trim();
      return s.isEmpty ? null : s;
    } catch (_) {
      return null;
    } finally {
      calloc.free(p);
    }
  }
}

