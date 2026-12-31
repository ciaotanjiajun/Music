/// 随机播放历史：状态转换由 Rust `playback.shuffle*` 唯一实现。
library;

import '../services/business_core.dart';

class PlayHistory {
  PlayHistory({this.maxDepth = 64}) : assert(maxDepth > 1);

  final int maxDepth;
  final List<int> _entries = <int>[];
  int _cursor = -1;

  Map<String, dynamic> _call(String action, [Map<String, dynamic>? extra]) {
    final env = BusinessCore.instance.command('playback', action, {
      'entries': _entries,
      'cursor': _cursor,
      'maxDepth': maxDepth,
      ...?extra,
    });
    if (env['ok'] != true) {
      throw StateError('playback.$action 失败：${env['error']}');
    }
    return Map<String, dynamic>.from(env['result'] as Map);
  }

  void _apply(Map<String, dynamic> r) {
    _entries
      ..clear()
      ..addAll((r['entries'] as List).cast<int>());
    _cursor = r['cursor'] as int;
  }

  int get depth => _entries.length;
  int get cursor => _cursor;
  bool get canBack => _cursor > 0;
  bool get canForward => _cursor >= 0 && _cursor < _entries.length - 1;
  List<int> get entries => List.unmodifiable(_entries);
  int? get current =>
      _cursor >= 0 && _cursor < _entries.length ? _entries[_cursor] : null;
  int? get forwardEntry => canForward ? _entries[_cursor + 1] : null;

  void record(int index) {
    _apply(_call('shuffleRecord', {'index': index}));
  }

  int? back() {
    final r = _call('shuffleBack');
    _apply(r);
    return r['value'] as int?;
  }

  int? forward() {
    final r = _call('shuffleForward');
    _apply(r);
    return r['value'] as int?;
  }

  void reset([int? seed]) {
    _apply(_call('shuffleReset', {'seed': seed}));
  }

  void clear() => reset();
}
