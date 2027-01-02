import 'dart:async';

import 'rust_core.dart';

/// 统一 Rust 业务核心的薄 Dart 网关。
///
/// 只做三件事：转发命令、缓存 Rust 快照、通知 UI 刷新；不保存任何业务状态，
/// 不实现兜底逻辑。插件宿主按既定架构保留在原有实现中，不经由本网关重写。
class BusinessCore {
  BusinessCore._();
  static final BusinessCore instance = BusinessCore._();

  Map<String, dynamic> _snapshot = const <String, dynamic>{};
  final StreamController<Map<String, dynamic>> _changes =
      StreamController<Map<String, dynamic>>.broadcast();

  Map<String, dynamic> get snapshot => _snapshot;
  Stream<Map<String, dynamic>> get changes => _changes.stream;

  void _accept(Map<String, dynamic> envelope, {bool allowSnapshot = false}) {
    final result = envelope['result'];
    Map? snap;
    if (allowSnapshot && result is Map && result['snapshot'] is Map) {
      snap = result['snapshot'] as Map;
    } else if (envelope['snapshot'] is Map) {
      snap = envelope['snapshot'] as Map;
    }
    if (snap != null) {
      _snapshot = Map<String, dynamic>.from(snap);
      _changes.add(_snapshot);
    }
  }

  int _effectDrainCountdown = 64;

  /// 性能诊断计数（测试与调试用）：统计 UI 线程发出的同步核心命令数。
  static int debugCommandCalls = 0;
  static int debugSnapshotCalls = 0;
  static int debugSummaryCalls = 0;
  static int debugEffectDrainCalls = 0;

  static void debugResetCounters() {
    debugCommandCalls = 0;
    debugSnapshotCalls = 0;
    debugSummaryCalls = 0;
    debugEffectDrainCalls = 0;
  }

  /// 发送统一命令并返回 Rust 结果信封（普通命令不携带完整快照与 effects）。
  Map<String, dynamic> command(String module, String action,
      [Map<String, dynamic>? payload]) {
    debugCommandCalls++;
    final out = RustCore.coreCommand(module, action, payload);
    _accept(out, allowSnapshot: module == 'core' && action == 'snapshot');
    // 生产路径持续消费效果队列：每若干条命令合并 drain 一次，防止无界增长；
    // 普通响应本身不再携带完整 effects 列表。
    if (module != 'effects' && --_effectDrainCountdown <= 0) {
      _effectDrainCountdown = 64;
      try {
        debugEffectDrainCalls++;
        RustCore.coreCommand('effects', 'drain');
      } catch (_) {}
    }
    return out;
  }

  /// 显式获取完整核心状态（启动恢复等低频场景使用）。
  Map<String, dynamic> commandFullSnapshot() {
    debugSnapshotCalls++;
    final out = RustCore.coreCommand('core', 'snapshot');
    _accept(out, allowSnapshot: true);
    return out;
  }

  /// 轻量摘要刷新，避免常规界面刷新拉取完整快照。
  Map<String, dynamic> commandSummary() {
    debugSummaryCalls++;
    return RustCore.coreCommand('core', 'summary');
  }

  /// 轮询 Rust 最新快照（启动自检已保证符号存在，缺失时直接抛错）。
  Map<String, dynamic> poll() {
    final snap = RustCore.coreSnapshot();
    _snapshot = Map<String, dynamic>.from(snap);
    _changes.add(_snapshot);
    return _snapshot;
  }

  /// 读取并清空待消费效果批次（单次原子 drain，不依赖普通响应携带 effects）。
  List<Map<String, dynamic>> takeEffects() {
    debugEffectDrainCalls++;
    final out = RustCore.coreCommand('effects', 'drain');
    final result = out['result'];
    if (result is! Map) return const <Map<String, dynamic>>[];
    final raw = result['effects'];
    if (raw is! List) return const <Map<String, dynamic>>[];
    return raw
        .whereType<Map>()
        .map((e) => Map<String, dynamic>.from(e))
        .toList(growable: false);
  }

  /// 取走当前待执行效果；效果只能由创建它的 Rust 核心确认或清理。
  List<Map<String, dynamic>> pendingEffects() {
    final raw = _snapshot['effects'];
    if (raw is! List) return const <Map<String, dynamic>>[];
    return raw
        .whereType<Map>()
        .map((e) => Map<String, dynamic>.from(e))
        .where((e) => e['acknowledged'] != true)
        .toList(growable: false);
  }

  void acknowledgeEffect(num id) {
    command('effects', 'ack', {'id': id});
  }

  void clearEffects() {
    command('effects', 'clear');
  }

  /// 生产路径的定期消费入口：取走并确认/清理一批效果，避免队列无界增长。
  void consumePendingEffects() {
    final batch = takeEffects();
    if (batch.isEmpty) return;
    command('effects', 'ackAll', {
      'ids': [
        for (final e in batch)
          if (e['id'] is num) (e['id'] as num).toInt(),
      ],
    });
  }

  /// 将快照中的效果交给系统桥接执行后确认；执行器本身只做音频/文件系统转接。
  Future<void> drainEffects(
      Future<void> Function(Map<String, dynamic> effect) executor) async {
    final batch = takeEffects();
    for (final effect in batch) {
      await executor(effect);
      final id = effect['id'];
      if (id is num) acknowledgeEffect(id);
    }
  }

  void dispose() {
    _changes.close();
  }
}
