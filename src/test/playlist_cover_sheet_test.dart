// 歌单封面面板测试（续81）：两种状态文案、回调、窄屏不溢出、golden。

import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:music/src/ui/playlist_cover_sheet.dart';

Future<void> _loadFont(String family, String path) async {
  final f = File(path);
  if (!f.existsSync()) throw StateError('字体不存在：$path');
  final bytes = await f.readAsBytes();
  final loader = FontLoader(family)
    ..addFont(Future.value(ByteData.sublistView(bytes)));
  await loader.load();
}

Widget _host(PlaylistCoverPanel panel) => MaterialApp(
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

  testWidgets('默认状态：只有选图，没有恢复默认；三个回调都能触发', (tester) async {
    var pick = 0;
    var clear = 0;
    var close = 0;
    await tester.pumpWidget(_host(PlaylistCoverPanel(
      name: '通勤',
      coverPath: '',
      hasCustomCover: false,
      onPick: () => pick++,
      onClear: () => clear++,
      onClose: () => close++,
    )));
    expect(find.text('歌单封面'), findsOneWidget);
    expect(find.text('通勤'), findsOneWidget);
    expect(find.text('还没有封面，默认显示占位图标'), findsOneWidget);
    expect(find.text('选择图片…'), findsOneWidget);
    expect(find.text('恢复默认封面'), findsNothing);

    await tester.tap(find.text('选择图片…'));
    await tester.pump();
    expect(pick, 1);

    await tester.tap(find.text('取消'));
    await tester.pump();
    expect(close, 1);
    expect(clear, 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets('自定义状态：显示更换图片与恢复默认，点恢复回调', (tester) async {
    var pick = 0;
    var clear = 0;
    await tester.pumpWidget(_host(PlaylistCoverPanel(
      name: '夜航',
      coverPath: '',
      hasCustomCover: true,
      onPick: () => pick++,
      onClear: () => clear++,
      onClose: () {},
    )));
    expect(find.text('正在使用自定义封面'), findsOneWidget);
    expect(find.text('更换图片…'), findsOneWidget);
    expect(find.text('恢复默认封面'), findsOneWidget);
    expect(find.text('选择图片…'), findsNothing);

    await tester.tap(find.text('恢复默认封面'));
    await tester.pump();
    expect(clear, 1);
    await tester.tap(find.text('更换图片…'));
    await tester.pump();
    expect(pick, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('320×640 窄屏不溢出且可滚动', (tester) async {
    await tester.binding.setSurfaceSize(const Size(320, 480));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(_host(PlaylistCoverPanel(
      name: '很长很长很长很长很长很长很长的歌单名',
      coverPath: '',
      hasCustomCover: true,
      onPick: () {},
      onClear: () {},
      onClose: () {},
    )));
    await tester.pumpAndSettle();
    expect(find.byType(SingleChildScrollView), findsOneWidget);
    await tester.drag(find.byType(SingleChildScrollView), const Offset(0, -120));
    await tester.pumpAndSettle();
    expect(find.text('取消'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('golden：歌单封面面板（自定义状态）', (tester) async {
    await tester.binding.setSurfaceSize(const Size(640, 560));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(_host(PlaylistCoverPanel(
      name: '夜航',
      coverPath: '',
      hasCustomCover: true,
      onPick: () {},
      onClear: () {},
      onClose: () {},
    )));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile('goldens/playlist_cover_panel.png'),
    );
  });
}