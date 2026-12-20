import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:music/src/framework/source/music_source.dart';
import 'package:music/src/models/models.dart';
import 'package:music/src/ui/charts_page.dart';
import 'package:music/src/ui/playlist_detail_page.dart';

/// 只提供排行榜能力的假源：榜单列表与榜单详情按 [chartsData] 返回。
class _ChartsFakeSource implements MusicSource {
  _ChartsFakeSource(this.chartsData);

  final List<SourceChart> chartsData;

  @override
  String get id => 'demo';

  @override
  String get displayName => '演示插件';

  @override
  Set<String> get capabilities => const {'chart'};

  @override
  bool get hasSession => false;

  @override
  bool supports(String capability) => capabilities.contains(capability);

  @override
  Future<List<SourceChart>> charts() async => chartsData;

  @override
  Future<SourcePlaylistDetail> playlistDetail(int id) async {
    final info = chartsData
        .map((c) => c.playlist)
        .firstWhere((p) => p.id == id, orElse: () => chartsData.first.playlist);
    return SourcePlaylistDetail(info: info);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

Playlist _chart(int id, String name) => Playlist(
      id: id,
      name: name,
      coverUrl: '',
      trackCount: 0,
      creatorName: '',
      subscribed: false,
    );

Widget _app(MusicSource source) => Provider<MusicSource>.value(
      value: source,
      child: const MaterialApp(home: ChartsPage()),
    );

/// 只在 AppBar 标题里找文字：详情页头部还会再展示一次榜单名，避免误匹配。
Finder _appBarTitle(String text) =>
    find.descendant(of: find.byType(AppBar), matching: find.text(text));

void main() {
  testWidgets('只有一个榜单时直接进入榜单详情，标题用榜单名', (tester) async {
    final source = _ChartsFakeSource([
      SourceChart(playlist: _chart(101, '音乐榜'), updateFrequency: '每天更新'),
    ]);
    await tester.pumpWidget(_app(source));
    await tester.pumpAndSettle();

    // 不再停留在只有一张卡片的「排行榜」列表页。
    expect(find.byType(ChartsPage), findsNothing);
    expect(find.text('排行榜'), findsNothing);
    // 直接是榜单详情，标题就是这个榜单名。
    expect(find.byType(PlaylistDetailPage), findsOneWidget);
    expect(_appBarTitle('音乐榜'), findsOneWidget);
  });

  testWidgets('多个榜单时保留列表页，点卡片再进详情', (tester) async {
    final source = _ChartsFakeSource([
      SourceChart(playlist: _chart(1, '热歌榜')),
      SourceChart(playlist: _chart(2, '新歌榜')),
      SourceChart(playlist: _chart(3, '飙升榜')),
    ]);
    await tester.pumpWidget(_app(source));
    await tester.pumpAndSettle();

    expect(find.byType(ChartsPage), findsOneWidget);
    expect(find.text('排行榜'), findsOneWidget);
    expect(find.byType(PlaylistDetailPage), findsNothing);
    expect(find.text('热歌榜'), findsOneWidget);
    expect(find.text('新歌榜'), findsOneWidget);
    expect(find.text('飙升榜'), findsOneWidget);

    await tester.tap(find.text('新歌榜'));
    await tester.pumpAndSettle();

    expect(find.byType(PlaylistDetailPage), findsOneWidget);
    expect(_appBarTitle('新歌榜'), findsOneWidget);
  });

  testWidgets('榜单里 id 为 0 的无效项被过滤后再按数量判断', (tester) async {
    final source = _ChartsFakeSource([
      SourceChart(playlist: _chart(0, '占位')),
      SourceChart(playlist: _chart(9, '音乐榜')),
    ]);
    await tester.pumpWidget(_app(source));
    await tester.pumpAndSettle();

    expect(find.byType(ChartsPage), findsNothing);
    expect(find.byType(PlaylistDetailPage), findsOneWidget);
    expect(_appBarTitle('音乐榜'), findsOneWidget);
  });
}