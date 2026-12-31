import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;

import '../library/tag_reader.dart';
import 'rust_core.dart';

/// ReplayGain 响度均衡纯公式 DTO，业务缓存与持久化由 Rust 存储负责。
class ReplayGain {
  ReplayGain._();

  static const double targetLufs = -14.0;
  static const double peakCeilingDbfs = -1.0;
  static const double minGainDb = -12.0;
  static const double maxGainDb = 12.0;

  static double gainDbFor({required double lufs, required double peak}) {
    if (!lufs.isFinite || !peak.isFinite || peak < 0) return 0.0;
    var gain = (targetLufs - lufs).clamp(minGainDb, maxGainDb).toDouble();
    if (gain > 0 && peak > 0) {
      final ceilingLinear = linearFromDb(peakCeilingDbfs);
      final allowedLinear = ceilingLinear / peak;
      if (allowedLinear <= 0) return 0.0;
      final peakLimitedDb = linearToDb(allowedLinear);
      if (gain > peakLimitedDb) gain = peakLimitedDb;
    }
    return gain.clamp(minGainDb, maxGainDb).toDouble();
  }

  static double? tagGainDb(double? gainDb, double? peak) {
    if (gainDb == null || !gainDb.isFinite) return null;
    if (gainDb.abs() > 100) return null;
    if (peak != null && (!peak.isFinite || peak < 0 || peak > 100)) return null;
    var gain = gainDb.clamp(minGainDb, maxGainDb).toDouble();
    if (peak != null && peak > 0 && gain > 0) {
      final allowed = linearToDb(linearFromDb(peakCeilingDbfs) / peak);
      if (gain > allowed) gain = allowed;
    }
    return gain.clamp(minGainDb, maxGainDb).toDouble();
  }

  static double linearFromDb(double db) {
    if (!db.isFinite) return 1.0;
    return math.pow(10.0, db / 20.0).toDouble();
  }

  static double linearToDb(double linear) {
    if (!linear.isFinite || linear <= 0) return minGainDb;
    return 20.0 * math.log(linear) / math.ln10;
  }

  static double gainLinearFor({required double lufs, required double peak}) =>
      linearFromDb(gainDbFor(lufs: lufs, peak: peak));
}

typedef ReplayGainAnalyzer = Future<Map<String, dynamic>?> Function(String path);

/// 本地音频响度均衡：标签读取与后台分析是系统桥接；缓存命中、缓存键比较、
/// 响度增益计算和持久化全部由 Rust `storage.replayGainCache*` 负责。
class ReplayGainService {
  ReplayGainService({
    String? cacheDir,
    ReplayGainAnalyzer? analyzer,
  })  : _analyzer = analyzer ?? _defaultAnalyze;

  static final ReplayGainService instance = ReplayGainService();

  static const String cacheFileName = 'replay_gain_cache.json';

  final ReplayGainAnalyzer _analyzer;

  static Future<Map<String, dynamic>?> _defaultAnalyze(String path) {
    return Isolate.run(() => RustCore.audioAnalyzeLoudness(path));
  }

  static String cacheKeyFor(String path, int size, int modifiedMs) =>
      '$path|$size|$modifiedMs';

  Future<double> gainLinearForFile(String path) async {
    if (path.trim().isEmpty) return 1.0;
    try {
      final tag = await AudioTagReader.read(path, allowEncryptedDecode: false);
      final tagDb =
          ReplayGain.tagGainDb(tag.replayGainTrackDb, tag.replayGainTrackPeak);
      if (tagDb != null) return ReplayGain.linearFromDb(tagDb);
    } catch (_) {}

    FileStat stat;
    try {
      final f = File(path);
      stat = await f.stat();
      if (stat.type == FileSystemEntityType.notFound) return 1.0;
    } catch (_) {
      return 1.0;
    }
    final key = cacheKeyFor(path, stat.size, stat.modified.millisecondsSinceEpoch);
    final hitOut = RustCore.coreCommand(
        'storage', 'replayGainCacheGet', {'path': path, 'key': key});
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
    });
    final putResult = putOut['result'];
    final linear = putResult is Map
        ? (putResult['gainLinear'] as num?)?.toDouble()
        : null;
    return linear ?? ReplayGain.gainLinearFor(lufs: lufs, peak: peak);
  }
}
