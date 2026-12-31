import 'dart:async';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

import '../framework/platform/platform_facts.dart';
import 'rust_core.dart';

/// 用户数据根目录解析与 Rust 存储桥接。
///
/// 数据目录仍按 `%LOCALAPPDATA%\音乐`、Android 应用私有目录等平台规则定位
/// 「平台路径属于系统桥接」；配置、Cookie、下载/缓存索引、旧 music.json 迁移、
/// JSON 解析与原子落盘全部由 Rust `music_core` 的 `storage` 模块唯一实现。
class ProfileStore {
  ProfileStore._();
  static final ProfileStore instance = ProfileStore._();

  static const String folderName = '音乐';
  static const String fileName = 'music.json';
  static const String schemaKey = '_schema';
  static const int schemaVersion = 1;

  String _rootPath = '';
  bool _initialized = false;
  List<String> _migrationLog = const <String>[];

  List<String> get migrationLog => _migrationLog;
  String get rootPath => _rootPath;
  String get filePath =>
      _rootPath.isEmpty ? '' : _pathJoin(_rootPath, 'core_state.json');

  Future<void> init() async {
    if (_initialized) return;
    _initialized = true;
    _rootPath = await _resolveRoot();
    if (_rootPath.isEmpty) {
      _rootPath = _pathJoin(Directory.current.path, folderName);
    }
    final out = RustCore.coreCommand('storage', 'init', {
      'dataRoot': _rootPath,
    });
    final result = out['result'];
    if (result is Map) {
      final root = (result['dataRoot'] ?? '').toString();
      if (root.isNotEmpty) _rootPath = root;
      final log = result['migrationLog'];
      if (log is List) {
        _migrationLog = log.map((e) => e.toString()).toList(growable: false);
      }
    }
  }

  dynamic _get(String key) {
    final out = RustCore.coreCommand('storage', 'getSetting', {'key': key});
    final result = out['result'];
    return result is Map ? result['value'] : null;
  }

  String? getString(String key) {
    final v = _get(key);
    return v is String ? v : null;
  }

  bool? getBool(String key) {
    final v = _get(key);
    if (v is bool) return v;
    if (v is String) return v == 'true';
    return null;
  }

  int? getInt(String key) {
    final v = _get(key);
    if (v is int) return v;
    if (v is double) return v.round();
    if (v is String) return int.tryParse(v);
    return null;
  }

  double? getDouble(String key) {
    final v = _get(key);
    if (v is double) return v;
    if (v is int) return v.toDouble();
    if (v is String) return double.tryParse(v);
    return null;
  }

  Map<String, Object?> get snapshot {
    final out = RustCore.coreCommand('storage', 'allSettings');
    final result = out['result'];
    final raw = result is Map ? result['settings'] : null;
    if (raw is Map) {
      return Map<String, Object?>.unmodifiable(
          raw.map((k, v) => MapEntry(k.toString(), v)));
    }
    return const <String, Object?>{};
  }

  Future<void> _set(String key, Object value) {
    RustCore.coreCommand('storage', 'setSetting', {'key': key, 'value': value});
    return Future<void>.value();
  }

  Future<void> setString(String key, String value) => _set(key, value);
  Future<void> setBool(String key, bool value) => _set(key, value);
  Future<void> setInt(String key, int value) => _set(key, value);
  Future<void> setDouble(String key, double value) => _set(key, value);

  Future<void> remove(String key) {
    RustCore.coreCommand('storage', 'removeSetting', {'key': key});
    return Future<void>.value();
  }

  Future<void> flush() => Future<void>.value();

  Future<String> _resolveRoot() async {
    final facts = PlatformFacts.current();
    if (facts.isMobile) {
      try {
        final base = await getApplicationSupportDirectory();
        if (base.path.isNotEmpty) return _pathJoin(base.path, folderName);
      } catch (_) {}
    }
    final root = facts.dataRoot(folderName);
    if (root.isNotEmpty) return root;
    return _pathJoin(Directory.current.path, folderName);
  }

  String _pathJoin(String a, [String? b, String? c, String? d]) {
    final sep = Platform.pathSeparator;
    final parts = <String>[
      a,
      if (b != null) b,
      if (c != null) c,
      if (d != null) d,
    ];
    return parts
        .map((p) => p.endsWith(sep) ? p.substring(0, p.length - 1) : p)
        .join(sep);
  }
}
