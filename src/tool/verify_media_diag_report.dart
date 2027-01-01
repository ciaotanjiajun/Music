/// 媒体诊断报告纯规则自检（`dart run tool/verify_media_diag_report.dart`）。
library;

import 'dart:io';

import 'package:music/src/library/media_diag_report.dart';
import 'package:music/src/services/rust_core.dart';

int _pass = 0;
int _fail = 0;

void check(String name, bool ok, [String extra = '']) {
  if (ok) {
    _pass++;
    stdout.writeln('PASS  $name${extra.isEmpty ? '' : '  ($extra)'}');
  } else {
    _fail++;
    stdout.writeln('FAIL  $name${extra.isEmpty ? '' : '  ($extra)'}');
  }
}

void main() {
  RustCore.ensureCoreAvailable();
  final t = DateTime(2026, 12, 16, 15, 3, 5);

  // ------------------------------------------------ 时间与文件名
  check('ts.basic', formatDiagTimestamp(t) == '2026-12-16 15:03:05');
  check('ts.padMonth', formatDiagTimestamp(DateTime(2026, 1, 2, 3, 4, 5)) ==
      '2026-01-02 03:04:05');
  check('file.basic', diagReportFileName(t) == 'music-media-diag-20261216-150305.txt');
  check('file.pad', diagReportFileName(DateTime(2026, 1, 2, 3, 4, 5)) ==
      'music-media-diag-20260102-030405.txt');

  // ------------------------------------------------ 日志尾部截断
  check('tail.empty', tailDiagLogLines(const []).isEmpty);
  check('tail.keepAll', tailDiagLogLines(['a', 'b', 'c']).join(',') == 'a,b,c');
  check('tail.keepLimit', tailDiagLogLines(['a', 'b', 'c'], max: 3).join(',') == 'a,b,c');
  check('tail.cut', tailDiagLogLines(['a', 'b', 'c', 'd'], max: 2).join(',') == 'c,d');
  check('tail.maxZero', tailDiagLogLines(['a'], max: 0).isEmpty);
  check('tail.maxNegative', tailDiagLogLines(['a'], max: -3).isEmpty);
  final orig = ['a', 'b', 'c'];
  final copied = tailDiagLogLines(orig);
  copied.add('d');
  check('tail.copyNotAlias', orig.length == 3);

  // ------------------------------------------------ 十六进制
  check('hex.zero', formatDiagHex(0) == '0x00000000');
  check('hex.small', formatDiagHex(0x1a2b) == '0x00001A2B');
  check('hex.neg', formatDiagHex(-1) == '0xFFFFFFFF');
  check('hex.max32', formatDiagHex(0x7FFFFFFF) == '0x7FFFFFFF');

  // ------------------------------------------------ 报告正文
  final full = buildMediaDiagReport(
    now: t,
    appVersion: '2026.12.16.7',
    shellId: 'windows',
    hasNativeCore: true,
    hasMediaSession: true,
    hasTray: true,
    hasFloatLyric: true,
    hasSystemIdle: true,
    diag: const {
      'ready': 1,
      'lastHr': 0x80070005,
      'ok': 12,
      'fail': 1,
      'buttons': 3,
    },
    hwnd: 0x1A2B,
    trayAlive: true,
    mainVisible: false,
    songName: '第一首',
    songArtist: '专辑甲',
    songAlbum: '专辑甲',
    coverUrl: 'https://example.invalid/c.jpg',
    durationMs: 30500,
    logLines: ['line1', 'line2', 'line3', 'line4'],
    maxLogLines: 2,
  );
  check('report.header', full.startsWith('音乐 媒体会话诊断报告\n'));
  check('report.time', full.contains('生成时间: 2026-12-16 15:03:05'));
  check('report.version', full.contains('应用版本: 2026.12.16.7'));
  check('report.shell', full.contains('平台壳: windows'));
  check('report.caps', full.contains('原生核: 是') &&
      full.contains('媒体会话能力: 是') &&
      full.contains('托盘能力: 是') &&
      full.contains('悬浮歌词能力: 是') &&
      full.contains('系统空闲能力: 是'));
  check('report.ready', full.contains('会话就绪: 是 | ready=1'));
  check('report.hwnd', full.contains('主窗句柄: 0x00001A2B'));
  check('report.hr', full.contains('最近 HRESULT: 0x80070005'));
  check('report.counts', full.contains('上报成功/失败: 12 / 1'));
  check('report.buttons', full.contains('媒体键事件: 3'));
  check('report.tray', full.contains('托盘存活: 是') && full.contains('主窗可见: 否'));
  check('report.song', full.contains('歌名: 第一首') &&
      full.contains('歌手: 专辑甲') &&
      full.contains('专辑: 专辑甲'));
  check('report.duration', full.contains('时长: 31 s'));
  check('report.cover', full.contains('封面地址: https://example.invalid/c.jpg'));
  check('report.logHeader', full.contains('[smtc.log 尾部 2 行]'));
  check('report.logTailOnly', full.contains('line3\nline4\n') && !full.contains('line1'));
  check('report.endsNewline', full.endsWith('\n'));
  check('report.noSecret', !full.contains('cookie') && !full.contains('token'));

  final empty = buildMediaDiagReport(
    now: t,
    appVersion: '2026.12.16.7',
    shellId: 'none',
    hasNativeCore: false,
    hasMediaSession: false,
    hasTray: false,
    hasFloatLyric: false,
    hasSystemIdle: false,
    diag: const {},
    hwnd: 0,
    trayAlive: false,
    mainVisible: true,
  );
  check('empty.shell', empty.contains('平台壳: none'));
  check('empty.notReady', empty.contains('会话就绪: 否 | ready=0'));
  check('empty.hrZero', empty.contains('最近 HRESULT: 0x00000000'));
  check('empty.countsZero', empty.contains('上报成功/失败: 0 / 0'));
  check('empty.songNone', empty.contains('歌名: 无') &&
      empty.contains('歌手: 无') &&
      empty.contains('专辑: 无') &&
      empty.contains('时长: 无') &&
      empty.contains('封面地址: 无'));
  check('empty.logNone', empty.contains('[smtc.log 尾部 0 行]\n无日志\n'));

  stdout.writeln(_fail == 0
      ? '\nALL DONE  PASS=$_pass'
      : '\n$_fail CHECK(S) FAILED');
  if (_fail != 0) exitCode = 1;
}