/// 断点续播服务（S1.10 / S1.14 多条候选）：把 [resume_point.dart] 的纯规则接到运行期。
///
/// 口径与 [PlayStatsService] 保持一致：
/// - 落盘位置由 [bindDir] 注入（曲库目录），不反向 import 曲库服务；
/// - 原子写（临时文件 → 改名）；
/// - 读坏了就当没有上次（返回空列表，不抛）。
///
/// 唯一不同的是写入节奏：播放位置每秒都在动，**不能每次都落盘**。
/// 内存里的 [points] 实时更新（界面要显示当前时间），磁盘最多每 3 秒写一次；
/// 切歌时立刻写一次——用户下一首听两秒就关机，也要留下「上次听的是哪首」。
///
/// 多条候选（S1.14）：[point] 永远是「最近那条」，[points] 全量（最多 5 条）。
/// 同一场收听（同一队列签名 / 同一文件）只会占一个位置，位置随听随更新。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'resume_point.dart';

class ResumeService extends ChangeNotifier {
  ResumeService._();

  static final ResumeService instance = ResumeService._();

  List<ResumePoint> _points = const <ResumePoint>[];
  bool _loaded = false;
  Timer? _flushTimer;
  bool _dirty = false;
  String? _dir;

  bool get loaded => _loaded;

  String? get dir => _dir;

  /// 最近的那条（卡片显示的就是它）；一条都没有时 null。
  ResumePoint? get point => _points.isEmpty ? null : _points.first;

  /// 全部候选，按「最近在前」排列。
  List<ResumePoint> get points => _points;

  File? get file => _dir == null ? null : File(_join(_dir!, 'last_session.json'));

  void bindDir(String dir) {
    final next = dir.trim();
    if (next.isEmpty || next == _dir) return;
    _dir = next;
    if (_loaded) {
      _loaded = false;
      _points = const <ResumePoint>[];
    }
  }

  Future<void> ensureLoaded() async {
    if (_loaded) return;
    final f = file;
    if (f == null) return;
    _loaded = true;
    var disk = const <ResumePoint>[];
    try {
      if (await f.exists()) {
        disk = resumeListFromJson(jsonDecode(await f.readAsString()));
      }
    } catch (_) {
      disk = const <ResumePoint>[];
    }
    // 读盘期间可能已经开始播了（noteLocal 已写入内存）：内存优先。
    if (_points.isEmpty) _points = disk;
    notifyListeners();
  }

  /// 记录播放位置。高频调用（每秒一次）——内部自己做节流。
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
    final next = makeResumePoint(
      path: path,
      posMs: posMs,
      durMs: durMs,
      title: title,
      artist: artist,
      savedAtMs: nowMs ?? DateTime.now().millisecondsSinceEpoch,
      queuePaths: queuePaths,
      queueIndex: queueIndex,
    );
    if (next == null) return;
    final prevKey = _points.isEmpty ? null : candidateKey(_points.first);
    final switched = prevKey != candidateKey(next);
    _points = upsertCandidate(_points, next);
    _dirty = true;
    if (switched) {
      // 换了一场收听（换了专辑/文件）：先让界面知道（卡片文案要跟着变），再尽快落盘。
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

  /// 丢弃全部续播记录（用户点了「忽略」）。
  Future<void> clear() async {
    _flushTimer?.cancel();
    if (_points.isEmpty) return;
    _points = const <ResumePoint>[];
    _dirty = true;
    notifyListeners();
    await flush();
  }

  /// 续播过一条就把它从这里拿掉，**别的候选留着**——
  /// 续播 A 不该顺手把 B、C 变成再也不会出现。
  Future<void> consume(ResumePoint p) async {
    _flushTimer?.cancel();
    final next = removeCandidate(_points, p);
    if (next.length == _points.length) return;
    _points = next;
    _dirty = true;
    notifyListeners();
    await flush();
  }

  /// 删除本地文件后清掉指向它的续播候选。
  Future<void> forgetPaths(Iterable<String> paths) async {
    final keys = <String>{
      for (final p in paths)
        if (p.trim().isNotEmpty) p.trim().toLowerCase(),
    };
    if (keys.isEmpty) return;
    final next = _points
        .where((p) => !keys.contains(p.path.trim().toLowerCase()))
        .toList();
    if (next.length == _points.length) return;
    _flushTimer?.cancel();
    _points = next;
    _dirty = true;
    notifyListeners();
    await flush();
  }

  Future<void> flush() async {
    _flushTimer?.cancel();
    if (!_dirty) return;
    final f = file;
    if (f == null || !_loaded) return;
    _dirty = false;
    try {
      final d = Directory(_dir!);
      if (!await d.exists()) await d.create(recursive: true);
      if (_points.isEmpty) {
        // 清空 = 删文件，别留个 `null` 让下次解析多一条分支。
        if (await f.exists()) await f.delete();
        return;
      }
      final tmp = File(_join(_dir!, 'last_session.json.tmp'));
      await tmp.writeAsString(jsonEncode(resumeListToJson(_points)), flush: true);
      if (await f.exists()) {
        try {
          await f.delete();
        } catch (_) {}
      }
      await tmp.rename(f.path);
    } catch (_) {
      _dirty = true; // 写失败不影响播放，下次 tick 再试
    }
  }

  String _join(String a, String b) {
    if (a.isEmpty) return b;
    final sep = Platform.pathSeparator;
    return a.endsWith(sep) ? '$a$b' : '$a$sep$b';
  }
}
