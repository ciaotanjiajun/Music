// 歌词文件面板测试（续83）：来源展示、选择 / 更换 / 恢复默认、失败提示、回退警告、窄屏、golden。

import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'font_paths.dart';
import 'package:music/src/library/lyric_file.dart';
import 'package:music/src/services/rust_core.dart';
import 'package:music/src/ui/lyric_file_sheet.dart';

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
        body: child,
      ),
    );

void main() {
  setUpAll(RustCore.ensureCoreAvailable);
  setUpAll(() async {
    await _loadFont('TestCN', testChineseFontPath());
    await _loadFont('MaterialIcons', materialIconsFontPath());
  });

  testWidgets('自定义歌词：展示来源与路径，更换后反馈并刷新状态', (tester) async {
    final applied = <String>[];
    const first = r'D:\Lyrics\夜航.lrc';
    const second = r'D:\Lyrics\新歌词.lrc';
    await tester.pumpWidget(_host(LyricFileSheet(
      songName: '夜航',
      audioPath: r'D:\Music\夜航.flac',
      initialCustomPath: first,
      initialInfo: const LyricSourceInfo(
        origin: LyricOrigin.custom,
        path: first,
        customPath: first,
      ),
      pickPath: (_) async => second,
      applyPath: (p) async {
        applied.add(p);
        return LyricFileIssue.none;
      },
      inspect: (audio, custom) async => custom.isEmpty
          ? const LyricSourceInfo(
              origin: LyricOrigin.sidecar,
              path: r'D:\Music\夜航.lrc',
            )
          : LyricSourceInfo(
              origin: LyricOrigin.custom,
              path: custom,
              customPath: custom,
            ),
      clearPath: () async => true,
      onClose: () {},
    )));
    await tester.pumpAndSettle();
    expect(find.text('歌词文件'), findsOneWidget);
    expect(find.text('夜航'), findsOneWidget);
    expect(find.text('当前歌词'), findsOneWidget);
    expect(find.text('自定义歌词文件'), findsOneWidget);
    expect(find.text('夜航.lrc'), findsOneWidget);
    expect(find.text('已关联的歌词文件'), findsOneWidget);
    expect(find.text(first), findsOneWidget);
    expect(find.text('更换歌词文件…'), findsOneWidget);
    expect(find.text('恢复默认歌词'), findsOneWidget);

    await tester.tap(find.text('更换歌词文件…'));
    await tester.pumpAndSettle();
    expect(applied, [second]);
    expect(find.text('已设置歌词文件：新歌词.lrc'), findsOneWidget);
    expect(find.text(second), findsOneWidget);
    expect(find.text('新歌词.lrc'), findsOneWidget);
    expect(find.text('自定义歌词文件'), findsOneWidget);

    await tester.tap(find.text('恢复默认歌词'));
    await tester.pumpAndSettle();
    expect(find.text('已恢复默认歌词'), findsOneWidget);
    expect(find.text('同名 .lrc'), findsOneWidget);
    expect(find.text('夜航.lrc'), findsOneWidget);
    expect(find.text('已关联的歌词文件'), findsNothing);
    final clearButton = tester.widget<OutlinedButton>(
        find.widgetWithText(OutlinedButton, '恢复默认歌词'));
    expect(clearButton.onPressed, isNull);
    expect(tester.takeException(), isNull);
  });

  testWidgets('没有自定义歌词：按钮文案为选择，恢复默认禁用', (tester) async {
    var clearCalls = 0;
    await tester.pumpWidget(_host(LyricFileSheet(
      songName: '雾岛',
      audioPath: r'D:\Music\雾岛.mp3',
      initialCustomPath: '',
      initialInfo: const LyricSourceInfo(origin: LyricOrigin.none),
      pickPath: (_) async => null,
      clearPath: () async {
        clearCalls++;
        return true;
      },
      onClose: () {},
    )));
    await tester.pumpAndSettle();
    expect(find.text('暂无歌词'), findsOneWidget);
    expect(find.text('选择歌词文件…'), findsOneWidget);
    expect(find.text('已关联的歌词文件'), findsNothing);
    final clearButton = tester.widget<OutlinedButton>(
        find.widgetWithText(OutlinedButton, '恢复默认歌词'));
    expect(clearButton.onPressed, isNull);
    expect(clearCalls, 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets('取消选择：不调用 apply、不显示反馈、按钮恢复可用', (tester) async {
    var applyCalls = 0;
    await tester.pumpWidget(_host(LyricFileSheet(
      songName: '雾岛',
      audioPath: r'D:\Music\雾岛.mp3',
      initialCustomPath: '',
      initialInfo: const LyricSourceInfo(origin: LyricOrigin.none),
      pickPath: (_) async => null,
      applyPath: (_) async {
        applyCalls++;
        return LyricFileIssue.none;
      },
      onClose: () {},
    )));
    await tester.pumpAndSettle();
    await tester.tap(find.text('选择歌词文件…'));
    await tester.pumpAndSettle();
    expect(applyCalls, 0);
    expect(find.textContaining('已设置歌词文件'), findsNothing);
    final pickButton = tester.widget<FilledButton>(
        find.widgetWithText(FilledButton, '选择歌词文件…'));
    expect(pickButton.onPressed, isNotNull);
    expect(tester.takeException(), isNull);
  });

  testWidgets('apply 返回问题：显示对应文案且不改成自定义来源', (tester) async {
    await tester.pumpWidget(_host(LyricFileSheet(
      songName: '雾岛',
      audioPath: r'D:\Music\雾岛.mp3',
      initialCustomPath: '',
      initialInfo: const LyricSourceInfo(
        origin: LyricOrigin.sidecar,
        path: r'D:\Music\雾岛.lrc',
      ),
      pickPath: (_) async => r'D:\Lyrics\空歌词.lrc',
      applyPath: (_) async => LyricFileIssue.emptyFile,
      onClose: () {},
    )));
    await tester.pumpAndSettle();
    await tester.tap(find.text('选择歌词文件…'));
    await tester.pumpAndSettle();
    expect(find.text('这个歌词文件是空的'), findsOneWidget);
    expect(find.text('同名 .lrc'), findsOneWidget);
    expect(find.text('已关联的歌词文件'), findsNothing);
    expect(find.text('选择歌词文件…'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('自定义文件丢失：显示回退警告，恢复默认后回到同名歌词', (tester) async {
    const missing = r'D:\Lyrics\丢了.lrc';
    await tester.pumpWidget(_host(LyricFileSheet(
      songName: '夜航',
      audioPath: r'D:\Music\夜航.flac',
      initialCustomPath: missing,
      initialInfo: const LyricSourceInfo(
        origin: LyricOrigin.sidecar,
        path: r'D:\Music\夜航.lrc',
        customPath: missing,
        customIssue: LyricFileIssue.missingFile,
      ),
      inspect: (audio, custom) async => const LyricSourceInfo(
        origin: LyricOrigin.sidecar,
        path: r'D:\Music\夜航.lrc',
      ),
      clearPath: () async => true,
      onClose: () {},
    )));
    await tester.pumpAndSettle();
    expect(find.text('同名 .lrc'), findsOneWidget);
    expect(find.text('自定义歌词文件不可用：找不到这个歌词文件，已回退默认歌词'),
        findsOneWidget);
    expect(find.text(missing), findsOneWidget);
    expect(find.text('更换歌词文件…'), findsOneWidget);
    await tester.tap(find.text('恢复默认歌词'));
    await tester.pumpAndSettle();
    expect(find.text('已恢复默认歌词'), findsOneWidget);
    expect(find.text('同名 .lrc'), findsOneWidget);
    expect(find.textContaining('自定义歌词文件不可用'), findsNothing);
    expect(find.text(missing), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('恢复默认返回 false：提示当前没有自定义歌词文件', (tester) async {
    await tester.pumpWidget(_host(LyricFileSheet(
      songName: '夜航',
      audioPath: r'D:\Music\夜航.flac',
      initialCustomPath: '',
      initialInfo: const LyricSourceInfo(
        origin: LyricOrigin.none,
        customPath: r'D:\Lyrics\旧.lrc',
      ),
      clearPath: () async => false,
      onClose: () {},
    )));
    await tester.pumpAndSettle();
    await tester.tap(find.text('恢复默认歌词'));
    await tester.pumpAndSettle();
    expect(find.text('当前没有自定义歌词文件'), findsOneWidget);
    expect(find.text('恢复默认歌词'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('320×480 窄屏不溢出且内容可滚动', (tester) async {
    tester.view.physicalSize = const Size(320, 480);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(_host(LyricFileSheet(
      songName: '夜航',
      audioPath: r'D:\Music\夜航.flac',
      initialCustomPath: r'D:\Lyrics\夜航.lrc',
      initialInfo: const LyricSourceInfo(
        origin: LyricOrigin.custom,
        path: r'D:\Lyrics\夜航.lrc',
        customPath: r'D:\Lyrics\夜航.lrc',
      ),
      onClose: () {},
    )));
    await tester.pumpAndSettle();
    expect(find.byType(SingleChildScrollView), findsOneWidget);
    await tester.drag(find.byType(SingleChildScrollView), const Offset(0, -120));
    await tester.pumpAndSettle();
    expect(find.text('更换歌词文件…'), findsOneWidget);
    expect(find.text('恢复默认歌词'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('golden：歌词文件面板', (tester) async {
    tester.view.physicalSize = const Size(640, 500);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(_host(LyricFileSheet(
      songName: '夜航',
      audioPath: r'D:\Music\夜航.flac',
      initialCustomPath: r'D:\Lyrics\夜航.lrc',
      initialInfo: const LyricSourceInfo(
        origin: LyricOrigin.custom,
        path: r'D:\Lyrics\夜航.lrc',
        customPath: r'D:\Lyrics\夜航.lrc',
      ),
      onClose: () {},
    )));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile(testGoldenPath('lyric_file_sheet.png')),
    );
  });
}