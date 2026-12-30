import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:music/src/library/equalizer.dart';
import 'package:music/src/ui/equalizer_sheet.dart';

class _Host extends StatefulWidget {
  const _Host();
  @override
  State<_Host> createState() => _HostState();
}

class _HostState extends State<_Host> {
  bool enabled = false;
  List<int> gains = List<int>.filled(kEqBandCount, 0);
  int resets = 0;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      theme: ThemeData(
        useMaterial3: true,
        colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF6750A4)),
      ),
      home: Scaffold(
        body: EqualizerPanel(
          enabled: enabled,
          gains: gains,
          onEnabledChanged: (v) => setState(() => enabled = v),
          onPresetSelected: (id) {
            setState(() {
              enabled = true;
              gains = normalizeEqGains(eqPresetById(id).gains);
            });
          },
          onGainChanged: (i, g) {
            setState(() {
              enabled = true;
              gains = List<int>.from(gains)..[i] = g;
            });
          },
          onReset: () {
            setState(() {
              resets++;
              enabled = false;
              gains = List<int>.filled(kEqBandCount, 0);
            });
          },
          onClose: () {},
        ),
      ),
    );
  }
}

void main() {
  testWidgets('均衡器面板：9 个预设 + 10 段滑杆 + 默认关闭摘要', (tester) async {
    await tester.pumpWidget(const _Host());
    expect(find.text('均衡器'), findsOneWidget);
    expect(find.text('已关闭'), findsOneWidget);
    for (final p in kEqPresets) {
      expect(find.text(p.name), findsOneWidget);
    }
    expect(find.byType(Slider), findsNWidgets(kEqBandCount));
    expect(find.text('16k'), findsOneWidget);
    expect(find.text('单位 dB'), findsOneWidget);
  });

  testWidgets('均衡器面板：点「摇滚」选中并更新摘要与增益', (tester) async {
    await tester.pumpWidget(const _Host());
    await tester.tap(find.text('摇滚'));
    await tester.pump();
    expect(find.text('摇滚'), findsNWidgets(2));
    final chip = tester.widget<ChoiceChip>(
      find.ancestor(
        of: find.text('摇滚').last,
        matching: find.byType(ChoiceChip),
      ),
    );
    expect(chip.selected, isTrue);
    expect(find.text('正在处理本机播放输出'), findsOneWidget);
    final slider = tester.widget<Slider>(find.byType(Slider).first);
    expect(slider.value, kEqPresets[2].gains.first.toDouble());
  });

  testWidgets('均衡器面板：开关开启 / 恢复默认可点', (tester) async {
    await tester.pumpWidget(const _Host());
    final resetBtn = find.widgetWithText(OutlinedButton, '恢复默认');
    expect(tester.widget<OutlinedButton>(resetBtn).onPressed, isNull);
    await tester.tap(find.byType(Switch));
    await tester.pump();
    expect(find.text('正在处理本机播放输出'), findsOneWidget);
    await tester.tap(find.text('人声'));
    await tester.pump();
    expect(find.text('人声  ').evaluate().isNotEmpty, isFalse);
    expect(tester.widget<OutlinedButton>(resetBtn).onPressed, isNotNull);
    await tester.tap(resetBtn);
    await tester.pump();
    expect(find.text('已关闭'), findsOneWidget);
    expect(find.text('正在处理本机播放输出'), findsNothing);
  });

  testWidgets('均衡器面板：320 宽窄屏不溢出', (tester) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(const _Host());
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(find.byType(Slider), findsNWidgets(kEqBandCount));
  });

  testWidgets('均衡器面板：原生失败回落显示提示，不显示虚假成功文案', (tester) async {
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: EqualizerPanel(
          enabled: false,
          gains: List<int>.filled(kEqBandCount, 0),
          errorText: '当前设备不支持系统均衡器',
          onEnabledChanged: (_) {},
          onPresetSelected: (_) {},
          onGainChanged: (_, __) {},
          onReset: () {},
          onClose: () {},
        ),
      ),
    ));
    await tester.pump();
    expect(find.text('当前设备不支持系统均衡器'), findsOneWidget);
    expect(find.text('正在处理本机播放输出'), findsNothing);
    expect(tester.widget<Switch>(find.byType(Switch)).value, isFalse);
  });
}