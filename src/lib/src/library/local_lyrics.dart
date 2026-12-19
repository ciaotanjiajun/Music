/// 本地歌词读取（S1.6）：用户指定的外部歌词优先，其次同名 `.lrc`，再次读文件内嵌歌词。
///
/// 为什么不做成「扫描时就抽出来存进索引」：一千首歌的歌词正文能让 `index.json`
/// 涨到几十 MB，而且绝大多数时候你只放其中一首。所以索引里只留一个
/// `hasLyrics` 布尔，正文在**开始播放那一刻**按需读一次（一次文件头读，几毫秒）。
///
/// 续83 增加「自定义歌词文件」：优先读 `app_lyric_files` 关联的外部 `.lrc` /
/// `.txt`；关联文件丢失或内容不可用时自动回退同名 `.lrc` / 内嵌歌词，不把
/// 播放页变成空白或报错。
///
/// 缓存放这里而不是放在 `LocalTrack` 上：同一个文件可能被重复点开（队列重放、
/// 上一首下一首来回切），读盘没必要重复做。容量小、FIFO 淘汰，不做持久化。
library;

import 'dart:convert';
import 'dart:io';

import 'lyric_file.dart';
import 'encrypted_audio.dart';
import 'tag_reader.dart';

class LocalLyrics {
  static const _capacity = 48;
  static final _cache = <String, String>{};
  static final _order = <String>[];

  /// 读一首本地音频的歌词文本；没有歌词返回空串。
  ///
  /// 顺序：外部自定义歌词文件（有效且非空）→ 同名 `.lrc`（用户手改过的、
  /// 外部下载的版本优先）→ 内嵌标签（ID3 `USLT` / Vorbis `LYRICS` / MP4 `©lyr`）。
  /// 返回的文本可能是带时间轴的 LRC，也可能是纯文本，由 `LrcParser` 判断，本类不猜。
  static Future<String> load(String audioPath, {String? customPath}) async {
    if (audioPath.isEmpty) return '';
    final custom = (customPath ?? '').trim();
    final key = '${audioPath.toLowerCase()}|$custom';
    final hit = _cache[key];
    if (hit != null) return hit;

    var text = '';
    if (custom.isNotEmpty) {
      final customResult = await readLyricFile(custom);
      if (customResult.issue == LyricFileIssue.none) {
        text = customResult.text;
      }
    }
    if (text.trim().isEmpty) text = _readSidecar(audioPath);
    if (text.trim().isEmpty) text = await _readEmbedded(audioPath);
    _remember(key, text);
    return text;
  }

  /// 只取内嵌歌词，忽略外部 / 同名 `.lrc`（自检与「查看文件里到底写了什么」时用）。
  /// 读下载时旁挂的译文歌词（`<stem>.t.lrc`）；没有返回空串。
  static Future<String> loadTranslation(String audioPath) async {
    if (audioPath.isEmpty) return '';
    return _readVariant(audioPath, 't');
  }

  /// 读下载时旁挂的罗马音歌词（`<stem>.r.lrc`）；没有返回空串。
  static Future<String> loadRomaji(String audioPath) async {
    if (audioPath.isEmpty) return '';
    return _readVariant(audioPath, 'r');
  }

  static String _readVariant(String audioPath, String kind) {
    final stem = _audioStem(audioPath);
    if (stem == null) return '';
    final path = '$stem.$kind.lrc';
    try {
      final f = File(path);
      if (!f.existsSync()) return '';
      return utf8.decode(f.readAsBytesSync(), allowMalformed: true);
    } catch (_) {
      return '';
    }
  }

  static String? _audioStem(String path) {
    final name = path.split(RegExp(r'[\\/]')).last;
    final dot = name.lastIndexOf('.');
    if (dot <= 0) return null;
    return path.substring(0, path.length - (name.length - dot));
  }

  static Future<String> loadEmbedded(String audioPath) async {
    if (audioPath.isEmpty) return '';
    return _readEmbedded(audioPath);
  }

  /// 加密格式先经统一解码缓存拿到普通音频，再读内嵌歌词。
  static Future<String> _readEmbedded(String audioPath) async {
    try {
      var path = audioPath;
      if (EncryptedAudio.isEncryptedExtension(audioPath) &&
          EncryptedAudio.playbackCacheDir.isNotEmpty) {
        path = await EncryptedAudio.resolveForPlayback(audioPath);
      }
      return (await AudioTagReader.read(path)).lyrics;
    } catch (_) {
      return '';
    }
  }

  /// 检查一首本地歌曲此刻生效的歌词来源（供「歌词文件」面板展示）。
  static Future<LyricSourceInfo> inspect(
    String audioPath, {
    String? customPath,
  }) async {
    final audio = audioPath.trim();
    final custom = (customPath ?? '').trim();
    LyricFileIssue? customIssue;
    if (custom.isNotEmpty) {
      final r = await readLyricFile(custom);
      if (r.issue == LyricFileIssue.none) {
        return LyricSourceInfo(
          origin: LyricOrigin.custom,
          path: custom,
          customPath: custom,
        );
      }
      customIssue = r.issue;
    }

    final sidecar = sidecarLyricPath(audio);
    if (sidecar.isNotEmpty) {
      final sideText = _readSidecarText(sidecar);
      if (sideText.trim().isNotEmpty) {
        return LyricSourceInfo(
          origin: LyricOrigin.sidecar,
          path: sidecar,
          customPath: custom,
          customIssue: customIssue,
        );
      }
    }

    final embedded = await loadEmbedded(audio);
    if (embedded.trim().isNotEmpty) {
      return LyricSourceInfo(
        origin: LyricOrigin.embedded,
        path: '',
        customPath: custom,
        customIssue: customIssue,
      );
    }

    return LyricSourceInfo(
      origin: LyricOrigin.none,
      path: '',
      customPath: custom,
      customIssue: customIssue,
    );
  }

  static void clear() {
    _cache.clear();
    _order.clear();
  }

  /// 同名 `.lrc`。**不用 `readAsString`**：那会在非 UTF-8 文件上直接抛异常，
  /// 一句「歌词加载失败」把好好的播放页弄成报错；这里容错解码，宁可一个字错。
  static String _readSidecar(String audioPath) {
    final path = sidecarLyricPath(audioPath);
    if (path.isEmpty) return '';
    return _readSidecarText(path);
  }

  static String _readSidecarText(String path) {
    try {
      final f = File(path);
      if (!f.existsSync()) return '';
      return utf8.decode(f.readAsBytesSync(), allowMalformed: true);
    } catch (_) {
      return '';
    }
  }

  static void _remember(String key, String text) {
    if (_cache.containsKey(key)) return;
    _cache[key] = text;
    _order.add(key);
    while (_order.length > _capacity) {
      final old = _order.removeAt(0);
      _cache.remove(old);
    }
  }
}