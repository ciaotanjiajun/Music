import 'dart:io' as io;

import 'package:flutter/services.dart';

import 'font_stack.dart';
import 'platform_shell.dart';

/// Windows 标准系统字体文件与真实字体族名的映射。
///
/// 标准字体直接按真实族名交给引擎即可（也避免 `.ttc` 收集装入取错 face）；
/// 只有非标准字体文件（用户替换/安装了自定义系统字体）才尝试装进
/// [kWinSysFontFamily] 别名。系统字体名（`winSystemFontFace`）非空时优先以它为准。
const Map<String, String> kWindowsStockFontFamilies = {
  'msyh.ttc': 'Microsoft YaHei UI',
  'msyhbd.ttc': 'Microsoft YaHei UI',
  'msyhl.ttc': 'Microsoft YaHei UI',
  'simhei.ttf': 'SimHei',
  'simsun.ttc': 'SimSun',
  'simkai.ttf': 'KaiTi',
  'simfang.ttf': 'FangSong',
  'simyou.ttf': 'YouYuan',
  'segoeui.ttf': 'Segoe UI',
  'seguisb.ttf': 'Segoe UI',
  'segoeuib.ttf': 'Segoe UI',
  'segoeuisl.ttf': 'Segoe UI',
  'segoeuiz.ttf': 'Segoe UI',
  'deng.ttf': 'DengXian',
  'dengb.ttf': 'DengXian',
  'dengl.ttf': 'DengXian',
};

String _baseFileName(String? path) {
  final trimmed = path?.trim() ?? '';
  if (trimmed.isEmpty) return '';
  return trimmed.split(RegExp(r'[\\/]')).last.toLowerCase();
}

/// 某个字体文件是否是 Windows 自带的标准字体文件。
bool isWindowsStockFontFile(String? path) =>
    kWindowsStockFontFamilies.containsKey(_baseFileName(path));

/// Windows 标准字体文件对应的真实字体族名；非标准文件返回 null。
String? windowsStockFontFamilyForFile(String? path) =>
    kWindowsStockFontFamilies[_baseFileName(path)];

/// 进程级系统字体解析结果。
///
/// `fontFamily` / `fontFamilyFallback` 是主题最终使用的解析结果；
/// 任何情况下都不会出现「主字体族是 [kWinSysFontFamily] 但自定义别名未加载成功」。
class SystemFontResolution {
  SystemFontResolution({
    required this.systemFontFace,
    required this.fontFile,
    required this.fontFamily,
    required List<String> fontFamilyFallback,
    required this.loadedCustomAlias,
    required this.realSystemFamily,
  }) : fontFamilyFallback = List<String>.unmodifiable(fontFamilyFallback);

  /// Windows 壳层报出的系统当前字体名（`winSystemFontFace`），可能为空。
  final String? systemFontFace;

  /// Windows 壳层报出的系统当前字体文件路径，可能为空。
  final String? fontFile;

  /// 主题最终主字体族。
  final String fontFamily;

  /// 去重并排除主字体族后的回退链。
  final List<String> fontFamilyFallback;

  /// 是否成功把自定义字体文件装入了 [kWinSysFontFamily] 别名。
  final bool loadedCustomAlias;

  /// 真实系统字体族（自定义别名加载时仍保留作为回退与诊断信息）。
  final String realSystemFamily;

  /// 启动日志一行解析结果：系统字体名、字体文件、最终 fontFamily、是否加载 WinSysFont。
  String get logLine =>
      'system font: face=${systemFontFace ?? ''} file=${fontFile ?? ''} '
      'fontFamily=$fontFamily winSysFontLoaded=$loadedCustomAlias';
}

/// 纯解析：根据平台、系统字体名、字体文件和自定义别名加载结果给出最终字体族与回退链。
SystemFontResolution resolveSystemFont({
  required String os,
  String? face,
  String? fontFile,
  bool loadedCustomAlias = false,
}) {
  final trimmedFace = face?.trim() ?? '';
  final faceValue = trimmedFace.isEmpty ? null : trimmedFace;
  final trimmedFile = fontFile?.trim() ?? '';
  final fileValue = trimmedFile.isEmpty ? null : trimmedFile;

  if (os != 'windows') {
    final family = systemFontFamilyFor(os);
    final fallback = <String>[];
    for (final item in systemFontFallbackFor(os, face: faceValue)) {
      final v = item.trim();
      if (v.isEmpty || v == family || v == kWinSysFontFamily) continue;
      if (!fallback.contains(v)) fallback.add(v);
    }
    return SystemFontResolution(
      systemFontFace: faceValue,
      fontFile: fileValue,
      fontFamily: family,
      fontFamilyFallback: fallback,
      loadedCustomAlias: false,
      realSystemFamily: family,
    );
  }

  var realFamily = faceValue ?? windowsStockFontFamilyForFile(fileValue) ?? 'Segoe UI';
  if (realFamily == kWinSysFontFamily) {
    // 防御异常壳层返回值：别名族名不能当作真实系统字体名。
    realFamily = 'Microsoft YaHei UI';
  }

  // 只有非标准字体文件且 FontLoader 确实成功时才允许使用 WinSysFont 别名。
  final canUseAlias = loadedCustomAlias &&
      fileValue != null &&
      !isWindowsStockFontFile(fileValue);
  final family = canUseAlias ? kWinSysFontFamily : realFamily;

  final fallback = <String>[];
  void addFallback(String? v) {
    final t = v?.trim() ?? '';
    if (t.isEmpty || t == family) return;
    // 未加载自定义别名时，回退链绝不能包含 WinSysFont；加载后主族已是它，也不重复。
    if (t == kWinSysFontFamily) return;
    if (!fallback.contains(t)) fallback.add(t);
  }

  addFallback(realFamily);
  for (final item in systemFontFallbackFor('windows', face: faceValue)) {
    addFallback(item);
  }

  // 兜底自检：绝不允许出现「主族是 WinSysFont 但别名未加载成功」的状态。
  assert(family != kWinSysFontFamily || canUseAlias,
      'WinSysFont alias cannot be the primary family unless FontLoader succeeded');

  return SystemFontResolution(
    systemFontFace: faceValue,
    fontFile: fileValue,
    fontFamily: family,
    fontFamilyFallback: fallback,
    loadedCustomAlias: canUseAlias,
    realSystemFamily: realFamily,
  );
}

typedef SystemFontAliasLoader = Future<bool> Function(String path);

/// 进程级系统字体运行时：启动时在 runApp 之前完成一次解析并保存结果。
///
/// 主题只读取这里的最终字体族 / 回退链，不在每次 `ThemeData` 构建时探测 FFI，
/// 也不自行固定 `WinSysFont`。
class SystemFontRuntime {
  SystemFontRuntime._();

  static final SystemFontRuntime instance = SystemFontRuntime._();

  SystemFontResolution? _resolution;
  PlatformShell? _resolutionShell;

  /// 最近一次进程级解析结果（未初始化时为 null）。
  SystemFontResolution? get resolution => _resolution;

  /// 若当前结果属于 [shell] 则返回，测试替换壳层后不会误用旧壳层结果。
  SystemFontResolution? resolutionFor(PlatformShell shell) =>
      identical(shell, _resolutionShell) ? _resolution : null;

  /// 在 runApp 前解析并保存系统字体。
  ///
  /// Windows 下读取系统字体名与字体文件：
  /// - 标准字体文件按真实族名解析，不装 `WinSysFont`；
  /// - 非标准字体文件尝试 `FontLoader(kWinSysFontFamily)`，只有确实成功才用别名；
  /// - 加载失败回退到真实系统字体名。
  Future<SystemFontResolution> resolveForStartup({
    PlatformShell? shell,
    String? os,
    SystemFontAliasLoader? aliasLoader,
  }) async {
    final sh = shell ?? PlatformShell.instance;
    final operatingSystem = os ?? io.Platform.operatingSystem;
    String? face;
    String? file;
    try {
      face = sh.systemFontFace();
    } catch (_) {}
    try {
      file = sh.systemFontFile();
    } catch (_) {}

    var loaded = false;
    final trimmedFile = file?.trim() ?? '';
    if (operatingSystem == 'windows' &&
        trimmedFile.isNotEmpty &&
        !isWindowsStockFontFile(trimmedFile)) {
      try {
        final exists = await io.File(trimmedFile).exists();
        if (exists) {
          loaded = aliasLoader != null
              ? await aliasLoader(trimmedFile)
              : await _loadAliasWithFontLoader(trimmedFile);
        }
      } catch (_) {
        loaded = false;
      }
    }

    final result = resolveSystemFont(
      os: operatingSystem,
      face: face,
      fontFile: file,
      loadedCustomAlias: loaded,
    );
    _resolution = result;
    _resolutionShell = sh;
    return result;
  }

  /// 未显式初始化时的兜底同步解析（例如 widget 测试或热重载路径）。
  ///
  /// 不会假设自定义别名已经加载，因此绝不会返回未注册的 `WinSysFont`。
  SystemFontResolution resolveWithoutAliasForShell(
    PlatformShell shell, {
    String? os,
  }) {
    final existing = resolutionFor(shell);
    if (existing != null) return existing;
    String? face;
    String? file;
    try {
      face = shell.systemFontFace();
    } catch (_) {}
    try {
      file = shell.systemFontFile();
    } catch (_) {}
    return resolveSystemFont(
      os: os ?? io.Platform.operatingSystem,
      face: face,
      fontFile: file,
      loadedCustomAlias: false,
    );
  }

  Future<bool> _loadAliasWithFontLoader(String path) async {
    final f = io.File(path);
    if (!await f.exists()) return false;
    final bytes = await f.readAsBytes();
    if (bytes.isEmpty) return false;
    final data = ByteData.view(
        bytes.buffer, bytes.offsetInBytes, bytes.lengthInBytes);
    final loader = FontLoader(kWinSysFontFamily);
    loader.addFont(Future.value(data));
    await loader.load();
    return true;
  }

  /// 测试用：恢复未初始化状态。
  void debugResetForTest() {
    _resolution = null;
    _resolutionShell = null;
  }
}
