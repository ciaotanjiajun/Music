import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:music/src/framework/source/music_source.dart';
import 'package:music/src/models/models.dart';
import 'package:music/src/state/mv_availability.dart';
import 'package:music/src/ui/song_tags.dart';

class _TagFakeSource implements MusicSource {
  @override
  String get id => 'demo';

  @override
  String get displayName => '测试源';

  @override
  String get version => '1.0.0';

  @override
  Set<String> get capabilities => const {};

  @override
  bool supports(String capability) => false;

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

Future<void> _pumpSurface(
  WidgetTester tester, {
  required Widget child,
  required Brightness brightness,
  double textScale = 1.0,
  double width = 360,
  MusicSource? source,
}) async {
  final scheme = ColorScheme.fromSeed(
    seedColor: const Color(0xFF8B5CF6),
    brightness: brightness,
  );
  final app = MaterialApp(
    theme: ThemeData(colorScheme: scheme, useMaterial3: true),
    builder: (context, home) => MediaQuery(
      data: MediaQuery.of(context).copyWith(
        textScaler: TextScaler.linear(textScale),
      ),
      child: home!,
    ),
    home: Scaffold(
      body: Center(
        child: SizedBox(width: width, child: child),
      ),
    ),
  );
  await tester.pumpWidget(
    source == null
        ? app
        : Provider<MusicSource>.value(value: source, child: app),
  );
  await tester.pump();
}

void _expectLabelCentered(
  WidgetTester tester,
  Finder chipFinder,
  String label, {
  String reason = '',
}) {
  final chipRect = tester.getRect(chipFinder);
  final labelRect = tester.getRect(
    find.descendant(of: chipFinder, matching: find.text(label)),
  );
  expect(chipRect.height, closeTo(16, 0.01), reason: '$reason 胶囊高度应为 16dp');
  expect(
    (labelRect.center.dy - chipRect.center.dy).abs(),
    lessThanOrEqualTo(0.5),
    reason: '$reason 标签文字中心应与胶囊中心垂直对齐',
  );
  expect(labelRect.top, greaterThanOrEqualTo(chipRect.top - 0.01),
      reason: '$reason 文字顶部不能超出胶囊');
  expect(labelRect.bottom, lessThanOrEqualTo(chipRect.bottom + 0.01),
      reason: '$reason 文字底部不能超出胶囊');
}

void _expectTitleAligned(
  WidgetTester tester, {
  required Key rowKey,
  required String name,
  required List<String> labels,
}) {
  final row = find.byKey(rowKey);
  expect(row, findsOneWidget);
  final nameRect = tester.getRect(
    find.descendant(of: row, matching: find.text(name)),
  );
  for (final label in labels) {
    final labelFinder = find.descendant(of: row, matching: find.text(label));
    expect(labelFinder, findsOneWidget, reason: '缺少标签 $label');
    final chipFinder =
        find.ancestor(of: labelFinder, matching: find.byType(Chip)).first;
    final chipRect = tester.getRect(chipFinder);
    final labelRect = tester.getRect(labelFinder);
    expect(chipRect.height, closeTo(16, 0.01));
    expect(
      (labelRect.center.dy - chipRect.center.dy).abs(),
      lessThanOrEqualTo(0.5),
      reason: '$label 文字应与胶囊中心对齐',
    );
    expect(
      (chipRect.center.dy - nameRect.center.dy).abs(),
      lessThanOrEqualTo(0.5),
      reason: '$label 标签中线应与歌名中线对齐',
    );
    expect(chipRect.top, greaterThanOrEqualTo(nameRect.top - 0.01),
        reason: '$label 标签不能高于歌名顶部');
    expect(chipRect.bottom, lessThanOrEqualTo(nameRect.bottom + 0.01),
        reason: '$label 标签不能低于歌名底部');
  }
}

Song _song(
  int id,
  String name, {
  List<String> tags = const [],
  int mvId = 0,
  String sourceId = '',
}) =>
    Song(
      id: id,
      name: name,
      artists: const [],
      album: '专辑',
      coverUrl: '',
      durationMs: 180000,
      tags: tags,
      mvId: mvId,
      sourceId: sourceId,
    );

void main() {
  setUp(MvAvailability.instance.clear);
  tearDown(MvAvailability.instance.clear);

  testWidgets('全部普通标签文字在 16dp 胶囊内垂直居中，明暗主题与 1.3 倍字体一致', (tester) async {
    const tags = [
      'original',
      'vip',
      'sq',
      'hires',
      'exclusive',
      'paid',
      'cover',
    ];
    const labels = ['原曲', 'VIP', 'SQ', 'Hi-Res', '独家', '付费', '翻唱'];
    final song = _song(1, '标签测试歌曲', tags: tags);

    for (final brightness in Brightness.values) {
      for (final scale in [1.0, 1.3]) {
        await _pumpSurface(
          tester,
          brightness: brightness,
          textScale: scale,
          width: 360,
          child: Center(
            child: SongTags(song: song, max: tags.length),
          ),
        );
        expect(tester.takeException(), isNull);
        for (final label in labels) {
          final chip = find
              .ancestor(of: find.text(label), matching: find.byType(Chip))
              .first;
          _expectLabelCentered(
            tester,
            chip,
            label,
            reason: '$brightness ${scale}x',
          );
        }
      }
    }
  });

  testWidgets('播放页、列表、队列与歌单详情 SongTitle 标签中线与歌名对齐且不越界', (tester) async {
    for (final brightness in Brightness.values) {
      for (final scale in [1.0, 1.3]) {
        for (final width in [320.0, 390.0, 800.0]) {
          final scheme = ColorScheme.fromSeed(
            seedColor: const Color(0xFF8B5CF6),
            brightness: brightness,
          );
          final textTheme = ThemeData(
            colorScheme: scheme,
            useMaterial3: true,
          ).textTheme;
          final suffix = '${brightness.name}-$scale-$width';
          final playbackName = '播放页歌名-$suffix';
          final miniName = '迷你播放条-$suffix';
          final listName = '歌单列表-$suffix';
          final queueName = '播放队列-$suffix';
          final searchName = '搜索结果-$suffix';

          await _pumpSurface(
            tester,
            brightness: brightness,
            textScale: scale,
            width: width,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                SongTitle(
                  key: const ValueKey('playback'),
                  song: _song(
                    11,
                    playbackName,
                    tags: const ['vip', 'sq', 'hires'],
                  ),
                  style: textTheme.titleLarge?.copyWith(
                    fontSize: 19,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                SongTitle(
                  key: const ValueKey('mini'),
                  song: _song(
                    12,
                    miniName,
                    tags: const ['vip', 'sq', 'hires'],
                  ),
                  style: TextStyle(
                    color: scheme.onSurface,
                    fontSize: 17,
                    height: 1.25,
                    fontWeight: FontWeight.w600,
                    letterSpacing: -0.1,
                  ),
                ),
                ListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  title: SongTitle(
                    key: const ValueKey('list'),
                    song: _song(
                      13,
                      listName,
                      tags: const ['original', 'vip', 'sq'],
                    ),
                  ),
                ),
                SongTitle(
                  key: const ValueKey('queue'),
                  song: _song(
                    14,
                    queueName,
                    tags: const ['exclusive', 'paid', 'cover'],
                  ),
                  style: const TextStyle(
                    fontSize: 14.5,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                ListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  title: SongTitle(
                    key: const ValueKey('search'),
                    song: _song(
                      15,
                      searchName,
                      tags: const ['vip', 'sq', 'hires'],
                    ),
                    style: const TextStyle(fontWeight: FontWeight.w500),
                  ),
                ),
              ],
            ),
          );
          expect(tester.takeException(), isNull,
              reason: '$brightness ${scale}x $width 不应溢出');
          _expectTitleAligned(
            tester,
            rowKey: const ValueKey('playback'),
            name: playbackName,
            labels: const ['VIP', 'SQ', 'Hi-Res'],
          );
          _expectTitleAligned(
            tester,
            rowKey: const ValueKey('mini'),
            name: miniName,
            labels: const ['VIP', 'SQ', 'Hi-Res'],
          );
          _expectTitleAligned(
            tester,
            rowKey: const ValueKey('list'),
            name: listName,
            labels: const ['原曲', 'VIP', 'SQ'],
          );
          _expectTitleAligned(
            tester,
            rowKey: const ValueKey('queue'),
            name: queueName,
            labels: const ['独家', '付费', '翻唱'],
          );
          _expectTitleAligned(
            tester,
            rowKey: const ValueKey('search'),
            name: searchName,
            labels: const ['VIP', 'SQ', 'Hi-Res'],
          );
        }
      }
    }
  });

  testWidgets('长歌名省略号下 SongTitle 标签仍居中且不裁切', (tester) async {
    const longName = '这是一首非常非常非常非常非常非常非常非常长的歌曲名称用于验证省略号';
    for (final brightness in Brightness.values) {
      for (final scale in [1.0, 1.3]) {
        await _pumpSurface(
          tester,
          brightness: brightness,
          textScale: scale,
          width: 320,
          child: SongTitle(
            key: const ValueKey('long-name'),
            song: _song(
              21,
              longName,
              tags: const ['vip', 'sq', 'hires'],
            ),
            style: const TextStyle(fontSize: 16),
          ),
        );
        expect(tester.takeException(), isNull);
        final paragraph = tester.renderObject<RenderParagraph>(
          find.text(longName),
        );
        expect(paragraph.didExceedMaxLines, isTrue);
        _expectTitleAligned(
          tester,
          rowKey: const ValueKey('long-name'),
          name: longName,
          labels: const ['VIP', 'SQ', 'Hi-Res'],
        );
      }
    }
  });

  testWidgets('MV ActionChip 与 VIP、SQ、Hi-Res 和歌名中线对齐，320dp 与 1.3 倍字体不溢出',
      (tester) async {
    MvAvailability.instance.remember(
      'demo',
      77,
      const SourceMv(
        id: 77,
        name: '测试 MV',
        artistName: '测试歌手',
        url: 'https://example.com/demo-mv.mp4',
      ),
    );
    const name = '带 MV 徽标的长歌曲名称用于验证窄屏省略与对齐';
    final song = _song(
      31,
      name,
      tags: const ['vip', 'sq', 'hires'],
      mvId: 77,
      sourceId: 'demo',
    );

    for (final brightness in Brightness.values) {
      for (final scale in [1.0, 1.3]) {
        await _pumpSurface(
          tester,
          brightness: brightness,
          textScale: scale,
          width: 320,
          source: _TagFakeSource(),
          child: SongTitle(
            key: const ValueKey('mv-title'),
            song: song,
            style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
          ),
        );
        await tester.pump();
        expect(tester.takeException(), isNull);
        expect(find.byType(ActionChip), findsOneWidget);
        final row = find.byKey(const ValueKey('mv-title'));
        for (final label in ['VIP', 'SQ', 'Hi-Res']) {
          final labelFinder =
              find.descendant(of: row, matching: find.text(label));
          final chipFinder =
              find.ancestor(of: labelFinder, matching: find.byType(Chip)).first;
          final chipRect = tester.getRect(chipFinder);
          final nameRect = tester.getRect(
            find.descendant(of: row, matching: find.text(name)),
          );
          expect(
            (chipRect.center.dy - nameRect.center.dy).abs(),
            lessThanOrEqualTo(0.5),
            reason: '$label 标签应与歌名中线对齐',
          );
          _expectLabelCentered(tester, chipFinder, label);
        }
        final mvChip = find.byType(ActionChip);
        final nameRect = tester.getRect(
          find.descendant(of: row, matching: find.text(name)),
        );
        final mvRect = tester.getRect(mvChip);
        expect((mvRect.center.dy - nameRect.center.dy).abs(),
            lessThanOrEqualTo(0.5));
        expect(mvRect.top, greaterThanOrEqualTo(nameRect.top - 0.01));
        expect(mvRect.bottom, lessThanOrEqualTo(nameRect.bottom + 0.01));
        _expectLabelCentered(tester, mvChip, 'MV',
            reason: '$brightness ${scale}x');
      }
    }
  });
}
