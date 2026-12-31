import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;

import '../library/tag_reader.dart';
import 'profile_store.dart';
import 'rust_core.dart';

/// ReplayGain 响度均衡的统一常量与纯函数。
class ReplayGain {
  ReplayGain._();

  /// 目标综合响度（LUFS）。
  static const double targetLufs = -14.0;

  /// 输出采样峰值上限（dBFS）。
  static const double peakCeilingDbfs = -1.0;

  /// 允许的增益范围（dB）。
  static const double minGainDb = -12.0;
  static const double maxGainDb = 12.0;

  /// 由目标响度与采样峰值计算增益（dB）：先按范围夹取，再在正增益会超过
  /// 峰值上限时按峰值限制降低增益，避免削波。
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

  /// 校验文件内已有 ReplayGain 标签增益：数值不合法返回 null，合法则套用
  /// 统一范围与正增益峰值保护后返回 dB。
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

  /// dB → 线性系数：`10^(dB / 20)`。
  static double linearFromDb(double db) {
    if (!db.isFinite) return 1.0;
    return math.pow(10.0, db / 20.0).toDouble();
  }

  /// 线性系数 → dB。
  static double linearToDb(double linear) {
    if (!linear.isFinite || linear <= 0) return minGainDb;
    return 20.0 * math.log(linear) / math.ln10;
  }

  static double gainLinearFor({required double lufs, required double peak}) =>
      linearFromDb(gainDbFor(lufs: lufs, peak: peak));
}

typedef ReplayGainAnalyzer = Future<Map<String, dynamic>?> Function(String path);

/// 本地音频响度均衡解析：文件内 ReplayGain 标签优先 → 磁盘缓存 → 后台
/// isolate 调用 Rust `music_core` 分析（EBU R128）并写回缓存。
class ReplayGainService {
  ReplayGainService({
    String? cacheDir,
    ReplayGainAnalyzer? analyzer,
  })  : _cacheDirOverride = cacheDir,
        _analyzer = analyzer ?? _defaultAnalyze;

  static final ReplayGainService instance = ReplayGainService();

  static const String cacheFileName = 'replay_gain_cache.json';

  final String? _cacheDirOverride;
  final ReplayGainAnalyzer _analyzer;

  Map<String, dynamic>? _cacheEntries;
  String? _cacheLoadedFrom;
  Future<void> _writeChain = Future<void>.value();

  static Future<Map<String, dynamic>?> _defaultAnalyze(String path) {
    // 响度解码分析可能耗时数百毫秒，必须放后台 isolate，绝不阻塞主 isolate。
    return Isolate.run(() => RustCore.audioAnalyzeLoudness(path));
  }

  String get _cacheDir {
    final override = _cacheDirOverride;
    if (override != null && override.trim().isNotEmpty) return override;
    try {
      return ProfileStore.instance.rootPath;
    } catch (_) {
      return '';
    }
  }

  String get _cachePath {
    final dir = _cacheDir;
    if (dir.isEmpty) return '';
    final sep = Platform.pathSeparator;
    return dir.endsWith(sep) || dir.endsWith('/')
        ? '${dir}replay_gain_cache.json'
        : '$dir$sep$cacheFileName';
  }

  /// 缓存键包含路径、文件大小与修改时间；任一变化都会失效。
  static String cacheKeyFor(String path, int size, int modifiedMs) =>
      '$path|$size|$modifiedMs';

  Future<Map<String, dynamic>> _loadCache() async {
    final dir = _cacheDir;
    if (_cacheEntries != null && _cacheLoadedFrom == dir) return _cacheEntries!;
    final entries = <String, dynamic>{};
    try {
      final f = File(_cachePath);
      if (_cachePath.isNotEmpty && await f.exists()) {
        final decoded = jsonDecode(await f.readAsString());
        if (decoded is Map) {
          for (final e in decoded.entries) {
            entries[e.key.toString()] = e.value;
          }
        }
      }
    } catch (_) {
      // 缓存损坏当作空缓存，下一次分析成功后会重写。
    }
    _cacheEntries = entries;
    _cacheLoadedFrom = dir;
    return entries;
  }

  Future<void> _saveCache(Map<String, dynamic> entries) async {
    final path = _cachePath;
    if (path.isEmpty) return;
    final encoded = jsonEncode(entries);
    _writeChain = _writeChain.then((_) async {
      try {
        final f = File(path);
        await f.parent.create(recursive: true);
        await f.writeAsString(encoded, flush: true);
      } catch (_) {}
    });
    await _writeChain;
  }

  /// 返回指定本地文件的线性响度增益；标签/缓存/分析都不可用时返回 1.0。
  ///
  /// 在线流媒体不应调用本方法；调用方负责只对本地路径或已解码落盘文件调用。
  Future<double> gainLinearForFile(String path) async {
    if (path.trim().isEmpty) return 1.0;
    // 1) 文件内已有 ReplayGain 标签优先。
    try {
      final tag = await AudioTagReader.read(path, allowEncryptedDecode: false);
      final tagDb = ReplayGain.tagGainDb(
          tag.replayGainTrackDb, tag.replayGainTrackPeak);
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
    final cache = await _loadCache();
    final entry = cache[path];
    if (entry is Map && entry['key'] == key) {
      final lufs = (entry['lufs'] as num?)?.toDouble();
      final peak = (entry['peak'] as num?)?.toDouble();
      if (lufs != null && peak != null && lufs.isFinite && peak.isFinite) {
        return ReplayGain.gainLinearFor(lufs: lufs, peak: peak);
      }
    }

    // 2) 缓存未命中：后台 isolate 分析。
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
    cache[path] = {
      'key': key,
      'lufs': lufs,
      'peak': peak,
      'duration': duration,
      'updatedAt': DateTime.now().millisecondsSinceEpoch,
    };
    await _saveCache(cache);
    return ReplayGain.gainLinearFor(lufs: lufs, peak: peak);
  }
}
