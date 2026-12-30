import '../framework/plugin/plugin_host.dart';
import '../framework/plugin/plugin_manifest.dart';
import '../framework/source/music_source.dart';
import '../models/models.dart';

/// 从插件条目中筛选可参与跨音源换源的音源：
/// 仅已启用、运行正常、支持 `search.tracks`，排除原歌曲 `sourceId`，并按 id 去重。
///
/// 手动「在其他音源查找」与播放失败后的自动换源共用这一份口径，避免两处筛选
/// 逻辑漂移。测试可传入自定义条目，不依赖真实插件宿主。
List<MusicSource> crossSourceSourcesFromEntries(
  Song song,
  Iterable<PluginEntry> entries,
) {
  final excluded = song.sourceId.trim();
  final out = <MusicSource>[];
  final seen = <String>{};
  for (final entry in entries) {
    if (!entry.enabled || entry.state != PluginState.ready) continue;
    final source = entry.source;
    if (source == null || !source.supports('search.tracks')) continue;
    if (source.id == excluded) continue;
    if (!seen.add(source.id)) continue;
    out.add(source);
  }
  return out;
}

/// 当前插件宿主中可用于跨音源换源的音源。
List<MusicSource> crossSourceSourcesForSong(Song song) =>
    crossSourceSourcesFromEntries(song, PluginHost.instance.entries);
