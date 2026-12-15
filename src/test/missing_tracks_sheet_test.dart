// 失效条目清单 UI 自检（Flutter widget test）。
//
// 为什么需要它：这个清单回答的是「到底是哪几首不见了」，而它**只有一条入口**
// （歌单页头那行红字），真机上点不进去（不能注入点击）。所以只能靠 widget test
// 把三件事钉住：
// - 每一行给出「文件名 + 所在目录」，同一张专辑里 01.flac 撞名时还能分辨；
// - 数量文案与清单条数一致（说 3 首就必须列 3 行、按钮写「清理这 3 首」）；
// - 「重新定位」「清理」都真的回调，且重新定位成功后那一行**当场消失**、数量递减
//   （真机注入不了点击，这是唯一的可执行证据）。
//
// 跑法：
//   cd src && flutter test --no-pub --update-goldens test\missing_tracks_sheet_test.dart
//   cd src && flutter test --no-pub test\missing_tracks_sheet_test.dart

import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:music/src/ui/missing_tracks_sheet.dart';

Future<void> _loadFont(String family, String path) async {
  final f = File(path);
  if (!f.existsSync()) {
    throw StateError('字体不存在：$path');
  }
  final bytes = await f.readAsBytes();
  final loader = FontLoader(family)
    ..addFont(Future.value(ByteData.sublistView(bytes)));
  await loader.load();
}

Widget _harness(Widget child) => MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        useMaterial3: true,
        fontFamily: 'TestCN',
        colorSchemeSeed: const Color(0xFF6750A4),
      ),
      home: Scaffold(body: child),
    );

const _three = [
  r'D:\外置盘\专辑甲\01 第一首.flac',
  r'D:\外置盘\专辑甲\02 第二首.flac',
  r'E:\备份\Live\某现场.mp3',
];

void main() {
  setUpAll(() async {
    await _loadFont('TestCN', r'C:\Windows\Fonts\Deng.ttf');
    await _loadFont(
      'MaterialIcons',
      r'C:\Users\Admin\Downloads\music\程序\data\flutter_assets\fonts\MaterialIcons-Regular.otf',
    );
  });

  testWidgets('每行给文件名 + 目录，按钮数量与清单一致，点它真的回调', (tester) async {
    var cleaned = 0;
    await tester.pumpWidget(_harness(MissingTracksSheet(
      paths: _three,
      onRelink: (_) async => false,
      onRelinkMany: () async => const <String>[],
      onClean: () async => cleaned++,
    )));

    expect(find.text('3 首暂时找不到文件'), findsOneWidget);
    expect(find.text('01 第一首.flac'), findsOneWidget);
    expect(find.text(r'D:\外置盘\专辑甲'), findsNWidgets(2)); // 同专辑两首共用目录
    expect(find.text('某现场.mp3'), findsOneWidget);
    expect(find.text(r'E:\备份\Live'), findsOneWidget);
    expect(find.text('清理这 3 首'), findsOneWidget);
    expect(find.text('批量重新定位这 3 首…'), findsOneWidget);
    expect(find.text('重新定位'), findsNWidgets(3));

    await tester.tap(find.text('清理这 3 首'));
    await tester.pump();
    expect(cleaned, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('重新定位成功后该行消失、数量递减', (tester) async {
    final asked = <String>[];
    await tester.pumpWidget(_harness(MissingTracksSheet(
      paths: _three,
      onRelink: (old) async {
        asked.add(old);
        return true;
      },
      onClean: () async {},
    )));

    await tester.tap(find.text('重新定位').first);
    await tester.pumpAndSettle();

    expect(asked, [_three[0]]);
    expect(find.text('01 第一首.flac'), findsNothing);
    expect(find.text('2 首暂时找不到文件'), findsOneWidget);
    expect(find.text('清理这 2 首'), findsOneWidget);
    expect(find.text('重新定位'), findsNWidgets(2));
    expect(tester.takeException(), isNull);
  });

  testWidgets('批量重新定位：返回修好的路径，对应行消失', (tester) async {
    var asked = 0;
    await tester.pumpWidget(_harness(MissingTracksSheet(
      paths: _three,
      onRelink: (_) async => false,
      onRelinkMany: () async {
        asked++;
        return [_three[0], _three[2]];
      },
      onClean: () async {},
    )));

    await tester.tap(find.text('批量重新定位这 3 首…'));
    await tester.pumpAndSettle();

    expect(asked, 1);
    expect(find.text('01 第一首.flac'), findsNothing);
    expect(find.text('某现场.mp3'), findsNothing);
    expect(find.text('02 第二首.flac'), findsOneWidget);
    expect(find.text('1 首暂时找不到文件'), findsOneWidget);
    expect(find.text('清理这 1 首'), findsOneWidget);
    // 只剩一条时不再显示批量入口（批量没有意义）。
    expect(find.textContaining('批量重新定位'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('重新定位失败时保留该行', (tester) async {
    await tester.pumpWidget(_harness(MissingTracksSheet(
      paths: _three,
      onRelink: (_) async => false,
      onClean: () async {},
    )));
    await tester.tap(find.text('重新定位').first);
    await tester.pumpAndSettle();
    expect(find.text('01 第一首.flac'), findsOneWidget);
    expect(find.text('3 首暂时找不到文件'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('没有失效条目时不画清理按钮', (tester) async {
    await tester.pumpWidget(_harness(MissingTracksSheet(
      paths: const [],
      onRelink: (_) async => false,
      onClean: () async {},
    )));
    expect(find.text('没有失效条目'), findsOneWidget);
    expect(find.textContaining('清理这'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('golden：三条失效条目', (tester) async {
    await tester.binding.setSurfaceSize(const Size(720, 420));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(_harness(MissingTracksSheet(
      paths: _three,
      onRelink: (_) async => false,
      onRelinkMany: () async => const <String>[],
      onClean: () async {},
    )));
    await tester.pumpAndSettle();
    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile('goldens/missing_tracks.png'),
    );
  });
}