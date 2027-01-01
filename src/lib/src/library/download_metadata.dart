/// 下载歌曲的旁挂元数据：同名封面、原文歌词 / 译文 / 罗马音与 `.music.json`。
///
/// 音频下载成功后调用；任何一项失败都不影响音频本身，下次重新扫描/补下时
/// 仍可按「缺哪补哪」恢复。文件命名与 [LibraryService] 的旁挂识别规则一致：
/// `<stem>.jpg|jpeg|png|webp`、`<stem>.lrc`、`<stem>.t.lrc`、`<stem>.r.lrc`、
/// `<stem>.music.json`（其中 stem 为音频完整路径去掉扩展名）。
library;

import 'dart:async';

import '../framework/source/music_source.dart';
import '../models/models.dart';
import '../services/business_core.dart';
import '../services/network_router.dart';
import '../services/rust_http.dart';

class DownloadMetadataOutcome {
  const DownloadMetadataOutcome({
    this.coverSaved = false,
    this.lyricSaved = false,
    this.translationSaved = false,
    this.romajiSaved = false,
    this.metaSaved = false,
  });

  final bool coverSaved;
  final bool lyricSaved;
  final bool translationSaved;
  final bool romajiSaved;
  final bool metaSaved;

  bool get anySaved =>
      coverSaved || lyricSaved || translationSaved || romajiSaved || metaSaved;
}

class DownloadMetadataWriter {
  const DownloadMetadataWriter({
    this.timeout = const Duration(seconds: 15),
  });

  final Duration timeout;

  static const _userAgent =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/122.0.0.0 Safari/537.36';

  static const _maxCoverBytes = 16 * 1024 * 1024;

  /// 给 [audioPath] 旁挂写入元数据；并发抓封面与歌词，各自吞掉错误。
  Future<DownloadMetadataOutcome> write({
    required String audioPath,
    required Song song,
    required MusicSource api,
  }) async {
    final stem = _stemOf(audioPath);
    if (stem == null) return const DownloadMetadataOutcome();

    var metaSaved = false;
    var coverSaved = false;
    var lyricSaved = false;
    var translationSaved = false;
    var romajiSaved = false;

    Future<void> metaTask() async {
      try {
        if (_nonEmpty('$stem.music.json')) return;
        final payload = _callMeta('metaPayload', {
          'title': song.name,
          'artists': song.artists,
          'album': song.album,
          'sourceId': song.sourceId.trim(),
        })['json'] as String;
        metaSaved = _writeStringAtomic('$stem.music.json', payload);
      } catch (_) {}
    }

    Future<void> coverTask() async {
      try {
        if (_existingCover(stem) != null) return;
        var url = song.coverUrl.trim();
        if (!_isHttp(url)) {
          try {
            final detail = await api.songsDetail([song.id]).timeout(timeout);
            if (detail.isNotEmpty) url = detail.first.coverUrl.trim();
          } catch (_) {}
        }
        if (!_isHttp(url)) return;
        coverSaved = await _fetchCover(url, song.sourceId, stem);
      } catch (_) {}
    }

    Future<void> lyricTask() async {
      try {
        if (_nonEmpty('$stem.lrc')) return;
        final m = await api.lyric(song.id, withRomaji: true).timeout(timeout);
        if (m.lrc.trim().isEmpty) return;
        lyricSaved = _writeStringAtomic('$stem.lrc', m.lrc);
        if (m.translated.trim().isNotEmpty) {
          translationSaved = _writeStringAtomic('$stem.t.lrc', m.translated);
        }
        if (m.romaji.trim().isNotEmpty) {
          romajiSaved = _writeStringAtomic('$stem.r.lrc', m.romaji);
        }
      } catch (_) {}
    }

    await Future.wait([metaTask(), coverTask(), lyricTask()]);
    return DownloadMetadataOutcome(
      coverSaved: coverSaved,
      lyricSaved: lyricSaved,
      translationSaved: translationSaved,
      romajiSaved: romajiSaved,
      metaSaved: metaSaved,
    );
  }

  static Map<String, dynamic> _callMeta(
      String action, Map<String, dynamic> payload) {
    final env = BusinessCore.instance.command('storage', action, payload);
    if (env['ok'] != true) {
      throw StateError('storage.$action 失败：${env['error']}');
    }
    return Map<String, dynamic>.from(env['result'] as Map);
  }

  static bool _isHttp(String url) =>
      _callMeta('metaIsHttp', {'url': url})['ok'] == true;

  static String? _stemOf(String path) =>
      _callMeta('metaStem', {'path': path})['stem'] as String?;

  static String? _existingCover(String stem) {
    final path = _callMeta('metaExistingCover', {'stem': stem})['path'];
    return path is String ? path : null;
  }

  static bool _nonEmpty(String path) =>
      _callMeta('metaNonEmpty', {'path': path})['nonEmpty'] == true;

  static bool _writeStringAtomic(String path, String text) =>
      _callMeta('metaWriteAtomic', {'path': path, 'text': text})['ok'] == true;

  Future<bool> _fetchCover(String url, String sourceId, String stem) async {
    final uri = Uri.tryParse(url);
    if (uri == null) return false;
    final purpose = NetworkRouter.instance.purposeForSource(sourceId, url: uri);
    await NetworkRouter.instance.ensureDetected();
    final decision =
        NetworkRouter.instance.resolveRoute(purpose, sourceId: sourceId);
    var proxy = '';
    if (decision.usesProxy && !NetworkRouter.isDirectUri(uri)) {
      proxy = rustProxyUrlFromFindProxy(decision.findProxy, uri);
    }
    final id = await rustHttpSubmitImageFetch({
      'url': url,
      'pathPrefix': stem,
      'headers': {
        'User-Agent': _userAgent,
        'Referer': 'https://music.163.com/',
      },
      'maxBytes': _maxCoverBytes,
      if (proxy.isNotEmpty) 'proxy': proxy,
      'connectMs': timeout.inMilliseconds,
      'responseMs': timeout.inMilliseconds,
      'readMs': timeout.inMilliseconds,
      'timeoutMs': timeout.inMilliseconds,
    });
    try {
      final result = await rustHttpWaitJob(id);
      return result['ok'] == true && _existingCover(stem) != null;
    } catch (_) {
      return false;
    }
  }
}
