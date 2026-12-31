/// DLL 导出面自检（S2.1）：`dart run tool/check_dll_exports.dart [dll路径]`
///
/// 为什么需要它：Rust 重编出来的 `music_core.dll` **哈希每次都不一样**
/// （PE 头里带时间戳 / PDB 路径），所以「哈希变了」既不能证明改坏、也不能证明没改。
/// 能证明的东西只有两件：① 导出符号一个不少；② 几个安全入口还能正常返回。
/// 这个脚本就把这两件事钉住，重编 DLL 后跑一遍，比对着哈希猜靠谱。
///
/// 只调用**不产生副作用**的入口：
/// - `weapi_encrypt` 纯计算；
/// - `smtc_diag` / `smtc_diag_hwnd` / `smtc_take_action` 只读原子量；
/// - `float_lyric_alive` / `shell_tray_alive` / `shell_main_visible` 只读状态；
/// - `win_system_font_face` 只读取系统字体名。
/// 故意**不调** `smtc_init`（会建系统媒体会话）、`shell_start`（起托盘线程）、
/// `shell_single_instance`（占互斥体）、`float_lyric_start`（开窗）。
library;

import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';

// ---- C 侧签名（只给要真调的这几个） ----
typedef _WeapiNative = Int32 Function(
    Pointer<Uint8>, Pointer<Uint8>, UintPtr, Pointer<Uint8>, UintPtr);
typedef _WeapiDart = int Function(
    Pointer<Uint8>, Pointer<Uint8>, int, Pointer<Uint8>, int);
typedef _DiagNative = Int32 Function(Pointer<Int32>);
typedef _DiagDart = int Function(Pointer<Int32>);
typedef _HwndNative = IntPtr Function();
typedef _HwndDart = int Function();
typedef _I32Native = Int32 Function();
typedef _I32Dart = int Function();
typedef _FontNative = UintPtr Function(Pointer<Uint8>, UintPtr);
typedef _FontDart = int Function(Pointer<Uint8>, int);

/// 全部导出符号（与 `rust/src/*.rs` 里的 `#[no_mangle] pub extern "C"` 一一对应）。
const List<String> kExports = [
  // lib.rs
  'weapi_encrypt',
  // smtc.rs
  'smtc_init',
  'smtc_update',
  'smtc_status',
  'smtc_position',
  'smtc_set_thumb',
  'smtc_shutdown',
  'smtc_take_action',
  'smtc_diag',
  'smtc_diag_hwnd',
  'smtc_log_path',
  // shell.rs
  'shell_single_instance',
  'shell_start',
  'shell_set_close_to_tray',
  'shell_tray_alive',
  'shell_main_visible',
  'shell_show_main',
  'shell_set_tip',
  'shell_take_open_path',
  // float_lyric.rs
  'float_lyric_start',
  'float_lyric_update',
  'float_lyric_update_ex',
  'float_lyric_set_config',
  'float_lyric_get_config',
  'float_lyric_set_colors',
  'float_lyric_set_pos',
  'float_lyric_stop',
  'float_lyric_alive',
  'win_system_font_face',
  'win_system_font_file',
  // win_a11y.rs
  'win_quiet_a11y',
  // core.rs
  'music_core_command',
  'music_core_snapshot',
  'music_core_free_string',
  // sleep_timer.rs
  'sleep_timer_command',
  'sleep_timer_snapshot',
  'sleep_timer_free_string',
];

int _pass = 0;
int _fail = 0;

void check(String name, bool ok, [String extra = '']) {
  if (ok) {
    _pass++;
    print('PASS  $name${extra.isEmpty ? '' : '  ($extra)'}');
  } else {
    _fail++;
    print('FAIL  $name${extra.isEmpty ? '' : '  ($extra)'}');
  }
}

void main(List<String> args) {
  final path = args.isNotEmpty
      ? args.first
      : '${Platform.environment['LOCALAPPDATA']}\\Programs\\音乐\\music_core.dll';
  final f = File(path);
  print('dll: $path');
  if (!f.existsSync()) {
    print('FAIL  文件不存在');
    exit(1);
  }
  print('size: ${f.lengthSync()}  md5: 见外部哈希（本脚本不重复算）');

  final DynamicLibrary lib;
  try {
    lib = DynamicLibrary.open(path);
  } catch (e) {
    print('FAIL  加载失败：$e');
    exit(1);
  }

  // ---- 1. 符号齐全 ----
  final missing = <String>[];
  for (final name in kExports) {
    var has = false;
    try {
      has = lib.providesSymbol(name);
    } catch (_) {
      // 老 SDK 没有 providesSymbol：退回 lookup。
      try {
        lib.lookup<NativeFunction<Int32 Function()>>(name);
        has = true;
      } catch (_) {
        has = false;
      }
    }
    if (!has) missing.add(name);
  }
  check('exports.count', missing.isEmpty,
      '${kExports.length - missing.length}/${kExports.length}'
      '${missing.isEmpty ? '' : '  missing=${missing.join(",")}'}');

  // ---- 2. 纯计算入口能跑 ----
  try {
    final enc = lib.lookupFunction<_WeapiNative, _WeapiDart>('weapi_encrypt');
    final json = utf8.encode('{"type":"1"}');
    final inBuf = calloc<Uint8>(json.length + 1);
    for (var i = 0; i < json.length; i++) {
      inBuf[i] = json[i];
    }
    inBuf[json.length] = 0;
    final params = calloc<Uint8>(65536);
    final sec = calloc<Uint8>(512);
    final rc = enc(inBuf, params, 65536, sec, 512);
    check('weapi_encrypt.rc', rc == 0, 'rc=$rc');
    final paramsLen = _strlen(params, 65536);
    final secLen = _strlen(sec, 512);
    check('weapi_encrypt.params', paramsLen > 20, 'len=$paramsLen');
    check('weapi_encrypt.sec', secLen == 256, 'len=$secLen');
    calloc.free(inBuf);
    calloc.free(params);
    calloc.free(sec);
  } catch (e) {
    check('weapi_encrypt.call', false, '$e');
  }

  // ---- 3. 只读入口返回合理值 ----
  try {
    final diag = lib.lookupFunction<_DiagNative, _DiagDart>('smtc_diag');
    final buf = calloc<Int32>(5);
    final rc = diag(buf);
    check('smtc_diag.rc', rc == 0, 'rc=$rc');
    calloc.free(buf);
  } catch (e) {
    check('smtc_diag.call', false, '$e');
  }
  try {
    final hwnd = lib.lookupFunction<_HwndNative, _HwndDart>('smtc_diag_hwnd');
    check('smtc_diag_hwnd.call', hwnd() == 0, 'hwnd=${hwnd()}');
  } catch (e) {
    check('smtc_diag_hwnd.call', false, '$e');
  }
  try {
    final take = lib.lookupFunction<_I32Native, _I32Dart>('smtc_take_action');
    check('smtc_take_action.call', take() >= 0);
  } catch (e) {
    check('smtc_take_action.call', false, '$e');
  }
  try {
    final alive = lib.lookupFunction<_I32Native, _I32Dart>('float_lyric_alive');
    check('float_lyric_alive.idle', alive() == 0, 'v=${alive()}');
  } catch (e) {
    check('float_lyric_alive.call', false, '$e');
  }
  try {
    final tray = lib.lookupFunction<_I32Native, _I32Dart>('shell_tray_alive');
    check('shell_tray_alive.idle', tray() == 0, 'v=${tray()}');
  } catch (e) {
    check('shell_tray_alive.call', false, '$e');
  }
  try {
    final vis = lib.lookupFunction<_I32Native, _I32Dart>('shell_main_visible');
    check('shell_main_visible.call', vis() >= 0);
  } catch (e) {
    check('shell_main_visible.call', false, '$e');
  }
  try {
    final font = lib.lookupFunction<_FontNative, _FontDart>('win_system_font_face');
    final buf = calloc<Uint8>(512);
    final n = font(buf, 512);
    check('win_system_font_face.read', n > 0, 'len=$n');
    calloc.free(buf);
  } catch (e) {
    check('win_system_font_face.call', false, '$e');
  }

  print(_fail == 0 ? '\nALL DONE  PASS=$_pass' : '\n$_fail CHECK(S) FAILED');
  exit(_fail == 0 ? 0 : 1);
}

/// 读 C 字符串长度（不含结尾 0）；找不到 0 就返回容量（说明没写终止符）。
int _strlen(Pointer<Uint8> p, int cap) {
  for (var i = 0; i < cap; i++) {
    if (p[i] == 0) return i;
  }
  return cap;
}