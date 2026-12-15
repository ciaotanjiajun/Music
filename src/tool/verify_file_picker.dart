// 文件选择器 ABI 自检：只校验 OPENFILENAMEW 的结构尺寸，不弹对话框。
//
// 期望 x64 下为 152 字节（Win32 SDK 的 sizeof(OPENFILENAMEW)）。
// 不一致说明 Dart 侧字段顺序/宽度与 C 不匹配，对话框会静默失败。
//
// 用法（在 src 目录）：dart run tool/verify_file_picker.dart
import 'dart:ffi';
import 'dart:io';

import '../lib/src/framework/platform/file_picker.dart';

void main() {
  final size = debugStructSize();
  stdout.writeln('OPENFILENAMEW size = $size');
  if (!Platform.isWindows) {
    stdout.writeln('RESULT SKIP（非 Windows）');
    return;
  }
  final expected = 8 == sizeOf<IntPtr>() ? 152 : 88;
  final ok = size == expected;
  stdout.writeln('expected = $expected');
  stdout.writeln('RESULT ${ok ? 'OK' : 'FAIL'}');
  if (!ok) exit(1);
}
