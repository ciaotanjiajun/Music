/// 本地曲目详情文案与行结构（续82，纯 Dart）。
///
/// 只做「把 [LocalTrack] 上的字段翻成人话」，不碰 Flutter、不读磁盘、不联网；
/// 歌曲信息面板、复制文本与自检共用同一份规则，避免三处各拼一套格式。
library;

import 'local_track.dart';

/// 信息面板的一行：左侧标签、右侧值。
class TrackInfoEntry {
  const TrackInfoEntry(this.label, this.value);

  final String label;
  final String value;
}

/// 空串统一显示为破折号，别让界面出现空白格。
String formatInfoText(String value) {
  final v = value.trim();
  return v.isEmpty ? '—' : v;
}

/// 毫秒时长：`mm:ss`；满 1 小时用 `h:mm:ss`；未知（<=0）显示 `—`。
String formatTrackDuration(int ms) {
  if (ms <= 0) return '—';
  final totalSeconds = ms ~/ 1000;
  final h = totalSeconds ~/ 3600;
  final m = (totalSeconds % 3600) ~/ 60;
  final s = totalSeconds % 60;
  String two(int n) => n.toString().padLeft(2, '0');
  if (h > 0) return '$h:${two(m)}:${two(s)}';
  return '${two(m)}:${two(s)}';
}

/// 字节数：二进制 1024 进制，最多一位小数，整数不拖 `.0`。
///
/// 例：`1024 → 1 KB`、`1536 → 1.5 KB`、`4823040 → 4.6 MB`、`100 MB → 100 MB`。
String formatFileSize(int bytes) {
  if (bytes <= 0) return '—';
  if (bytes < 1024) return '$bytes B';
  const units = ['KB', 'MB', 'GB', 'TB'];
  var value = bytes / 1024;
  var unit = 0;
  while (value >= 1024 && unit < units.length - 1) {
    value /= 1024;
    unit++;
  }
  final fixed = value >= 100 ? value.toStringAsFixed(0) : value.toStringAsFixed(1);
  final text =
      fixed.endsWith('.0') ? fixed.substring(0, fixed.length - 2) : fixed;
  return '$text ${units[unit]}';
}

/// 码率：`bps → kbps`；整除不拖小数；未知（<=0）显示 `—`。
String formatBitrate(int bps) {
  if (bps <= 0) return '—';
  if (bps < 1000) return '$bps bps';
  final kbps = bps / 1000;
  final text = kbps == kbps.roundToDouble()
      ? kbps.toStringAsFixed(0)
      : kbps.toStringAsFixed(1);
  return '$text kbps';
}

/// 采样率：`44100 → 44.1 kHz`、`48000 → 48 kHz`、`22050 → 22.05 kHz`。
String formatSampleRate(int hz) {
  if (hz <= 0) return '—';
  var text = (hz / 1000).toStringAsFixed(3);
  if (text.contains('.')) {
    text = text.replaceFirst(RegExp(r'0+$'), '');
    text = text.replaceFirst(RegExp(r'\.$'), '');
  }
  return '$text kHz';
}

/// 声道数：本地常见的 1/2 声道给中文名，其余如实报数量。
String formatChannelCount(int channels) {
  if (channels <= 0) return '—';
  if (channels == 1) return '单声道';
  if (channels == 2) return '立体声 | 2 声道';
  return '$channels 声道';
}

/// 扩展名（`.mp3` / `mp3` → `MP3`）；未知显示 `—`。
String formatExtensionLabel(String extension) {
  final e = extension.trim().replaceFirst(RegExp(r'^\.'), '').toUpperCase();
  return e.isEmpty ? '—' : e;
}

/// 年份；0 表示未知。
String formatYearLabel(int year) => year > 0 ? '$year' : '—';

/// 音轨号 / 碟号：`1 → 01`，两位数以上原样。
String formatTrackNumber(int number) {
  if (number <= 0) return '—';
  return number < 10 ? '0$number' : '$number';
}

/// 歌词可用性。
String formatLyricsAvailability(bool hasLyrics) =>
    hasLyrics ? '有可用歌词' : '未找到歌词';

/// 固定格式 `YYYY-MM-DD HH:mm`（本地时间）。
String formatDateTimeLabel(DateTime dt) {
  String two(int n) => n.toString().padLeft(2, '0');
  return '${dt.year.toString().padLeft(4, '0')}-${two(dt.month)}-${two(dt.day)} '
      '${two(dt.hour)}:${two(dt.minute)}';
}

/// 文件修改时间（毫秒时间戳）；<=0 显示 `—`。
String formatModifiedAt(int ms) {
  if (ms <= 0) return '—';
  return formatDateTimeLabel(DateTime.fromMillisecondsSinceEpoch(ms));
}

/// 面板第一组：标签与曲目基本信息（固定 10 行）。
List<TrackInfoEntry> basicTrackInfo(LocalTrack track) => [
      TrackInfoEntry('歌曲名', formatInfoText(track.title)),
      TrackInfoEntry(
          '歌手', track.artists.isEmpty ? '未知歌手' : track.artists.join(' / ')),
      TrackInfoEntry('专辑', formatInfoText(track.album)),
      TrackInfoEntry('专辑歌手', formatInfoText(track.albumArtist)),
      TrackInfoEntry('流派', formatInfoText(track.genre)),
      TrackInfoEntry('年份', formatYearLabel(track.year)),
      TrackInfoEntry('音轨', formatTrackNumber(track.trackNo)),
      TrackInfoEntry('碟号', formatTrackNumber(track.discNo)),
      TrackInfoEntry('时长', formatTrackDuration(track.durationMs)),
      TrackInfoEntry('歌词', formatLyricsAvailability(track.hasLyrics)),
    ];

/// 面板第二组：音频参数与文件位置（固定 8 行，完整路径在路径卡片单独展示）。
List<TrackInfoEntry> fileTrackInfo(LocalTrack track) => [
      TrackInfoEntry('格式', formatExtensionLabel(track.extension)),
      TrackInfoEntry('码率', formatBitrate(track.bitrate)),
      TrackInfoEntry('采样率', formatSampleRate(track.sampleRate)),
      TrackInfoEntry('声道', formatChannelCount(track.channels)),
      TrackInfoEntry('文件大小', formatFileSize(track.sizeBytes)),
      TrackInfoEntry('修改时间', formatModifiedAt(track.modifiedMs)),
      TrackInfoEntry('文件名', formatInfoText(track.fileName)),
      TrackInfoEntry('所在目录', formatInfoText(track.folder)),
    ];

/// 「复制完整歌曲信息」使用的纯文本；不含尾随换行，末尾单独带完整路径。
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