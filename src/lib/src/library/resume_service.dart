/// 断点续播服务：内存态由 Rust 持有并按增量参数更新，写盘在常驻后台 worker 完成。
///
/// UI 线程只做一次轻量 C ABI 调用，不读写整张表 JSON、不执行同步磁盘 IO。
/// 候选规则、队列校验、排序与兼容解析仍由 Rust 唯一实现。
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../services/rust_scalar.dart';
import '../services/tracking_worker.dart';
import 'resume_point.dart';

class ResumeService extends ChangeNotifier {
  ResumeService._();

  static final ResumeService instance = ResumeService._();

  List<ResumePoint> _points = const <ResumePoint>[];
  bool _loaded = false;
  Timer? _flushTimer;
  bool _dirty = false;
  String? _dir;
  Future<void>? _inFlightFlush;

  bool get loaded => _loaded;
  String? get dir => _dir;

  ResumePoint? get point => _points.isEmpty ? null : _points.first;
  List<ResumePoint> get points => _points;

  void bindDir(String dir) {
    final next = dir.trim();
    if (next.isEmpty || next == _dir) return;
    _dir = next;
    if (_loaded) {
      _loaded = false;
      _points = const <ResumePoint>[];
      try {
        RustTracking.resumeReset();
      } catch (_) {}
    }
  }

  static List<ResumePoint> _parsePoints(String raw) {
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return const <ResumePoint>[];
      final list = decoded['points'];
      if (list is! List) return const <ResumePoint>[];
      final out = <ResumePoint>[];
      for (final e in list) {
        if (e is! Map) continue;
        final q = e['queuePaths'];
        out.add(ResumePoint(
          path: e['path']?.toString() ?? '',
          posMs: (e['posMs'] as num?)?.toInt() ?? 0,
          durMs: (e['durMs'] as num?)?.toInt() ?? 0,
          title: e['title']?.toString() ?? '',
          artist: e['artist']?.toString() ?? '',
          savedAtMs: (e['savedAtMs'] as num?)?.toInt() ?? 0,
          queuePaths: List<String>.unmodifiable(
              [for (final x in (q as List? ?? const [])) x.toString()]),
          queueIndex: (e['queueIndex'] as num?)?.toInt() ?? 0,
        ));
      }
      return List<ResumePoint>.unmodifiable(out);
    } catch (_) {
      return const <ResumePoint>[];
    }
  }

  void _syncFromNative() {
    try {
      _points = _parsePoints(RustTracking.resumePointsJson());
    } catch (_) {}
  }

  Future<void> ensureLoaded() async {
    if (_loaded) return;
    final dir = _dir;
    if (dir == null) return;
    _loaded = true;
    try {
      final raw = await TrackingWorker.instance.loadResume(dir);
      if (_dir != dir) return;
      final loaded = _parsePoints(raw);
      // 读盘期间可能已经开始播了（noteLocal 已写入 Rust 内存）：Rust 已做合并，
      // 这里拿到的是内存优先的最终候选表。
      _points = loaded;
    } catch (_) {
      if (_points.isEmpty) _points = const <ResumePoint>[];
    }
    notifyListeners();
  }

  /// 记录播放位置（心跳）。每次只调用一次标量 C ABI，由 Rust 内存态增量更新。
  void noteLocal({
    required String path,
    required int posMs,
    int durMs = 0,
    String title = '',
    String artist = '',
    int? nowMs,
    List<String> queuePaths = const <String>[],
    int queueIndex = 0,
  }) {
    final trimmed = path.trim();
    if (trimmed.isEmpty) return;
    final savedAt = nowMs ?? DateTime.now().millisecondsSinceEpoch;
    final List<int> r;
    try {
      r = RustTracking.resumeNote(
        path: trimmed,
        posMs: posMs,
        durMs: durMs,
        title: title,
        artist: artist,
        savedAtMs: savedAt,
        queuePaths: queuePaths,
        queueIndex: queueIndex,
      );
    } catch (_) {
      return;
    }
    if (r.length < 3 || r[2] == 0) return;
    final switched = r[1] != 0;
    notePositionApplied(
      path: trimmed,
      clampedPosMs: r[0],
      durMs: durMs,
      title: title,
      artist: artist,
      savedAtMs: savedAt,
      switched: switched,
      valid: true,
    );
  }

  // 实际入口拆成可被合并追踪复用的应用函数。
  void notePositionApplied({
    required String path,
    required int clampedPosMs,
    required int durMs,
    required String title,
    required String artist,
    required int savedAtMs,
    required bool switched,
    required bool valid,
  }) {
    if (!valid) return;
    _applyNativeResult(
      path: path.trim(),
      posMs: clampedPosMs,
      durMs: durMs,
      title: title,
      artist: artist,
      savedAtMs: savedAtMs,
      switched: switched,
    );
  }

  void _applyNativeResult({
    required String path,
    required int posMs,
    required int durMs,
    required String title,
    required String artist,
    required int savedAtMs,
    required bool switched,
  }) {
    if (switched) {
      _syncFromNative();
    } else if (_points.isNotEmpty) {
      final first = _points.first;
      final updated = ResumePoint(
        path: first.path,
        posMs: posMs,
        durMs: durMs < 0 ? 0 : durMs,
        title: title.trim(),
        artist: artist.trim(),
        savedAtMs: savedAtMs,
        queuePaths: first.queuePaths,
        queueIndex: first.queueIndex,
      );
      _points = List<ResumePoint>.unmodifiable([updated, ..._points.skip(1)]);
    } else {
      _syncFromNative();
    }
    _dirty = true;
    if (switched) {
      notifyListeners();
      _flushTimer?.cancel();
      _flushTimer = Timer(const Duration(milliseconds: 500), () {
        unawaited(flush());
      });
      return;
    }
    if (_flushTimer?.isActive ?? false) return;
    _flushTimer = Timer(const Duration(seconds: 3), () {
      unawaited(flush());
    });
  }

  Future<void> clear() async {
    _flushTimer?.cancel();
    try {
      RustTracking.resumeClear();
    } catch (_) {}
    if (_points.isEmpty) return;
    _points = const <ResumePoint>[];
    _dirty = true;
    notifyListeners();
    await flush();
  }

  Future<void> consume(ResumePoint p) async {
    _flushTimer?.cancel();
    int removed = 0;
    try {
      removed = RustTracking.resumeConsume(p.path, p.queuePaths);
    } catch (_) {}
    if (removed == 0) return;
    _syncFromNative();
    _dirty = true;
    notifyListeners();
    await flush();
  }

  Future<void> forgetPaths(Iterable<String> paths) async {
    final list = <String>[
      for (final p in paths)
        if (p.trim().isNotEmpty) p.trim(),
    ];
    if (list.isEmpty) return;
    int removed = 0;
    try {
      removed = RustTracking.resumeForget(list);
    } catch (_) {}
    if (removed <= 0) return;
    _flushTimer?.cancel();
    _syncFromNative();
    _dirty = true;
    notifyListeners();
    await flush();
  }

  /// 冲刷移到后台 worker：UI 线程不等待磁盘完成，后台原子替换写文件。
  Future<void> flush() async {
    _flushTimer?.cancel();
    final dir = _dir;
    if (!_dirty || dir == null || !_loaded) return;
    final existing = _inFlightFlush;
    if (existing != null) {
      await existing;
      if (!_dirty) return;
    }
    final future = () async {
      _dirty = false;
      try {
        final ok = await TrackingWorker.instance.flushResume(dir);
        if (!ok) _dirty = true;
      } catch (_) {
        _dirty = true;
      }
    }();
    _inFlightFlush = future;
    try {
      await future;
    } finally {
      if (identical(_inFlightFlush, future)) _inFlightFlush = null;
    }
  }
}
