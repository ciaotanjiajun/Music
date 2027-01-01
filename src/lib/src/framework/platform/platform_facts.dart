/// 平台事实层的 Rust 适配壳：环境变量、数据根、默认音乐目录、路径规范化与系统命令规则
/// 全部由 Rust `platform` 模块唯一实现；本类只保留可注入的测试数据与目录存在性回调。
///
/// 性能约束：`PlatformFacts.current()` 是进程级单例；`_info`、`_base` 与环境变量
/// 查询结果保存在静态缓存中，同一组平台事实只调用一次 Rust `platform.info`。
library;

import 'dart:io';

import '../../services/business_core.dart';

/// 目录存在性探测：默认真的查磁盘，自检时可以注入假实现。
typedef DirExists = bool Function(String path);

final Map<String, Map<String, dynamic>> _staticInfoCache =
    <String, Map<String, dynamic>>{};
final Map<String, Map<String, dynamic>> _staticBaseCache =
    <String, Map<String, dynamic>>{};
final Map<String, Map<String, String?>> _staticEnvValueCache =
    <String, Map<String, String?>>{};
final Map<String, String> _staticDataRootCache = <String, String>{};

Map<String, dynamic> _platformCall(String action, Map<String, dynamic> payload) {
  final env = BusinessCore.instance.command('platform', action, payload);
  if (env['ok'] != true) {
    throw StateError('platform.$action 失败：${env['error']}');
  }
  final result = Map<String, dynamic>.from(env['result'] as Map);
  if (result['ok'] == false) {
    final error = result['error'];
    final message = error is Map ? error['message'] : error;
    throw UnsupportedError('platform.$action 不支持：$message');
  }
  return result;
}

final Map<String, String> _androidCanonicalPathCache = <String, String>{};

/// 把 Android 公共存储的多个路径别名归一到 `/storage/emulated/0`。
String canonicalAndroidStoragePath(String raw) {
  final cached = _androidCanonicalPathCache[raw];
  if (cached != null) return cached;
  final out = _platformCall(
    'canonicalPath',
    {'os': 'android', 'path': raw},
  )['path'].toString();
  _androidCanonicalPathCache[raw] = out;
  return out;
}

class PlatformFacts {
  const PlatformFacts({
    required this.os,
    required this.env,
    required this.pathSeparator,
    this.directoryExists,
    bool probeReal = false,
  })  : _probeReal = probeReal,
        _namespace = null;

  const PlatformFacts._current({
    required this.os,
    required this.env,
    required this.pathSeparator,
  })  : directoryExists = null,
        _probeReal = true,
        _namespace = 'current';

  final String? _namespace;

  static PlatformFacts? _currentInstance;

  /// 当前机器的真实事实；进程内只创建一次，所有调用共享同一实例与静态缓存。
  factory PlatformFacts.current() {
    final existing = _currentInstance;
    if (existing != null) return existing;
    final created = PlatformFacts._current(
      os: Platform.operatingSystem,
      env: Platform.environment,
      pathSeparator: Platform.pathSeparator,
    );
    _currentInstance = created;
    return created;
  }

  final String os;
  final Map<String, String> env;
  final String pathSeparator;
  final DirExists? directoryExists;
  final bool _probeReal;

  String get _cacheKey => _namespace ?? _buildCacheKey();

  String _buildCacheKey() {
    final keys = env.keys.toList(growable: false)..sort();
    final buffer = StringBuffer()
      ..write(os)
      ..write('\u0000')
      ..write(pathSeparator);
    for (final key in keys) {
      buffer
        ..write('\u0000')
        ..write(key)
        ..write('=')
        ..write(env[key]);
    }
    return buffer.toString();
  }

  Map<String, dynamic> get _base {
    final cached = _staticBaseCache[_cacheKey];
    if (cached != null) return cached;
    final base = <String, dynamic>{
      'os': os,
      'env': env,
      'pathSeparator': pathSeparator,
    };
    _staticBaseCache[_cacheKey] = base;
    return base;
  }

  Map<String, dynamic> _call(String action, [Map<String, dynamic>? extra]) {
    final payload = <String, dynamic>{..._base, ...?extra};
    return _platformCall(action, payload);
  }

  Map<String, dynamic> get _info {
    final cached = _staticInfoCache[_cacheKey];
    if (cached != null) return cached;
    final info = _call('info');
    _staticInfoCache[_cacheKey] = info;
    return info;
  }

  bool get isWindows => _info['isWindows'] == true;
  bool get isLinux => _info['isLinux'] == true;
  bool get isAndroid => _info['isAndroid'] == true;

  /// 仅 Android 属于移动端。
  bool get isMobile => isAndroid;

  /// 仅 Windows 与 Linux 属于桌面端。
  bool get isDesktop => isWindows || isLinux;

  String get exeSuffix => _info['exeSuffix'].toString();

  String get nativeLibFileName => _info['nativeLibFileName'].toString();

  String? envValue(String key) {
    final cache = _staticEnvValueCache.putIfAbsent(
      _cacheKey,
      () => <String, String?>{},
    );
    if (cache.containsKey(key)) return cache[key];
    final value = _call('envValue', {'key': key})['value'];
    final out = value is String ? value : null;
    cache[key] = out;
    return out;
  }

  String get homeDir => _info['homeDir'].toString();

  String dataRoot(String folder) {
    final cacheKey = '$_cacheKey\u0003$folder';
    final cached = _staticDataRootCache[cacheKey];
    if (cached != null) return cached;
    final out = _call('dataRoot', {'folder': folder})['path'].toString();
    _staticDataRootCache[cacheKey] = out;
    return out;
  }

  List<String> defaultMusicRoots() {
    final raw = _call('defaultMusicRoots', {'probe': _probeReal})['roots'];
    final roots = raw is List
        ? raw.map((e) => e.toString()).toList(growable: false)
        : const <String>[];
    if (directoryExists == null) return List.unmodifiable(roots);
    return List.unmodifiable(roots.where((p) => directoryExists!(p)));
  }

  bool dirExists(String path) {
    if (directoryExists != null) return directoryExists!(path);
    if (_probeReal) return _call('dirExists', {'path': path})['exists'] == true;
    return true;
  }

  String canonicalStoragePath(String path) =>
      _call('canonicalPath', {'path': path})['path'].toString();

  String storageKey(String path) =>
      _call('storageKey', {'path': path})['key'].toString();

  List<String> openDirCommand(String path) => (_call('openDirCommand', {
        'path': path,
      })['command'] as List)
          .map((e) => e.toString())
          .toList(growable: false);

  List<String>? killByNameCommand(String name) {
    final raw = _call('killByNameCommand', {'name': name})['command'];
    if (raw is! List) return null;
    return raw.map((e) => e.toString()).toList(growable: false);
  }

  List<String>? unzipCommand(String zipPath, String destPath) {
    final raw = _call('unzipCommand', {
      'zipPath': zipPath,
      'destPath': destPath,
    })['command'];
    if (raw is! List) return null;
    return raw.map((e) => e.toString()).toList(growable: false);
  }
}


