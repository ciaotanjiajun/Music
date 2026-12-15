/// 本地歌词读取（S1.6）：同名 `.lrc` 优先，其次读文件内嵌歌词。
///
/// 为什么不做成「扫描时就抽出来存进索引」：一千首歌的歌词正文能让 `index.json`
/// 涨到几十 MB，而且绝大多数时候你只放其中一首。所以索引里只留一个
/// `hasLyrics` 布尔，正文在**开始播放那一刻**按需读一次（一次文件头读，几毫秒）。
///
/// 缓存放这里而不是放在 `LocalTrack` 上：同一个文件可能被重复点开（队列重放、
/// 上一首下一首来回切），读盘没必要重复做。容量小、FIFO 淘汰，不做持久化。
library;

import 'dart:convert';
import 'dart:io';

import 'tag_reader.dart';

class LocalLyrics {
  static const _capacity = 48;
  static final _cache = <String, String>{};
  static final _order = <String>[];

  /// 读一首本地音频的歌词文本；没有歌词返回空串。
  ///
  /// 顺序：同名 `.lrc`（用户手改过的、外部下载的版本优先）→ 内嵌标签
  /// （ID3 `USLT` / Vorbis `LYRICS` / MP4 `©lyr`）。返回的文本可能是带时间轴的
  /// LRC，也可能是纯文本，由 `LrcParser` 判断，本类不猜。
  static Future<String> load(String audioPath) async {
    if (audioPath.isEmpty) return '';
    final key = audioPath.toLowerCase();
    final hit = _cache[key];
    if (hit != null) return hit;

    var text = _readSidecar(audioPath);
    if (text.trim().isEmpty) {
      try {
        text = (await AudioTagReader.read(audioPath)).lyrics;
      } catch (_) {
        text = '';
      }
    }
    _remember(key, text);
    return text;
  }

  /// 只取内嵌歌词，忽略同名 `.lrc`（自检与「查看文件里到底写了什么」时用）。
  static Future<String> loadEmbedded(String audioPath) async {
    if (audioPath.isEmpty) return '';
    try {
      return (await AudioTagReader.read(audioPath)).lyrics;
    } catch (_) {
      return '';
    }
  }

  static void clear() {
    _cache.clear();
    _order.clear();
  }

  /// 同名 `.lrc`。**不用 `readAsString`**：那会在非 UTF-8 文件上直接抛异常，
  /// 一句「歌词加载失败」把好好的播放页弄成报错；这里容错解码，宁可一个字错。
  static String _readSidecar(String audioPath) {
    final dot = audioPath.lastIndexOf('.');
    if (dot <= 0) return '';
    try {
      final f = File('${audioPath.substring(0, dot)}.lrc');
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
