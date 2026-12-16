// 本地曲目详情面板测试（续82）：文案与回调、导航按钮、空路径守卫、窄屏滚动、golden。

import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:music/src/library/local_track.dart';
import 'package:music/src/ui/track_info_sheet.dart';

Future<void> _loadFont(String family, String path) async {
  final f = File(path);
  if (!f.existsSync()) throw StateError('字体不存在：$path');
  final bytes = await f.readAsBytes();
  final loader = FontLoader(family)
    ..addFont(Future.value(ByteData.sublistView(bytes)));
  await loader.load();
}

const _track = LocalTrack(
  path: r'D:\Music\夜航\02 - 夜航.flac',
  title: '夜航',
  artists: ['林火'],
  album: '夜航',
  albumArtist: '林火',
  genre: '民谣',
  trackNo: 2,
  discNo: 1,
  year: 2026,
  durationMs: 245000,
  bitrate: 890000,
  sampleRate: 44100,
  channels: 2,
  sizeBytes: 4823040,
  modifiedMs: 1797414000000,
  hasLyrics: true,
);

Widget _host(TrackInfoPanel panel) => MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        useMaterial3: true,
        fontFamily: 'TestCN',
        colorSchemeSeed: const Color(0xFF6750A4),
      ),
      home: Scaffold(
        backgroundColor: const Color(0xFFEADDFF),
        body: panel,
      ),
    );

void main() {
  setUpAll(() async {
    await _loadFont('TestCN', r'C:\Windows\Fonts\Deng.ttf');
    await _loadFont(
      'MaterialIcons',
      r'C:\Users\Admin\Downloads\music\程序\data\flutter_assets\fonts\MaterialIcons-Regular.otf',
    );
  });

  testWidgets('完整曲目：标签/音频/路径都在，三个文件回调可触发并显示反馈',
      (tester) async {
    String? copiedPath;
    String? copiedAll;
    String? openedFolder;
    await tester.pumpWidget(_host(TrackInfoPanel(
      track: _track,
      onCopyPath: (t) async {
        copiedPath = t;
        return '已复制文件路径';
      },
      onCopyAll: (t) async {
        copiedAll = t;
        return '已复制完整歌曲信息';
      },
      onOpenFolder: (f) async {
        openedFolder = f;
        return '已打开所在文件夹';
      },
    )));
    expect(find.text('歌曲信息'), findsOneWidget);
    expect(find.text('夜航'), findsWidgets);
    expect(find.text('林火 / 未知歌手'), findsNothing);
    expect(find.textContaining('林火 · 本地文件'), findsOneWidget);
    expect(find.text('基本信息'), findsOneWidget);
    expect(find.text('音频与文件'), findsOneWidget);
    expect(find.text('FLAC'), findsOneWidget);
    expect(find.text('890 kbps'), findsOneWidget);
    expect(find.text('44.1 kHz'), findsOneWidget);
    expect(find.text('4.6 MB'), findsOneWidget);
    expect(find.text('有可用歌词'), findsOneWidget);
    expect(find.text('文件路径'), findsOneWidget);
    expect(find.text(r'D:\Music\夜航\02 - 夜航.flac'), findsOneWidget);
    expect(find.text('复制文件路径'), findsOneWidget);
    expect(find.text('打开所在文件夹'), findsOneWidget);
    expect(find.text('复制完整歌曲信息'), findsOneWidget);

    await tester.tap(find.text('复制文件路径'));
    await tester.pump();
    expect(copiedPath, r'D:\Music\夜航\02 - 夜航.flac');
    expect(find.text('已复制文件路径'), findsOneWidget);

    await tester.tap(find.text('复制完整歌曲信息'));
    await tester.pump();
    expect(copiedAll, contains('歌曲名：夜航'));
    expect(copiedAll, contains('文件路径：D:\\Music\\夜航\\02 - 夜航.flac'));
    expect(find.text('已复制完整歌曲信息'), findsOneWidget);

    await tester.tap(find.text('打开所在文件夹'));
    await tester.pump();
    expect(openedFolder, r'D:\Music\夜航');
    expect(find.text('已打开所在文件夹'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('查看本地专辑 / 歌手：有回调才出现，点击各触发一次', (tester) async {
    var album = 0;
    var artist = 0;
    await tester.pumpWidget(_host(TrackInfoPanel(track: _track)));
    expect(find.text('查看本地专辑'), findsNothing);
    expect(find.text('查看本地歌手'), findsNothing);

    await tester.pumpWidget(_host(TrackInfoPanel(
      track: _track,
      onViewAlbum: () => album++,
      onViewArtist: () => artist++,
    )));
    expect(find.text('查看本地专辑'), findsOneWidget);
    expect(find.text('查看本地歌手'), findsOneWidget);
    await tester.tap(find.text('查看本地专辑'));
    await tester.pump();
    await tester.tap(find.text('查看本地歌手'));
    await tester.pump();
    expect(album, 1);
    expect(artist, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('空路径：复制路径给提示且不调回调', (tester) async {
    var copied = 0;
    await tester.pumpWidget(_host(TrackInfoPanel(
      track: const LocalTrack(path: '', title: ''),
      onCopyPath: (_) async {
        copied++;
        return '不该被调用';
      },
    )));
    expect(find.text('未知歌手 · 本地文件'), findsOneWidget);
    await tester.tap(find.text('复制文件路径'));
    await tester.pump();
    expect(copied, 0);
    expect(find.text('没有可复制的文件路径'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('320×480 窄屏不溢出且内容可滚动', (tester) async {
    tester.view.physicalSize = const Size(320, 480);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(_host(TrackInfoPanel(track: _track)));
    await tester.pumpAndSettle();
    expect(find.byType(SingleChildScrollView), findsOneWidget);
    await tester.drag(find.byType(SingleChildScrollView), const Offset(0, -160));
    await tester.pumpAndSettle();
    expect(find.text('复制文件路径'), findsOneWidget);
    expect(find.text('打开所在文件夹'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('golden：本地曲目详情面板', (tester) async {
    tester.view.physicalSize = const Size(640, 1080);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(_host(TrackInfoPanel(track: _track)));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile('goldens/track_info_panel.png'),
    );
  });
}