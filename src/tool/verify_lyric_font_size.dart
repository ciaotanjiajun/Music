/// 歌词字号纯规则自检（`dart run tool/verify_lyric_font_size.dart`）。
///
/// 覆盖：归一化/夹取/取整、默认档与各派生字号、行高、徽标、默认判定。
library;

import 'dart:io';

import 'package:music/src/library/lyric_font_size.dart';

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

bool near(double a, double b) => (a - b).abs() < 1e-9;

void main() {
  // ------------------------------------------------ 常量与档位
  check('consts', kLyricFontSizeMin == 14 && kLyricFontSizeMax == 30);
  check('default.17', kLyricFontSizeDefault == 17);
  check('presets.len', kLyricFontSizePresets.length == 5);
  var sorted = true;
  for (var i = 1; i < kLyricFontSizePresets.length; i++) {
    if (kLyricFontSizePresets[i] <= kLyricFontSizePresets[i - 1])
      sorted = false;
  }
  check('presets.sorted', sorted);
  check(
      'presets.inRange',
      kLyricFontSizePresets
          .every((e) => e >= kLyricFontSizeMin && e <= kLyricFontSizeMax));
  check('presets.hasDefault', kLyricFontSizePresets.contains(17));

  // ------------------------------------------------ 归一化
  check('norm.null', normalizeLyricFontSize(null) == 17);
  check('norm.nan', normalizeLyricFontSize(double.nan) == 17);
  check('norm.inf', normalizeLyricFontSize(double.infinity) == 17);
  check('norm.negInf', normalizeLyricFontSize(double.negativeInfinity) == 17);
  check('norm.low', normalizeLyricFontSize(0) == 14);
  check('norm.neg', normalizeLyricFontSize(-50) == 14);
  check('norm.high', normalizeLyricFontSize(100) == 30);
  check('norm.roundDown', normalizeLyricFontSize(19.4) == 19);
  check('norm.roundUp', normalizeLyricFontSize(19.6) == 20);
  check('norm.within', normalizeLyricFontSize(22) == 22);

  // ------------------------------------------------ 派生字号
  check('active.default', near(activeLyricFontSize(17), 20.0));
  check('active.min', near(activeLyricFontSize(14), 14 * 20 / 17));
  check('active.max', near(activeLyricFontSize(30), 30 * 20 / 17));
  check('mobileStrip.base', kMobileLyricStripBaseFontSize == 15);
  check('mobileStrip.active', kMobileLyricStripActiveFontSize == 16);
  check(
      'mobileStrip.translation', kMobileLyricStripTranslationFontSize == 11.5);
  check(
      'mobileStrip.subordinateToTitle',
      kMobileLyricStripActiveFontSize < 17 &&
          kMobileLyricStripBaseFontSize < kMobileLyricStripActiveFontSize);
  check('trans.activeDefault',
      near(lyricTranslationFontSize(17, active: true), 13.0));
  check('trans.inactiveDefault',
      near(lyricTranslationFontSize(17, active: false), 11.5));
  check(
      'trans.scales',
      near(lyricTranslationFontSize(30, active: true), 30 * 13 / 17) &&
          near(lyricTranslationFontSize(30, active: false), 30 * 11.5 / 17));
  var monotonic = true;
  for (final p in kLyricFontSizePresets) {
    if (activeLyricFontSize(p) <= p) monotonic = false;
  }
  check('active.gtBase', monotonic);

  // ------------------------------------------------ 行高
  check('extent.default', lyricLineExtent(17) == 76);
  check('extent.min', lyricLineExtent(14) == 76);
  check('extent.max', lyricLineExtent(30) == 84);
  var extMonotonic = true;
  for (var i = 1; i < kLyricFontSizePresets.length; i++) {
    if (lyricLineExtent(kLyricFontSizePresets[i]) <
        lyricLineExtent(kLyricFontSizePresets[i - 1])) {
      extMonotonic = false;
    }
  }
  check('extent.monotonic', extMonotonic);
  check('extent.fitsActive',
      lyricLineExtent(30) >= activeLyricFontSize(30) * 1.8);

  // ------------------------------------------------ 完整歌词页排版（0.88 权重）
  check('page.scale', near(kLyricsPageFontScale, 0.88));
  check('page.baseDefault', near(lyricsPageBaseFontSize(17), 17 * 0.88));
  check('page.activeDefault', near(lyricsPageActiveFontSize(17), 17.6));
  check('page.transActiveDefault',
      near(lyricsPageTranslationFontSize(17, active: true), 11.44));
  check('page.transInactiveDefault',
      near(lyricsPageTranslationFontSize(17, active: false), 10.12));
  check('page.extentDefault', lyricsPageLineExtent(17) == 68);
  check('page.extentMin', lyricsPageLineExtent(14) == 68);
  check('page.extentMax', lyricsPageLineExtent(30) == 74);
  check(
      'page.smallerThanStrip',
      lyricsPageBaseFontSize(17) < kLyricFontSizeDefault &&
          lyricsPageActiveFontSize(17) < activeLyricFontSize(17));

  // ------------------------------------------------ 文案与默认判定
  check('label.default', lyricFontSizeLabel(17) == '17 px');
  check('label.max', lyricFontSizeLabel(30) == '30 px');
  check('label.null', lyricFontSizeLabel(null) == '17 px');
  check('label.round', lyricFontSizeLabel(18.6) == '19 px');
  check('isDefault.true',
      isDefaultLyricFontSize(17) && isDefaultLyricFontSize(17.2));
  check('isDefault.false',
      !isDefaultLyricFontSize(18) && !isDefaultLyricFontSize(14));

  stdout.writeln(
      _fail == 0 ? '\nALL DONE  PASS=$_pass' : '\n$_fail CHECK(S) FAILED');
  if (_fail != 0) exitCode = 1;
}
