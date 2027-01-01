/// 本地曲目详情纯规则自检（续82，纯 Dart）。
///
/// 用法（在 src 目录）：`dart run tool\verify_track_details.dart`
library;

import 'dart:io';

import 'package:music/src/library/local_track.dart';
import 'package:music/src/library/track_details.dart';
import 'package:music/src/services/rust_core.dart';

int _pass = 0;
int _fail = 0;

void _check(String name, bool ok, [String detail = '']) {
  if (ok) {
    _pass++;
    print('PASS $name');
  } else {
    _fail++;
    print('FAIL $name${detail.isEmpty ? '' : ' :: $detail'}');
  }
}

const _full = LocalTrack(
  path: r'D:\Music\夜航\02 - 夜航.flac',
  title: '夜航',
  artists: ['林火', 'Rinagi'],
  album: '夜航',
  albumArtist: '林火',
  genre: '民谣',
  trackNo: 2,
  discNo: 1,
  year: 2026,
  durationMs: 245000,
  bitrate: 890000,
  sampleRate: 44100,
  channels: 2,
  sizeBytes: 4823040,
  modifiedMs: 1797414000000,
  coverPath: r'C:\covers\a.jpg',
  hasLyrics: true,
);

const _bare = LocalTrack(path: '', title: '');

void main() {
  RustCore.ensureCoreAvailable();
  // formatInfoText
  _check('formatInfoText 空串', formatInfoText('') == '—');
  _check('formatInfoText 全空白', formatInfoText(' \t ') == '—');
  _check('formatInfoText 去首尾空白', formatInfoText('  夜航  ') == '夜航');
  _check('formatInfoText 正常', formatInfoText('林火') == '林火');

  // 时长
  _check('duration 0', formatTrackDuration(0) == '—');
  _check('duration 负数', formatTrackDuration(-5) == '—');
  _check('duration 999ms', formatTrackDuration(999) == '00:00');
  _check('duration 1s', formatTrackDuration(1000) == '00:01');
  _check('duration 59.999s', formatTrackDuration(59999) == '00:59');
  _check('duration 1min', formatTrackDuration(60000) == '01:00');
  _check('duration 59:59', formatTrackDuration(3599000) == '59:59');
  _check('duration 1h', formatTrackDuration(3600000) == '1:00:00');
  _check('duration 1:01:01', formatTrackDuration(3661000) == '1:01:01');
  _check('duration 1:02:03', formatTrackDuration(3723000) == '1:02:03');

  // 文件大小
  _check('size 0', formatFileSize(0) == '—');
  _check('size 负数', formatFileSize(-1) == '—');
  _check('size 1 B', formatFileSize(1) == '1 B');
  _check('size 1023 B', formatFileSize(1023) == '1023 B');
  _check('size 1 KB', formatFileSize(1024) == '1 KB');
  _check('size 1.5 KB', formatFileSize(1536) == '1.5 KB');
  _check('size 100 KB 取整', formatFileSize(102400) == '100 KB');
  _check('size 1 MB', formatFileSize(1048576) == '1 MB');
  _check('size 4.6 MB', formatFileSize(4823040) == '4.6 MB');
  _check('size 1 GB', formatFileSize(1073741824) == '1 GB');
  _check('size 1 TB', formatFileSize(1099511627776) == '1 TB');

  // 码率
  _check('bitrate 0', formatBitrate(0) == '—');
  _check('bitrate 负数', formatBitrate(-3) == '—');
  _check('bitrate 999 bps', formatBitrate(999) == '999 bps');
  _check('bitrate 1 kbps', formatBitrate(1000) == '1 kbps');
  _check('bitrate 128 kbps', formatBitrate(128000) == '128 kbps');
  _check('bitrate 320 kbps', formatBitrate(320000) == '320 kbps');
  _check('bitrate 1411.2 kbps', formatBitrate(1411200) == '1411.2 kbps');

  // 采样率
  _check('sample 0', formatSampleRate(0) == '—');
  _check('sample 44100', formatSampleRate(44100) == '44.1 kHz');
  _check('sample 48000', formatSampleRate(48000) == '48 kHz');
  _check('sample 22050', formatSampleRate(22050) == '22.05 kHz');
  _check('sample 11025', formatSampleRate(11025) == '11.025 kHz');
  _check('sample 8000', formatSampleRate(8000) == '8 kHz');
  _check('sample 96000', formatSampleRate(96000) == '96 kHz');

  // 声道
  _check('channels 0', formatChannelCount(0) == '—');
  _check('channels 1', formatChannelCount(1) == '单声道');
  _check('channels 2', formatChannelCount(2) == '立体声 | 2 声道');
  _check('channels 6', formatChannelCount(6) == '6 声道');

  // 扩展名
  _check('ext 空', formatExtensionLabel('') == '—');
  _check('ext .mp3', formatExtensionLabel('.mp3') == 'MP3');
  _check('ext flac', formatExtensionLabel('flac') == 'FLAC');
  _check('ext 带空白与大小写', formatExtensionLabel(' .M4a ') == 'M4A');

  // 年份 / 序号
  _check('year 0', formatYearLabel(0) == '—');
  _check('year 负数', formatYearLabel(-1) == '—');
  _check('year 2026', formatYearLabel(2026) == '2026');
  _check('trackNo 0', formatTrackNumber(0) == '—');
  _check('trackNo 1', formatTrackNumber(1) == '01');
  _check('trackNo 9', formatTrackNumber(9) == '09');
  _check('trackNo 10', formatTrackNumber(10) == '10');
  _check('trackNo 100', formatTrackNumber(100) == '100');

  // 歌词 / 时间
  _check('歌词有', formatLyricsAvailability(true) == '有可用歌词');
  _check('歌词无', formatLyricsAvailability(false) == '未找到歌词');
  _check('日期 2026-12-16 18:05',
      formatDateTimeLabel(DateTime(2026, 12, 16, 18, 5)) == '2026-12-16 18:05');
  _check('日期补零',
      formatDateTimeLabel(DateTime(2026, 1, 2, 3, 4, 5)) == '2026-01-02 03:04');
  _check('modifiedAt 0', formatModifiedAt(0) == '—');
  _check(
      'modifiedAt 正数格式',
      RegExp(r'^\d{4}-\d{2}-\d{2} \d{2}:\d{2}$')
          .hasMatch(formatModifiedAt(1797414000000)));

  // 分组行数
  final basic = basicTrackInfo(_full);
  final file = fileTrackInfo(_full);
  _check('基本信息 10 行', basic.length == 10, 'len=${basic.length}');
  _check('文件信息 8 行', file.length == 8, 'len=${file.length}');
  _check('完整曲目歌曲名', basic[0].label == '歌曲名' && basic[0].value == '夜航');
  _check('完整曲目歌手合并',
      basic[1].label == '歌手' && basic[1].value == '林火 / Rinagi');
  _check('完整曲目专辑', basic[2].value == '夜航');
  _check('完整曲目专辑歌手', basic[3].value == '林火');
  _check('完整曲目流派', basic[4].value == '民谣');
  _check('完整曲目年份', basic[5].value == '2026');
  _check('完整曲目音轨', basic[6].value == '02');
  _check('完整曲目碟号', basic[7].value == '01');
  _check('完整曲目时长', basic[8].value == '04:05');
  _check('完整曲目歌词', basic[9].value == '有可用歌词');
  _check('完整曲目格式', file[0].label == '格式' && file[0].value == 'FLAC');
  _check('完整曲目码率', file[1].label == '码率' && file[1].value == '890 kbps');
  _check('完整曲目采样率', file[2].value == '44.1 kHz');
  _check('完整曲目声道', file[3].value == '立体声 | 2 声道');
  _check('完整曲目大小', file[4].value == '4.6 MB');
  _check(
      '完整曲目修改时间',
      RegExp(r'^\d{4}-\d{2}-\d{2} \d{2}:\d{2}$').hasMatch(file[5].value));
  _check('完整曲目文件名', file[6].value == '02 - 夜航.flac');
  _check('完整曲目目录', file[7].value == r'D:\Music\夜航');

  // 空元数据回落
  final bareBasic = basicTrackInfo(_bare);
  final bareFile = fileTrackInfo(_bare);
  _check('空曲目歌手未知', bareBasic[1].value == '未知歌手');
  _check('空曲目专辑破折号', bareBasic[2].value == '—');
  _check('空曲目专辑歌手破折号', bareBasic[3].value == '—');
  _check('空曲目流派破折号', bareBasic[4].value == '—');
  _check('空曲目年份破折号', bareBasic[5].value == '—');
  _check('空曲目音轨破折号', bareBasic[6].value == '—');
  _check('空曲目碟号破折号', bareBasic[7].value == '—');
  _check('空曲目时长破折号', bareBasic[8].value == '—');
  _check('空曲目歌词未找到', bareBasic[9].value == '未找到歌词');
  _check('空曲目格式破折号', bareFile[0].value == '—');
  _check('空曲目码率破折号', bareFile[1].value == '—');
  _check('空曲目采样率破折号', bareFile[2].value == '—');
  _check('空曲目声道破折号', bareFile[3].value == '—');
  _check('空曲目大小破折号', bareFile[4].value == '—');
  _check('空曲目修改时间破折号', bareFile[5].value == '—');
  _check('空曲目文件名破折号', bareFile[6].value == '—');
  _check('空曲目目录破折号', bareFile[7].value == '—');

  // 复制文本
  final plain = trackInfoPlainText(_full);
  final plainLines = plain.split('\n');
  _check('plain 不含尾随换行', !plain.endsWith('\n'));
  _check('plain 行数 21', plainLines.length == 21, 'lines=${plainLines.length}');
  _check('plain 首行', plainLines.first == '【基本信息】');
  _check('plain 含基本信息歌曲名', plain.contains('歌曲名：夜航'));
  _check('plain 含码率行', plain.contains('码率：890 kbps'));
  _check('plain 含文件信息标题', plain.contains('【音频与文件】'));
  _check('plain 末行完整路径', plainLines.last == r'文件路径：D:\Music\夜航\02 - 夜航.flac');
  _check('plain 不含 null', !plain.contains('null'));
  final barePlain = trackInfoPlainText(_bare);
  _check('plain 空元数据路径', barePlain.endsWith('文件路径：—'));

  print('PASS_TOTAL=$_pass FAIL_TOTAL=$_fail');
  if (_fail > 0) {
    exitCode = 1;
  }
}