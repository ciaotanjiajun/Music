// 批量重新定位预览对话框的 UI 自检（Flutter widget test，续52）。
//
// 为什么单独测它：这是批量重定位链上**唯一没有测试**的一环——以前它埋在歌单页里，
// 页面 import 了播放器与平台插件，测试一碰就拖进在线侧（红线 65）。续52 把它抽成
// 纯 widget（大小由调用方量好传进来、不读磁盘），于是「三条信息怎么摆、差多少转红、
// 点应用/取消返回什么」都能在这里钉住，不必依赖真机点击（本机也注入不了）。
//
// 跑法：
//   cd src && flutter test --no-pub --update-goldens test\relink_preview_sheet_test.dart
//   cd src && flutter test --no-pub test\relink_preview_sheet_test.dart

import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:music/src/services/rust_core.dart';

import 'font_paths.dart';
import 'package:music/src/library/local_playlist.dart';
import 'package:music/src/library/relink_flow.dart';
import 'package:music/src/ui/relink_preview_sheet.dart';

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

/// 真实入口：按钮 → `showRelinkPreview`，把返回值记下来。
Widget _opener(
  List<RelinkPreviewItem> entries,
  void Function(bool?) onDone,
) =>
    _harness(Builder(
      builder: (c) => Center(
        child: TextButton(
          onPressed: () async => onDone(await showRelinkPreview(c, entries)),
          child: const Text('open'),
        ),
      ),
    ));

const _okEntry = RelinkPreviewItem(
  oldPath: r'D:\外置盘\专辑甲\01 第一首.flac',
  newPath: r'E:\新盘\专辑甲\01 第一首.flac',
  newSizeBytes: 1100,
  snapshot: TrackSnapshot(sizeBytes: 1000, durationMs: 200000, title: '第一首'),
);

const _nearEntry = RelinkPreviewItem(
  oldPath: r'D:\外置盘\专辑甲\01 第一首.flac',
  newPath: r'E:\新盘\专辑甲\01 第一首.flac',
  newSizeBytes: 1020,
  snapshot: TrackSnapshot(sizeBytes: 1000, durationMs: 200000, title: '第一首'),
);

const _bigEntry = RelinkPreviewItem(
  oldPath: r'D:\外置盘\专辑甲\02 第二首.flac',
  newPath: r'F:\备份\另一张专辑\02 第二首.flac',
  newSizeBytes: 2621440,
);

const _noSizeEntry = RelinkPreviewItem(
  oldPath: r'D:\外置盘\专辑甲\03 第三首.flac',
  newPath: r'G:\读不到的盘\03 第三首.flac',
  newSizeBytes: 0,
);

void main() {
  setUpAll(RustCore.ensureCoreAvailable);
  setUpAll(() async {
    await _loadFont('TestCN', testChineseFontPath());
    await _loadFont('MaterialIcons', materialIconsFontPath());
  });

  testWidgets('三条信息都在：原文件名 / 新目录 | 大小 / 记录与差值', (tester) async {
    await tester.pumpWidget(_harness(const RelinkPreviewSheet(
      entries: [_nearEntry, _bigEntry],
    )));

    expect(find.text('确认重新定位 2 首'), findsOneWidget);
    expect(find.text('01 第一首.flac'), findsOneWidget);
    expect(find.text(r'→ E:\新盘\专辑甲 | 1 KB'), findsOneWidget);
    expect(find.text('记录：1 KB | 3:20'), findsOneWidget);

    expect(find.text('02 第二首.flac'), findsOneWidget);
    expect(find.text(r'→ F:\备份\另一张专辑 | 2.5 MB'), findsOneWidget);
    expect(find.text('应用 2 条'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('大小差超过 5% 转 error 色并写明相差多少', (tester) async {
    await tester.pumpWidget(_harness(const RelinkPreviewSheet(
      entries: [_okEntry],
    )));
    final warn = find.textContaining('请确认');
    expect(warn, findsOneWidget);
    expect(
      (tester.widget<Text>(warn).style?.color),
      Theme.of(tester.element(warn)).colorScheme.error,
    );
  });

  testWidgets('没有基线时只显示新位置，不编造「记录」行', (tester) async {
    await tester.pumpWidget(_harness(const RelinkPreviewSheet(
      entries: [_bigEntry],
    )));
    expect(find.textContaining('记录：'), findsNothing);
    expect(find.textContaining('请确认'), findsNothing);
  });

  testWidgets('读不到大小如实写，不显示 0 KB', (tester) async {
    await tester.pumpWidget(_harness(const RelinkPreviewSheet(
      entries: [_noSizeEntry],
    )));
    expect(find.text(r'→ G:\读不到的盘 | 读不到大小'), findsOneWidget);
    expect(find.textContaining('0 KB'), findsNothing);
  });

  testWidgets('点「应用 N 条」返回 true，点「取消」返回 false', (tester) async {
    bool? got;
    await tester.pumpWidget(_opener(const [_okEntry], (v) => got = v));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('应用 1 条'));
    await tester.pumpAndSettle();
    expect(got, isTrue);

    got = null;
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(got, isFalse);
    expect(tester.takeException(), isNull);
  });

  testWidgets('golden：一条有基线且告警、一条无基线', (tester) async {
    await tester.binding.setSurfaceSize(const Size(720, 520));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(_opener(const [_okEntry, _bigEntry], (_) {}));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile(testGoldenPath('relink_preview.png')),
    );
  });
}