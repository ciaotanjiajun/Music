import 'dart:isolate';

import '../library/tag_reader.dart';
import 'rust_core.dart';

/// ReplayGain 响度均衡公式与缓存规则全部由 Rust `storage` 模块实现。
class ReplayGain {
  ReplayGain._();

  static const double targetLufs = -14.0;
  static const double peakCeilingDbfs = -1.0;
  static const double minGainDb = -12.0;
  static const double maxGainDb = 12.0;

  static Map<String, dynamic> _call(String action, Map<String, dynamic> payload) {
    final env = RustCore.coreCommand('storage', action, payload);
    final result = env['result'];
    if (env['ok'] == true && result is Map) {
      return Map<String, dynamic>.from(result);
    }
    throw StateError('storage.$action 失败：${env['error']}');
  }

  static double gainDbFor({required double lufs, required double peak}) =>
      ((_call('replayGainGainDb', {
                'lufs': lufs.isFinite ? lufs : null,
                'peak': peak.isFinite ? peak : null,
              })['gainDb'] as num?) ??
              0.0)
          .toDouble();

  static double? tagGainDb(double? gainDb, double? peak) {
    final r = _call('replayGainTagGainDb', {
      'gainDb': gainDb != null && gainDb.isFinite ? gainDb : null,
      if (peak != null) 'peak': peak.isFinite ? peak : -1.0,
    });
    return (r['gainDb'] as num?)?.toDouble();
  }

  static double linearFromDb(double db) => ((_call(
            'replayGainLinearFromDb',
            {'db': db.isFinite ? db : null},
          )['linear'] as num?) ??
          1.0)
      .toDouble();

  static double linearToDb(double linear) => ((_call(
            'replayGainLinearToDb',
            {'linear': linear.isFinite ? linear : null},
          )['db'] as num?) ??
          minGainDb)
      .toDouble();

  static double gainLinearFor({required double lufs, required double peak}) =>
      ((_call('replayGainGainLinear', {
                'lufs': lufs.isFinite ? lufs : null,
                'peak': peak.isFinite ? peak : null,
              })['linear'] as num?) ??
              1.0)
          .toDouble();
}

typedef ReplayGainAnalyzer = Future<Map<String, dynamic>?> Function(String path);

/// 本地音频响度均衡：标签读取与后台分析是系统桥接；缓存命中、缓存键比较、
/// 响度增益计算和持久化全部由 Rust `storage.replayGain*` 负责。
class ReplayGainService {
  ReplayGainService({
    String? cacheDir,
    ReplayGainAnalyzer? analyzer,
  })  : _cacheDir = cacheDir,
        _analyzer = analyzer ?? _defaultAnalyze;

  static final ReplayGainService instance = ReplayGainService();

  static const String cacheFileName = 'replay_gain_cache.json';

  final String? _cacheDir;
  final ReplayGainAnalyzer _analyzer;

  static Future<Map<String, dynamic>?> _defaultAnalyze(String path) {
    return Isolate.run(() => RustCore.audioAnalyzeLoudness(path));
  }

  static String cacheKeyFor(String path, int size, int modifiedMs) {
    final env = RustCore.coreCommand('storage', 'replayGainCacheKey', {
      'path': path,
      'size': size,
      'modifiedMs': modifiedMs,
    });
    final result = env['result'];
    if (env['ok'] == true && result is Map) {
      return (result['key'] ?? '').toString();
    }
    return '$path|$size|$modifiedMs';
  }

  Future<double> gainLinearForFile(String path) async {
    if (path.trim().isEmpty) return 1.0;
    try {
      final tag = await AudioTagReader.read(path, allowEncryptedDecode: false);
      final tagDb =
          ReplayGain.tagGainDb(tag.replayGainTrackDb, tag.replayGainTrackPeak);
      if (tagDb != null) return ReplayGain.linearFromDb(tagDb);
    } catch (_) {}

    final statOut =
        RustCore.coreCommand('storage', 'replayGainStat', {'path': path});
    final statResult = statOut['result'];
    if (statOut['ok'] != true || statResult is! Map) return 1.0;
    if (statResult['exists'] != true) return 1.0;
    final key = statResult['key'].toString();
    final hitOut = RustCore.coreCommand('storage', 'replayGainCacheGet', {
      'path': path,
      'key': key,
      if (_cacheDir != null) 'cacheDir': _cacheDir,
    });
    final hitResult = hitOut['result'];
    if (hitResult is Map && hitResult['hit'] == true) {
      final linear = (hitResult['gainLinear'] as num?)?.toDouble();
      if (linear != null && linear.isFinite) return linear;
    }

    Map<String, dynamic>? result;
    try {
      result = await _analyzer(path);
    } catch (_) {
      result = null;
    }
    if (result == null || result['ok'] != true) return 1.0;
    final lufs = (result['lufs'] as num?)?.toDouble();
    final peak = (result['peak'] as num?)?.toDouble();
    final duration = (result['duration'] as num?)?.toDouble() ?? 0.0;
    if (lufs == null ||
        peak == null ||
        !lufs.isFinite ||
        !peak.isFinite ||
        peak < 0) {
      return 1.0;
    }
    final putOut = RustCore.coreCommand('storage', 'replayGainCachePut', {
      'path': path,
      'key': key,
      'lufs': lufs,
      'peak': peak,
      'duration': duration,
      'nowMs': DateTime.now().millisecondsSinceEpoch,
      if (_cacheDir != null) 'cacheDir': _cacheDir,
    });
    final putResult = putOut['result'];
    final linear = putResult is Map
        ? (putResult['gainLinear'] as num?)?.toDouble()
        : null;
    return linear ?? ReplayGain.gainLinearFor(lufs: lufs, peak: peak);
  }
}
