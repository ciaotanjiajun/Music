/// 系统文件选择对话框（零第三方依赖）。
///
/// 走 Win32 `comdlg32!GetOpenFileNameW`：与「打开文件」一致的系统原生对话框，
/// 不引入 file_picker / file_selector 之类需要联网拉取的依赖——这个项目要在
/// 离线环境里也能 `dart analyze` 与 AOT 构建。
///
/// **平台边界**：目前只实现 Windows。macOS / Linux 返回 null，调用方需按
/// 「当前平台不支持选择文件」提示用户手动把文件放进插件目录（见插件页说明）。
library;

import 'dart:ffi';
import 'platform_facts.dart';

import 'package:ffi/ffi.dart';

/// `OPENFILENAMEW`（commdlg.h）。字段顺序与 C 一致，ffi 按 ABI 自动补齐对齐。
final class _OpenFileNameW extends Struct {
  @Uint32()
  external int lStructSize;

  external Pointer<Void> hwndOwner;
  external Pointer<Void> hInstance;
  external Pointer<Uint16> lpstrFilter;
  external Pointer<Uint16> lpstrCustomFilter;
  @Uint32()
  external int nMaxCustFilter;
  @Uint32()
  external int nFilterIndex;
  external Pointer<Uint16> lpstrFile;
  @Uint32()
  external int nMaxFile;
  external Pointer<Uint16> lpstrFileTitle;
  @Uint32()
  external int nMaxFileTitle;
  external Pointer<Uint16> lpstrInitialDir;
  external Pointer<Uint16> lpstrTitle;
  @Uint32()
  external int flags;
  @Uint16()
  external int nFileOffset;
  @Uint16()
  external int nFileExtension;
  external Pointer<Uint16> lpstrDefExt;
  @IntPtr()
  external int lCustData;
  external Pointer<Void> lpfnHook;
  external Pointer<Uint16> lpTemplateName;
  external Pointer<Void> pvReserved;
  @Uint32()
  external int dwReserved;
  @Uint32()
  external int flagsEx;
}

/// `OPENFILENAMEW` 的 ABI 尺寸（x64 应为 152）。
///
/// 结构体布局一旦与 C 不一致，`GetOpenFileNameW` 只会静默失败（返回 0），
/// 表现为「点了没反应」。用自检脚本比对这个值，比人眼看字段顺序可靠。
int debugStructSize() => sizeOf<_OpenFileNameW>();

typedef _GetOpenFileNameNative = Int32 Function(Pointer<_OpenFileNameW>);
typedef _GetOpenFileNameDart = int Function(Pointer<_OpenFileNameW>);

const int _ofnReadOnly = 0x00000004;
const int _ofnNoChangeDir = 0x00000008;
const int _ofnAllowMultiSelect = 0x00000200;
const int _ofnPathMustExist = 0x00000800;
const int _ofnFileMustExist = 0x00001000;
const int _ofnExplorer = 0x00080000;
const int _ofnOverwritePrompt = 0x00000002;

/// 把 Dart 字符串写成 UTF-16 双零结尾缓冲区。
Pointer<Uint16> _utf16(String s) {
  final units = s.codeUnits;
  final p = calloc<Uint16>(units.length + 1);
  for (var i = 0; i < units.length; i++) {
    p[i] = units[i];
  }
  p[units.length] = 0;
  return p;
}

/// 弹出「选择文件」对话框，返回绝对路径；用户取消或平台不支持时返回 null。
///
/// [filter] 形如 `插件包 (*.zip)`，[pattern] 形如 `*.zip`（多个用 `;` 分隔）。
Future<String?> pickFile({
  String title = '选择文件',
  String filter = '所有文件 (*.*)',
  String pattern = '*.*',
  String? initialDir,
}) async {
  if (!PlatformFacts.current().isWindows) return null;

  final dialog = calloc<_OpenFileNameW>();
  // lpstrFilter 是「显示名\0模式\0显示名\0模式\0\0」的双零结尾串。
  final filterBuf = _utf16('$filter\u0000$pattern\u0000\u0000');
  final titleBuf = _utf16(title);
  final initialBuf = initialDir == null ? nullptr : _utf16(initialDir);
  final fileBuf = calloc<Uint16>(2048);
  fileBuf[0] = 0;

  try {
    dialog.ref
      ..lStructSize = sizeOf<_OpenFileNameW>()
      ..hwndOwner = nullptr
      ..hInstance = nullptr
      ..lpstrFilter = filterBuf
      ..lpstrCustomFilter = nullptr
      ..nMaxCustFilter = 0
      ..nFilterIndex = 1
      ..lpstrFile = fileBuf
      ..nMaxFile = 2048
      ..lpstrFileTitle = nullptr
      ..nMaxFileTitle = 0
      ..lpstrInitialDir = initialBuf
      ..lpstrTitle = titleBuf
      ..flags = _ofnExplorer |
          _ofnFileMustExist |
          _ofnPathMustExist |
          _ofnNoChangeDir |
          _ofnReadOnly
      ..nFileOffset = 0
      ..nFileExtension = 0
      ..lpstrDefExt = nullptr
      ..lCustData = 0
      ..lpfnHook = nullptr
      ..lpTemplateName = nullptr
      ..pvReserved = nullptr
      ..dwReserved = 0
      ..flagsEx = 0;

    final fn = DynamicLibrary.open('comdlg32.dll')
        .lookupFunction<_GetOpenFileNameNative, _GetOpenFileNameDart>(
            'GetOpenFileNameW');
    final ok = fn(dialog);
    if (ok == 0) return null;

    // 读回 UTF-16 直到 0。
    final buf = StringBuffer();
    for (var i = 0; i < 2048 && fileBuf[i] != 0; i++) {
      buf.writeCharCode(fileBuf[i]);
    }
    final path = buf.toString();
    return path.isEmpty ? null : path;
  } finally {
    calloc.free(dialog);
    calloc.free(filterBuf);
    calloc.free(titleBuf);
    if (initialBuf != nullptr) calloc.free(initialBuf);
    calloc.free(fileBuf);
  }
}

/// 弹出「选择文件」对话框（可多选），返回绝对路径列表；取消或非 Windows 返回空表。
///
/// `OPENFILENAMEW` 的多选返回格式有两种：只选一个时是「完整路径\0」；选了多个时
/// 是「目录\0文件名1\0文件名2\0\0」。这里按双零结尾解析，少了这一步会把整段缓冲区
/// 当成一个路径（表现为歌单里出现一串乱码文件名）。
Future<List<String>> pickFiles({
  String title = '选择文件',
  String filter = '所有文件 (*.*)',
  String pattern = '*.*',
  String? initialDir,
}) async {
  if (!PlatformFacts.current().isWindows) return const <String>[];

  const cap = 65536; // 多选上限：够选几千首，且不至于占太多内存
  final dialog = calloc<_OpenFileNameW>();
  final filterBuf = _utf16('$filter\u0000$pattern\u0000\u0000');
  final titleBuf = _utf16(title);
  final initialBuf = initialDir == null ? nullptr : _utf16(initialDir);
  final fileBuf = calloc<Uint16>(cap);
  fileBuf[0] = 0;

  try {
    dialog.ref
      ..lStructSize = sizeOf<_OpenFileNameW>()
      ..hwndOwner = nullptr
      ..hInstance = nullptr
      ..lpstrFilter = filterBuf
      ..lpstrCustomFilter = nullptr
      ..nMaxCustFilter = 0
      ..nFilterIndex = 1
      ..lpstrFile = fileBuf
      ..nMaxFile = cap
      ..lpstrFileTitle = nullptr
      ..nMaxFileTitle = 0
      ..lpstrInitialDir = initialBuf
      ..lpstrTitle = titleBuf
      ..flags = _ofnExplorer |
          _ofnAllowMultiSelect |
          _ofnFileMustExist |
          _ofnPathMustExist |
          _ofnNoChangeDir |
          _ofnReadOnly
      ..nFileOffset = 0
      ..nFileExtension = 0
      ..lpstrDefExt = nullptr
      ..lCustData = 0
      ..lpfnHook = nullptr
      ..lpTemplateName = nullptr
      ..pvReserved = nullptr
      ..dwReserved = 0
      ..flagsEx = 0;

    final fn = DynamicLibrary.open('comdlg32.dll')
        .lookupFunction<_GetOpenFileNameNative, _GetOpenFileNameDart>(
            'GetOpenFileNameW');
    final ok = fn(dialog);
    if (ok == 0) return const <String>[];
    return _readMultiPaths(fileBuf, cap);
  } finally {
    calloc.free(dialog);
    calloc.free(filterBuf);
    calloc.free(titleBuf);
    if (initialBuf != nullptr) calloc.free(initialBuf);
    calloc.free(fileBuf);
  }
}

/// 解析 `GetOpenFileNameW` 的多选缓冲区（见 [pickFiles] 的说明）。
List<String> _readMultiPaths(Pointer<Uint16> buf, int cap) {
  final parts = <String>[];
  final sb = StringBuffer();
  for (var i = 0; i < cap; i++) {
    final c = buf[i];
    if (c == 0) {
      parts.add(sb.toString());
      sb.clear();
      // 双零 = 结束。单文件时第二个零紧随其后。
      if (i + 1 < cap && buf[i + 1] == 0) break;
    } else {
      sb.writeCharCode(c);
    }
  }
  if (sb.isNotEmpty) parts.add(sb.toString());
  while (parts.isNotEmpty && parts.last.isEmpty) {
    parts.removeLast();
  }
  if (parts.isEmpty) return const <String>[];
  if (parts.length == 1) return [parts.first];
  final dir = parts.first;
  return [for (final name in parts.skip(1)) '$dir\\$name'];
}

/// 弹出「另存为」对话框，返回目标绝对路径；取消或非 Windows 返回 null。
///
/// 与 [pickFile] 共用同一个 `OPENFILENAMEW` 结构，只是换 `GetSaveFileNameW` +
/// 打开 `OFN_OVERWRITEPROMPT`。用户看不到「扩展名被吞」的坑：`lpstrDefExt`
/// 给了默认扩展名，用户不写后缀时系统会补上。
Future<String?> pickSaveFile({
  String title = '保存文件',
  String filter = '所有文件 (*.*)',
  String pattern = '*.*',
  String defaultName = '',
  String defExt = '',
  String? initialDir,
}) async {
  if (!PlatformFacts.current().isWindows) return null;

  final dialog = calloc<_OpenFileNameW>();
  final filterBuf = _utf16('$filter\u0000$pattern\u0000\u0000');
  final titleBuf = _utf16(title);
  final initialBuf = initialDir == null ? nullptr : _utf16(initialDir);
  final defExtBuf = defExt.isEmpty ? nullptr : _utf16(defExt);
  final fileBuf = calloc<Uint16>(2048);
  fileBuf[0] = 0;
  if (defaultName.isNotEmpty) {
    final units = defaultName.codeUnits;
    for (var i = 0; i < units.length && i < 2047; i++) {
      fileBuf[i] = units[i];
    }
    fileBuf[units.length < 2047 ? units.length : 2047] = 0;
  }

  try {
    dialog.ref
      ..lStructSize = sizeOf<_OpenFileNameW>()
      ..hwndOwner = nullptr
      ..hInstance = nullptr
      ..lpstrFilter = filterBuf
      ..lpstrCustomFilter = nullptr
      ..nMaxCustFilter = 0
      ..nFilterIndex = 1
      ..lpstrFile = fileBuf
      ..nMaxFile = 2048
      ..lpstrFileTitle = nullptr
      ..nMaxFileTitle = 0
      ..lpstrInitialDir = initialBuf
      ..lpstrTitle = titleBuf
      ..flags = _ofnExplorer |
          _ofnPathMustExist |
          _ofnNoChangeDir |
          _ofnOverwritePrompt
      ..nFileOffset = 0
      ..nFileExtension = 0
      ..lpstrDefExt = defExtBuf
      ..lCustData = 0
      ..lpfnHook = nullptr
      ..lpTemplateName = nullptr
      ..pvReserved = nullptr
      ..dwReserved = 0
      ..flagsEx = 0;

    final fn = DynamicLibrary.open('comdlg32.dll')
        .lookupFunction<_GetOpenFileNameNative, _GetOpenFileNameDart>(
            'GetSaveFileNameW');
    final ok = fn(dialog);
    if (ok == 0) return null;

    final buf = StringBuffer();
    for (var i = 0; i < 2048 && fileBuf[i] != 0; i++) {
      buf.writeCharCode(fileBuf[i]);
    }
    final path = buf.toString();
    return path.isEmpty ? null : path;
  } finally {
    calloc.free(dialog);
    calloc.free(filterBuf);
    calloc.free(titleBuf);
    if (initialBuf != nullptr) calloc.free(initialBuf);
    if (defExtBuf != nullptr) calloc.free(defExtBuf);
    calloc.free(fileBuf);
  }
}

/// `BROWSEINFOW`（shlobj.h）。x64 下 ABI 尺寸为 64 字节。
final class _BrowseInfoW extends Struct {
  external Pointer<Void> hwndOwner;
  external Pointer<Void> pidlRoot;
  external Pointer<Uint16> pszDisplayName;
  external Pointer<Uint16> lpszTitle;
  @Uint32()
  external int ulFlags;
  external Pointer<Void> lpfn;
  @IntPtr()
  external int lParam;
  @Int32()
  external int iImage;
}

int debugBrowseInfoSize() => sizeOf<_BrowseInfoW>();

typedef _SHBrowseForFolderNative = Pointer<Void> Function(
    Pointer<_BrowseInfoW>);
typedef _SHBrowseForFolderDart = Pointer<Void> Function(
    Pointer<_BrowseInfoW>);
typedef _SHGetPathFromIDListNative = Int32 Function(
    Pointer<Void>, Pointer<Uint16>);
typedef _SHGetPathFromIDListDart = int Function(
    Pointer<Void>, Pointer<Uint16>);
typedef _CoTaskMemFreeNative = Void Function(Pointer<Void>);
typedef _CoTaskMemFreeDart = void Function(Pointer<Void>);
typedef _CoInitializeExNative = Int32 Function(Pointer<Void>, Uint32);
typedef _CoInitializeExDart = int Function(Pointer<Void>, int);
typedef _CoUninitializeNative = Void Function();
typedef _CoUninitializeDart = void Function();

const int _bifReturnOnlyFsDirs = 0x0001;
const int _bifEditBox = 0x0010;
const int _bifNewDialogStyle = 0x0040;

/// 弹出系统原生「选择文件夹」对话框，返回绝对路径；取消或非 Windows 返回 null。
///
/// 走 `shell32!SHBrowseForFolderW` 的现代样式（可编辑路径框 + 树视图），
/// 不依赖 PowerShell / COM 脚本，离线也能用。
Future<String?> pickFolder({
  String title = '选择文件夹',
  String? initialDir,
}) async {
  if (!PlatformFacts.current().isWindows) return null;

  final shell32 = DynamicLibrary.open('shell32.dll');
  final ole32 = DynamicLibrary.open('ole32.dll');
  final browse = shell32.lookupFunction<_SHBrowseForFolderNative,
      _SHBrowseForFolderDart>('SHBrowseForFolderW');
  final getPath = shell32.lookupFunction<_SHGetPathFromIDListNative,
      _SHGetPathFromIDListDart>('SHGetPathFromIDListW');
  final coTaskMemFree = ole32
      .lookupFunction<_CoTaskMemFreeNative, _CoTaskMemFreeDart>(
          'CoTaskMemFree');
  final coInit = ole32.lookupFunction<_CoInitializeExNative,
      _CoInitializeExDart>('CoInitializeEx');
  final coUninit = ole32
      .lookupFunction<_CoUninitializeNative, _CoUninitializeDart>(
          'CoUninitialize');

  final hr = coInit(nullptr, 0x2); // COINIT_APARTMENTTHREADED
  final needUninit = hr == 0 || hr == 1;
  final info = calloc<_BrowseInfoW>();
  final displayBuf = calloc<Uint16>(260);
  final pathBuf = calloc<Uint16>(4096);
  final titleBuf = _utf16(title);
  Pointer<Void> pidl = nullptr;
  try {
    info.ref
      ..hwndOwner = nullptr
      ..pidlRoot = nullptr
      ..pszDisplayName = displayBuf
      ..lpszTitle = titleBuf
      ..ulFlags = _bifReturnOnlyFsDirs |
          _bifEditBox |
          _bifNewDialogStyle
      ..lpfn = nullptr
      ..lParam = 0
      ..iImage = 0;
    pidl = browse(info);
    if (pidl == nullptr) return null;
    final ok = getPath(pidl, pathBuf);
    if (ok == 0) return null;
    final buf = StringBuffer();
    for (var i = 0; i < 4095 && pathBuf[i] != 0; i++) {
      buf.writeCharCode(pathBuf[i]);
    }
    final path = buf.toString();
    return path.isEmpty ? null : path;
  } finally {
    if (pidl != nullptr) coTaskMemFree(pidl);
    calloc.free(info);
    calloc.free(displayBuf);
    calloc.free(pathBuf);
    calloc.free(titleBuf);
    if (needUninit) coUninit();
  }
}
