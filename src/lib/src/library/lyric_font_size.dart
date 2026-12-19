/// 歌词字号：归一化、默认档换算、行高与译文/竖屏条字号（纯 Dart，可被自检直接 import）。
///
/// 默认基准 [kLyricFontSizeDefault] = 17：
/// - 当前行 = 基准 × 20 / 17（默认正好 20，贴近网易云/QQ音乐的克制高亮）
/// - 完整歌词页再乘 [kLyricsPageFontScale] = 0.88：默认 15.0 / 17.6 / 译文 11.4 / 10.1
/// - 播放页单行歌词条固定 15 / 16 / 译文 11.5，不随歌词页的倍数放大
/// - 行高 = max(76, 当前行字号 × 2.375 四舍五入)；完整歌词页下限 68
library;

import 'dart:math' as math;

const double kLyricFontSizeMin = 14;
const double kLyricFontSizeMax = 30;
const double kLyricFontSizeDefault = 17;

/// 快捷档位（小 / 标准 / 大 / 特大 / 超大）。
const List<double> kLyricFontSizePresets = [14, 17, 20, 24, 28];

/// 把输入夹到 14–30 并取整到 1 px；null / NaN / 无穷回默认 17。
double normalizeLyricFontSize(double? raw) {
  if (raw == null || raw.isNaN || raw.isInfinite) return kLyricFontSizeDefault;
  return raw.clamp(kLyricFontSizeMin, kLyricFontSizeMax).roundToDouble();
}

/// 当前行（高亮行）字号。
double activeLyricFontSize(double base) =>
    normalizeLyricFontSize(base) * 20 / 17;

/// 播放页单行歌词条使用独立固定字号（15 / 16 / 译文 11.5），
/// 不跟随完整歌词页的「歌词字号」倍数；否则用户把歌词页调大后，
/// 首页/播放页那行歌词会反超歌名，和网易云、QQ 音乐的层级脱节。
const double kMobileLyricStripBaseFontSize = 15;
const double kMobileLyricStripActiveFontSize = 16;
const double kMobileLyricStripTranslationFontSize = 11.5;

/// 译文/副行字号：当前行 13、非当前 11.5（按基准等比缩放）。
double lyricTranslationFontSize(double base, {required bool active}) =>
    normalizeLyricFontSize(base) * (active ? 13 / 17 : 11.5 / 17);

/// 列表每行高度：基准 76；大字号时跟随当前行字号增大，避免上下行挤压。
///
/// 系数 2.375 是按「当前行 20/17」配套换算的：默认档仍是 76，旧 25/17 比例下
/// 的预设档位绝对行高保持不变（28 档 78、30 档 84），不会因为字号调轻而挤行。
double lyricLineExtent(double base) =>
    math.max(76.0, (activeLyricFontSize(base) * 2.375).roundToDouble());

/// 带罗马音副行（原文 + 译文 + 罗马音三行）时播放页歌词列表的行高。
/// 没有罗马音时仍用原 [lyricLineExtent]，不改变既有排版。
double lyricLineExtentWithRomaji(double base) =>
    lyricLineExtent(base) +
    lyricTranslationFontSize(base, active: true) * 1.2 +
    2;

/// 完整歌词页的独立排版权重：整页歌词比播放页单行歌词更克制，
/// 默认基准 17 时正文 15.0、当前行 17.6、译文 11.4/10.1，行高 68。
const double kLyricsPageFontScale = 0.88;
const double kLyricsPageMinLineExtent = 68;

double lyricsPageBaseFontSize(double base) =>
    normalizeLyricFontSize(base) * kLyricsPageFontScale;

double lyricsPageActiveFontSize(double base) =>
    activeLyricFontSize(base) * kLyricsPageFontScale;

double lyricsPageTranslationFontSize(double base, {required bool active}) =>
    lyricTranslationFontSize(base, active: active) * kLyricsPageFontScale;

double lyricsPageLineExtent(double base) => math.max(kLyricsPageMinLineExtent,
    (lyricsPageActiveFontSize(base) * 2.375).roundToDouble());

/// 带罗马音副行时完整歌词页的行高；无罗马音时保持 [lyricsPageLineExtent]。
double lyricsPageLineExtentWithRomaji(double base) =>
    lyricsPageLineExtent(base) +
    lyricsPageTranslationFontSize(base, active: true) * 1.2 +
    2;

/// 字号徽标（如 `17 px`）；null 回默认 17。
String lyricFontSizeLabel(double? base) =>
    '${normalizeLyricFontSize(base).round()} px';

/// 是否默认字号。
bool isDefaultLyricFontSize(double base) =>
    normalizeLyricFontSize(base) == kLyricFontSizeDefault;
