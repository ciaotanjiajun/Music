import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:provider/provider.dart';

import '../framework/source/music_source.dart';
import '../framework/source/song_source_router.dart';
import '../models/models.dart';

/// 读取可选的统一歌曲来源路由。
SongSourceRouter? maybeSongSourceRouter(BuildContext context) {
  try {
    return Provider.of<SongSourceRouter>(context, listen: false);
  } catch (_) {
    return null;
  }
}

MusicSource? _maybeActiveSource(BuildContext context) {
  try {
    return Provider.of<MusicSource>(context, listen: false);
  } catch (_) {
    return null;
  }
}

String _idOfSource(MusicSource source) {
  try {
    return source.id;
  } catch (_) {
    return '';
  }
}

void _logFallback(String action, int songId, String sourceId, String routed) {
  debugPrint(
    '[song-route] $action 未找到来源插件，回退当前音源 '
    'songId=$songId sourceId=$sourceId active=$routed',
  );
}

/// 按 [Song.sourceId] 解析歌曲所属在线源；没有可用源时返回 null。
///
/// 找不到对应插件时回退 active（或 [preferred]）并记录日志；不记录 Cookie。
MusicSource? resolveSongSourceOrNull(
  BuildContext context,
  Song song, {
  MusicSource? preferred,
  String action = '歌曲请求',
}) =>
    resolveSongSourceIdOrNull(
      context,
      song.id,
      song.sourceId,
      preferred: preferred,
      action: action,
    );

/// 同 [resolveSongSourceOrNull]，但找不到任何在线源时抛出 Provider 异常。
MusicSource resolveSongSource(
  BuildContext context,
  Song song, {
  MusicSource? preferred,
  String action = '歌曲请求',
}) {
  final resolved = resolveSongSourceOrNull(
    context,
    song,
    preferred: preferred,
    action: action,
  );
  if (resolved != null) return resolved;
  // 沿用原有行为：没有可用源时让 Provider 抛出统一异常。
  return Provider.of<MusicSource>(context, listen: false);
}

/// 按歌曲 id + sourceId 解析在线源（评论等只传 id 的入口使用）。
MusicSource? resolveSongSourceIdOrNull(
  BuildContext context,
  int songId,
  String sourceId, {
  MusicSource? preferred,
  String action = '歌曲请求',
}) {
  final router = maybeSongSourceRouter(context);
  if (router != null) {
    return router.resolveSourceId(
      songId: songId,
      sourceId: sourceId,
      preferred: preferred,
      action: action,
    );
  }
  final active = _maybeActiveSource(context);
  final id = sourceId.trim();
  if (id.isEmpty) return preferred ?? active;
  if (preferred != null && _idOfSource(preferred) == id) return preferred;
  if (active != null) {
    final activeId = _idOfSource(active);
    if (activeId != id) {
      _logFallback(action, songId, id, activeId);
    }
    return active;
  }
  if (preferred != null) {
    final preferredId = _idOfSource(preferred);
    if (preferredId != id) {
      _logFallback(action, songId, id, preferredId);
    }
    return preferred;
  }
  return null;
}

MusicSource resolveSongSourceId(
  BuildContext context,
  int songId,
  String sourceId, {
  MusicSource? preferred,
  String action = '歌曲请求',
}) {
  final resolved = resolveSongSourceIdOrNull(
    context,
    songId,
    sourceId,
    preferred: preferred,
    action: action,
  );
  if (resolved != null) return resolved;
  return Provider.of<MusicSource>(context, listen: false);
}