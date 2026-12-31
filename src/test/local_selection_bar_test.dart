// 本地曲库多选底部条测试（续86；续87 加「加入队列」）：渲染 / 回调 / 全选态 / 0 选禁用 / 320 宽不溢出 / 曲目行长按与勾选 / golden。

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'font_paths.dart';
import 'package:music/src/library/local_track.dart';
import 'package:music/src/ui/local_selection_bar.dart';
import 'package:music/src/ui/local_widgets.dart';

Future<void> _loadFont(String family, String path) async {
  final f = File(path);
  if (!f.existsSync()) throw StateError('字体不存在：$path');
  final bytes = await f.readAsBytes();
  final loader = FontLoader(family)
    ..addFont(Future.value(ByteData.sublistView(bytes)));
  await loader.load();
}

Widget _host(Widget child) => MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        useMaterial3: true,
        fontFamily: 'TestCN',
        colorSchemeSeed: const Color(0xFF6750A4),
      ),
      home: Scaffold(
        backgroundColor: const Color(0xFFEADDFF),
        body: Align(alignment: Alignment.topLeft, child: child),
      ),
    );

Widget _bar({
  int selectedCount = 3,
  bool allSelected = false,
  VoidCallback? onToggleAll,
  VoidCallback? onPlayNext,
  VoidCallback? onAddToQueue,
  VoidCallback? onAddToPlaylist,
  VoidCallback? onMatchLyricsCover,
  VoidCallback? onExit,
}) =>
    LocalSelectionBar(
      selectedCount: selectedCount,
      allSelected: allSelected,
      onToggleAll: onToggleAll ?? () {},
      onPlayNext: onPlayNext ?? () {},
      onAddToQueue: onAddToQueue ?? () {},
      onAddToPlaylist: onAddToPlaylist ?? () {},
      onMatchLyricsCover: onMatchLyricsCover,
      onExit: onExit ?? () {},
    );

void main() {
  setUpAll(() async {
    await _loadFont('TestCN', testChineseFontPath());
    await _loadFont('MaterialIcons', materialIconsFontPath());
  });

  testWidgets('渲染已选数量与文案，并响应五个回调', (tester) async {
    var toggleAll = 0;
    var playNext = 0;
    var addQueue = 0;
    var add = 0;
    var exit = 0;
    await tester.pumpWidget(_host(SizedBox(
      width: 640,
      child: _bar(
        selectedCount: 3,
        allSelected: false,
        onToggleAll: () => toggleAll++,
        onPlayNext: () => playNext++,
        onAddToQueue: () => addQueue++,
        onAddToPlaylist: () => add++,
        onExit: () => exit++,
      ),
    )));
    await tester.pumpAndSettle();
    expect(find.byType(BottomAppBar), findsOneWidget);
    expect(find.byType(FilledButton), findsOneWidget);
    expect(find.byType(OutlinedButton), findsOneWidget);
    expect(find.text('已选 3 首'), findsOneWidget);
    expect(find.text('加入队列'), findsOneWidget);
    expect(find.text('全选'), findsOneWidget);
    expect(find.text('退出多选'), findsOneWidget);
    expect(find.text('下一首播放'), findsOneWidget);
    expect(find.text('加入歌单…'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('local-selection-add-queue')));
    await tester.tap(find.byKey(const ValueKey('local-selection-toggle-all')));
    await tester.tap(find.byKey(const ValueKey('local-selection-play-next')));
    await tester.tap(find.byKey(const ValueKey('local-selection-add')));
    await tester.tap(find.byKey(const ValueKey('local-selection-exit')));
    await tester.pumpAndSettle();
    expect(toggleAll, 1);
    expect(playNext, 1);
    expect(addQueue, 1);
    expect(add, 1);
    expect(exit, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('全选状态显示取消全选', (tester) async {
    var toggleAll = 0;
    await tester.pumpWidget(_host(SizedBox(
      width: 640,
      child: _bar(
        selectedCount: 4,
        allSelected: true,
        onToggleAll: () => toggleAll++,
      ),
    )));
    await tester.pumpAndSettle();
    expect(find.text('已选 4 首'), findsOneWidget);
    expect(find.text('取消全选'), findsOneWidget);
    expect(find.text('全选'), findsNothing);
    await tester.tap(find.byKey(const ValueKey('local-selection-toggle-all')));
    await tester.pumpAndSettle();
    expect(toggleAll, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('0 首选中时禁用下一首播放、加入队列与加入歌单，但全选与退出仍可用', (tester) async {
    var toggleAll = 0;
    var exit = 0;
    var playNext = 0;
    var addQueue = 0;
    var add = 0;
    await tester.pumpWidget(_host(SizedBox(
      width: 640,
      child: _bar(
        selectedCount: 0,
        onToggleAll: () => toggleAll++,
        onExit: () => exit++,
        onPlayNext: () => playNext++,
        onAddToQueue: () => addQueue++,
        onAddToPlaylist: () => add++,
      ),
    )));
    await tester.pumpAndSettle();
    expect(find.text('已选 0 首'), findsOneWidget);
    final play = tester.widget<OutlinedButton>(
        find.byKey(const ValueKey('local-selection-play-next')));
    final queueBtn = tester.widget<TextButton>(
        find.byKey(const ValueKey('local-selection-add-queue')));
    final addBtn = tester.widget<FilledButton>(
        find.byKey(const ValueKey('local-selection-add')));
    expect(play.onPressed, isNull);
    expect(queueBtn.onPressed, isNull);
    expect(addBtn.onPressed, isNull);
    await tester.tap(find.byKey(const ValueKey('local-selection-play-next')));
    await tester.tap(find.byKey(const ValueKey('local-selection-add-queue')));
    await tester.tap(find.byKey(const ValueKey('local-selection-add')));
    await tester.tap(find.byKey(const ValueKey('local-selection-toggle-all')));
    await tester.tap(find.byKey(const ValueKey('local-selection-exit')));
    await tester.pumpAndSettle();
    expect(playNext, 0);
    expect(addQueue, 0);
    expect(add, 0);
    expect(toggleAll, 1);
    expect(exit, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('320 宽窄屏不溢出且全部文案可见', (tester) async {
    tester.view.physicalSize = const Size(320, 160);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(_host(SizedBox(
      width: 320,
      child: _bar(selectedCount: 12),
    )));
    await tester.pumpAndSettle();
    expect(find.text('已选 12 首'), findsOneWidget);
    expect(find.text('取消全选'), findsNothing);
    expect(find.text('加入队列'), findsOneWidget);
    expect(find.text('全选'), findsOneWidget);
    expect(find.text('退出多选'), findsOneWidget);
    expect(find.text('下一首播放'), findsOneWidget);
    expect(find.text('加入歌单…'), findsOneWidget);
    expect(
        tester.getSize(find.byKey(const ValueKey('local-selection-bar'))).width,
        320);
    expect(tester.takeException(), isNull);
  });

  testWidgets('曲目行支持长按回调，勾选模式下点行等同勾选', (tester) async {
    const track = LocalTrack(path: r'C:\Music\A.mp3', title: 'A');
    var tapped = 0;
    var longPressed = 0;
    await tester.pumpWidget(_host(SizedBox(
      width: 640,
      child: LocalTrackTile(
        track: track,
        playing: false,
        onTap: () => tapped++,
        onLongPress: () => longPressed++,
      ),
    )));
    await tester.pumpAndSettle();
    await tester.tap(find.text('A'));
    await tester.pumpAndSettle();
    expect(tapped, 1);
    await tester.longPress(find.text('A'));
    await tester.pumpAndSettle();
    expect(longPressed, 1);

    var checkedTap = 0;
    await tester.pumpWidget(_host(SizedBox(
      width: 640,
      child: LocalTrackTile(
        track: track,
        playing: false,
        checked: true,
        onTap: () => checkedTap++,
      ),
    )));
    await tester.pumpAndSettle();
    expect(find.byType(Checkbox), findsOneWidget);
    expect(tester.widget<Checkbox>(find.byType(Checkbox)).value, isTrue);
    await tester.tap(find.text('A'));
    await tester.pumpAndSettle();
    expect(checkedTap, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('多选删除入口：按选中状态启用，320 宽不溢出', (tester) async {
    tester.view.physicalSize = const Size(320, 160);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    var deleted = 0;
    await tester.pumpWidget(_host(SizedBox(
      width: 320,
      child: LocalSelectionBar(
        selectedCount: 2,
        allSelected: false,
        onToggleAll: () {},
        onPlayNext: () {},
        onAddToQueue: () {},
        onAddToPlaylist: () {},
        onDelete: () => deleted++,
        onExit: () {},
      ),
    )));
    await tester.pumpAndSettle();
    final deleteBtn = find.byKey(const ValueKey('local-selection-delete'));
    expect(deleteBtn, findsOneWidget);
    await tester.tap(deleteBtn);
    await tester.pumpAndSettle();
    expect(deleted, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('多选操作栏匹配歌词封面入口：选中可用、0 选禁用、320 宽不溢出', (tester) async {
    tester.view.physicalSize = const Size(320, 220);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    var matched = 0;
    await tester.pumpWidget(_host(SizedBox(
      width: 320,
      child: _bar(
        selectedCount: 2,
        onMatchLyricsCover: () => matched++,
      ),
    )));
    await tester.pumpAndSettle();
    final matchBtn = find.byKey(const ValueKey('local-selection-match'));
    expect(matchBtn, findsOneWidget);
    expect(find.text('匹配歌词封面'), findsOneWidget);
    expect(tester.widget<TextButton>(matchBtn).onPressed, isNotNull);
    await tester.tap(matchBtn);
    await tester.pumpAndSettle();
    expect(matched, 1);
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(_host(SizedBox(
      width: 320,
      child: _bar(
        selectedCount: 0,
        onMatchLyricsCover: () => matched++,
      ),
    )));
    await tester.pumpAndSettle();
    final disabledBtn = find.byKey(const ValueKey('local-selection-match'));
    expect(disabledBtn, findsOneWidget);
    expect(tester.widget<TextButton>(disabledBtn).onPressed, isNull);
    await tester.tap(disabledBtn);
    await tester.pumpAndSettle();
    expect(matched, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('golden：本地曲库多选底部操作条', (tester) async {
    tester.view.physicalSize = const Size(640, 100);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(_host(SizedBox(
      width: 640,
      child: _bar(selectedCount: 3, allSelected: false),
    )));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile(testGoldenPath('local_selection_bar.png')),
    );
  });
}
