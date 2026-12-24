import '../../models/models.dart';
import 'music_source.dart';

/// 歌曲级请求的统一来源路由。
///
/// 规则：
/// - `Song.sourceId` 有值且能解析到插件时，一律发给该插件；
/// - `sourceId` 为空或解析不到插件时回退当前 active 源，并记录日志；
/// - 日志只包含 songId / sourceId / active 插件 id，绝不记录 Cookie 或请求头。
///
/// 这是纯 Dart 类：不依赖 Flutter 与 PluginHost，便于单元测试和 `dart run`
/// 工具直接复用。
class SongSourceRouter {
  SongSourceRouter({
    required this.active,
    this.lookup,
    this.logger,
  });

  /// 当前 active 音源，只作为缺省与找不到来源时的兜底。
  final MusicSource active;

  /// 按插件 id 解析已就绪插件；返回 null 表示未找到。
  final MusicSource? Function(String sourceId)? lookup;

  /// 诊断日志回调，由宿主注入；不传时静默。
  final void Function(String message)? logger;

  /// 按 [Song.sourceId] 路由一首歌的请求。
  ///
  /// [preferred] 只在 `sourceId` 为空时作为更具体的默认源；一旦 `sourceId`
  /// 非空，仍以 `sourceId` 解析结果为准，解析不到回退 [active]。
  MusicSource resolve(
    Song song, {
    MusicSource? preferred,
    String action = '歌曲请求',
  }) =>
      resolveSourceId(
        songId: song.id,
        sourceId: song.sourceId,
        preferred: preferred,
        action: action,
      );

  /// 按歌曲 id 与 `sourceId` 路由（评论等只拿到 songId 的入口使用）。
  MusicSource resolveSourceId({
    required int songId,
    required String sourceId,
    MusicSource? preferred,
    String action = '歌曲请求',
  }) {
    final id = sourceId.trim();
    if (id.isEmpty) {
      final fallback = preferred ?? active;
      logger?.call(
        '$action sourceId 为空，回退当前音源 songId=$songId '
        'active=${_idOf(fallback)} routed=${_idOf(fallback)}',
      );
      return fallback;
    }
    final hit = lookup?.call(id);
    if (hit != null) return hit;
    final fallback = active;
    logger?.call(
      '$action 未找到来源插件，回退当前音源 songId=$songId '
      'sourceId=$id active=${_idOf(fallback)}',
    );
    return fallback;
  }

  static String _idOf(MusicSource source) {
    try {
      return source.id;
    } catch (_) {
      return '';
    }
  }
}