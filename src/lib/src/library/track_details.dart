/// 本地曲目详情文案与行结构适配层，规则由 Rust `library` 唯一实现。
library;

import '../services/business_core.dart';
import 'local_track.dart';

class TrackInfoEntry {
  const TrackInfoEntry(this.label, this.value);
  final String label;
  final String value;
}

Map<String, dynamic> _call(String action, Map<String, dynamic> payload) {
  final env = BusinessCore.instance.command('library', action, payload);
  if (env['ok'] != true) {
    throw StateError('library.$action 失败：${env['error']}');
  }
  return Map<String, dynamic>.from(env['result'] as Map);
}

String formatInfoText(String value) =>
    _call('formatInfoText', {'value': value})['text'].toString();

String formatTrackDuration(int ms) =>
    _call('formatDuration', {'ms': ms})['text'].toString();

String formatFileSize(int bytes) =>
    _call('formatFileSize', {'bytes': bytes})['text'].toString();

String formatBitrate(int bps) =>
    _call('formatBitrate', {'bps': bps})['text'].toString();

String formatSampleRate(int hz) =>
    _call('formatSampleRate', {'hz': hz})['text'].toString();

String formatChannelCount(int channels) =>
    _call('formatChannels', {'channels': channels})['text'].toString();

String formatExtensionLabel(String extension) =>
    _call('formatExtension', {'extension': extension})['text'].toString();

String formatYearLabel(int year) =>
    _call('formatYear', {'year': year})['text'].toString();

String formatTrackNumber(int number) =>
    _call('formatTrackNumber', {'number': number})['text'].toString();

String formatLyricsAvailability(bool hasLyrics) =>
    _call('formatLyrics', {'hasLyrics': hasLyrics})['text'].toString();

/// 固定格式 `YYYY-MM-DD HH:mm`（本地时间），由 Rust 做日期换算。
String formatDateTimeLabel(DateTime dt) {
  final offset = dt.timeZoneOffset.inMinutes;
  return _call('formatDateTime', {
    'ms': dt.millisecondsSinceEpoch,
    'offsetMin': offset,
  })['text'].toString();
}

String formatModifiedAt(int ms) {
  if (ms <= 0) return '—';
  final offset = DateTime.fromMillisecondsSinceEpoch(ms).timeZoneOffset.inMinutes;
  return _call('formatDateTime', {'ms': ms, 'offsetMin': offset})['text'].toString();
}

Map<String, dynamic> _trackJson(LocalTrack t) => {
      'title': t.title,
      'artists': t.artists,
      'album': t.album,
      'albumArtist': t.albumArtist,
      'genre': t.genre,
      'year': t.year,
      'trackNo': t.trackNo,
      'discNo': t.discNo,
      'durationMs': t.durationMs,
      'hasLyrics': t.hasLyrics,
      'extension': t.extension,
      'bitrate': t.bitrate,
      'sampleRate': t.sampleRate,
      'channels': t.channels,
      'sizeBytes': t.sizeBytes,
      'modifiedMs': t.modifiedMs,
      'fileName': t.fileName,
      'folder': t.folder,
    };

List<TrackInfoEntry> _entries(Map<String, dynamic> r) => [
      for (final e in (r['entries'] as List).cast<Map>())
        TrackInfoEntry(e['label'].toString(), e['value'].toString()),
    ];

List<TrackInfoEntry> basicTrackInfo(LocalTrack track) =>
    _entries(_call('trackBasicInfo', {'track': _trackJson(track)}));

List<TrackInfoEntry> fileTrackInfo(LocalTrack track) =>
    _entries(_call('trackFileInfo', {
      'track': _trackJson(track),
      'offsetMin': DateTime.now().timeZoneOffset.inMinutes,
    }));

String trackInfoPlainText(LocalTrack track) {
  final out = StringBuffer();
  out.writeln('【基本信息】');
  for (final e in basicTrackInfo(track)) {
    out.writeln('${e.label}：${e.value}');
  }
  out.writeln('【音频与文件】');
  for (final e in fileTrackInfo(track)) {
    out.writeln('${e.label}：${e.value}');
  }
  out.write('文件路径：${formatInfoText(track.path)}');
  return out.toString();
}
