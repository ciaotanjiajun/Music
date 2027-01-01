import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:music/src/framework/platform/noop_shell.dart';
import 'package:music/src/framework/platform/platform_shell.dart';
import 'package:music/src/framework/source/music_source.dart';
import 'package:music/src/library/equalizer.dart';
import 'package:music/src/state/player_controller.dart';
import 'package:music/src/ui/equalizer_sheet.dart';

class _DummySource implements MusicSource {
  @override
  String get id => 'demo';
  @override
  String get displayName => '测试源';
  @override
  String get version => '1.0.0';
  @override
  Set<String> get capabilities => const {};
  @override
  bool get hasSession => false;
  @override
  bool supports(String capability) => false;
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _Host extends StatefulWidget {
  const _Host({this.width = 400, this.textScale = 1.0, this.errorText});
  final double width;
  final double textScale;
  final String? errorText;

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
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context)
            .copyWith(textScaler: TextScaler.linear(widget.textScale)),
        child: child!,
      ),
      home: Scaffold(
        body: Align(
          alignment: Alignment.topLeft,
          child: SizedBox(
            key: const ValueKey('eq-panel-host'),
            width: widget.width,
            child: EqualizerPanel(
              enabled: enabled,
              gains: gains,
              errorText: widget.errorText,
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
        ),
      ),
    );
  }
}

void _expectBandInside(WidgetTester tester, double width) {
  final panelRect = tester.getRect(find.byKey(const ValueKey('eq-panel-host')));
  expect(panelRect.width, closeTo(width, 0.01));

  final label = find.text('16k');
  expect(label, findsOneWidget);
  final labelBox = tester.getRect(find.ancestor(
    of: label,
    matching: find.byType(FittedBox),
  ));
  expect(labelBox.left, greaterThanOrEqualTo(panelRect.left - 0.01));
  expect(labelBox.right, lessThanOrEqualTo(panelRect.right + 0.01));

  final tenth = find.byKey(const ValueKey('eq-band-16k'));
  expect(tenth, findsOneWidget);
  final tenthRect = tester.getRect(tenth);
  expect(tenthRect.left, greaterThanOrEqualTo(panelRect.left - 0.01));
  expect(tenthRect.right, lessThanOrEqualTo(panelRect.right + 0.01));
  expect(tenthRect.width, greaterThan(0));
  expect(tenthRect.height, greaterThan(0));

  final sliders = tester.widgetList<Slider>(find.byType(Slider)).toList();
  expect(sliders, hasLength(kEqBandCount));
  for (var i = 0; i < kEqBandCount; i++) {
    final band = find.byKey(ValueKey('eq-band-${eqBandLabel(kEqFrequencies[i])}'));
    final rect = tester.getRect(band);
    expect(rect.left, greaterThanOrEqualTo(panelRect.left - 0.01));
    expect(rect.right, lessThanOrEqualTo(panelRect.right + 0.01));
  }

  final scrolls = tester
      .widgetList<SingleChildScrollView>(find.byType(SingleChildScrollView))
      .toList();
  expect(scrolls.where((s) => s.scrollDirection == Axis.horizontal), isEmpty);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => PlatformShell.debugOverride(NoopShell()));
  tearDown(() => PlatformShell.debugOverride(null));

  testWidgets('均衡器面板：仅保留必要控件，不显示说明性小字', (tester) async {
    await tester.pumpWidget(const _Host(width: 400));
    expect(find.text('均衡器'), findsOneWidget);
    expect(find.text('开启均衡器'), findsOneWidget);
    for (final p in kEqPresets) {
      expect(find.text(p.name), findsOneWidget);
    }
    expect(find.byType(Slider), findsNWidgets(kEqBandCount));
    for (final f in kEqFrequencies) {
      expect(find.text(eqBandLabel(f)), findsOneWidget);
    }
    for (final removed in const [
      '已关闭',
      '已旁路，保留当前增益数值',
      '正在处理本机播放输出',
      '低音',
      '单位 dB',
      '高音',
      '10 段均衡器 · -12…+12 dB',
      '仅影响本机播放输出，重启后保持',
    ]) {
      expect(find.text(removed), findsNothing, reason: '不应保留说明小字：$removed');
    }
  });

  testWidgets('均衡器面板：点「摇滚」选中并更新增益，不重复显示摘要', (tester) async {
    await tester.pumpWidget(const _Host(width: 400));
    await tester.tap(find.text('摇滚'));
    await tester.pump();
    expect(find.text('摇滚'), findsOneWidget);
    final chip = tester.widget<ChoiceChip>(
      find.ancestor(
        of: find.text('摇滚'),
        matching: find.byType(ChoiceChip),
      ),
    );
    expect(chip.selected, isTrue);
    final slider = tester.widget<Slider>(find.byType(Slider).first);
    expect(slider.value, kEqPresets[2].gains.first.toDouble());
  });

  testWidgets('均衡器面板：开关开启 / 恢复默认可点', (tester) async {
    await tester.pumpWidget(const _Host(width: 400));
    final resetBtn = find.widgetWithText(OutlinedButton, '恢复默认');
    expect(tester.widget<OutlinedButton>(resetBtn).onPressed, isNull);
    await tester.tap(find.byType(Switch));
    await tester.pump();
    for (final p in kEqPresets) {
      expect(find.text(p.name), findsOneWidget);
    }
    await tester.tap(find.text('摇滚'));
    await tester.pump();
    expect(tester.widget<OutlinedButton>(resetBtn).onPressed, isNotNull);
    await tester.tap(resetBtn);
    await tester.pump();
    expect(tester.widget<Switch>(find.byType(Switch)).value, isFalse);
    expect(tester.widget<OutlinedButton>(resetBtn).onPressed, isNull);
  });

  for (final width in const <double>[440, 400, 360, 320]) {
    testWidgets('均衡器面板：${width.toInt()} 宽下 10 段完整可见且无横向滚动', (tester) async {
      tester.view.physicalSize = Size(width, 760);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(_Host(width: width));
      await tester.pump();
      expect(tester.takeException(), isNull);
      _expectBandInside(tester, width);
    });
  }

  testWidgets('均衡器面板：320 宽大字号下标签和增益不溢出', (tester) async {
    tester.view.physicalSize = const Size(320, 760);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(const _Host(width: 320, textScale: 2.0));
    await tester.pump();
    expect(tester.takeException(), isNull);
    _expectBandInside(tester, 320);
  });

  testWidgets('均衡器真实桌面弹窗宽度为 500，10 段完整位于面板内', (tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final player = PlayerController(_DummySource());
    addTearDown(player.dispose);
    await tester.pumpWidget(MaterialApp(
      theme: ThemeData(
        useMaterial3: true,
        platform: TargetPlatform.windows,
        colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF6750A4)),
      ),
      home: Scaffold(
        body: Builder(
          builder: (context) => Center(
            child: FilledButton(
              onPressed: () => showEqualizerSheet(context, player),
              child: const Text('打开均衡器'),
            ),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('打开均衡器'));
    await tester.pumpAndSettle();

    final panelRect =
        tester.getRect(find.byKey(const ValueKey('adaptive-sheet-panel')));
    expect(panelRect.width, closeTo(500, 0.1));
    expect(find.byType(Slider), findsNWidgets(kEqBandCount));
    final tenthRect = tester.getRect(find.byKey(const ValueKey('eq-band-16k')));
    expect(tenthRect.left, greaterThanOrEqualTo(panelRect.left - 0.01));
    expect(tenthRect.right, lessThanOrEqualTo(panelRect.right + 0.01));
    final scrolls = tester
        .widgetList<SingleChildScrollView>(find.byType(SingleChildScrollView))
        .toList();
    expect(scrolls.where((s) => s.scrollDirection == Axis.horizontal), isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('均衡器面板：原生失败回落显示可读错误文本，不显示虚假成功文案', (tester) async {
    await tester.pumpWidget(const _Host(
      width: 400,
      errorText: '当前设备不支持系统均衡器',
    ));
    await tester.pump();
    final error = find.text('当前设备不支持系统均衡器');
    expect(error, findsOneWidget);
    final style = tester.widget<Text>(error).style;
    expect(style?.fontSize, 14);
    expect(style?.color, Theme.of(tester.element(error)).colorScheme.error);
    expect(find.text('正在处理本机播放输出'), findsNothing);
    expect(tester.widget<Switch>(find.byType(Switch)).value, isFalse);
  });
}
