/// 「本周回顾」聚合适配层：分组、排序、时间窗过滤与合计由 Rust `storage` 唯一实现。
library;

import '../services/business_core.dart';

class ListenEntry {
  const ListenEntry({
    required this.path,
    required this.artist,
    required this.album,
    required this.listenedMs,
    required this.plays,
    required this.lastMs,
  });

  final String path;
  final String artist;
  final String album;
  final int listenedMs;
  final int plays;
  final int lastMs;

  Map<String, dynamic> _toJson() => {
        'path': path,
        'artist': artist,
        'album': album,
        'listenedMs': listenedMs,
        'plays': plays,
        'lastMs': lastMs,
      };
}

class ListenGroup {
  const ListenGroup({
    required this.name,
    required this.listenedMs,
    required this.plays,
    required this.trackCount,
  });

  final String name;
  final int listenedMs;
  final int plays;
  final int trackCount;

  bool get isEmpty => listenedMs <= 0 && plays <= 0;
}

Map<String, dynamic> _listenCall(String action, Map<String, dynamic> p) {
  final env = BusinessCore.instance.command('storage', action, p);
  if (env['ok'] != true) {
    throw StateError('storage.$action 失败：${env['error']}');
  }
  return Map<String, dynamic>.from(env['result'] as Map);
}

List<Map<String, dynamic>> _entriesJson(Iterable<ListenEntry> entries) =>
    [for (final e in entries) e._toJson()];

List<ListenGroup> topGroups(
  Iterable<ListenEntry> entries, {
  required String Function(ListenEntry e) field,
  int limit = 3,
  int minListenedMs = 0,
}) {
  // 兼容旧泛型回调：仅按字段名调用 Rust，未知字段返回空。
  final probe = entries.isEmpty ? null : entries.first;
  final fieldName = probe == null
      ? 'artist'
      : (field(probe) == probe.artist ? 'artist' : 'album');
  final r = _listenCall('listenTop', {
    'entries': _entriesJson(entries),
    'field': fieldName,
    'limit': limit,
    'minListenedMs': minListenedMs,
  });
  return [
    for (final g in (r['groups'] as List))
      ListenGroup(
        name: (g as Map)['name'] as String,
        listenedMs: (g['listenedMs'] as num).toInt(),
        plays: (g['plays'] as num).toInt(),
        trackCount: (g['trackCount'] as num).toInt(),
      ),
  ];
}

List<ListenGroup> topArtists(
  Iterable<ListenEntry> entries, {
  int limit = 3,
  int minListenedMs = 0,
}) {
  final r = _listenCall('listenTop', {
    'entries': _entriesJson(entries),
    'field': 'artist',
    'limit': limit,
    'minListenedMs': minListenedMs,
  });
  return [
    for (final g in (r['groups'] as List))
      ListenGroup(
        name: (g as Map)['name'] as String,
        listenedMs: (g['listenedMs'] as num).toInt(),
        plays: (g['plays'] as num).toInt(),
        trackCount: (g['trackCount'] as num).toInt(),
      ),
  ];
}

List<ListenGroup> topAlbums(
  Iterable<ListenEntry> entries, {
  int limit = 3,
  int minListenedMs = 0,
}) {
  final r = _listenCall('listenTop', {
    'entries': _entriesJson(entries),
    'field': 'album',
    'limit': limit,
    'minListenedMs': minListenedMs,
  });
  return [
    for (final g in (r['groups'] as List))
      ListenGroup(
        name: (g as Map)['name'] as String,
        listenedMs: (g['listenedMs'] as num).toInt(),
        plays: (g['plays'] as num).toInt(),
        trackCount: (g['trackCount'] as num).toInt(),
      ),
  ];
}

List<ListenEntry> entriesWithin(
  Iterable<ListenEntry> entries, {
  int days = 7,
  int nowMs = 0,
}) {
  final list = entries.toList();
  final now = nowMs > 0 ? nowMs : DateTime.now().millisecondsSinceEpoch;
  final idx = (_listenCall('listenEntriesWithin', {
    'entries': _entriesJson(list),
    'days': days,
    'nowMs': now,
  })['indices'] as List)
      .cast<int>();
  return [for (final i in idx) list[i]];
}

int sumListened(Iterable<ListenEntry> entries) =>
    (_listenCall('listenSum', {'entries': _entriesJson(entries)})['listenedMs']
            as num)
        .toInt();
