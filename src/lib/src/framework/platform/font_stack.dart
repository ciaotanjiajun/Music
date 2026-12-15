/// 字体链的纯规则层（S2.3 第三批）。
///
/// 为什么从 `ui/theme.dart` 里挪出来：主题文件 import 了 `package:flutter/material.dart`，
/// `dart run tool/verify_*.dart` 这类纯 Dart 自检脚本读不到它——于是「非 Windows 会不会
/// 误用微软雅黑」这条只能靠人眼。抽成不依赖 Flutter 的纯函数后，可以直接拿
/// `'linux'` / `'macos'` 断言字体链里没有 Windows 字体名。
library;

/// 主字体族：Windows 用启动时装入引擎的族名（`FontLoader` 装的就是这个名字），
/// macOS 用系统中文黑体，其余落到 Noto Sans（Linux 发行版与 Android 都有）。
String systemFontFamilyFor(String os, {String windowsFamily = 'WinSysFont'}) {
  if (os == 'windows') return windowsFamily;
  if (os == 'macos') return 'PingFang SC';
  return 'Noto Sans';
}

/// 回退链：补 CJK 缺字。**每个平台只列本平台真实存在的字体**——
/// 乱塞一个别的系统的字体名不会崩，但会让字形回退变得不可预测。
List<String> systemFontFallbackFor(String os, {String? face}) {
  final out = <String>[];
  void add(String? v) {
    if (v == null) return;
    final t = v.trim();
    if (t.isEmpty || out.contains(t)) return;
    out.add(t);
  }

  if (os == 'windows') {
    add(face); // 系统当前字体（RustCore.winSystemFontFace），可能为 null
    add('Microsoft YaHei UI');
    add('Microsoft YaHei');
    add('Segoe UI');
    add('SimSun');
  } else if (os == 'macos') {
    add('PingFang SC');
    add('Hiragino Sans GB');
    add('Helvetica Neue');
  } else {
    add('Noto Sans CJK SC');
    add('Noto Sans');
    add('DejaVu Sans');
  }
  return out;
}
