import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:music/src/framework/platform/noop_shell.dart';
import 'package:music/src/framework/platform/platform_shell.dart';
import 'package:music/src/framework/plugin/plugin_host.dart';
import 'package:music/src/framework/plugin/plugin_manifest.dart';
import 'package:music/src/framework/plugin/plugin_nav_order.dart';
import 'package:music/src/framework/plugin/plugin_process.dart';
import 'package:music/src/framework/plugin/plugin_sort.dart';
import 'package:music/src/framework/source/music_source.dart';
import 'package:music/src/framework/source/plugin_music_source.dart';
import 'package:music/src/services/app_settings.dart';
import 'package:music/src/state/auth_controller.dart';
import 'package:music/src/state/liked_controller.dart';
import 'package:music/src/state/lyric_controller.dart';
import 'package:music/src/state/monet_controller.dart';
import 'package:music/src/state/player_controller.dart';
import 'package:music/src/state/sleep_timer_controller.dart';
import 'package:music/src/ui/home_page.dart';
import 'package:music/src/ui/plugin_page.dart';
import 'package:music/src/ui/plugins_page.dart';

class _DummyPluginProcess implements PluginProcessHandle {
  @override
  Future<Object?> call(
    String method, [
    Map<String, Object?>? params,
    Duration timeout = const Duration(seconds: 30),
  ]) async =>
      <String, Object?>{};

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

PluginEntry _entry(String id, String name) {
  final entry = PluginEntry(PluginManifest(
    id: id,
    name: name,
    version: '1.0.0',
    entry: 'plugin.js',
  ));
  entry.state = PluginState.ready;
  entry.source = PluginMusicSource(
    manifestId: id,
    displayName: name,
    version: '1.0.0',
    capabilities: const {},
    process: _DummyPluginProcess(),
  );
  return entry;
}

List<PluginEntry> _officialFive() => [
      _entry('netease', '网易云音乐'),
      _entry('bilibili', '哔哩哔哩'),
      _entry('qqmusic', 'QQ音乐'),
      _entry('kugou', '酷狗音乐'),
      _entry('ytmusic', 'YouTube Music'),
    ];

List<String> _ids(Iterable<PluginEntry> entries) =>
    entries.map((e) => e.id).toList();

class _SortHomeSource implements MusicSource {
  @override
  String get id => 'sort-demo';
  @override
  String get displayName => '排序测试音源';
  @override
  Set<String> get capabilities => const {};
  @override
  bool get hasSession => false;
  @override
  bool supports(String capability) => false;
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _SortHomeHarness {
  _SortHomeHarness() {
    player = PlayerController(source);
    auth = AuthController(source);
    liked = LikedController(source);
    timer = SleepTimerController(player);
    lyric = LyricController(source, player);
    monet = MonetController(player);
  }

  final _SortHomeSource source = _SortHomeSource();
  late final PlayerController player;
  late final AuthController auth;
  late final LikedController liked;
  late final SleepTimerController timer;
  late final LyricController lyric;
  late final MonetController monet;

  Widget build() {
    return MultiProvider(
      providers: [
        Provider<MusicSource>.value(value: source),
        ChangeNotifierProvider<AppSettings>.value(value: AppSettings.instance),
        ChangeNotifierProvider<AuthController>.value(value: auth),
        ChangeNotifierProvider<PlayerController>.value(value: player),
        ChangeNotifierProvider<SleepTimerController>.value(value: timer),
        ChangeNotifierProvider<LyricController>.value(value: lyric),
        ChangeNotifierProvider<MonetController>.value(value: monet),
        ChangeNotifierProvider<LikedController>.value(value: liked),
      ],
      child: const MaterialApp(home: HomePage()),
    );
  }

  void dispose() {
    auth.dispose();
    player.dispose();
    liked.dispose();
    timer.dispose();
    lyric.dispose();
    monet.dispose();
  }
}

void _setViewSize(WidgetTester tester, Size size) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

void _expectVerticalOrder(WidgetTester tester, List<Finder> finders) {
  for (var i = 1; i < finders.length; i++) {
    final prev = tester.getTopLeft(finders[i - 1]).dy;
    final next = tester.getTopLeft(finders[i]).dy;
    expect(next, greaterThan(prev));
  }
}

void main() {
  setUp(() {
    PlatformShell.debugOverride(NoopShell());
    PluginHost.instance.debugSetReadyEntriesForTest([]);
  });

  tearDown(() {
    PluginHost.instance.debugSetReadyEntriesForTest([]);
  });

  group('统一插件排序比较器', () {
    test('五个官方插件统一按显示名称首字母排序为 B K Q W Y', () {
      final entries = _officialFive();
      final sorted = sortPluginEntries(entries);
      expect(
        sorted.map((e) => e.manifest.name).toList(),
        ['哔哩哔哩', '酷狗音乐', 'QQ音乐', '网易云音乐', 'YouTube Music'],
      );
      expect(
        sorted.map((e) => pluginDisplayInitial(e.manifest.name, e.id)).toList(),
        ['B', 'K', 'Q', 'W', 'Y'],
      );
    });

    test('新增中英文插件也统一按首字母排序，不再按中英文分组', () {
      final sorted = sortPluginDisplayOrder(
        const [
          ('qqmusic', 'QQ音乐'),
          ('netease', '网易云音乐'),
          ('alpha', 'Apple Music'),
          ('kugou', '酷狗音乐'),
          ('zebra', 'Zebra 音乐'),
          ('bilibili', '哔哩哔哩'),
        ],
        runningOf: (_) => true,
        idOf: (e) => e.$1,
        nameOf: (e) => e.$2,
      );
      expect(
        sorted.map((e) => e.$1).toList(),
        ['alpha', 'bilibili', 'kugou', 'qqmusic', 'netease', 'zebra'],
      );
      expect(
        sorted.map((e) => pluginDisplayInitial(e.$2, e.$1)).toList(),
        ['A', 'B', 'K', 'Q', 'W', 'Z'],
      );
    });

    test('英文首字母忽略大小写，中文取拼音首字母', () {
      expect(pluginDisplayInitial('youtube music', 'ytmusic'), 'Y');
      expect(pluginDisplayInitial('QQ音乐', 'qqmusic'), 'Q');
      expect(pluginDisplayInitial('哔哩哔哩', 'bilibili'), 'B');
      expect(pluginDisplayInitial('酷狗音乐', 'kugou'), 'K');
      expect(pluginDisplayInitial('网易云音乐', 'netease'), 'W');
      expect(pluginDisplayInitial('😀', 'qqmusic'), 'Q');
    });

    test('首字母相同按名称长度、名称字典序、插件 id 字典序稳定排序', () {
      final sorted = sortPluginDisplayOrder(
        const [
          ('z', '爱音乐'),
          ('a', '爱音乐'),
          ('b', '阿音乐'),
          ('c', '爱乐'),
        ],
        runningOf: (_) => true,
        idOf: (e) => e.$1,
        nameOf: (e) => e.$2,
      );
      expect(sorted.map((e) => e.$1).toList(), ['c', 'a', 'z', 'b']);
    });

    test('只按显示名称排序，运行状态变化不重排', () {
      final entries = _officialFive();
      entries.firstWhere((e) => e.id == 'kugou').state = PluginState.stopped;
      entries.firstWhere((e) => e.id == 'qqmusic').state = PluginState.failed;
      entries.firstWhere((e) => e.id == 'ytmusic').state =
          PluginState.discovered;
      final sorted = sortPluginEntries(entries);
      expect(_ids(sorted), [
        'bilibili',
        'kugou',
        'qqmusic',
        'netease',
        'ytmusic',
      ]);
    });

    test('旧入口 sortPluginNavOrder 与统一比较器结果一致', () {
      final sorted = sortPluginNavOrder(
        _officialFive(),
        idOf: (e) => e.id,
        nameOf: (e) => e.manifest.name,
      );
      expect(_ids(sorted), [
        'bilibili',
        'kugou',
        'qqmusic',
        'netease',
        'ytmusic',
      ]);
      expect(
        comparePluginNavOrder(
          idA: 'netease',
          nameA: '网易云音乐',
          idB: 'qqmusic',
          nameB: 'QQ音乐',
        ),
        greaterThan(0),
      );
    });

    test('状态变化广播后顺序保持稳定，当前选中 id 不变', () async {
      final entries = _officialFive();
      PluginHost.instance.debugSetReadyEntriesForTest(entries);
      expect(_ids(PluginHost.instance.ready), [
        'bilibili',
        'kugou',
        'qqmusic',
        'netease',
        'ytmusic',
      ]);
      final emitted = <List<PluginEntry>>[];
      final sub = PluginHost.instance.changes.listen(emitted.add);
      PluginHost.instance
          .debugSetEntryStateForTest('bilibili', PluginState.stopped);
      await Future<void>.delayed(Duration.zero);
      expect(_ids(PluginHost.instance.entries), [
        'bilibili',
        'kugou',
        'qqmusic',
        'netease',
        'ytmusic',
      ]);
      expect(_ids(PluginHost.instance.ready), [
        'kugou',
        'qqmusic',
        'netease',
        'ytmusic',
      ]);
      expect(emitted, isNotEmpty);
      expect(emitted.last.first.id, 'bilibili');
      await sub.cancel();
    });
  });

  group('插件列表与音源列表共用同一排序', () {
    testWidgets('设置插件列表按统一顺序展示，状态变化后实时重排',
        (tester) async {
      final entries = _officialFive();
      PluginHost.instance.debugSetReadyEntriesForTest(entries);
      await tester.pumpWidget(MaterialApp(
        home: PluginsPage(debugEntries: PluginHost.instance.entries),
      ));
      await tester.pump();

      _expectVerticalOrder(tester, [
        find.text('哔哩哔哩'),
        find.text('酷狗音乐'),
        find.text('QQ音乐'),
        find.text('网易云音乐'),
        find.text('YouTube Music'),
      ]);
      expect(find.text('运行中'), findsNWidgets(5));

      PluginHost.instance
          .debugSetEntryStateForTest('bilibili', PluginState.stopped);
      await tester.pump();
      await tester.pump();
      _expectVerticalOrder(tester, [
        find.text('哔哩哔哩'),
        find.text('酷狗音乐'),
        find.text('QQ音乐'),
        find.text('网易云音乐'),
        find.text('YouTube Music'),
      ]);
      expect(find.text('运行中'), findsNWidgets(4));
      expect(find.text('已停止'), findsOneWidget);

      // 恢复 ready 后仍在原位置，不重排。
      PluginHost.instance
          .debugSetEntryStateForTest('bilibili', PluginState.ready);
      await tester.pump();
      await tester.pump();
      _expectVerticalOrder(tester, [
        find.text('哔哩哔哩'),
        find.text('酷狗音乐'),
        find.text('QQ音乐'),
        find.text('网易云音乐'),
        find.text('YouTube Music'),
      ]);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('插件页待安装官方区必须按统一比较器排序后再渲染',
        (tester) async {
      PlatformShell.debugOverride(NoopShell());
      PluginHost.instance.debugSetReadyEntriesForTest(const []);
      PluginHost.debugSetOfficialPluginsForTest(const [
        OfficialPluginInfo(
          id: 'ytmusic',
          name: 'YouTube Music',
          repo: 'a/y',
          asset: 'y.js',
        ),
        OfficialPluginInfo(
          id: 'netease',
          name: '网易云音乐',
          repo: 'a/n',
          asset: 'n.js',
        ),
        OfficialPluginInfo(
          id: 'qqmusic',
          name: 'QQ音乐',
          repo: 'a/q',
          asset: 'q.js',
        ),
        OfficialPluginInfo(
          id: 'bilibili',
          name: '哔哩哔哩',
          repo: 'a/b',
          asset: 'b.js',
        ),
        OfficialPluginInfo(
          id: 'kugou',
          name: '酷狗音乐',
          repo: 'a/k',
          asset: 'k.js',
        ),
      ]);
      addTearDown(() {
        PluginHost.debugSetOfficialPluginsForTest(null);
      });
      await tester.pumpWidget(const MaterialApp(
        home: PluginsPage(debugEntries: []),
      ));
      await tester.pump();
      _expectVerticalOrder(tester, [
        find.text('哔哩哔哩'),
        find.text('酷狗音乐'),
        find.text('QQ音乐'),
        find.text('网易云音乐'),
        find.text('YouTube Music'),
      ]);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('顶部胶囊菜单与底部音源列表顺序一致，状态变化不影响当前选中音源',
        (tester) async {
      _setViewSize(tester, const Size(390, 844));
      final entries = _officialFive();
      PluginHost.instance.debugSetReadyEntriesForTest(entries);
      final h = _SortHomeHarness();
      await tester.pumpWidget(h.build());
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));

      // 从本地点底部音源进入首个音源页。
      await tester.tap(find.text('音源'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      var button = tester.widget<HomeSourceMenuButton>(
          find.byType(HomeSourceMenuButton));
      expect(button.items.map((e) => e.$1).toList(), [
        'plugin:bilibili',
        'plugin:kugou',
        'plugin:qqmusic',
        'plugin:netease',
        'plugin:ytmusic',
      ]);
      expect(button.currentKey, 'plugin:bilibili');

      // 顶部胶囊菜单顺序。
      await tester.tap(find.byKey(const ValueKey('home-source-menu-trigger')));
      await tester.pumpAndSettle();
      _expectVerticalOrder(tester, [
        for (final id in [
          'bilibili',
          'kugou',
          'qqmusic',
          'netease',
          'ytmusic'
        ])
          find.byKey(ValueKey('home-source-menu-item-plugin:$id')),
      ]);

      // 选中网易云音乐。
      await tester
          .tap(find.byKey(const ValueKey('home-source-menu-item-plugin:netease')));
      await tester.pumpAndSettle();
      button = tester.widget<HomeSourceMenuButton>(
          find.byType(HomeSourceMenuButton));
      expect(button.currentKey, 'plugin:netease');
      expect(find.text('网易云音乐'), findsWidgets);

      // 底部音源列表顺序一致。
      await tester.tap(find.text('音源'));
      await tester.pumpAndSettle();
      expect(find.text('选择音源'), findsOneWidget);
      _expectVerticalOrder(tester, [
        for (final id in [
          'bilibili',
          'kugou',
          'qqmusic',
          'netease',
          'ytmusic'
        ])
          find.byKey(ValueKey('source-sheet-item-plugin:$id')),
      ]);
      await tester.tapAt(const Offset(20, 20));
      await tester.pumpAndSettle();

      // 哔哩哔哩停止后列表重排；当前选中仍是网易云音乐，胶囊文案不跳源。
      PluginHost.instance
          .debugSetEntryStateForTest('bilibili', PluginState.stopped);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pumpAndSettle();
      button = tester.widget<HomeSourceMenuButton>(
          find.byType(HomeSourceMenuButton));
      expect(button.currentKey, 'plugin:netease');
      expect(button.items.map((e) => e.$1).toList(), [
        'plugin:kugou',
        'plugin:qqmusic',
        'plugin:netease',
        'plugin:ytmusic',
      ]);
      expect(find.text('网易云音乐'), findsWidgets);
      expect(tester.takeException(), isNull);

      await tester.pumpWidget(const SizedBox());
      h.dispose();
    });

    testWidgets('扫描后侧边栏立即显示全部已启用插件，状态变化只原地更新不重排',
        (tester) async {
      _setViewSize(tester, const Size(1200, 800));
      PluginEntry raw(String id, String name) => PluginEntry(PluginManifest(
            id: id,
            name: name,
            version: '1.0.0',
            entry: 'plugin.js',
          ));
      final entries = [
        raw('bilibili', '哔哩哔哩'),
        raw('kugou', '酷狗音乐'),
        raw('qqmusic', 'QQ音乐'),
        raw('netease', '网易云音乐'),
        raw('ytmusic', 'YouTube Music'),
      ];
      // scan 完成、startEnabled 尚未全部 ready：全部已启用插件都应立刻出现。
      PluginHost.instance.debugSetEntriesForTest(entries);

      Finder navText(String label) => find.descendant(
            of: find.byKey(const ValueKey('home-sidebar')),
            matching: find.text(label),
          );
      List<Finder> orderedNav() => [
            navText('哔哩哔哩'),
            navText('酷狗音乐'),
            navText('QQ音乐'),
            navText('网易云音乐'),
            navText('YouTube Music'),
          ];

      final h = _SortHomeHarness();
      await tester.pumpWidget(h.build());
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      _expectVerticalOrder(tester, orderedNav());

      // 点击正在启动的插件：保留在原位置，页面显示加载进度指示。
      await tester.tap(navText('网易云音乐'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.byKey(const ValueKey('plugin-loading-netease')),
          findsOneWidget);
      var rail = tester.widget<NavigationRail>(find.byType(NavigationRail));
      expect(rail.selectedIndex, 4);

      // starting → failed：入口仍在原位置，页面显示可重试状态和「重试」按钮。
      PluginHost.instance
          .debugSetEntryStateForTest('netease', PluginState.failed);
      await tester.pump();
      await tester.pump();
      expect(find.byKey(const ValueKey('plugin-error-netease')),
          findsOneWidget);
      expect(find.byKey(const ValueKey('plugin-retry-netease')),
          findsOneWidget);
      expect(find.text('重试'), findsOneWidget);
      expect(find.textContaining('请'), findsNothing);
      _expectVerticalOrder(tester, orderedNav());
      rail = tester.widget<NavigationRail>(find.byType(NavigationRail));
      expect(rail.selectedIndex, 4);

      // failed → ready（带 source）：就绪插件在原位置直接替换为正式页面。
      final netease = entries.firstWhere((e) => e.id == 'netease');
      netease.source = PluginMusicSource(
        manifestId: 'netease',
        displayName: '网易云音乐',
        version: '1.0.0',
        capabilities: const {},
        process: _DummyPluginProcess(),
      );
      PluginHost.instance
          .debugSetEntryStateForTest('netease', PluginState.ready);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 150));
      expect(find.byKey(const ValueKey('plugin-loading-netease')),
          findsNothing);
      expect(
          find.byKey(const ValueKey('plugin-error-netease')), findsNothing);
      expect(find.byType(PluginPage), findsWidgets);
      _expectVerticalOrder(tester, orderedNav());
      rail = tester.widget<NavigationRail>(find.byType(NavigationRail));
      expect(rail.selectedIndex, 4);
      expect(tester.takeException(), isNull);

      await tester.pumpWidget(const SizedBox());
      h.dispose();
    });

    testWidgets('宽屏侧边栏音源导航使用同一排序', (tester) async {
      _setViewSize(tester, const Size(1200, 800));
      final entries = _officialFive();
      PluginHost.instance.debugSetReadyEntriesForTest(entries);
      final h = _SortHomeHarness();
      await tester.pumpWidget(h.build());
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));

      // 宽屏初始在本地页，插件名称只出现在侧边栏。
      _expectVerticalOrder(tester, [
        find.text('哔哩哔哩'),
        find.text('酷狗音乐'),
        find.text('QQ音乐'),
        find.text('网易云音乐'),
        find.text('YouTube Music'),
      ]);
      expect(find.byType(HomeSourceMenuButton), findsNothing);
      expect(tester.takeException(), isNull);

      await tester.pumpWidget(const SizedBox());
      h.dispose();
    });
  });
}