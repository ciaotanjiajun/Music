import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:music/src/models/models.dart';
import 'package:music/src/ui/song_artists_text.dart';

void main() {
  List<TextSpan> linksOf(RichText rich) {
    final links = <TextSpan>[];
    void visit(InlineSpan span) {
      if (span is! TextSpan) return;
      if (span.recognizer != null) links.add(span);
      for (final child in span.children ?? const <InlineSpan>[]) {
        visit(child);
      }
    }

    visit(rich.text);
    return links;
  }

  testWidgets('多歌手文本：每个歌手独立绑定自己的歌手 id', (tester) async {
    final taps = <String>[];
    const song = Song(
      id: 1,
      name: '合唱',
      artists: ['甲', '乙', '丙'],
      artistIds: [11, 22, 33],
      album: '',
      coverUrl: '',
      durationMs: 1000,
    );
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: SongArtistsText(
          song,
          onOpenArtist: (_, id, name) => taps.add('$id:$name'),
        ),
      ),
    ));
    final rich = tester.widget<RichText>(find.descendant(
        of: find.byType(SongArtistsText), matching: find.byType(RichText)));
    final links = linksOf(rich);
    expect(links.map((s) => s.text).toList(), ['甲', '乙', '丙']);
    for (final span in links) {
      (span.recognizer! as TapGestureRecognizer).onTap!();
    }
    expect(taps, ['11:甲', '22:乙', '33:丙']);
  });

  testWidgets('多歌手文本：未返回 id 的歌手不可点', (tester) async {
    final taps = <String>[];
    const song = Song(
      id: 2,
      name: '合唱',
      artists: ['甲', '乙'],
      artistIds: [11, 0],
      album: '',
      coverUrl: '',
      durationMs: 1000,
    );
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: SongArtistsText(
          song,
          onOpenArtist: (_, id, name) => taps.add('$id:$name'),
        ),
      ),
    ));
    final rich = tester.widget<RichText>(find.descendant(
        of: find.byType(SongArtistsText), matching: find.byType(RichText)));
    final links = linksOf(rich);
    expect(links.map((s) => s.text).toList(), ['甲']);
    (links.single.recognizer! as TapGestureRecognizer).onTap!();
    expect(taps, ['11:甲']);
  });
}
