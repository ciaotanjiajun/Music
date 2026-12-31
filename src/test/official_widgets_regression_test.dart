// 官方 Material 3 组件重构回归：
// 设置行 / 睡眠定时分钟选择 / 搜索历史 / 多选条 / 官方页签与分段控件
// 在手机 320·360·412dp、桌面窗口、浅深色、1.3 倍字体与禁用动画下的行为与无溢出校验。

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:music/src/framework/platform/noop_shell.dart';
import 'package:music/src/framework/platform/platform_shell.dart';
import 'package:music/src/framework/source/music_source.dart';
import 'package:music/src/state/player_controller.dart';
import 'package:music/src/state/sleep_timer_controller.dart';
import 'package:music/src/ui/home_page.dart';
import 'package:music/src/ui/local_search_history_bar.dart';
import 'package:music/src/ui/local_selection_bar.dart';
import 'package:music/src/ui/page_chrome.dart';
import 'package:music/src/ui/settings_widgets.dart';
import 'package:music/src/ui/sleep_timer_sheet.dart';
import 'package:music/src/ui/theme.dart';

class _FakeSource implements MusicSource {
  @override
  String get id => 'demo';

  @override
  String get displayName => '演示音源';

  @override
  bool get hasSession => false;

  @override
  bool supports(String capability) => false;

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

const _sizes = <Size>[
  Size(320, 640),
  Size(360, 800),
  Size(412, 915),
  Size(1280, 800),
];

Widget _themed({
  required ThemeData theme,
  required Widget home,
  double textScale = 1.3,
  bool disableAnimations = true,
}) {
  return MaterialApp(
    debugShowCheckedModeBanner: false,
    theme: theme,
    builder: (context, child) => MediaQuery(
      data: MediaQuery.of(context).copyWith(
        textScaler: TextScaler.linear(textScale),
        disableAnimations: disableAnimations,
      ),
      child: child!,
    ),
    home: home,
  );
}

void _setView(WidgetTester tester, Size size) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
}

void _resetView(WidgetTester tester) {
  tester.view.resetPhysicalSize();
  tester.view.resetDevicePixelRatio();
}

Widget _settingsHarness({
  required bool switchValue,
  required VoidCallback onNav,
  required ValueChanged<bool> onSwitch,
}) {
  return SettingsSectionCard(
    title: '外观与通知',
    child: Column(
      children: [
        SettingsNavRow(
          key: const ValueKey('settings-nav-row'),
          icon: Icons.palette_outlined,
          title: '主题外观',
          value: '跟随系统',
          onTap: onNav,
        ),
        SettingsSwitchRow(
          key: const ValueKey('settings-switch-row'),
          icon: Icons.notifications_outlined,
          title: '接收更新通知',
          value: switchValue,
          onChanged: onSwitch,
        ),
      ],
    ),
  );
}

Widget _selectionBarHarness() {
  return Scaffold(
    body: const SizedBox.expand(),
    bottomNavigationBar: LocalSelectionBar(
      selectedCount: 12,
      allSelected: true,
      onToggleAll: () {},
      onPlayNext: () {},
      onAddToQueue: () {},
      onAddToPlaylist: () {},
      onDelete: () {},
      onExit: () {},
    ),
  );
}

void main() {
  setUp(() {
    PlatformShell.debugOverride(NoopShell());
  });

  testWidgets(
      '设置组件使用官方 Card / CircleAvatar / ListTile / SwitchListTile 并响应回调与开关',
      (tester) async {
    var navTaps = 0;
    var value = false;
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: StatefulBuilder(
          builder: (context, setState) => Scaffold(
            body: SingleChildScrollView(
              padding: const EdgeInsets.all(16),
              child: _settingsHarness(
                switchValue: value,
                onNav: () => navTaps++,
                onSwitch: (next) => setState(() => value = next),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byType(Card), findsOneWidget);
    expect(find.byType(CircleAvatar), findsNWidgets(2));
    expect(find.byType(SwitchListTile), findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(SettingsNavRow),
        matching: find.byType(ListTile),
      ),
      findsOneWidget,
    );
    expect(
      tester
          .widget<ListTile>(find.descendant(
            of: find.byType(SettingsNavRow),
            matching: find.byType(ListTile),
          ))
          .minTileHeight,
      56,
    );

    await tester.tap(find.byKey(const ValueKey('settings-nav-row')));
    await tester.pump();
    expect(navTaps, 1);

    expect(value, isFalse);
    await tester.tap(find.byKey(const ValueKey('settings-switch-row')));
    await tester.pump();
    expect(value, isTrue);
    expect(
      tester.widget<SwitchListTile>(find.byType(SwitchListTile)).value,
      isTrue,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('睡眠定时：官方 ChoiceChip 选择分钟与播完整首歌勾选项并更新控制器', (tester) async {
    _setView(tester, const Size(360, 800));
    addTearDown(() => _resetView(tester));
    final api = _FakeSource();
    final player = PlayerController(api);
    final timer = SleepTimerController(player);
    addTearDown(() {
      timer.dispose();
      player.dispose();
    });

    await tester.pumpWidget(
      _themed(
        theme: AppTheme.light(),
        textScale: 1.0,
        disableAnimations: false,
        home: ChangeNotifierProvider<SleepTimerController>.value(
          value: timer,
          child: const Scaffold(body: SleepTimerSheet()),
        ),
      ),
    );
    await tester.pump();

    for (final m in const [10, 20, 30, 45, 60, 90]) {
      final chip = find.byKey(ValueKey('sleep-minute-$m'));
      expect(chip, findsOneWidget);
      expect(tester.widget(chip), isA<ChoiceChip>());
    }
    expect(
      tester
          .widget<ChoiceChip>(find.byKey(const ValueKey('sleep-minute-30')))
          .selected,
      isTrue,
    );
    expect(find.byType(ChoiceChip), findsNWidgets(7));

    await tester.tap(find.byKey(const ValueKey('sleep-minute-20')));
    await tester.pump();
    expect(timer.mode, SleepMode.countdown);
    expect(timer.countdownTotal, const Duration(minutes: 20));
    expect(
      tester
          .widget<ChoiceChip>(find.byKey(const ValueKey('sleep-minute-20')))
          .selected,
      isTrue,
    );
    expect(
      tester
          .widget<ChoiceChip>(find.byKey(const ValueKey('sleep-minute-30')))
          .selected,
      isFalse,
    );

    await tester.tap(find.byKey(const ValueKey('sleep-minute-45')));
    await tester.pump();
    expect(timer.countdownTotal, const Duration(minutes: 45));
    expect(
      tester
          .widget<ChoiceChip>(find.byKey(const ValueKey('sleep-minute-45')))
          .selected,
      isTrue,
    );

    final finishCurrent = find.byKey(const ValueKey('sleep-after-current'));
    await tester.ensureVisible(finishCurrent);
    await tester.tap(finishCurrent);
    await tester.pump();
    expect(timer.finishCurrentTrack, isTrue);
    expect(timer.mode, SleepMode.countdown);
    expect(timer.countdownTotal, const Duration(minutes: 45));
    expect(tester.widget<ChoiceChip>(finishCurrent).selected, isTrue);

    await tester.tap(finishCurrent);
    await tester.pump();
    expect(timer.finishCurrentTrack, isFalse);
    expect(timer.mode, SleepMode.countdown);
    expect(timer.countdownTotal, const Duration(minutes: 45));
    expect(tester.widget<ChoiceChip>(finishCurrent).selected, isFalse);
    expect(tester.takeException(), isNull);
  });

  testWidgets('官方组件矩阵：页签 / 设置行 / 搜索历史在四种宽度、浅深色、1.3 字体、禁用动画下无溢出',
      (tester) async {
    addTearDown(() => _resetView(tester));
    for (final brightness in Brightness.values) {
      for (final size in _sizes) {
        _setView(tester, size);
        final theme =
            brightness == Brightness.light ? AppTheme.light() : AppTheme.dark();
        var selectedTab = 0;
        var selectedSub = 0;
        await tester.pumpWidget(
          _themed(
            theme: theme,
            home: StatefulBuilder(
              builder: (context, setState) => Scaffold(
                body: SingleChildScrollView(
                  padding: const EdgeInsets.all(12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      PageTabs(
                        labels: const [
                          '本地曲库',
                          '网易云音乐',
                          'QQ 音乐',
                          '酷狗音乐',
                          '哔哩哔哩',
                          '设置',
                        ],
                        selected: selectedTab,
                        onSelected: (i) => setState(() => selectedTab = i),
                      ),
                      const SizedBox(height: 10),
                      PageSubTabs(
                        labels: const ['全部', '喜欢', '收藏歌手', '收藏专辑'],
                        selected: selectedSub,
                        onSelected: (i) => setState(() => selectedSub = i),
                      ),
                      const SizedBox(height: 14),
                      _settingsHarness(
                        switchValue: false,
                        onNav: () {},
                        onSwitch: (_) {},
                      ),
                      const SizedBox(height: 14),
                      LocalSearchHistoryBar(
                        items: const [
                          '歌手:林火',
                          '格式:flac 年份:2026',
                          '专辑:"夜航 精选"',
                          '文件夹:D:\\Music\\夜航',
                          '-格式:mp3',
                        ],
                        onPick: (_) {},
                        onClear: () {},
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byType(TabBar), findsNWidgets(2));
        expect(
          find.byWidgetPredicate((w) => w is SegmentedButton<int>),
          findsNothing,
        );
        expect(
          find.byKey(const ValueKey('page-sub-tab-2')),
          findsOneWidget,
        );
        final subTab = find.byKey(const ValueKey('page-sub-tab-2'));
        await tester.ensureVisible(subTab);
        await tester.tap(subTab);
        await tester.pumpAndSettle();
        final subBar = tester.widget<TabBar>(
          find.descendant(
            of: find.byType(PageSubTabs),
            matching: find.byType(TabBar),
          ),
        );
        expect(subBar.isScrollable, isFalse);
        expect(subBar.tabAlignment, TabAlignment.fill);
        expect((subBar.indicator! as BoxDecoration).borderRadius,
            BorderRadius.circular(14));
        expect(subBar.controller!.index, 2);
        expect(
          tester.takeException(),
          isNull,
          reason: '$brightness ${size.width.toInt()}dp 1.3 字体无溢出',
        );
        await tester.pumpWidget(const SizedBox());
      }
    }
  });

  testWidgets('官方组件矩阵：睡眠定时在四种宽度、浅深色、1.3 字体、禁用动画下可点选且无溢出', (tester) async {
    addTearDown(() => _resetView(tester));
    for (final brightness in Brightness.values) {
      for (final size in _sizes) {
        _setView(tester, size);
        final theme =
            brightness == Brightness.light ? AppTheme.light() : AppTheme.dark();
        final api = _FakeSource();
        final player = PlayerController(api);
        final timer = SleepTimerController(player);
        await tester.pumpWidget(
          _themed(
            theme: theme,
            home: ChangeNotifierProvider<SleepTimerController>.value(
              value: timer,
              child: const Scaffold(body: SleepTimerSheet()),
            ),
          ),
        );
        await tester.pump();

        final chip20 = find.byKey(const ValueKey('sleep-minute-20'));
        expect(chip20, findsOneWidget);
        await tester.tap(chip20);
        await tester.pump();
        expect(timer.countdownTotal, const Duration(minutes: 20));
        expect(tester.takeException(), isNull,
            reason: '睡眠定时 $brightness ${size.width.toInt()}dp 1.3 字体无溢出');

        final finishCurrent = find.byKey(const ValueKey('sleep-after-current'));
        await tester.ensureVisible(finishCurrent);
        await tester.tap(finishCurrent);
        await tester.pump();
        expect(timer.finishCurrentTrack, isTrue);
        expect(timer.mode, SleepMode.countdown);
        expect(tester.takeException(), isNull);

        await tester.pumpWidget(const SizedBox());
        timer.dispose();
        player.dispose();
      }
    }
  });

  testWidgets('官方组件矩阵：本地多选条在四种宽度、浅深色、1.3 字体、禁用动画下无溢出', (tester) async {
    addTearDown(() => _resetView(tester));
    for (final brightness in Brightness.values) {
      for (final size in _sizes) {
        _setView(tester, size);
        final theme =
            brightness == Brightness.light ? AppTheme.light() : AppTheme.dark();
        await tester.pumpWidget(
          _themed(theme: theme, home: _selectionBarHarness()),
        );
        await tester.pumpAndSettle();
        expect(find.byType(BottomAppBar), findsOneWidget);
        expect(find.text('已选 12 首'), findsOneWidget);
        expect(find.text('取消全选'), findsOneWidget);
        expect(tester.takeException(), isNull,
            reason: '多选条 $brightness ${size.width.toInt()}dp 1.3 字体无溢出');
        await tester.pumpWidget(const SizedBox());
      }
    }
  });

  testWidgets('音源菜单在 320dp、1.3 字体、禁用动画、浅深色下定位避让与外部点击关闭', (tester) async {
    addTearDown(() => _resetView(tester));
    _setView(tester, const Size(320, 640));
    for (final brightness in Brightness.values) {
      final theme =
          brightness == Brightness.light ? AppTheme.light() : AppTheme.dark();
      String? selected;
      await tester.pumpWidget(
        _themed(
          theme: theme,
          home: Scaffold(
            body: Align(
              alignment: Alignment.topLeft,
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: HomeSourceMenuButton(
                  items: const [
                    ('plugin:netease', '网易云音乐'),
                    ('plugin:qqmusic', 'QQ 音乐'),
                    ('plugin:kugou', '酷狗音乐'),
                    ('plugin:bilibili', '哔哩哔哩'),
                  ],
                  currentKey: 'plugin:netease',
                  onSelected: (k) => selected = k,
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.byKey(const ValueKey('home-source-menu-trigger')));
      await tester.pumpAndSettle();
      expect(find.byType(MenuAnchor), findsOneWidget);
      expect(find.byType(MenuItemButton), findsNWidgets(4));
      final panel =
          tester.getRect(find.byKey(const ValueKey('home-source-menu-panel')));
      expect(panel.left, greaterThanOrEqualTo(0));
      expect(panel.right, lessThanOrEqualTo(320));
      expect(panel.bottom, lessThanOrEqualTo(640));
      expect(tester.takeException(), isNull);

      await tester.tapAt(const Offset(304, 560));
      await tester.pumpAndSettle();
      expect(
          find.byKey(const ValueKey('home-source-menu-panel')), findsNothing);
      expect(selected, isNull);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    }
  });
}
