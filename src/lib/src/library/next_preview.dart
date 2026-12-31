/// 「下一首会是谁」规则适配层：预告判定由 Rust `playback` 唯一实现。
library;

import '../services/business_core.dart';
import 'play_mode.dart';

enum NextKind { none, track, repeatCurrent, endOfQueue, unknown }

class NextPreview {
  const NextPreview(this.kind, [this.index = -1]);
  final NextKind kind;
  final int index;
  bool get hasIndex => index >= 0;
  bool get tappable =>
      kind == NextKind.track ||
      kind == NextKind.repeatCurrent ||
      kind == NextKind.unknown;
  @override
  String toString() => 'NextPreview($kind, $index)';
}

NextPreview previewNext({
  required int index,
  required int queueLength,
  required PlayMode mode,
  int? redoIndex,
  bool auto = true,
}) {
  final env = BusinessCore.instance.command('playback', 'previewNext', {
    'index': index,
    'queueLength': queueLength,
    'mode': mode.index,
    'redoIndex': redoIndex,
    'auto': auto,
  });
  if (env['ok'] != true) {
    throw StateError('playback.previewNext 失败：${env['error']}');
  }
  final r = Map<String, dynamic>.from(env['result'] as Map);
  final kind = NextKind.values.firstWhere((e) => e.name == r['kind']);
  return NextPreview(kind, (r['index'] as num).toInt());
}
