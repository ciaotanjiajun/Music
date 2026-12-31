/// 本地歌曲在线匹配歌词与封面服务。
///
/// 只负责候选检索与「获取 lyric.get / 下载封面」并把结果交给宿主回调保存；
/// 是否覆盖已有绑定由界面在调用前向用户确认。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data' show BytesBuilder;

import '../framework/source/music_source.dart';
import '../models/models.dart';
import '../services/cross_source_service.dart';
import 'local_lyrics.dart';
import 'local_track.dart';

class LocalMatchApplyResult {
  const LocalMatchApplyResult({
    required this.lyricSaved,
    this.lyricPath = '',
    this.lyricError = '',
    required this.coverSaved,
    this.coverPath = '',
    this.coverError = '',
  });

  final bool lyricSaved;
  final String lyricPath;
  final String lyricError;
  final bool coverSaved;
  final String coverPath;
  final String coverError;

  bool get anySaved => lyricSaved || coverSaved;

  String get summary {
    if (!anySaved) {
      final parts = <String>[
        if (lyricError.isNotEmpty) lyricError,
        if (coverError.isNotEmpty) coverError,
      ];
      return parts.isEmpty ? '没有应用任何匹配结果' : parts.join(' | ');
    }
    final parts = <String>[
      if (lyricSaved) '歌词已绑定',
      if (coverSaved) '封面已更新',
      if (!lyricSaved && lyricError.isNotEmpty) lyricError,
      if (!coverSaved && coverError.isNotEmpty) coverError,
    ];
    return parts.join(' | ');
  }
}

class LocalMatchService {
  const LocalMatchService({
    this.searchService = const CrossSourceSearchService(),
    this.timeout = const Duration(seconds: 8),
  });

  final CrossSourceSearchService searchService;
  final Duration timeout;

  /// 用本地曲目标题和歌手搜索候选，并复用跨音源匹配评分过滤。
  Future<List<CrossSourceCandidate>> search(
    MusicSource source,
    LocalTrack track,
  ) async {
    final original = _localAsSong(track);
    final keyword = [
      track.title.trim(),
      ...track.artists.map((a) => a.trim()).where((a) => a.isNotEmpty),
    ].where((s) => s.isNotEmpty).join(' ');
    final page = await source.searchTracks(keyword, limit: 20).timeout(timeout);
    return searchService.rankCandidates(
      original: original,
      source: source,
      items: page.items,
    );
  }

  Song _localAsSong(LocalTrack track) => Song(
        id: track.numericId,
        name: track.title,
        artists: track.artists,
        album: track.album,
        coverUrl: '',
        durationMs: track.durationMs,
        filePath: track.path,
      );

  /// 批量匹配复用：查询所有已启用在线音源并按统一匹配阈值/评分排序。
  Future<CrossSourceSearchResult> searchAll(
    LocalTrack track,
    List<MusicSource> sources,
  ) {
    return searchService.search(
      original: _localAsSong(track),
      sources: sources,
    );
  }

  /// 应用某个候选：歌词走 `lyric.get`，封面从候选 coverUrl 下载；两项相互独立，
  /// 任一项失败都不影响另一项，也不修改原音频文件。
  Future<LocalMatchApplyResult> apply({
    required LocalTrack track,
    required MusicSource source,
    required Song candidate,
    required Future<String> Function(String lrc) saveLyric,
    required Future<String> Function(List<int> bytes, String mimeOrUrl)
        saveCover,
    Future<List<int>?> Function(String url)? fetchCoverBytes,
    bool applyLyric = true,
    bool applyCover = true,
    bool Function()? isCancelled,
  }) async {
    var lyricSaved = false;
    var lyricPath = '';
    var lyricError = '';
    if (applyLyric && !(isCancelled?.call() ?? false)) {
      try {
        final lyric = await source.lyric(candidate.id).timeout(timeout);
        if (isCancelled?.call() ?? false) {
          lyricError = '';
        } else {
          final text =
              lyric.lrc.trim().isNotEmpty ? lyric.lrc.trim() : lyric.yrc.trim();
          if (text.isNotEmpty) {
            lyricPath = await saveLyric(text);
            lyricSaved = lyricPath.trim().isNotEmpty;
            if (!lyricSaved) lyricError = '保存匹配歌词失败，已保留原歌词';
          } else {
            lyricError = lyric.message.trim().isNotEmpty
                ? lyric.message.trim()
                : '该候选没有可用歌词，已保留原歌词';
          }
        }
      } catch (_) {
        lyricError = '获取匹配歌词失败，已保留原歌词';
      }
    }

    var coverSaved = false;
    var coverPath = '';
    var coverError = '';
    final coverUrl = candidate.coverUrl.trim();
    if (!applyCover || (isCancelled?.call() ?? false)) {
      // 只补缺失项时跳过对应组件；取消后也不再发起新请求。
    } else if (coverUrl.isEmpty) {
      coverError = '候选没有封面，已保留原封面';
    } else {
      try {
        final bytes =
            await (fetchCoverBytes?.call(coverUrl) ?? _downloadBytes(coverUrl))
                .timeout(timeout + const Duration(seconds: 2));
        if (isCancelled?.call() ?? false) {
          coverError = '';
        } else if (bytes != null && bytes.isNotEmpty) {
          coverPath = await saveCover(bytes, coverUrl);
          coverSaved = coverPath.trim().isNotEmpty;
          if (!coverSaved) coverError = '保存匹配封面失败，已回退原封面';
        } else {
          coverError = '封面下载失败，已回退原封面';
        }
      } catch (_) {
        coverError = '封面下载失败，已回退原封面';
      }
    }
    return LocalMatchApplyResult(
      lyricSaved: lyricSaved,
      lyricPath: lyricPath,
      lyricError: lyricError,
      coverSaved: coverSaved,
      coverPath: coverPath,
      coverError: coverError,
    );
  }

  /// 把歌词文本写入应用数据目录（不写原音频所在目录），返回文件路径。
  static Future<String> saveLyricFile(
    String audioPath,
    String text, {
    required String lyricsDir,
  }) async {
    final dir = Directory(lyricsDir);
    await dir.create(recursive: true);
    final name =
        '${_fnv(audioPath.trim().toLowerCase()).toRadixString(16)}.lrc';
    final file = File('${dir.path}${Platform.pathSeparator}$name');
    await file.writeAsBytes(utf8.encode(text), flush: true);
    return file.path;
  }

  /// 验证歌词绑定持久化后仍能读回同一文本（测试与自检用）。
  static Future<String> loadBoundLyric(
    String audioPath,
    String lyricPath,
  ) async {
    LocalLyrics.clear();
    return LocalLyrics.load(audioPath, customPath: lyricPath);
  }

  Future<List<int>?> _downloadBytes(String url) async {
    final uri = Uri.tryParse(url.trim());
    if (uri == null || !(uri.scheme == 'http' || uri.scheme == 'https')) {
      return null;
    }
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 8);
    try {
      final req = await client.getUrl(uri);
      req.headers.set(HttpHeaders.userAgentHeader,
          'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36');
      final res = await req.close();
      if (res.statusCode < 200 || res.statusCode >= 300) return null;
      final builder = BytesBuilder(copy: false);
      await for (final chunk in res) {
        builder.add(chunk);
        if (builder.length > 8 * 1024 * 1024) return null;
      }
      return builder.takeBytes();
    } catch (_) {
      return null;
    } finally {
      client.close(force: true);
    }
  }
}

int _fnv(String s) {
  var hash = 0x811C9DC5;
  for (final unit in s.codeUnits) {
    hash ^= unit;
    hash = (hash * 0x01000193) & 0xFFFFFFFF;
  }
  return hash & 0x7FFFFFFF;
}
