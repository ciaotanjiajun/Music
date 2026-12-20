import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:music/src/framework/source/music_source.dart';
import 'package:music/src/models/models.dart';
import 'package:music/src/ui/playlist_detail_page.dart';

/// 只提供歌单详情的假源：详情曲目按构造时给的 [tracks] 返回。
class _DetailFakeSource implements MusicSource {
  _DetailFakeSource(this.playlist, this.tracks);

  final Playlist playlist;
  final List<Song> tracks;

  @override
  String get id => 'demo';

  @override
  String get displayName => '演示插件';

  @override
  Set<String> get capabilities => const {};

  @override
  bool get hasSession => false;

  @override
  bool supports(String capability) => false;

  @override
  Future<SourcePlaylistDetail> playlistDetail(int id) async =>
      SourcePlaylistDetail(info: playlist, tracks: tracks);

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

Song _song(int i) => Song(
      id: i,
      name: '歌曲 $i',
      artists: const ['测试歌手'],
      album: '测试专辑',
      coverUrl: '',
      durationMs: 200000,
    );

Playlist _playlist({required int trackCount, String creatorName = '哔哩哔哩'}) =>
    Playlist(
      id: 1,
      name: '音乐榜',
      coverUrl: '',
      trackCount: trackCount,
      creatorName: creatorName,
      subscribed: false,
    );

Widget _app(Playlist playlist, List<Song> tracks) => Provider<MusicSource>.value(
      value: _DetailFakeSource(playlist, tracks),
      child: MaterialApp(home: PlaylistDetailPage(playlist: playlist)),
    );

void main() {
  testWidgets('榜单详情页头部与曲目列表留出间距，滚动裁切不贴「播放全部」', (tester) async {
    final playlist = _playlist(trackCount: 0);
    final tracks = [for (var i = 1; i <= 12; i++) _song(i)];
    await tester.pumpWidget(_app(playlist, tracks));
    await tester.pumpAndSettle();

    final button = tester.getRect(find.widgetWithText(FilledButton, '播放全部'));
    final list = tester.getRect(find.byType(ListView));
    final firstTile = tester.getRect(find.byType(ListTile).first);

    // 列表视口顶在按钮下方至少 16（头部底 16），首行在按钮下方至少 28（+列表顶 12）。
    expect(list.top - button.bottom, greaterThanOrEqualTo(16));
    expect(firstTile.top - button.bottom, greaterThanOrEqualTo(28));

    // 往上滚 40 后列表在自身视口顶部被裁切，裁切边界仍在按钮下方，不会压住按钮。
    await tester.drag(find.byType(ListView), const Offset(0, -40));
    await tester.pumpAndSettle();
    final buttonAfter = tester.getRect(find.widgetWithText(FilledButton, '播放全部'));
    final listAfter = tester.getRect(find.byType(ListView));
    expect(listAfter.top - buttonAfter.bottom, greaterThanOrEqualTo(16));
    expect(tester.takeException(), isNull);
  });

  testWidgets('trackCount 为 0 时用实际加载曲目数兜底，不出现「0 首」', (tester) async {
    final playlist = _playlist(trackCount: 0);
    await tester.pumpWidget(_app(playlist, [_song(1), _song(2), _song(3)]));
    await tester.pumpAndSettle();

    expect(find.text('3 首 | 哔哩哔哩'), findsOneWidget);
    expect(find.textContaining('0 首'), findsNothing);
  });

  testWidgets('trackCount 大于 0 时沿用歌单自带数量', (tester) async {
    final playlist = _playlist(trackCount: 10, creatorName: '网易云音乐');
    await tester.pumpWidget(_app(playlist, [_song(1), _song(2)]));
    await tester.pumpAndSettle();

    expect(find.text('10 首 | 网易云音乐'), findsOneWidget);
  });

  testWidgets('创建者名称为空时只显示曲目数，不留裸竖线', (tester) async {
    final playlist = _playlist(trackCount: 0, creatorName: '');
    await tester.pumpWidget(_app(playlist, [_song(1), _song(2)]));
    await tester.pumpAndSettle();

    expect(find.text('2 首'), findsOneWidget);
    expect(find.textContaining('|'), findsNothing);
  });
}