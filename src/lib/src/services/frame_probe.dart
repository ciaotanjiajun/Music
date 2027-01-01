import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';

/// Flutter 根组件截图边界 key：整棵树（含 Navigator / Overlay）的最外层
/// RepaintBoundary，供发布版性能诊断脚本截图使用，不影响正常渲染逻辑。
const Key kAppRootBoundaryKey = ValueKey('app-root-boundary');

/// 发布版帧耗时采样器：仅当环境变量 `MUSIC_PERF_LOG` 指向日志路径时启用。
///
/// 不改变正常启动路径，不依赖 debug/profile：在 release AOT 中通过
/// [SchedulerBinding.addTimingsCallback] 收集真实构建/光栅耗时，每 500ms
/// 批量异步追加写入 CSV：`时间戳ms,build_us,raster_us,vsync_overhead_us,total_span_us`。
/// 写盘一律异步，避免同步文件 I/O 反过来污染被测帧耗时。
class FrameProbe {
  FrameProbe._();

  static bool _started = false;
  static String _path = '';
  static final List<String> _buffer = <String>[];
  static Future<void> _writeChain = Future<void>.value();

  static void maybeStart() {
    if (_started) return;
    final path = Platform.environment['MUSIC_PERF_LOG']?.trim() ?? '';
    if (path.isEmpty) return;
    _started = true;
    _path = path;
    try {
      File(path).openSync(mode: FileMode.append).closeSync();
    } catch (_) {
      return;
    }
    SchedulerBinding.instance.addTimingsCallback(_onTimings);
    Timer.periodic(
      const Duration(milliseconds: 500),
      (_) => _flush(),
    );
  }

  static void _onTimings(List<ui.FrameTiming> timings) {
    if (timings.isEmpty) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    for (final t in timings) {
      _buffer.add('$now,${t.buildDuration.inMicroseconds},'
          '${t.rasterDuration.inMicroseconds},'
          '${t.vsyncOverhead.inMicroseconds},'
          '${t.totalSpan.inMicroseconds}\n');
    }
    if (_buffer.length >= 240) _flush();
  }

  static void _flush() {
    if (_path.isEmpty || _buffer.isEmpty) return;
    final chunk = _buffer.join();
    _buffer.clear();
    final path = _path;
    _writeChain = _writeChain.then((_) async {
      try {
        await File(path).writeAsString(chunk, mode: FileMode.append);
      } catch (_) {
        // 采样失败不能影响应用运行。
      }
    });
  }

  static Future<void> flushNow() async {
    _flush();
    await _writeChain;
  }
}
