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