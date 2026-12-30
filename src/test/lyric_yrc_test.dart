// YRC 逐字歌词回归：协议字段透传、解析逐字时间戳、逐字进度与整句高亮回退。
import 'package:flutter_test/flutter_test.dart';
import 'package:music/src/framework/platform/noop_shell.dart';
import 'package:music/src/framework/platform/platform_shell.dart';
import 'package:music/src/framework/plugin/plugin_process.dart';
import 'package:music/src/framework/source/music_source.dart';
import 'package:music/src/framework/source/plugin_music_source.dart';
import 'package:music/src/state/lyric_controller.dart';
import 'package:music/src/state/player_controller.dart';
import 'package:music/src/utils/lrc_parser.dart';

class _FakeProcess implements PluginProcessHandle {
  _FakeProcess(this.handler);
  final Future<Object?> Function(String, Map<String, Object?>?) handler;

  @override
  Future<Object?> call(String method,
          [Map<String, Object?>? params,
          Duration timeout = const Duration(seconds: 30)]) =>
      handler(method, params);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeSource implements MusicSource {
  @override
  String get id => 'fake';
  @override
  String get displayName => 'fake';
  @override
  String get version => '1.0';
  @override
  Set<String> get capabilities => const {};
  @override
  bool get hasSession => false;
  @override
  bool supports(String capability) => false;
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => PlatformShell.debugOverride(NoopShell()));

  group('YRC 解析与逐字进度', () {
    const yrc = '[12580,3470](12580,250,0)难(12830,300,0)以(13130,370,0)忘'
        '(13500,430,0)记(13930,570,0)初(14500,280,0)次(14780,300,0)见'
        '(15080,970,0)你\n';
    const lrc = '[00:12.570]难以忘记初次见你\n';

    test('解析 YRC 行起始/时长与逐字时间戳，并合并译文/罗马音', () {
      final lines = LrcParser.parseLyrics(
        lrc: lrc,
        yrc: yrc,
        ytlrc: '[00:12.580]难以忘记初次见你（译）\n',
        yromalrc: '[00:12.580]nan yi wang ji\n',
      );
      expect(lines, hasLength(1));
      final line = lines.single;
      expect(line.text, '难以忘记初次见你');
      expect(line.time, const Duration(milliseconds: 12580));
      expect(line.duration, const Duration(milliseconds: 3470));
      expect(line.translation, '难以忘记初次见你（译）');
      expect(line.romaji, 'nan yi wang ji');
      expect(line.words, hasLength(8));
      expect(line.words.first.start, const Duration(milliseconds: 12580));
      expect(line.words.first.duration, const Duration(milliseconds: 250));
      expect(line.words.first.text, '难');
      expect(line.words.last.end, const Duration(milliseconds: 16050));
    });

    test('逐字进度按当前播放位置查词时间戳，而不是整行线性估算', () {
      final line = LrcParser.parseLyrics(lrc: lrc, yrc: yrc).single;
      // 第 3 个字「忘」开始：前 2 字已唱 = 2/8。
      expect(
        LrcParser.lineProgress([line], 0, const Duration(milliseconds: 13130)),
        closeTo(2 / 8, 1e-6),
      );
      // 「忘」唱到一半（13130 + 370/2 = 13315）：(2 + 0.5)/8。
      expect(
        LrcParser.lineProgress([line], 0, const Duration(milliseconds: 13315)),
        closeTo(2.5 / 8, 1e-6),
      );
      // 线性估算在 13315 会得到 (13315-12580)/(12580+3470-12580) ≈ 0.212；
      // 逐字进度为 0.3125，两者明显不同，证明不再按整行摊进度。
      expect(
        LrcParser.lineProgress([line], 0, const Duration(milliseconds: 13315)),
        isNot(closeTo((13315 - 12580) / 3470, 0.02)),
      );
      // 最后一个字唱完 = 1.0。
      expect(
        LrcParser.lineProgress([line], 0, const Duration(milliseconds: 17000)),
        1.0,
      );
    });

    test('词间停顿保持边界进度，长音在词内推进', () {
      const pauseYrc = '[1000,2000](1000,300,0)你(1700,1000,0)好\n';
      final line = LrcParser.parseYrc(pauseYrc).single;
      // 停顿区（1300~1700）：整行线性会继续走，逐字进度应停在 0.5。
      expect(line.progressAt(const Duration(milliseconds: 1500)),
          closeTo(0.5, 1e-6));
      // 「好」持续 1 秒，800ms 时在第二字内推进到 0.5 + 0.4 = 0.9。
      expect(line.progressAt(const Duration(milliseconds: 2500)),
          closeTo(0.9, 1e-6));
      expect(line.progressAt(const Duration(milliseconds: 2700)), 1.0);
    });

    test('英文逐词 YRC：保留词间空格并按字符权重推进到词边界', () {
      const enYrc = '[11820,2220](11820,120,0)The (11940,420,0)club '
          '(12360,240,0)isn\'t\n';
      final line = LrcParser.parseYrc(enYrc).single;
      expect(line.text, "The club isn't");
      expect(
          line.words.map((w) => w.text).toList(), ['The ', 'club ', "isn't"]);
      // 共 14 字符（The_4 + club_5 + isn't_5）。
      expect(line.progressAt(const Duration(milliseconds: 11940)),
          closeTo(4 / 14, 1e-6));
      expect(line.progressAt(const Duration(milliseconds: 12360)),
          closeTo(9 / 14, 1e-6));
      expect(line.progressAt(const Duration(milliseconds: 12150)),
          closeTo((4 + 5 * 0.5) / 14, 1e-6));
    });

    test('翻译优先用 ytlrc；缺失时回退 tlyric 并容忍行起点偏差', () {
      const y = '[830,4980](830,380,0)夢(1210,330,0)な\n';
      final withYt = LrcParser.parseLyrics(
        lrc: '[00:00.851]夢な\n',
        translated: '[00:00.851]如果这一切都是梦境\n',
        yrc: y,
        ytlrc: '[00:00.830]如果这一切都是梦境（Y）\n',
      ).single;
      expect(withYt.translation, '如果这一切都是梦境（Y）');

      final fallback = LrcParser.parseLyrics(
        lrc: '[00:00.851]夢な\n',
        translated: '[00:01.110]普通译文（偏差 280ms）\n',
        yrc: y,
      ).single;
      expect(fallback.translation, '普通译文（偏差 280ms）');
    });

    test('无 YRC 时当前行整句高亮，不再按整行时长匀速估算', () {
      final lines = LrcParser.parseWithTranslation(
        '[00:10.000]第一句\n[00:14.000]第二句\n',
        '',
      );
      expect(lines.first.hasWordTiming, isFalse);
      // 行中、行尾都直接整句亮色，不产生半截进度。
      expect(
        LrcParser.lineProgress(lines, 0, const Duration(seconds: 11)),
        1.0,
      );
      expect(
        LrcParser.lineProgress(lines, 0, const Duration(seconds: 12)),
        1.0,
      );
      expect(
        LrcParser.lineProgress(lines, 0, const Duration(milliseconds: 13999)),
        1.0,
      );
      // 尚未进入第一句时仍是 0，未唱行不会被提前点亮。
      expect(
        LrcParser.lineProgress(lines, -1, const Duration(seconds: 9)),
        0.0,
      );
      expect(lines, hasLength(2));
    });

    test('YRC 只返回部分行时：有逐词的行按词推进，其余无逐词行整句高亮', () {
      final lines = LrcParser.parseLyrics(
        lrc: '[00:10.000]第一句\n[00:14.000]第二句\n',
        yrc: '[10000,1500](10000,500,0)第(10500,500,0)一(11000,500,0)句\n',
      );
      expect(lines, hasLength(2));
      expect(lines[0].hasWordTiming, isTrue);
      expect(
        LrcParser.lineProgress(lines, 0, const Duration(milliseconds: 10750)),
        closeTo(0.5, 1e-6),
      );
      expect(lines[1].hasWordTiming, isFalse);
      expect(lines[1].text, '第二句');
      expect(
        LrcParser.lineProgress(lines, 1, const Duration(milliseconds: 15000)),
        1.0,
      );
    });
  });

  group('协议字段与控制器', () {
    test('SourceLyric 默认 yrc 为空，isEmpty 同时看 lrc 与 yrc', () {
      const plain = SourceLyric(lrc: '[00:01.00] hi');
      expect(plain.yrc, '');
      expect(plain.ytlrc, '');
      expect(plain.yromalrc, '');
      expect(plain.isEmpty, isFalse);
      expect(const SourceLyric(yrc: '[0,100](0,100,0)hi').isEmpty, isFalse);
      expect(const SourceLyric().isEmpty, isTrue);
    });

    test('PluginMusicSource.lyric 透传 yrc / ytlrc / yromalrc', () async {
      final source = PluginMusicSource(
        manifestId: 'netease',
        displayName: '网易云',
        version: '1.0',
        capabilities: const {'lyric'},
        process: _FakeProcess((method, params) async {
          expect(method, 'lyric.get');
          return {
            'lrc': '[00:01.00]你好\n',
            'translated': '',
            'romaji': '',
            'yrc': '[1000,500](1000,250,0)你(1250,250,0)好\n',
            'ytlrc': '[00:01.00]hello\n',
            'yromalrc': '',
            'message': '',
          };
        }),
      );
      final l = await source.lyric(1);
      expect(l.yrc, contains('(1000,250,0)你'));
      expect(l.ytlrc, '[00:01.00]hello\n');
      expect(l.yromalrc, '');
    });

    test('旧插件不返回 YRC 字段时保持空串，不抛异常', () async {
      final source = PluginMusicSource(
        manifestId: 'legacy',
        displayName: 'old',
        version: '1.0',
        capabilities: const {'lyric'},
        process: _FakeProcess((_, __) async => {'lrc': '[00:01.00]hi'}),
      );
      final l = await source.lyric(1);
      expect(l.yrc, '');
      expect(l.ytlrc, '');
      expect(l.yromalrc, '');
      expect(l.lrc, '[00:01.00]hi');
    });

    test('LyricController.lineProgress 使用逐字时间戳（含歌词偏移）', () {
      final api = _FakeSource();
      final player = PlayerController(api);
      final lyric = LyricController(api, player);
      addTearDown(() {
        lyric.dispose();
        player.dispose();
      });
      lyric.lines = LrcParser.parseLyrics(
        lrc: '[00:12.570]难以忘记初次见你\n',
        yrc: '[12580,3470](12580,250,0)难(12830,300,0)以(13130,370,0)忘'
            '(13500,430,0)记(13930,570,0)初(14500,280,0)次(14780,300,0)见'
            '(15080,970,0)你\n',
      );
      lyric.index = 0;
      lyric.offsetMs = 0;
      expect(
        lyric.lineProgress(const Duration(milliseconds: 13315)),
        closeTo(2.5 / 8, 1e-6),
      );
    });

    test('LyricController.lineProgress 对无逐词行返回 1 整句高亮', () {
      final api = _FakeSource();
      final player = PlayerController(api);
      final lyric = LyricController(api, player);
      addTearDown(() {
        lyric.dispose();
        player.dispose();
      });
      lyric.lines = LrcParser.parse('[00:10.000]第一句\n[00:14.000]第二句\n');
      lyric.index = 0;
      lyric.offsetMs = 0;
      expect(
        lyric.lineProgress(const Duration(seconds: 12)),
        1.0,
      );
    });
  });
}
