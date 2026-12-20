// 歌词解析：原文 + 译文 + 罗马音（网易云 romalrc）按时间戳合并。
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:music/src/library/lyric_font_size.dart';
import 'package:music/src/services/app_settings.dart';
import 'package:music/src/utils/lrc_parser.dart';

void main() {
  test('parseWithTranslation 合并原文 / 译文 / 罗马音，并就近匹配时间戳', () {
    const lrc = '[00:20.542]初めてのルーブルは\n'
        '[00:22.559]なんてことはなかったわ\n';
    const tlyric = '[00:20.500]第一次去卢浮宫时\n'
        '[00:22.559]并没有发生什么特别的事\n';
    const romalrc = '[00:20.542]ha ji me te no ruu bu ru wa\n'
        '[00:22.600]na n te ko to wa na ka tta wa\n';

    final lines = LrcParser.parseWithTranslation(lrc, tlyric, romalrc);
    expect(lines.length, 2);
    expect(lines[0].text, '初めてのルーブルは');
    expect(lines[0].translation, '第一次去卢浮宫时');
    expect(lines[0].romaji, 'ha ji me te no ruu bu ru wa');
    expect(lines[1].text, 'なんてことはなかったわ');
    expect(lines[1].translation, '并没有发生什么特别的事');
    expect(lines[1].romaji, 'na n te ko to wa na ka tta wa');
  });

  test('没有罗马音时保持旧行为，romaji 为空串', () {
    const lrc = '[00:09.480]Shape of You\n';
    const tlyric = '[00:09.480]夜店不是寻找情人的好地方\n';
    final lines = LrcParser.parseWithTranslation(lrc, tlyric);
    expect(lines.single.translation, '夜店不是寻找情人的好地方');
    expect(lines.single.romaji, isEmpty);
  });

  test('译文与罗马音共用同一副行字号，完整歌词页行高只跟主行字号走', () {
    for (final base in [14.0, 17.0, 24.0, 30.0]) {
      expect(
        lyricsPageTranslationFontSize(base, active: true),
        lessThan(lyricsPageActiveFontSize(base)),
      );
      expect(lyricsPageLineExtent(base), greaterThanOrEqualTo(68));
    }
  });

  test('设置项：译文与罗马音互斥，打开一个会自动关闭另一个', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    final s = AppSettings.instance;
    await s.load();
    expect(s.showTranslation, isFalse);
    expect(s.showRomaji, isFalse);
    // 所有带开关的效果默认关闭，不替用户提前打开。
    expect(s.smartFade, isFalse);
    expect(s.fadeInOut, isFalse);
    expect(s.floatLyric, isFalse);
    expect(s.floatShowSub, isFalse);
    expect(s.floatOnTop, isFalse);
    expect(s.floatLocked, isFalse);
    expect(s.monet, isFalse);
    expect(s.coverSpin, isFalse);
    expect(s.closeToTray, isFalse);
    expect(s.audioCacheEnabled, isFalse);
    expect(s.simultaneousPlayback, isFalse);

    await s.setShowRomaji(true);
    expect(s.showRomaji, isTrue);
    expect(s.showTranslation, isFalse);

    await s.setShowTranslation(true);
    expect(s.showTranslation, isTrue);
    expect(s.showRomaji, isFalse);

    await s.setShowTranslation(false);
    expect(s.showTranslation, isFalse);
    expect(s.showRomaji, isFalse);
  });
}
