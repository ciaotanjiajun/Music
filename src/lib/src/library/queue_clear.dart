/// 「清空播放队列」的撤销规则适配层：下标夹取、恢复判准与提示文案由 Rust `playback` 唯一实现。
library;

import '../services/business_core.dart';

class QueueClearSnapshot<T> {
  const QueueClearSnapshot({required this.items, required this.index});
  final List<T> items;
  final int index;
  @override
  String toString() => 'QueueClearSnapshot(index=$index, items=$items)';
}

Map<String, dynamic> _call(String action, Map<String, dynamic> payload) {
  final env = BusinessCore.instance.command('playback', action, payload);
  if (env['ok'] != true) {
    throw StateError('playback.$action 失败：${env['error']}');
  }
  return Map<String, dynamic>.from(env['result'] as Map);
}

QueueClearSnapshot<T>? captureQueueClear<T>(List<T> items, int index) {
  final r = _call('captureClear', {'length': items.length, 'index': index});
  if (r['valid'] != true) return null;
  return QueueClearSnapshot<T>(
    items: List<T>.unmodifiable(items),
    index: (r['index'] as num).toInt(),
  );
}

class QueueRestoreView<T> {
  const QueueRestoreView({
    required this.items,
    required this.index,
    required this.restored,
    required this.message,
  });
  final List<T> items;
  final int index;
  final bool restored;
  final String message;
  @override
  String toString() =>
      'QueueRestoreView(restored=$restored, index=$index, items=$items)';
}

QueueRestoreView<T> restoreClearedQueueView<T>(
  QueueClearSnapshot<T>? snapshot,
  List<T> currentItems,
  int currentIndex,
) {
  final r = _call('restoreClear', {
    'snapshotLength': snapshot?.items.length ?? 0,
    'snapshotIndex': snapshot?.index ?? 0,
    'currentLength': currentItems.length,
    'currentIndex': currentIndex,
  });
  final restored = r['restored'] == true;
  return QueueRestoreView<T>(
    items: restored ? List<T>.of(snapshot!.items) : currentItems,
    index: (r['index'] as num).toInt(),
    restored: restored,
    message: r['message'] as String,
  );
}

const String noQueueToRestoreNotice = '没有可恢复的播放队列';
const String queueRestoreBlockedNotice = '队列已有内容，未撤销清空';

String queueClearedNotice(int count) =>
    _call('queueClearedNotice', {'count': count})['text'] as String;

String queueRestoredNotice(int count) =>
    _call('queueRestoredNotice', {'count': count})['text'] as String;
