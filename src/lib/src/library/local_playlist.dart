/// 本地自建歌单数据模型与 Rust 规则适配层。
///
/// 曲目增删改序、撤销存根、重新定位配对、封面校验与路径规则全部由 Rust `playlists` 唯一实现；
/// 本文件只保留数据对象、JSON 编解码与文件读写。
library;

import 'dart:collection';
import 'dart:convert';
import 'dart:io';

import '../services/business_core.dart';

const kPlaylistSchema = 3;

Map<String, dynamic> _call(String action, Map<String, dynamic> payload) {
  final env = BusinessCore.instance.command('playlists', action, payload);
  if (env['ok'] != true) {
    throw StateError('playlists.$action 失败：${env['error']}');
  }
  return Map<String, dynamic>.from(env['result'] as Map);
}

Map<String, dynamic> _raw(LocalPlaylist p) {
  final m = <String, dynamic>{};
  p.toJson().forEach((k, v) => m[k] = v);
  m['coverPath'] = p.coverPath;
  m['snapshots'] = {
    for (final e in p.snapshots.entries) e.key: e.value.toJson(),
  };
  return m;
}

void _apply(LocalPlaylist p, dynamic raw) {
  if (raw is! Map) return;
  final name = raw['name']?.toString();
  if (name != null) p.name = name;
  final list = raw['tracks'];
  if (list is List) {
    p.tracks
      ..clear()
      ..addAll([for (final e in list) e.toString()]);
  }
  final sm = raw['snapshots'];
  p.snapshots.clear();
  if (sm is Map) {
    sm.forEach((key, value) {
      final k = key.toString().toLowerCase();
      final s = TrackSnapshot.fromJson(value);
      if (k.isNotEmpty && s != null) p.snapshots[k] = s;
    });
  }
  p.coverPath = raw['cover']?.toString().trim() ?? '';
  final upd = raw['updatedAtMs'];
  if (upd is num) p.updatedAtMs = upd.toInt();
}

class TrackSnapshot {
  const TrackSnapshot({
    this.sizeBytes = 0,
    this.durationMs = 0,
    this.title = '',
  });

  final int sizeBytes;
  final int durationMs;
  final String title;

  bool get isEmpty => sizeBytes == 0 && durationMs == 0 && title.isEmpty;

  Map<String, Object?> toJson() => {
        if (sizeBytes != 0) 'sizeBytes': sizeBytes,
        if (durationMs != 0) 'durationMs': durationMs,
        if (title.isNotEmpty) 'title': title,
      };

  static TrackSnapshot? fromJson(Object? raw) {
    if (raw is! Map) return null;
    int intOf(Object? v) => v is num ? v.toInt() : 0;
    final s = TrackSnapshot(
      sizeBytes: intOf(raw['sizeBytes']),
      durationMs: intOf(raw['durationMs']),
      title: raw['title']?.toString() ?? '',
    );
    return s.isEmpty ? null : s;
  }
}

class LocalPlaylist {
  LocalPlaylist({
    required this.id,
    required this.name,
    List<String>? tracks,
    Map<String, TrackSnapshot>? snapshots,
    required this.createdAtMs,
    required this.updatedAtMs,
    String coverPath = '',
  })  : tracks = tracks ?? <String>[],
        snapshots = snapshots ?? <String, TrackSnapshot>{},
        coverPath = coverPath.trim();

  final String id;
  String name;
  final List<String> tracks;
  String coverPath;
  final Map<String, TrackSnapshot> snapshots;
  final int createdAtMs;
  int updatedAtMs;

  int get count => tracks.length;

  bool contains(String path) =>
      _call('contains', {'playlist': _raw(this), 'path': path})['contains'] ==
      true;

  Map<String, Object?> toJson() => {
        'id': id,
        'name': name,
        'createdAtMs': createdAtMs,
        'updatedAtMs': updatedAtMs,
        if (coverPath.isNotEmpty) 'cover': coverPath,
        'tracks': tracks,
        if (snapshots.isNotEmpty)
          'snapshots': {
            for (final e in snapshots.entries) e.key: e.value.toJson(),
          },
      };

  static LocalPlaylist? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final id = raw['id']?.toString() ?? '';
    if (id.isEmpty) return null;
    final list = <String>[];
    final t = raw['tracks'];
    if (t is List) {
      for (final e in t) {
        final s = e?.toString() ?? '';
        if (s.isNotEmpty) list.add(s);
      }
    }
    final snaps = <String, TrackSnapshot>{};
    final rawSnaps = raw['snapshots'];
    if (rawSnaps is Map) {
      rawSnaps.forEach((key, value) {
        final k = key.toString().toLowerCase();
        final s = TrackSnapshot.fromJson(value);
        if (k.isNotEmpty && s != null) snaps[k] = s;
      });
    }
    int intOf(Object? v) => v is num ? v.toInt() : 0;
    return LocalPlaylist(
      id: id,
      name: (raw['name']?.toString() ?? '').isEmpty
          ? '未命名歌单'
          : raw['name'].toString(),
      tracks: list,
      snapshots: snaps,
      coverPath: raw['cover']?.toString().trim() ?? '',
      createdAtMs: intOf(raw['createdAtMs']),
      updatedAtMs: intOf(raw['updatedAtMs']),
    );
  }
}

class LocalPlaylistFile {
  LocalPlaylistFile(this.dir);

  final String dir;

  File get file => File(_join(dir, 'playlists.json'));

  Future<List<LocalPlaylist>> load() async {
    try {
      if (!await file.exists()) return <LocalPlaylist>[];
      final raw = jsonDecode(await file.readAsString());
      if (raw is! Map) return <LocalPlaylist>[];
      final schema = (raw['schema'] as num?)?.toInt() ?? 0;
      if (schema != 1 && schema != 2 && schema != kPlaylistSchema) {
        return <LocalPlaylist>[];
      }
      final out = <LocalPlaylist>[];
      final list = raw['playlists'];
      if (list is List) {
        for (final e in list) {
          final p = LocalPlaylist.fromJson(e);
          if (p != null) out.add(p);
        }
      }
      return out;
    } catch (_) {
      return <LocalPlaylist>[];
    }
  }

  Future<void> save(List<LocalPlaylist> playlists) async {
    final d = Directory(dir);
    if (!await d.exists()) await d.create(recursive: true);
    final tmp = File(_join(dir, 'playlists.json.tmp'));
    await tmp.writeAsString(
      jsonEncode({
        'schema': kPlaylistSchema,
        'playlists': [for (final p in playlists) p.toJson()],
      }),
      flush: true,
    );
    if (await file.exists()) {
      try {
        await file.delete();
      } catch (_) {}
    }
    await tmp.rename(file.path);
  }
}

List<String> addTracksDetailed(
  LocalPlaylist p,
  Iterable<String> paths, {
  int nowMs = 0,
}) {
  final r = _call('addTracks', {
    'playlist': _raw(p),
    'paths': paths.toList(),
    'nowMs': nowMs,
  });
  _apply(p, r['playlist']);
  return [for (final e in r['added'] as List) e.toString()];
}

int addTracksTo(LocalPlaylist p, Iterable<String> paths, {int nowMs = 0}) =>
    addTracksDetailed(p, paths, nowMs: nowMs).length;

class RemovedTrack {
  const RemovedTrack({required this.index, required this.path, this.snapshot});
  final int index;
  final String path;
  final TrackSnapshot? snapshot;

  Map<String, dynamic> _toJson() =>
      {'index': index, 'path': path, 'snapshot': snapshot?.toJson()};
}

RemovedTrack? removeTrackAtDetailed(
  LocalPlaylist p,
  int index, {
  int nowMs = 0,
}) {
  final r = _call('removeTrackAt', {
    'playlist': _raw(p),
    'index': index,
    'nowMs': nowMs,
  });
  _apply(p, r['playlist']);
  final m = r['removed'];
  if (m is! Map) return null;
  return RemovedTrack(
    index: (m['index'] as num).toInt(),
    path: m['path'].toString(),
    snapshot: TrackSnapshot.fromJson(m['snapshot']),
  );
}

bool removeTrackAt(LocalPlaylist p, int index, {int nowMs = 0}) =>
    removeTrackAtDetailed(p, index, nowMs: nowMs) != null;

bool moveTrack(LocalPlaylist p, int from, int to, {int nowMs = 0}) {
  final r = _call('moveTrack', {
    'playlist': _raw(p),
    'from': from,
    'to': to,
    'nowMs': nowMs,
  });
  _apply(p, r['playlist']);
  return r['moved'] == true;
}

int removePaths(LocalPlaylist p, Iterable<String> paths, {int nowMs = 0}) =>
    removePathsDetailed(p, paths, nowMs: nowMs).length;

List<RemovedTrack> removePathsDetailed(
  LocalPlaylist p,
  Iterable<String> paths, {
  int nowMs = 0,
}) {
  final r = _call('removePaths', {
    'playlist': _raw(p),
    'paths': paths.toList(),
    'nowMs': nowMs,
  });
  _apply(p, r['playlist']);
  return [
    for (final m in (r['removed'] as List).cast<Map>())
      RemovedTrack(
        index: (m['index'] as num).toInt(),
        path: m['path'].toString(),
        snapshot: TrackSnapshot.fromJson(m['snapshot']),
      ),
  ];
}

List<String> restoreRemoved(
  LocalPlaylist p,
  List<RemovedTrack> removed, {
  int nowMs = 0,
}) {
  final r = _call('restoreRemoved', {
    'playlist': _raw(p),
    'removed': [for (final e in removed) e._toJson()],
    'nowMs': nowMs,
  });
  _apply(p, r['playlist']);
  return [for (final e in r['restored'] as List) e.toString()];
}

bool applyVisibleOrder(
  LocalPlaylist p,
  List<String> ordered, {
  Set<String>? resolvable,
  int nowMs = 0,
}) {
  final r = _call('applyVisibleOrder', {
    'playlist': _raw(p),
    'ordered': ordered,
    if (resolvable != null) 'resolvable': resolvable.toList(),
    'nowMs': nowMs,
  });
  _apply(p, r['playlist']);
  return r['applied'] == true;
}

bool restoreTracksOrder(
  LocalPlaylist p,
  List<String> previousOrder, {
  int nowMs = 0,
}) {
  final r = _call('restoreTracksOrder', {
    'playlist': _raw(p),
    'previousOrder': previousOrder,
    'nowMs': nowMs,
  });
  _apply(p, r['playlist']);
  return r['restored'] == true;
}

class DeletedPlaylist {
  const DeletedPlaylist({required this.index, required this.playlist});
  final int index;
  final LocalPlaylist playlist;
}

DeletedPlaylist? detachPlaylist(List<LocalPlaylist> items, String id) {
  final r = _call('detach', {
    'items': [for (final p in items) _raw(p)],
    'id': id,
  });
  final del = r['deleted'];
  if (del is! Map) return null;
  final idx = (del['index'] as num).toInt();
  final original = items.removeAt(idx);
  return DeletedPlaylist(index: idx, playlist: original);
}

bool attachPlaylist(List<LocalPlaylist> items, DeletedPlaylist deleted) {
  final r = _call('attach', {
    'items': [for (final p in items) _raw(p)],
    'deleted': {'index': deleted.index, 'playlist': _raw(deleted.playlist)},
  });
  if (r['attached'] != true) return false;
  final at = (r['at'] as num).toInt().clamp(0, items.length);
  items.insert(at, deleted.playlist);
  return true;
}

String cleanPlaylistName(String raw) =>
    _call('cleanName', {'raw': raw})['name'].toString();

class RenamedPlaylist {
  const RenamedPlaylist({
    required this.playlistId,
    required this.oldName,
    required this.newName,
  });
  final String playlistId;
  final String oldName;
  final String newName;
}

RenamedPlaylist? renamePlaylist(LocalPlaylist p, String name, {int nowMs = 0}) {
  final r = _call('rename', {
    'playlist': _raw(p),
    'name': name,
    'nowMs': nowMs,
  });
  _apply(p, r['playlist']);
  final m = r['rename'];
  if (m is! Map) return null;
  return RenamedPlaylist(
    playlistId: m['playlistId'].toString(),
    oldName: m['oldName'].toString(),
    newName: m['newName'].toString(),
  );
}

bool restorePlaylistName(LocalPlaylist p, RenamedPlaylist rename,
    {int nowMs = 0}) {
  final r = _call('restoreName', {
    'playlist': _raw(p),
    'rename': {
      'playlistId': rename.playlistId,
      'oldName': rename.oldName,
      'newName': rename.newName,
    },
    'nowMs': nowMs,
  });
  _apply(p, r['playlist']);
  return r['restored'] == true;
}

class CreatedPlaylist {
  const CreatedPlaylist({
    required this.playlistId,
    required this.name,
    required this.count,
    required this.updatedAtMs,
  });
  final String playlistId;
  final String name;
  final int count;
  final int updatedAtMs;
}

CreatedPlaylist createdPlaylistOf(LocalPlaylist p) {
  final m = _call('createdOf', {'playlist': _raw(p)})['created'] as Map;
  return CreatedPlaylist(
    playlistId: m['playlistId'].toString(),
    name: m['name'].toString(),
    count: (m['count'] as num).toInt(),
    updatedAtMs: (m['updatedAtMs'] as num).toInt(),
  );
}

enum CreateUndoOutcome { undone, changed, missing }

CreateUndoOutcome undoCreatedPlaylist(
    List<LocalPlaylist> items, CreatedPlaylist created) {
  final r = _call('undoCreated', {
    'items': [for (final p in items) _raw(p)],
    'created': {
      'playlistId': created.playlistId,
      'name': created.name,
      'count': created.count,
      'updatedAtMs': created.updatedAtMs,
    },
  });
  final outcome = CreateUndoOutcome.values
      .firstWhere((e) => e.name == r['outcome']?.toString());
  if (outcome == CreateUndoOutcome.undone) {
    final i = items.indexWhere((p) => p.id == created.playlistId);
    if (i >= 0) items.removeAt(i);
  }
  return outcome;
}

String? nextUndoneCreateId(CreateUndoOutcome outcome, String playlistId) =>
    _call('nextUndoneCreateId', {
      'outcome': outcome.name,
      'playlistId': playlistId,
    })['id'] as String?;

bool shouldLeaveMissingPlaylist(String? undoneCreateId, String playlistId) =>
    _call('shouldLeaveMissing', {
      'undoneCreateId': undoneCreateId,
      'playlistId': playlistId,
    })['leave'] == true;

List<String> unresolvedTracks(
  Iterable<String> tracks,
  bool Function(String path) resolves,
) {
  final list = tracks.toList();
  final r = _call('unresolvedTracks', {
    'tracks': list,
    'resolved': [for (final p in list) resolves(p)],
  });
  return [for (final e in r['unresolved'] as List) e.toString()];
}

String playlistFileName(String path) =>
    _call('fileName', {'path': path})['name'].toString();

String playlistParentDir(String path) =>
    _call('parentDir', {'path': path})['dir'].toString();

Map<String, String> matchRelinkTargets(
  List<String> missing,
  List<String> picked, {
  List<String> existing = const [],
}) {
  final r = _call('matchRelink', {
    'missing': missing,
    'picked': picked,
    'existing': existing,
  });
  final out = LinkedHashMap<String, String>();
  for (final pair in (r['pairs'] as List).cast<Map>()) {
    out[pair['old'].toString()] = pair['new'].toString();
  }
  return out;
}

bool replaceTrackPath(
  LocalPlaylist p,
  String oldPath,
  String newPath, {
  int nowMs = 0,
}) {
  final r = _call('replacePath', {
    'playlist': _raw(p),
    'oldPath': oldPath,
    'newPath': newPath,
    'nowMs': nowMs,
  });
  _apply(p, r['playlist']);
  return r['replaced'] == true;
}

void putSnapshot(LocalPlaylist p, String path, TrackSnapshot snapshot) {
  final r = _call('putSnapshot', {
    'playlist': _raw(p),
    'path': path,
    'snapshot': snapshot.toJson(),
  });
  _apply(p, r['playlist']);
}

TrackSnapshot? snapshotOf(LocalPlaylist p, String path) {
  final r = _call('snapshotOf', {'playlist': _raw(p), 'path': path});
  return TrackSnapshot.fromJson(r['snapshot']);
}

int? snapshotSizeDeltaPercent(TrackSnapshot? snapshot, int newSizeBytes) {
  final v = _call('sizeDelta', {
    'snapshot': snapshot?.toJson(),
    'newSizeBytes': newSizeBytes,
  })['percent'];
  return v is num ? v.toInt() : null;
}

int revertRelink(
  LocalPlaylist p,
  Map<String, String> appliedOldToNew, {
  int nowMs = 0,
}) =>
    revertRelinkDetailed(p, appliedOldToNew, nowMs: nowMs).length;

List<String> revertRelinkDetailed(
  LocalPlaylist p,
  Map<String, String> appliedOldToNew, {
  int nowMs = 0,
}) {
  final r = _call('revertRelink', {
    'playlist': _raw(p),
    'applied': [
      for (final e in appliedOldToNew.entries) {'old': e.key, 'new': e.value}
    ],
    'nowMs': nowMs,
  });
  _apply(p, r['playlist']);
  return [for (final e in r['restored'] as List) e.toString()];
}

int backfillSnapshots(LocalPlaylist p, TrackSnapshot? Function(String path) lookup) {
  final lookups = <String, dynamic>{};
  for (final raw in p.tracks) {
    lookups[raw] = lookup(raw)?.toJson();
  }
  final r = _call('backfillSnapshots', {
    'playlist': _raw(p),
    'lookups': lookups,
  });
  _apply(p, r['playlist']);
  return (r['added'] as num).toInt();
}

String newPlaylistId(int nowMs, int seq) =>
    _call('newId', {'nowMs': nowMs, 'seq': seq})['id'].toString();

const kPlaylistCoverDirName = 'playlist_covers';
const kPlaylistCoverMaxBytes = 20 * 1024 * 1024;
const kPlaylistCoverExtensions = <String>{'png', 'jpg', 'jpeg', 'webp'};

enum PlaylistCoverIssue {
  none,
  emptyPath,
  unsupportedFormat,
  missingSource,
  emptyFile,
  tooLarge,
  copyFailed,
  playlistMissing,
}

String playlistCoverIssueMessage(PlaylistCoverIssue issue) =>
    _call('coverIssueMessage', {'issue': issue.name})['message'].toString();

String resolvePlaylistCover(String customCover, String firstTrackCover) =>
    _call('resolveCover', {
      'customCover': customCover,
      'firstTrackCover': firstTrackCover,
    })['cover'].toString();

bool setPlaylistCover(LocalPlaylist p, String path, {int nowMs = 0}) {
  final r = _call('setCover', {
    'playlist': _raw(p),
    'path': path,
    'nowMs': nowMs,
  });
  _apply(p, r['playlist']);
  return r['changed'] == true;
}

PlaylistCoverIssue validatePlaylistCoverSource(
  String sourcePath, {
  required bool exists,
  required int sizeBytes,
}) {
  final name = _call('validateCover', {
    'sourcePath': sourcePath,
    'exists': exists,
    'sizeBytes': sizeBytes,
  })['issue'].toString();
  return PlaylistCoverIssue.values.firstWhere((e) => e.name == name);
}

String playlistCoverFileBase(String playlistId) =>
    _call('coverFileBase', {'playlistId': playlistId})['base'].toString();

String playlistCoverDirPath(String dataDir) =>
    _call('coverDirPath', {'dataDir': dataDir})['dir'].toString();

String playlistCoverTargetPath({
  required String dataDir,
  required String playlistId,
  required int stampMicros,
}) =>
    _call('coverTargetPath', {
      'dataDir': dataDir,
      'playlistId': playlistId,
      'stampMicros': stampMicros,
    })['path'].toString();

class PlaylistCoverInstallResult {
  const PlaylistCoverInstallResult({required this.issue, required this.path});
  final PlaylistCoverIssue issue;
  final String path;
  bool get ok => issue == PlaylistCoverIssue.none && path.isNotEmpty;
}

Future<PlaylistCoverInstallResult> installPlaylistCover({
  required String playlistId,
  required String sourcePath,
  required String dataDir,
  int? stampMicros,
}) async {
  final src = sourcePath.trim();
  var exists = false;
  var size = 0;
  if (src.isNotEmpty) {
    try {
      final f = File(src);
      exists = await f.exists();
      if (exists) size = await f.length();
    } catch (_) {}
  }
  final issue = validatePlaylistCoverSource(src, exists: exists, sizeBytes: size);
  if (issue != PlaylistCoverIssue.none) {
    return PlaylistCoverInstallResult(issue: issue, path: '');
  }
  final stamp = stampMicros ?? DateTime.now().microsecondsSinceEpoch;
  final dir = Directory(playlistCoverDirPath(dataDir));
  final targetPath = playlistCoverTargetPath(
    dataDir: dataDir,
    playlistId: playlistId,
    stampMicros: stamp,
  );
  final tmp = File('$targetPath.tmp');
  final target = File(targetPath);
  try {
    if (!await dir.exists()) await dir.create(recursive: true);
    final bytes = await File(src).readAsBytes();
    await tmp.writeAsBytes(bytes, flush: true);
    if (await target.exists()) await target.delete();
    await tmp.rename(target.path);
    return PlaylistCoverInstallResult(issue: PlaylistCoverIssue.none, path: target.path);
  } catch (_) {
    try {
      if (await tmp.exists()) await tmp.delete();
    } catch (_) {}
    return PlaylistCoverInstallResult(issue: PlaylistCoverIssue.copyFailed, path: '');
  }
}

Future<bool> removePlaylistCoverFile(String path, {required String dataDir}) async {
  final p = path.trim();
  if (p.isEmpty) return false;
  final dir = playlistCoverDirPath(dataDir);
  final parent = File(p).parent.path;
  if (parent.toLowerCase() != dir.toLowerCase()) return false;
  try {
    final f = File(p);
    if (!await f.exists()) return false;
    await f.delete();
    return true;
  } catch (_) {
    return false;
  }
}

Future<List<String>> pruneOrphanPlaylistCovers({
  required String dataDir,
  required Iterable<String> referencedPaths,
}) async {
  final dir = Directory(playlistCoverDirPath(dataDir));
  if (!await dir.exists()) return const <String>[];
  final keep = <String>{};
  for (final raw in referencedPaths) {
    final p = raw.trim();
    if (p.isEmpty) continue;
    if (File(p).parent.path.toLowerCase() == dir.path.toLowerCase()) {
      keep.add(_baseName(p).toLowerCase());
    }
  }
  final deleted = <String>[];
  try {
    await for (final e in dir.list()) {
      if (e is! File) continue;
      final name = _baseName(e.path);
      final lower = name.toLowerCase();
      final isTmp = lower.endsWith('.tmp');
      final isImg = lower.endsWith('.img');
      if (!isTmp && !(isImg && !keep.contains(lower))) continue;
      try {
        await e.delete();
        deleted.add(name);
      } catch (_) {}
    }
  } catch (_) {}
  deleted.sort();
  return deleted;
}

String _baseName(String path) {
  final i = path.lastIndexOf(RegExp(r'[\\/]'));
  return i < 0 ? path : path.substring(i + 1);
}

String _join(String a, String b) {
  final sep = Platform.pathSeparator;
  if (a.endsWith(sep) || a.endsWith('/')) return '$a$b';
  return '$a$sep$b';
}
