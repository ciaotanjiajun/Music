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

  void _accept(Map<String, dynamic> envelope) {
    final snap = envelope['snapshot'];
    if (snap is Map) {
      _snapshot = Map<String, dynamic>.from(snap);
      _changes.add(_snapshot);
    }
  }

  /// 发送统一命令并返回 Rust 结果信封。
  Map<String, dynamic> command(String module, String action,
      [Map<String, dynamic>? payload]) {
    final out = RustCore.coreCommand(module, action, payload);
    _accept(out);
    return out;
  }

  /// 轮询 Rust 最新快照（启动自检已保证符号存在，缺失时直接抛错）。
  Map<String, dynamic> poll() {
    final snap = RustCore.coreSnapshot();
    _snapshot = Map<String, dynamic>.from(snap);
    _changes.add(_snapshot);
    return _snapshot;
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

  /// 将快照中的效果交给系统桥接执行后确认；执行器本身只做音频/文件系统转接。
  Future<void> drainEffects(
      Future<void> Function(Map<String, dynamic> effect) executor) async {
    for (final effect in pendingEffects()) {
      await executor(effect);
      final id = effect['id'];
      if (id is num) acknowledgeEffect(id);
    }
  }

  void dispose() {
    _changes.close();
  }
}
