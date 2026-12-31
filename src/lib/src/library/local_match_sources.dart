/// 本地匹配与自动换源共用的在线音源筛选：只返回已启用、运行正常且支持
/// 曲目搜索的音源，去重并保持 PluginHost 中的顺序。
library;

import '../framework/plugin/plugin_host.dart';
import '../framework/plugin/plugin_manifest.dart';
import '../framework/source/music_source.dart';

List<MusicSource> enabledOnlineSearchSources() {
  final out = <MusicSource>[];
  final seen = <String>{};
  for (final e in PluginHost.instance.entries) {
    if (!e.enabled || e.state != PluginState.ready) continue;
    final s = e.source;
    if (s == null || !s.supports('search.tracks')) continue;
    if (seen.add(s.id)) out.add(s);
  }
  return out;
}
