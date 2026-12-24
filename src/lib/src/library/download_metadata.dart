/// 下载歌曲的旁挂元数据：同名封面、原文歌词 / 译文 / 罗马音与 `.music.json`。
///
/// 音频下载成功后调用；任何一项失败都不影响音频本身，下次重新扫描/补下时
/// 仍可按「缺哪补哪」恢复。文件命名与 [LibraryService] 的旁挂识别规则一致：
/// `<stem>.jpg|jpeg|png|webp`、`<stem>.lrc`、`<stem>.t.lrc`、`<stem>.r.lrc`、
/// `<stem>.music.json`（其中 stem 为音频完整路径去掉扩展名）。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../framework/source/music_source.dart';
import '../models/models.dart';
import '../services/network_router.dart';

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
        final metaFile = File('$stem.music.json');
        if (await _nonEmpty(metaFile)) return;
        final payload = jsonEncode({
          'title': song.name,
          'artists': song.artists,
          'album': song.album,
          'albumArtist': song.artists.isEmpty ? '' : song.artists.first,
          if (song.sourceId.trim().isNotEmpty) 'sourceId': song.sourceId.trim(),
        });
        metaSaved = await _writeStringAtomic(metaFile.path, payload);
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
        final fetched = await _fetchCover(url, song.sourceId);
        if (fetched == null) return;
        coverSaved =
            await _writeBytesAtomic('$stem${fetched.ext}', fetched.bytes);
      } catch (_) {}
    }

    Future<void> lyricTask() async {
      try {
        final lrcFile = File('$stem.lrc');
        if (await _nonEmpty(lrcFile)) return;
        final m = await api.lyric(song.id, withRomaji: true).timeout(timeout);
        if (m.lrc.trim().isEmpty) return;
        lyricSaved = await _writeStringAtomic(lrcFile.path, m.lrc);
        if (m.translated.trim().isNotEmpty) {
          translationSaved =
              await _writeStringAtomic('$stem.t.lrc', m.translated);
        }
        if (m.romaji.trim().isNotEmpty) {
          romajiSaved = await _writeStringAtomic('$stem.r.lrc', m.romaji);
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

  static bool _isHttp(String url) =>
      url.startsWith('http://') || url.startsWith('https://');

  static String? _stemOf(String path) {
    final name = path.split(RegExp(r'[\\/]')).last;
    final dot = name.lastIndexOf('.');
    if (dot <= 0) return null;
    return path.substring(0, path.length - (name.length - dot));
  }

  static String? _existingCover(String stem) {
    for (final ext in const ['.jpg', '.jpeg', '.png', '.webp']) {
      final p = '$stem$ext';
      try {
        final f = File(p);
        if (f.existsSync() && f.lengthSync() > 0) return p;
      } catch (_) {}
    }
    return null;
  }

  static Future<bool> _nonEmpty(File f) async {
    try {
      return await f.exists() && await f.length() > 0;
    } catch (_) {
      return false;
    }
  }

  static Future<bool> _writeStringAtomic(String path, String text) =>
      _writeBytesAtomic(path, utf8.encode(text));

  static Future<bool> _writeBytesAtomic(String path, List<int> bytes) async {
    if (bytes.isEmpty) return false;
    final tmp = File('$path.part');
    try {
      await tmp.writeAsBytes(bytes, flush: true);
      final target = File(path);
      if (await target.exists()) await target.delete();
      await tmp.rename(path);
      return true;
    } catch (_) {
      try {
        if (await tmp.exists()) await tmp.delete();
      } catch (_) {}
      return false;
    }
  }

  Future<_FetchedCover?> _fetchCover(String url, String sourceId) async {
    final uri = Uri.tryParse(url);
    if (uri == null) return null;
    final client = NetworkRouter.instance.createHttpClient(
      NetworkRouter.instance.purposeForSource(sourceId, url: uri),
      sourceId: sourceId,
    )..connectionTimeout = timeout;
    try {
      final req = await client.getUrl(uri).timeout(timeout);
      req.headers.set(HttpHeaders.userAgentHeader, _userAgent);
      req.headers.set(HttpHeaders.refererHeader, 'https://music.163.com/');
      final resp = await req.close().timeout(timeout);
      if (resp.statusCode != 200) {
        await resp.drain<void>().catchError((_) {});
        return null;
      }
      final mime = (resp.headers.contentType?.mimeType ?? '').toLowerCase();
      if (mime.contains('html') || mime.startsWith('text/')) {
        await resp.drain<void>().catchError((_) {});
        return null;
      }
      final builder = BytesBuilder(copy: false);
      await for (final chunk in resp.timeout(timeout)) {
        builder.add(chunk);
        if (builder.length > _maxCoverBytes) return null;
      }
      final bytes = builder.takeBytes();
      if (bytes.length < 32) return null;
      final ext = _sniffImageExt(bytes);
      if (ext == null) return null;
      return _FetchedCover(bytes, ext);
    } catch (_) {
      return null;
    } finally {
      client.close(force: true);
    }
  }

  static String? _sniffImageExt(Uint8List b) {
    if (b.length >= 8 &&
        b[0] == 0x89 &&
        b[1] == 0x50 &&
        b[2] == 0x4E &&
        b[3] == 0x47 &&
        b[4] == 0x0D &&
        b[5] == 0x0A &&
        b[6] == 0x1A &&
        b[7] == 0x0A) {
      return '.png';
    }
    if (b.length >= 3 && b[0] == 0xFF && b[1] == 0xD8 && b[2] == 0xFF) {
      return '.jpg';
    }
    if (b.length >= 12 &&
        b[0] == 0x52 &&
        b[1] == 0x49 &&
        b[2] == 0x46 &&
        b[3] == 0x46 &&
        b[8] == 0x57 &&
        b[9] == 0x45 &&
        b[10] == 0x42 &&
        b[11] == 0x50) {
      return '.webp';
    }
    return null;
  }
}

class _FetchedCover {
  const _FetchedCover(this.bytes, this.ext);
  final Uint8List bytes;
  final String ext;
}
