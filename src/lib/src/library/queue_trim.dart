/// 「清除已播」规则适配层：剪枝下标与提示文案由 Rust `playback` 唯一实现。
library;

import '../services/business_core.dart';

class QueueTrimView<T> {
  const QueueTrimView({
    required this.items,
    required this.index,
    required this.removed,
    required this.changed,
  });
  final List<T> items;
  final int index;
  final int removed;
  final bool changed;
  @override
  String toString() =>
      'QueueTrimView(index=$index, removed=$removed, items=$items)';
}

QueueTrimView<T> trimPlayedQueueView<T>(List<T> items, int current) {
  final env = BusinessCore.instance.command('playback', 'trimPlayed',
      {'index': current, 'length': items.length});
  if (env['ok'] != true) {
    throw StateError('playback.trimPlayed 失败：${env['error']}');
  }
  final r = Map<String, dynamic>.from(env['result'] as Map);
  if (r['changed'] != true) {
    return QueueTrimView<T>(
      items: items,
      index: (r['index'] as num).toInt(),
      removed: (r['removed'] as num).toInt(),
      changed: false,
    );
  }
  final removed = (r['removed'] as num).toInt();
  return QueueTrimView<T>(
    items: List<T>.of(items.sublist(removed)),
    index: (r['index'] as num).toInt(),
    removed: removed,
    changed: true,
  );
}

String queueTrimmedNotice(int removed) {
  final env = BusinessCore.instance
      .command('playback', 'trimNotice', {'removed': removed});
  if (env['ok'] != true) {
    throw StateError('playback.trimNotice 失败：${env['error']}');
  }
  return (Map<String, dynamic>.from(env['result'] as Map))['text'] as String;
}
