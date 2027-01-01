/// 批量重新定位流程编排与 Rust 提示规则适配层。
/// 提示文案、撤销规则、回填顺序与已应用配对由 Rust `playlists` 唯一实现。
library;

import '../services/business_core.dart';
import 'local_playlist.dart';

Map<String, dynamic> _plCall(String action, Map<String, dynamic> payload) {
  final env = BusinessCore.instance.command('playlists', action, payload);
  if (env['ok'] != true) {
    throw StateError('playlists.$action 失败：${env['error']}');
  }
  return Map<String, dynamic>.from(env['result'] as Map);
}

RelinkNotice? _noticeFrom(dynamic raw) {
  if (raw is! Map) return null;
  return RelinkNotice(
    raw['message'].toString(),
    canUndo: raw['canUndo'] == true,
    seconds: (raw['seconds'] as num?)?.toInt() ?? 0,
  );
}

class RelinkPreviewItem {
  const RelinkPreviewItem({
    required this.oldPath,
    required this.newPath,
    required this.newSizeBytes,
    this.snapshot,
  });

  final String oldPath;
  final String newPath;
  final int newSizeBytes;
  final TrackSnapshot? snapshot;
}

enum RelinkOutcome { pickedNothing, noMatch, cancelled, applied, unsupported }

class RelinkResult {
  const RelinkResult({
    required this.outcome,
    this.pairs = const <String, String>{},
    this.fixed = const <String>[],
  });

  final RelinkOutcome outcome;
  final Map<String, String> pairs;
  final List<String> fixed;

  int get skipped => pairs.length - fixed.length;
}

String relinkOutcomeMessage(RelinkResult r) => _plCall('relinkMessage', {
      'outcome': r.outcome.name,
      'fixedCount': r.fixed.length,
      'skipped': r.skipped,
    })['message'] as String;

enum SingleRelinkOutcome { pickedNothing, rejected, applied }

class SingleRelinkResult {
  const SingleRelinkResult(this.outcome, {this.newPath});
  final SingleRelinkOutcome outcome;
  final String? newPath;
}

class RelinkNotice {
  const RelinkNotice(this.message, {this.canUndo = false, this.seconds = 0});
  final String message;
  final bool canUndo;
  final int seconds;
}

RelinkNotice? relinkNoticeFor(RelinkResult r) =>
    _noticeFrom(_plCall('relinkNotice', {
      'outcome': r.outcome.name,
      'fixedCount': r.fixed.length,
      'skipped': r.skipped,
    })['notice']);

RelinkNotice? singleRelinkNoticeFor(SingleRelinkResult r) =>
    _noticeFrom(_plCall('singleRelinkNotice', {
      'outcome': r.outcome.name,
    })['notice']);

RelinkNotice undoRelinkNoticeFor(List<String> restored) =>
    _noticeFrom(_plCall('undoRelinkNotice', {
      'count': restored.length,
    })['notice'])!;

RelinkNotice cleanNoticeFor(int removed) =>
    _noticeFrom(_plCall('cleanNotice', {'removed': removed})['notice'])!;

RelinkNotice undoCleanNoticeFor(List<String> restored) =>
    _noticeFrom(_plCall('undoCleanNotice', {
      'count': restored.length,
    })['notice'])!;

RelinkNotice removeNoticeFor(int removed) =>
    _noticeFrom(_plCall('removeNotice', {'removed': removed})['notice'])!;

RelinkNotice undoRemoveNoticeFor(List<String> restored) =>
    _noticeFrom(_plCall('undoRemoveNotice', {
      'count': restored.length,
    })['notice'])!;

int snackSecondsFor(
  RelinkNotice notice, {
  int undoSeconds = 8,
  int passiveSeconds = 4,
}) =>
    (_plCall('snackSeconds', {
      'canUndo': notice.canUndo,
      'seconds': notice.seconds,
      'undoSeconds': undoSeconds,
      'passiveSeconds': passiveSeconds,
    })['seconds'] as num)
        .toInt();

RelinkNotice reorderNoticeFor() =>
    _noticeFrom(_plCall('reorderNotice', {})['notice'])!;

RelinkNotice undoReorderNoticeFor(bool restored) =>
    _noticeFrom(_plCall('undoReorderNotice', {'restored': restored})['notice'])!;

RelinkNotice deletePlaylistNoticeFor(String name) =>
    _noticeFrom(_plCall('deletePlaylistNotice', {'name': name})['notice'])!;

RelinkNotice undoDeletePlaylistNoticeFor(bool restored, String name) =>
    _noticeFrom(_plCall('undoDeletePlaylistNotice', {
      'restored': restored,
      'name': name,
    })['notice'])!;

RelinkNotice renameNoticeFor(String name) =>
    _noticeFrom(_plCall('renameNotice', {'name': name})['notice'])!;

RelinkNotice undoRenameNoticeFor(bool restored, String oldName) =>
    _noticeFrom(_plCall('undoRenameNotice', {
      'restored': restored,
      'oldName': oldName,
    })['notice'])!;

RelinkNotice addTracksNoticeFor(int added, String name, {int skipped = 0}) =>
    _noticeFrom(_plCall('addTracksNotice', {
      'added': added,
      'name': name,
      'skipped': skipped,
    })['notice'])!;

RelinkNotice undoAddTracksNoticeFor(List<String> removed) =>
    _noticeFrom(_plCall('undoAddTracksNotice', {
      'count': removed.length,
    })['notice'])!;

RelinkNotice createPlaylistNoticeFor(String name, int count) =>
    _noticeFrom(_plCall('createPlaylistNotice', {
      'name': name,
      'count': count,
    })['notice'])!;

RelinkNotice undoCreatePlaylistNoticeFor(CreateUndoOutcome outcome) =>
    _noticeFrom(_plCall('undoCreatePlaylistNotice', {
      'outcome': outcome.name,
    })['notice'])!;

List<String> restoreMissingRows({
  required List<String> originalOrder,
  required List<String> current,
  required List<String> restored,
}) =>
    [
      for (final e in (_plCall('restoreMissingRows', {
        'originalOrder': originalOrder,
        'current': current,
        'restored': restored,
      })['rows'] as List))
        e.toString(),
    ];

Map<String, String> appliedPairsOf(RelinkResult r) {
  final out = <String, String>{};
  final rows = _plCall('appliedPairsOf', {
    'fixed': r.fixed,
    'pairs': [
      for (final e in r.pairs.entries) {'old': e.key, 'new': e.value}
    ],
  })['pairs'] as List;
  for (final row in rows.cast<Map>()) {
    out[row['old'].toString()] = row['new'].toString();
  }
  return out;
}

class RelinkFlow {
  const RelinkFlow({
    required this.pick,
    required this.sizeOf,
    required this.snapshotOf,
    required this.confirm,
    required this.apply,
  });

  final Future<List<String>> Function(String? initialDir) pick;
  final int Function(String newPath) sizeOf;
  final TrackSnapshot? Function(String oldPath) snapshotOf;
  final Future<bool> Function(List<RelinkPreviewItem> items) confirm;
  final Future<List<String>> Function(Map<String, String> pairs) apply;

  Future<RelinkResult> run({
    required List<String> missing,
    required List<String> existing,
  }) async {
    final picked = await pick(
      missing.isEmpty ? null : playlistParentDir(missing.first),
    );
    if (picked.isEmpty) {
      return const RelinkResult(outcome: RelinkOutcome.pickedNothing);
    }

    final pairs = matchRelinkTargets(missing, picked, existing: existing);
    if (pairs.isEmpty) {
      return const RelinkResult(outcome: RelinkOutcome.noMatch);
    }

    final items = <RelinkPreviewItem>[
      for (final e in pairs.entries)
        RelinkPreviewItem(
          oldPath: e.key,
          newPath: e.value,
          newSizeBytes: sizeOf(e.value),
          snapshot: snapshotOf(e.key),
        ),
    ];
    final ok = await confirm(items);
    if (!ok) {
      return RelinkResult(outcome: RelinkOutcome.cancelled, pairs: pairs);
    }

    final fixed = await apply(pairs);
    return RelinkResult(
      outcome: RelinkOutcome.applied,
      pairs: pairs,
      fixed: fixed,
    );
  }
}
