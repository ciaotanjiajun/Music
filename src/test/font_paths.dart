// 测试用字体路径解析：不写死本机路径，从当前 Flutter SDK 里找 MaterialIcons。
import 'dart:io';

/// 返回当前 Flutter SDK 自带的 MaterialIcons-Regular.otf 绝对路径。
String materialIconsFontPath() {
  final roots = <String>[];
  final env = Platform.environment['FLUTTER_ROOT'];
  if (env != null && env.isNotEmpty) roots.add(env);
  final fromExe = _flutterRootFromExecutable();
  if (fromExe != null) roots.add(fromExe);

  for (final root in roots) {
    final dir = Directory(
      '$root${Platform.pathSeparator}bin${Platform.pathSeparator}cache'
      '${Platform.pathSeparator}artifacts${Platform.pathSeparator}material_fonts',
    );
    if (!dir.existsSync()) continue;
    for (final entity in dir.listSync(followLinks: false)) {
      if (entity is! File) continue;
      final name = entity.uri.pathSegments.last.toLowerCase();
      if (name == 'materialicons-regular.otf') return entity.path;
    }
  }
  throw StateError('未找到 Flutter SDK 自带的 MaterialIcons-Regular.otf，请确认已执行 flutter test');
}

String? _flutterRootFromExecutable() {
  var dir = File(Platform.resolvedExecutable).parent;
  for (var i = 0; i < 12; i++) {
    final isRoot = File('${dir.path}${Platform.pathSeparator}bin${Platform.pathSeparator}flutter').existsSync() ||
        File('${dir.path}${Platform.pathSeparator}bin${Platform.pathSeparator}flutter.bat').existsSync();
    if (isRoot) return dir.path;
    final parent = dir.parent;
    if (parent.path == dir.path) break;
    dir = parent;
  }
  return null;
}

/// 返回测试用中文字体。Windows 沿用系统等线字体保持既有 golden 不变；
/// 其他平台使用仓库自带的 Noto Sans CJK SC 子集，避免依赖系统字体。
String testChineseFontPath() {
  if (Platform.isWindows) {
    const winFont = r'C:\Windows\Fonts\Deng.ttf';
    if (File(winFont).existsSync()) return winFont;
  }
  final sep = Platform.pathSeparator;
  final path = 'test${sep}fixtures${sep}TestCN-Regular.otf';
  if (!File(path).existsSync()) {
    throw StateError('测试中文字体不存在：$path');
  }
  return path;
}

/// 返回当前平台对应的 golden 基准路径：Windows 使用原基准，Linux 使用独立基准。
String testGoldenPath(String name) {
  final sep = Platform.pathSeparator;
  if (Platform.isWindows) return 'goldens$sep$name';
  return 'goldens${sep}linux$sep$name';
}
