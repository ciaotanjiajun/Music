import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:music/src/framework/source/music_source.dart';
import 'package:music/src/models/models.dart';
import 'package:music/src/ui/song_artists_text.dart';
import 'package:music/src/ui/song_sheets.dart';

class _FakeWikiSource implements MusicSource {
  _FakeWikiSource(this.wiki);
  final SourceSongWiki wiki;

  @override
  bool get hasSession => false;

  @override
  Future<SourceSongWiki> songWiki(int id) async => wiki;

  @override
  @override
  bool supports(String capability) => true;

  dynamic noSuchMethod(Invocation invocation) => null;
}

void main() {
  testWidgets('歌曲百科面板：统一信息行展示，歌手/专辑改为可点软链接', (tester) async {
    tester.view.physicalSize = const Size(392, 873);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    const song = Song(
      id: 1330348068,
      name: '晴天',
      artists: ['周杰伦'],
      artistIds: [6452],
      album: '叶惠美',
      albumId: 18905,
      coverUrl: '',
      durationMs: 269000,
    );
    final api = _FakeWikiSource(const SourceSongWiki(
      sections: [
        SourceSongWikiSection(title: '曲风', values: ['流行', '摇滚']),
        SourceSongWikiSection(title: '语种', values: ['日语']),
      ],
    ));
    await tester.pumpWidget(MultiProvider(
      providers: [Provider<MusicSource>.value(value: api)],
      child: MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: ElevatedButton(
                onPressed: () => showSongInfo(context, song),
                child: const Text('打开'),
              ),
            ),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();
    expect(find.text('歌曲百科'), findsOneWidget);
    expect(find.text('曲风'), findsOneWidget);
    expect(find.text('流行 / 摇滚'), findsOneWidget);
    expect(find.text('语种'), findsOneWidget);
    expect(find.text('日语'), findsOneWidget);
    expect(find.text('基本信息'), findsOneWidget);
    // 歌手 / 专辑改为行内软链接，不再有底部大按钮。
    expect(find.text('查看歌手'), findsNothing);
    expect(find.text('查看专辑'), findsNothing);
    expect(find.byType(SongArtistsText), findsOneWidget);
    // 歌手改为行内逐人软链接，不再整行挂箭头；只剩专辑行保留箭头。
    expect(find.byIcon(Icons.chevron_right_rounded), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('歌曲百科面板：接口无数据时显示兜底文案', (tester) async {
    tester.view.physicalSize = const Size(392, 873);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    const song = Song(
      id: 42,
      name: '空百科歌曲',
      artists: ['测试歌手'],
      album: '测试专辑',
      coverUrl: '',
      durationMs: 180000,
    );
    final api = _FakeWikiSource(const SourceSongWiki());
    await tester.pumpWidget(MultiProvider(
      providers: [Provider<MusicSource>.value(value: api)],
      child: MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: ElevatedButton(
                onPressed: () => showSongInfo(context, song),
                child: const Text('打开'),
              ),
            ),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();
    expect(find.text('该歌曲暂无百科资料'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('歌曲百科面板避开顶部状态栏：拖拽把手落进安全区下方', (tester) async {
    tester.view.physicalSize = const Size(392, 873);
    tester.view.devicePixelRatio = 1.0;
    tester.view.padding = const FakeViewPadding(top: 48);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPadding);

    const song = Song(
      id: 1330348068,
      name: '晴天',
      artists: ['周杰伦'],
      album: '叶惠美',
      albumId: 18905,
      coverUrl: '',
      durationMs: 269000,
    );
    final api = _FakeWikiSource(const SourceSongWiki());
    await tester.pumpWidget(MultiProvider(
      providers: [Provider<MusicSource>.value(value: api)],
      child: MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: ElevatedButton(
                onPressed: () => showSongInfo(context, song),
                child: const Text('打开'),
              ),
            ),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();
    final top = tester.getTopLeft(find.byType(BottomSheet)).dy;
    expect(top, greaterThanOrEqualTo(48));
    expect(tester.takeException(), isNull);
  });
}
