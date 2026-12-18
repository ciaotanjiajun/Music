/// 歌词字号：归一化、默认档换算、行高与译文/竖屏条字号（纯 Dart，可被自检直接 import）。
///
/// 默认基准 [kLyricFontSizeDefault] = 17：
/// - 当前行 = 基准 × 20 / 17（默认正好 20，贴近网易云/QQ音乐的克制高亮）
/// - 译文当前/非当前 = 基准 × 13 / 17、基准 × 11.5 / 17（默认正好 13 / 11.5）
/// - 竖屏单行歌词条当前行 = 基准 × 18 / 17（默认正好 18）
/// - 行高 = max(76, 当前行字号 × 2.375 四舍五入)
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

/// 竖屏单行歌词条里高亮行的字号（默认 18，比行内正文略大）。
double mobileActiveLyricFontSize(double base) =>
    normalizeLyricFontSize(base) * 18 / 17;

/// 译文/副行字号：当前行 13、非当前 11.5（按基准等比缩放）。
double lyricTranslationFontSize(double base, {required bool active}) =>
    normalizeLyricFontSize(base) * (active ? 13 / 17 : 11.5 / 17);

/// 列表每行高度：基准 76；大字号时跟随当前行字号增大，避免上下行挤压。
///
/// 系数 2.375 是按「当前行 20/17」配套换算的：默认档仍是 76，旧 25/17 比例下
/// 的预设档位绝对行高保持不变（28 档 78、30 档 84），不会因为字号调轻而挤行。
double lyricLineExtent(double base) =>
    math.max(76.0, (activeLyricFontSize(base) * 2.375).roundToDouble());

/// 字号徽标（如 `17 px`）；null 回默认 17。
String lyricFontSizeLabel(double? base) =>
    '${normalizeLyricFontSize(base).round()} px';

/// 是否默认字号。
bool isDefaultLyricFontSize(double base) =>
    normalizeLyricFontSize(base) == kLyricFontSizeDefault;
