import 'dart:ffi';

import 'package:ffi/ffi.dart';

import '../framework/platform/platform_shell.dart';

final class _LastInputInfo extends Struct {
  @Uint32()
  external int cbSize;
  @Uint32()
  external int dwTime;
}

/// 系统空闲时长检测，用于“睡眠自动暂停”。
///
/// Windows：通过 user32!GetLastInputInfo 获取真实的鼠标/键盘无输入时长；
/// 其他平台：退化为应用内交互（点击/触摸）计时。
class IdleDetector {
  static DateTime? _lastAppActivity;

  /// 应用内任意指针交互时调用。
  static void noteAppActivity() => _lastAppActivity = DateTime.now();

  /// 距离上一次应用内交互的时长。
  static Duration? get appIdle => _lastAppActivity == null
      ? null
      : DateTime.now().difference(_lastAppActivity!);

  /// 系统级（鼠标/键盘）空闲时长；不支持的平台返回 null。
  ///
  /// 判据是**能力位**而不是 `Platform.isWindows`：能力位可以被自检注入/断言，
  /// 也不会在非 Windows 上去 `DynamicLibrary.open('user32.dll')`。
  static Duration? get systemIdle {
    if (!PlatformShell.instance.hasSystemIdle) return null;
    try {
      final lastInput = _lastInputTick();
      if (lastInput == null) return null;
      var diff = _tickCount() - lastInput;
      if (diff < 0) diff += 0x100000000; // GetTickCount 回绕
      return Duration(milliseconds: diff);
    } catch (_) {
      return null;
    }
  }

  /// 睡眠检测使用的空闲时长：优先系统输入空闲，退化为应用内空闲。
  static Duration? get idle => systemIdle ?? appIdle;

  // ------------------------------------------------------------- Win32

  static final DynamicLibrary _user32 = DynamicLibrary.open('user32.dll');
  static final DynamicLibrary _kernel32 = DynamicLibrary.open('kernel32.dll');

  static int _tickCount() => _kernel32
      .lookupFunction<Uint32 Function(), int Function()>('GetTickCount')();

  static int? _lastInputTick() {
    final getLastInputInfo = _user32.lookupFunction<
        Int32 Function(Pointer<_LastInputInfo>),
        int Function(Pointer<_LastInputInfo>)>('GetLastInputInfo');
    final info = calloc<_LastInputInfo>();
    try {
      info.ref.cbSize = sizeOf<_LastInputInfo>();
      final ok = getLastInputInfo(info);
      return ok == 0 ? null : info.ref.dwTime;
    } finally {
      calloc.free(info);
    }
  }
}
