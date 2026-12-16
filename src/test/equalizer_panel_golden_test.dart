// 均衡器面板 golden（Flutter widget test）。
//
// 本机不能向 Flutter 窗口注入点击，均衡器面板的视觉只能靠渲染生产组件出图：
// 这里用真实 EqualizerPanel + 摇滚预设生成一张 640×720 的参考图（桌面底部面板最大宽，
// 10 段全部可见），改样式时对比。

import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:music/src/library/equalizer.dart';
import 'package:music/src/ui/equalizer_sheet.dart';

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

void main() {
  setUpAll(() async {
    await _loadFont('TestCN', r'C:\Windows\Fonts\Deng.ttf');
    await _loadFont(
      'MaterialIcons',
      r'C:\Users\Admin\Downloads\music\程序\data\flutter_assets\fonts\MaterialIcons-Regular.otf',
    );
  });

  testWidgets('golden：均衡器面板（摇滚预设）', (tester) async {
    await tester.binding.setSurfaceSize(const Size(640, 720));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final rock = kEqPresets.firstWhere((p) => p.id == 'rock').gains;
    await tester.pumpWidget(MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        useMaterial3: true,
        fontFamily: 'TestCN',
        colorSchemeSeed: const Color(0xFF6750A4),
      ),
      home: Builder(builder: (ctx) {
        final s = Theme.of(ctx).colorScheme;
        return Scaffold(
          backgroundColor: s.surfaceContainerHigh,
          body: EqualizerPanel(
            enabled: true,
            gains: rock,
            onEnabledChanged: (_) {},
            onPresetSelected: (_) {},
            onGainChanged: (_, __) {},
            onReset: () {},
            onClose: () {},
          ),
        );
      }),
    ));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile('goldens/equalizer_panel.png'),
    );
  });
}