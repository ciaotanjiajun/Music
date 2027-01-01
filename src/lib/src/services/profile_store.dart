import 'dart:async';
import 'dart:collection';
import 'dart:io';
import 'dart:isolate';

import 'package:path_provider/path_provider.dart';

import '../framework/platform/platform_facts.dart';
import 'rust_core.dart';

/// 用户数据根目录解析与 Rust 存储桥接。
///
/// 数据目录仍按 `%LOCALAPPDATA%\音乐`、Android 应用私有目录等平台规则定位
/// 「平台路径属于系统桥接」；配置、Cookie、下载/缓存索引、旧 music.json 迁移、
/// JSON 解析与原子落盘全部由 Rust `music_core` 的 `storage` 模块唯一实现。
///
/// 性能约束：启动时把全部设置读入内存快照；`get*`/`snapshot` 只读内存，
/// 写入先更新内存再合并后异步落盘，界面构建与高频回调不会触发存储 FFI。
class ProfileStore {
  ProfileStore._();
  static final ProfileStore instance = ProfileStore._();

  static const String folderName = '音乐';
  static const String fileName = 'music.json';
  static const String schemaKey = '_schema';
  static const int schemaVersion = 1;

  String _rootPath = '';
  bool _initialized = false;
  bool _cacheLoaded = false;
  List<String> _migrationLog = const <String>[];

  /// 测试进程（flutter test 的 FakeAsync 区域）不等待真实后台 isolate，
  /// 避免 flush 在假时钟里永不完成；真实运行时读写全部经后台 isolate 落盘。
  static bool get _useIsolate {
    final v = Platform.environment['FLUTTER_TEST'];
    return v != 'true' && v != '1';
  }

  final LinkedHashMap<String, Object?> _cache = LinkedHashMap<String, Object?>();
  final LinkedHashMap<String, Object?> _dirty = LinkedHashMap<String, Object?>();
  bool _draining = false;
  Completer<void>? _idleCompleter;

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
    final rootArg = _rootPath;
    try {
      final loaded = _useIsolate
          ? await Isolate.run(() => _loadStoreInIsolate(rootArg))
          : _loadStoreInIsolate(rootArg);
      final result = loaded['init'];
      if (result is Map) {
        final root = (result['dataRoot'] ?? '').toString();
        if (root.isNotEmpty) _rootPath = root;
        final log = result['migrationLog'];
        if (log is List) {
          _migrationLog = log.map((e) => e.toString()).toList(growable: false);
        }
      }
      final settings = loaded['settings'];
      if (settings is Map) {
        _cache.clear();
        settings.forEach((k, v) => _cache[k.toString()] = v);
        // 保留启动加载期间已发生的本地内存写入（极少数提前调用场景）。
        for (final entry in _dirty.entries) {
          if (identical(entry.value, _removedToken)) {
            _cache.remove(entry.key);
          } else {
            _cache[entry.key] = entry.value;
          }
        }
      } else {
        _cache.clear();
      }
      _cacheLoaded = true;
    } catch (_) {
      _initialized = false;
    }
  }

  static final Object _removedToken = Object();

  Object? _get(String key) => _cache[key];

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

  Map<String, Object?> get snapshot =>
      Map<String, Object?>.unmodifiable(Map<String, Object?>.from(_cache));

  Future<void> _set(String key, Object value) {
    _cache[key] = value;
    _dirty[key] = value;
    _scheduleDrain();
    return Future<void>.value();
  }

  Future<void> setString(String key, String value) => _set(key, value);
  Future<void> setBool(String key, bool value) => _set(key, value);
  Future<void> setInt(String key, int value) => _set(key, value);
  Future<void> setDouble(String key, double value) => _set(key, value);

  Future<void> remove(String key) {
    _cache.remove(key);
    _dirty[key] = _removedToken;
    _scheduleDrain();
    return Future<void>.value();
  }

  /// 由 AppSettings 等直接经 Rust `appSettingsPatch` 写入后同步内存镜像，
  /// 不再次排队落盘（Rust 已经持久化）。
  void syncExternalSettings(Map<String, dynamic> settings) {
    void put(String rawKey, Object? value) {
      if (value == null) {
        _cache.remove(rawKey);
      } else {
        _cache[rawKey] = value;
      }
    }

    if (settings.containsKey('qualityBr')) {
      put('app_quality_br', settings['qualityBr']);
    }
    if (settings.containsKey('smartFade')) {
      put('app_smart_fade', settings['smartFade']);
    }
    if (settings.containsKey('fadeInOut')) {
      put('app_fade_in_out', settings['fadeInOut']);
    }
    if (settings.containsKey('fadeDurationSeconds')) {
      put('app_fade_duration', settings['fadeDurationSeconds']);
    }
    if (settings.containsKey('showTranslation')) {
      put('app_show_translation', settings['showTranslation']);
    }
    if (settings.containsKey('showRomaji')) {
      put('app_show_romaji', settings['showRomaji']);
    }
    if (settings.containsKey('lyricFontSize')) {
      put('app_lyric_font_size', settings['lyricFontSize']);
    }
    if (settings.containsKey('floatLyric')) {
      put('app_float_lyric', settings['floatLyric']);
    }
    if (settings.containsKey('floatStyle')) {
      put('app_float_style', settings['floatStyle']);
    }
    if (settings.containsKey('floatFontSize')) {
      put('app_float_font_size', settings['floatFontSize']);
    }
    if (settings.containsKey('floatShowSub')) {
      put('app_float_show_sub', settings['floatShowSub']);
    }
    if (settings.containsKey('floatOpacity')) {
      put('app_float_opacity', settings['floatOpacity']);
    }
    if (settings.containsKey('floatOnTop')) {
      put('app_float_on_top', settings['floatOnTop']);
    }
    if (settings.containsKey('floatWeight')) {
      put('app_float_weight', settings['floatWeight']);
    }
    if (settings.containsKey('floatLocked')) {
      put('app_float_locked', settings['floatLocked']);
    }
    if (settings.containsKey('floatPosX')) {
      put('app_float_x', settings['floatPosX']);
    }
    if (settings.containsKey('floatPosY')) {
      put('app_float_y', settings['floatPosY']);
    }
    if (settings.containsKey('monet')) put('app_monet', settings['monet']);
    if (settings.containsKey('coverStyle')) {
      put('app_cover_style', settings['coverStyle']);
    }
    if (settings.containsKey('coverSpin')) {
      put('app_cover_spin', settings['coverSpin']);
    }
    if (settings.containsKey('closeToTray')) {
      put('app_close_to_tray', settings['closeToTray']);
    }
    if (settings.containsKey('simultaneousPlayback')) {
      put('app_mix_audio', settings['simultaneousPlayback']);
    }
    if (settings.containsKey('updateChannel')) {
      put('app_update_channel', settings['updateChannel']);
    }
    if (settings.containsKey('updateNotifications')) {
      put('app_update_notifications', settings['updateNotifications']);
    }
    if (settings.containsKey('audioCacheEnabled')) {
      put('app_audio_cache_enabled', settings['audioCacheEnabled']);
    }
    if (settings.containsKey('audioCacheLimitMb')) {
      put('app_audio_cache_limit_mb', settings['audioCacheLimitMb']);
    }
    if (settings.containsKey('autoSourceEnabled')) {
      put('app_auto_source', settings['autoSourceEnabled']);
    }
    if (settings.containsKey('replayGainEnabled')) {
      put('app_replay_gain', settings['replayGainEnabled']);
    }
  }

  void _scheduleDrain() {
    if (_draining || _dirty.isEmpty) return;
    _draining = true;
    Future<void>.microtask(_drainWrites).catchError((_) {});
  }

  Future<void> _drainWrites() async {
    try {
      while (_dirty.isNotEmpty) {
        final batch = <Map<String, Object?>>[];
        for (final entry in _dirty.entries) {
          if (identical(entry.value, _removedToken)) {
            batch.add(<String, Object?>{'key': entry.key, 'remove': true});
          } else {
            batch.add(<String, Object?>{
              'key': entry.key,
              'remove': false,
              'value': entry.value,
            });
          }
        }
        _dirty.clear();
        try {
          if (_useIsolate) {
            await Isolate.run(() => _persistBatchInIsolate(batch));
          } else {
            _persistBatchInIsolate(batch);
          }
        } catch (_) {
          // 落盘失败不阻塞后续写入与界面；下次写入会再次尝试。
        }
      }
    } finally {
      _draining = false;
      final idle = _idleCompleter;
      _idleCompleter = null;
      if (idle != null && !idle.isCompleted) idle.complete();
      if (_dirty.isNotEmpty) _scheduleDrain();
    }
  }

  Future<void> flush() {
    if (_dirty.isEmpty && !_draining) {
      return _cacheLoaded ? Future<void>.value() : Future<void>.value();
    }
    _scheduleDrain();
    final idle = _idleCompleter ??= Completer<void>();
    return idle.future;
  }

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

Map<String, Object?> _loadStoreInIsolate(String rootPath) {
  final initOut = RustCore.coreCommand('storage', 'init', {
    'dataRoot': rootPath,
  });
  final initResult = initOut['result'];
  final allOut = RustCore.coreCommand('storage', 'allSettings', const {});
  final allResult = allOut['result'];
  final raw = allResult is Map ? allResult['settings'] : null;
  return <String, Object?>{
    'init': initResult is Map ? Map<String, Object?>.from(initResult) : null,
    'settings': raw is Map ? Map<String, Object?>.from(raw) : null,
  };
}

bool _persistBatchInIsolate(List<Map<String, Object?>> batch) {
  for (final op in batch) {
    final key = op['key']?.toString();
    if (key == null || key.isEmpty) continue;
    try {
      if (op['remove'] == true) {
        RustCore.coreCommand('storage', 'removeSetting', {'key': key});
      } else {
        RustCore.coreCommand('storage', 'setSetting', {
          'key': key,
          'value': op['value'],
        });
      }
    } catch (_) {}
  }
  return true;
}
