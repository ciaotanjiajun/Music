// 队列行 UI 自检（Flutter widget test）。
//
// 为什么需要它：本机不能向 Flutter 窗口注入点击（红线里记着），所以「按钮真的
// 渲染出来了没有、窄窗口会不会挤爆」这两件事，只能靠 widget test 来验。
// 这里渲染的是**生产代码里的 QueueRow**，不是另写一份仿制品：
// - 非当前曲必须有「下一首」；
// - 当前曲不能有「下一首」（把正在播的排到它自己后面没有意义）；
// - 在线曲（filePath 为空）额外有「加入歌单」；
// - 360dp 窄窗不允许溢出；
// - 固定一张 golden，供以后改样式时对比。
//
// 跑法：
//   cd src && flutter test --update-goldens test\queue_sheet_golden_test.dart  （首次/改样式）
//   cd src && flutter test test\queue_sheet_golden_test.dart                    （回归）

import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:music/src/models/models.dart';
import 'package:music/src/ui/queue_sheet.dart';

/// 测试环境默认只有 Ahem 字体（中文会画成方块），把系统字体与图标字体塞进去，
/// golden 才有参考价值。字体路径取本机现有文件，缺失时直接报错而不是静默退化。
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

Song _song(int id, String name, String artist, {String? path}) => Song(
      id: id,
      name: name,
      artists: [artist],
      album: '专辑甲',
      coverUrl: '',
      durationMs: 30000,
      filePath: path,
    );

Widget _harness(List<Widget> rows) => MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        useMaterial3: true,
        fontFamily: 'TestCN',
        colorSchemeSeed: const Color(0xFF6750A4),
      ),
      home: Scaffold(body: ListView(children: rows)),
    );

QueueRow _row(Song s, {required bool current, required bool playing}) =>
    QueueRow(
      song: s,
      isCurrent: current,
      playing: playing,
      onTap: () {},
      onPlayNext: () async {},
      onRemove: () {},
    );

void main() {
  setUpAll(() async {
    await _loadFont('TestCN', r'C:\Windows\Fonts\Deng.ttf');
    await _loadFont(
      'MaterialIcons',
      r'C:\Users\Admin\Downloads\music\程序\data\flutter_assets\fonts\MaterialIcons-Regular.otf',
    );
  });

  testWidgets('队列行：按钮按角色出现', (tester) async {
    await tester.pumpWidget(_harness([
      _row(_song(1, '第一首', '专辑甲', path: r'C:\music\a.wav'),
          current: true, playing: true),
      _row(_song(2, '第二首', '专辑甲', path: r'C:\music\b.wav'),
          current: false, playing: true),
      _row(_song(3, '在线的一首', '某歌手'), current: false, playing: true),
    ]));

    // 当前曲没有「下一首」；另外两行各一个。
    expect(find.text('下一首'), findsNWidgets(2));
    // 只有在线曲有「加入歌单」。
    expect(find.text('加入歌单'), findsOneWidget);
    expect(find.text('移除'), findsNWidgets(3));
    // 当前曲的副标题走「正在播放」。
    expect(find.textContaining('正在播放'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('360dp 窄窗不溢出', (tester) async {
    await tester.binding.setSurfaceSize(const Size(360, 640));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(_harness([
      _row(_song(1, '第一首', '专辑甲', path: r'C:\music\a.wav'),
          current: true, playing: false),
      _row(_song(2, '很长很长很长很长很长很长的一首歌名', '专辑甲',
              path: r'C:\music\b.wav'),
          current: false, playing: false),
      _row(_song(3, '在线的一首', '某歌手'), current: false, playing: false),
    ]));
    expect(tester.takeException(), isNull);
    expect(find.text('下一首'), findsNWidgets(2));
  });

  testWidgets('golden：三种行同屏', (tester) async {
    await tester.binding.setSurfaceSize(const Size(900, 300));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(_harness([
      _row(_song(1, '第一首', '专辑甲', path: r'C:\music\a.wav'),
          current: true, playing: true),
      _row(_song(2, '第二首', '专辑甲', path: r'C:\music\b.wav'),
          current: false, playing: true),
      _row(_song(3, '在线的一首', '某歌手'), current: false, playing: true),
    ]));
    await tester.pumpAndSettle();
    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile('goldens/queue_rows.png'),
    );
  });
}