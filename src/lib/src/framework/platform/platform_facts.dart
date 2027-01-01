/// 平台事实层的 Rust 适配壳：环境变量、数据根、默认音乐目录、路径规范化与系统命令规则
/// 全部由 Rust `platform` 模块唯一实现；本类只保留可注入的测试数据与目录存在性回调。
library;

import 'dart:io';

import '../../services/business_core.dart';

/// 目录存在性探测：默认真的查磁盘，自检时可以注入假实现。
typedef DirExists = bool Function(String path);

final Expando<Map<String, dynamic>> _infoCache = Expando('platformInfo');
final Expando<Map<String, dynamic>> _baseCache = Expando('platformBase');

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

/// 把 Android 公共存储的多个路径别名归一到 `/storage/emulated/0`。
String canonicalAndroidStoragePath(String raw) =>
    _platformCall('canonicalPath', {'os': 'android', 'path': raw})['path']
        .toString();

class PlatformFacts {
  const PlatformFacts({
    required this.os,
    required this.env,
    required this.pathSeparator,
    this.directoryExists,
    bool probeReal = false,
  }) : _probeReal = probeReal;

  /// 当前机器的真实事实；目录存在性由 Rust 直接查文件系统。
  factory PlatformFacts.current() => PlatformFacts(
        os: Platform.operatingSystem,
        env: Platform.environment,
        pathSeparator: Platform.pathSeparator,
        probeReal: true,
      );

  final String os;
  final Map<String, String> env;
  final String pathSeparator;
  final DirExists? directoryExists;
  final bool _probeReal;

  Map<String, dynamic> get _base {
    final cached = _baseCache[this];
    if (cached != null) return cached;
    final base = <String, dynamic>{
      'os': os,
      'env': env,
      'pathSeparator': pathSeparator,
    };
    _baseCache[this] = base;
    return base;
  }

  Map<String, dynamic> _call(String action, [Map<String, dynamic>? extra]) {
    final payload = <String, dynamic>{..._base, ...?extra};
    return _platformCall(action, payload);
  }

  Map<String, dynamic> get _info {
    final cached = _infoCache[this];
    if (cached != null) return cached;
    final info = _call('info');
    _infoCache[this] = info;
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
    final value = _call('envValue', {'key': key})['value'];
    return value is String ? value : null;
  }

  String get homeDir => _info['homeDir'].toString();

  String dataRoot(String folder) =>
      _call('dataRoot', {'folder': folder})['path'].toString();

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
