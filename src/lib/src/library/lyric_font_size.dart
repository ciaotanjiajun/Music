/// 歌词字号适配层：归一化、行高与各级字号计算由 Rust `lyrics` 唯一实现。
library;

import '../services/business_core.dart';

const double kLyricFontSizeMin = 14;
const double kLyricFontSizeMax = 30;
const double kLyricFontSizeDefault = 17;
const List<double> kLyricFontSizePresets = [14, 17, 20, 24, 28];
const double kMobileLyricStripBaseFontSize = 15;
const double kMobileLyricStripActiveFontSize = 16;
const double kMobileLyricStripTranslationFontSize = 11.5;
const double kLyricsPageFontScale = 0.88;
const double kLyricsPageMinLineExtent = 68;

Map<String, dynamic> _metrics(double? base) {
  final env = BusinessCore.instance
      .command('lyrics', 'fontMetrics', {'base': base != null && base.isFinite ? base : null});
  if (env['ok'] != true) {
    throw StateError('lyrics.fontMetrics 失败：${env['error']}');
  }
  return Map<String, dynamic>.from(env['result'] as Map);
}

double _d(dynamic v) => (v as num).toDouble();

double normalizeLyricFontSize(double? raw) => _d(_metrics(raw)['base']);
double activeLyricFontSize(double base) => _d(_metrics(base)['active']);
double lyricTranslationFontSize(double base, {required bool active}) => _d(
    _metrics(base)[active ? 'translationActive' : 'translationIdle']);
double lyricLineExtent(double base) => _d(_metrics(base)['lineExtent']);
double lyricsPageBaseFontSize(double base) => _d(_metrics(base)['pageBase']);
double lyricsPageActiveFontSize(double base) => _d(_metrics(base)['pageActive']);
double lyricsPageTranslationFontSize(double base, {required bool active}) => _d(
    _metrics(base)[active ? 'pageTranslationActive' : 'pageTranslationIdle']);
double lyricsPageLineExtent(double base) => _d(_metrics(base)['pageLineExtent']);
String lyricFontSizeLabel(double? base) => _metrics(base)['label'] as String;
bool isDefaultLyricFontSize(double base) => _metrics(base)['isDefault'] == true;
