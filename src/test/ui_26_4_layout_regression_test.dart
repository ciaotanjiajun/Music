import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:music/src/framework/platform/noop_shell.dart';
import 'package:music/src/framework/platform/platform_shell.dart';
import 'package:music/src/framework/plugin/plugin_host.dart';
import 'package:music/src/framework/plugin/plugin_manifest.dart';
import 'package:music/src/framework/plugin/plugin_process.dart';
import 'package:music/src/framework/source/music_source.dart';
import 'package:music/src/framework/source/plugin_music_source.dart';
import 'package:music/src/framework/source/source_exception.dart';
import 'package:music/src/models/models.dart';
import 'package:music/src/services/app_settings.dart';
import 'package:music/src/state/auth_controller.dart';
import 'package:music/src/state/liked_controller.dart';
import 'package:music/src/state/lyric_controller.dart';
import 'package:music/src/state/monet_controller.dart';
import 'package:music/src/state/player_controller.dart';
import 'package:music/src/state/sleep_timer_controller.dart';
import 'package:music/src/ui/adaptive.dart';
import 'package:music/src/ui/home_page.dart';
import 'package:music/src/ui/local_library_page.dart';
import 'package:music/src/ui/page_chrome.dart';
import 'package:music/src/ui/playlist_detail_page.dart';
import 'package:music/src/ui/settings_page.dart';
import 'package:music/src/ui/theme.dart';

Song _song(int id, String name) => Song(
      id: id,
      name: name,
      artists: const ['测试歌手'],
      album: '测试专辑',
      coverUrl: '',
      durationMs: 200000,
      sourceId: 'demo',
    );

Playlist _playlist() => const Playlist(
      id: 1,
      name: '测试歌单',
      coverUrl: '',
      trackCount: 2,
      creatorName: '测试账号',
      subscribed: false,
    );

class _DemoSource implements MusicSource {
  _DemoSource({this.tracks = const []});

  final List<Song> tracks;

  @override
  String get id => 'demo';
  @override
  String get displayName => '测试源';
  @override
  String get version => '1.0.0';
  @override
  Set<String> get capabilities => const {'auth', 'playlist', 'lyric'};
  @override
  bool get hasSession => true;
  @override
  bool supports(String capability) => capabilities.contains(capability);

  @override
  Future<SourcePlaylistDetail> playlistDetail(int id) async =>
      SourcePlaylistDetail(info: _playlist(), tracks: tracks);

  @override
  Future<List<int>> likedSongIds(int uid) async => const [];

  @override
  Future<Map<int, SourceStream>> songUrls(List<int> ids,
          {int br = 320000}) async =>
      throw const SourceException('测试环境不取流');

  @override
  Future<SourceLyric> lyric(int id, {bool withRomaji = false}) async =>
      const SourceLyric(lrc: '[00:00.00] 占位');

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _DummyProcess implements PluginProcessHandle {
  @override
  Future<Object?> call(
    String method, [
    Map<String, Object?>? params,
    Duration timeout = const Duration(seconds: 30),
  ]) async {
    if (method == 'auth.account') return <String, Object?>{'loggedIn': false};
    return <String, Object?>{};
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

List<PluginEntry> _makePlugins(int count) {
  final out = <PluginEntry>[];
  for (var i = 0; i < count; i++) {
    final id = i == 0 ? 'auth' : 'plugin$i';
    final name = i == 0 ? 'A网易云音乐' : 'B长名称插件${i.toString().padLeft(2, '0')}';
    final source = PluginMusicSource(
      manifestId: id,
      displayName: name,
      version: '1.0.0',
      capabilities: i == 0 ? const {'auth'} : const {},
      process: _DummyProcess(),
    );
    final entry = PluginEntry(PluginManifest(
      id: id,
      name: name,
      version: '1.0.0',
      entry: 'plugin.js',
    ));
    entry.state = PluginState.ready;
    entry.source = source;
    out.add(entry);
  }
  return out;
}

class _HomeFixture {
  _HomeFixture({MusicSource? source}) : source = source ?? _DemoSource() {
    player = PlayerController(this.source);
    auth = AuthController(this.source);
    liked = LikedController(this.source);
    timer = SleepTimerController(player);
    lyric = LyricController(this.source, player);
    monet = MonetController(player);
  }

  final MusicSource source;
  late final PlayerController player;
  late final AuthController auth;
  late final LikedController liked;
  late final SleepTimerController timer;
  late final LyricController lyric;
  late final MonetController monet;

  Widget build({double textScale = 1.0}) {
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
      child: MaterialApp(
        theme: AppTheme.light(),
        builder: (context, child) {
          final base = Theme.of(context);
          final scaled = MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(textScale)),
            child: child!,
          );
          return Theme(
            data: adaptiveThemeData(context, base),
            child: scaled,
          );
        },
        home: const HomePage(),
      ),
    );
  }

  Widget buildDetail(Playlist playlist) {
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
      child: MaterialApp(
        theme: AppTheme.light(),
        builder: (context, child) => Theme(
          data: adaptiveThemeData(context, Theme.of(context)),
          child: child!,
        ),
        home: PlaylistDetailPage(playlist: playlist),
      ),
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

Future<void> _settleFrames(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 120));
  await tester.pump(const Duration(milliseconds: 320));
}

Future<void> _teardownWidget(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox());
  await tester.pump(const Duration(milliseconds: 30));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() {
    PlatformShell.debugOverride(NoopShell());
    PluginHost.instance.debugSetReadyEntriesForTest([]);
  });
  tearDown(() {
    PlatformShell.debugOverride(null);
    PluginHost.instance.debugSetReadyEntriesForTest([]);
  });

  test('统一布局分类：compact / rail / sidebar 与平台、shortestSide 一致', () {
    AppLayout at(Size size, TargetPlatform p) =>
        resolveAppLayout(size, platform: p);

    final portrait = at(const Size(390, 844), TargetPlatform.android);
    expect(portrait.mode, AppLayoutMode.compact);
    expect(portrait.desktopDensity, isFalse);

    for (final size in const [Size(873, 393), Size(740, 360)]) {
      final phoneLandscape = at(size, TargetPlatform.android);
      expect(phoneLandscape.mode, AppLayoutMode.rail,
          reason: '$size 手机横屏走 rail');
      expect(phoneLandscape.isSidebar, isFalse, reason: '$size 不得出现桌面 sidebar');
      expect(phoneLandscape.desktopDensity, isFalse, reason: '$size 保持移动密度');
    }

    final tablet = at(const Size(1024, 768), TargetPlatform.android);
    expect(tablet.mode, AppLayoutMode.sidebar);
    expect(tablet.desktopDensity, isTrue);

    final desktopMin = at(const Size(960, 640), TargetPlatform.windows);
    expect(desktopMin.mode, AppLayoutMode.sidebar);
    expect(desktopMin.desktopDensity, isTrue);

    final desktopRail = at(const Size(760, 640), TargetPlatform.windows);
    expect(desktopRail.mode, AppLayoutMode.rail);
    expect(desktopRail.desktopDensity, isTrue);

    final linuxWide = at(const Size(1280, 720), TargetPlatform.linux);
    expect(linuxWide.mode, AppLayoutMode.sidebar);
    expect(linuxWide.desktopDensity, isTrue);
  });

  testWidgets('HomePage 手机横屏 / 平板 / 最小桌面 + 多插件 + 150% 字体：无溢出、无桌面侧栏误判且账号设置可访问',
      (tester) async {
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final cases = <({
      Size size,
      AppLayoutMode mode,
      bool desktopDensity,
      String label,
    })>[
      (
        size: const Size(873, 393),
        mode: AppLayoutMode.rail,
        desktopDensity: false,
        label: '手机横屏 873×393',
      ),
      (
        size: const Size(740, 360),
        mode: AppLayoutMode.rail,
        desktopDensity: false,
        label: '手机横屏 740×360',
      ),
      (
        size: const Size(1024, 768),
        mode: AppLayoutMode.sidebar,
        desktopDensity: true,
        label: '平板 1024×768',
      ),
      (
        size: const Size(960, 640),
        mode: AppLayoutMode.sidebar,
        desktopDensity: true,
        label: '桌面最小窗口 960×640',
      ),
      (
        size: const Size(390, 844),
        mode: AppLayoutMode.compact,
        desktopDensity: false,
        label: '手机竖屏 390×844',
      ),
    ];

    for (final c in cases) {
      tester.view.physicalSize = c.size;
      final plugins = _makePlugins(10);
      PluginHost.instance.debugSetReadyEntriesForTest(plugins);
      final fixture = _HomeFixture();
      await tester.pumpWidget(fixture.build(textScale: 1.5));
      await _settleFrames(tester);
      expect(tester.takeException(), isNull, reason: '${c.label} 初始渲染不得溢出');

      final homeElement = tester.element(find.byType(HomePage));
      expect(appLayoutOf(homeElement).mode, c.mode, reason: c.label);
      expect(AppDensity.of(homeElement).isDesktop, c.desktopDensity,
          reason: '${c.label} 密度档位统一跟随布局分类');

      final sidebar = find.byKey(const ValueKey('home-sidebar'));
      final rail = find.byKey(const ValueKey('home-rail'));
      expect(find.byKey(const ValueKey('home-bottom-nav')),
          c.mode == AppLayoutMode.compact ? findsOneWidget : findsNothing,
          reason: '${c.label} 底部导航只在 compact 出现');

      if (c.mode == AppLayoutMode.compact) {
        expect(sidebar, findsNothing, reason: '${c.label} 手机竖屏不得出现桌面侧边栏');
        expect(rail, findsNothing);
      } else if (c.mode == AppLayoutMode.rail) {
        expect(sidebar, findsNothing, reason: '${c.label} 手机横屏不得出现桌面 _sidebar');
        expect(rail, findsOneWidget);

        // 所有导航项可滚动到达：最后一个插件与设置都在 rail 内部滚动视图里。
        final settingsRail = find.byKey(const ValueKey('rail-nav-settings'));
        await tester.ensureVisible(settingsRail);
        await tester.pump();
        final settingsRect = tester.getRect(settingsRail);
        expect(settingsRect.top, greaterThanOrEqualTo(-0.1), reason: c.label);
        expect(settingsRect.bottom, lessThanOrEqualTo(c.size.height + 0.1),
            reason: '${c.label} 设置项可滚动到可视区');

        // 选中 auth 插件后：顶部账号入口可访问，保持移动密度。
        final authRail = find.byKey(const ValueKey('rail-nav-plugin:auth'));
        await tester.ensureVisible(authRail);
        await tester.pump();
        await tester.tap(authRail);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 120));
        expect(find.byKey(const ValueKey('home-top-account')), findsOneWidget,
            reason: '${c.label} 手机横屏顶部账号入口可见可点');

        // 设置入口点击后进入设置页。
        await tester.ensureVisible(settingsRail);
        await tester.pump();
        await tester.tap(settingsRail);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 120));
        expect(find.byType(SettingsPage), findsOneWidget,
            reason: '${c.label} 设置入口可访问');
      } else {
        expect(sidebar, findsOneWidget);
        expect(rail, findsNothing);
        // 桌面侧栏由官方 NavigationRail extended 承载，不再自绘 _SideNavItem。
        expect(find.byType(NavigationRail), findsOneWidget);
        expect(
          tester.widget<NavigationRail>(find.byType(NavigationRail)).extended,
          isTrue,
        );

        final authSide = find.byKey(const ValueKey('side-nav-plugin:auth'));
        await tester.ensureVisible(authSide);
        await tester.pump();
        await tester.tap(authSide);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 120));

        // 选中插件后账号卡出现在侧栏底部；空间不足时整体滚动，无溢出裁切。
        final account = find.byKey(const ValueKey('side-user-card'));
        await tester.ensureVisible(account);
        await tester.pump();
        final accountRect = tester.getRect(account);
        expect(accountRect.top, greaterThanOrEqualTo(-0.1), reason: c.label);
        expect(accountRect.bottom, lessThanOrEqualTo(c.size.height + 0.1),
            reason: '${c.label} 账号卡可滚动到达');

        final settingsSide = find.byKey(const ValueKey('side-nav-settings'));
        await tester.ensureVisible(settingsSide);
        await tester.pump();
        final settingsRect = tester.getRect(settingsSide);
        expect(settingsRect.top, greaterThanOrEqualTo(-0.1), reason: c.label);
        expect(settingsRect.bottom, lessThanOrEqualTo(c.size.height + 0.1),
            reason: '${c.label} 设置可滚动到达');
        await tester.tap(settingsSide);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 120));
        expect(find.byType(SettingsPage), findsOneWidget,
            reason: '${c.label} 设置入口可访问');
      }

      expect(tester.takeException(), isNull, reason: '${c.label} 交互后不得溢出');
      await _teardownWidget(tester);
      fixture.dispose();
    }
  });

  testWidgets('主页与歌单详情页 MiniPlayer 水平中心一致且不遮挡侧栏；手机 compact 位置不回退',
      (tester) async {
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final song = _song(1, '测试歌曲');
    for (final size in const [Size(1280, 720), Size(960, 640)]) {
      tester.view.physicalSize = size;
      final plugins = _makePlugins(1);
      PluginHost.instance.debugSetReadyEntriesForTest(plugins);
      final source = _DemoSource(tracks: [song]);
      final homeFixture = _HomeFixture(source: source);
      unawaited(homeFixture.player.playQueue([song], 0));
      await tester.pumpWidget(homeFixture.build());
      await _settleFrames(tester);
      expect(tester.takeException(), isNull, reason: '$size 主页无溢出');
      expect(find.byKey(const ValueKey('home-sidebar')), findsOneWidget);
      expect(find.byKey(const ValueKey('mini-player-shell')), findsOneWidget);

      final sidebarRect =
          tester.getRect(find.byKey(const ValueKey('home-sidebar')));
      final homeMiniRect =
          tester.getRect(find.byKey(const ValueKey('mini-player-shell')));
      final expectedMax = math.min(
        720.0,
        size.width - 2 * (sidebarRect.width + 16),
      );

      expect(homeMiniRect.center.dx, closeTo(size.width / 2, 0.5),
          reason: '$size 主页播放条相对整窗水平居中');
      expect(homeMiniRect.width, lessThanOrEqualTo(expectedMax + 0.01),
          reason: '$size 主页播放条受侧栏避让上限约束');
      expect(homeMiniRect.left,
          greaterThanOrEqualTo(sidebarRect.right + 16 - 0.01),
          reason: '$size 主页播放条不覆盖左侧边栏');
      expect(
          find.descendant(
            of: find.byType(HomePage),
            matching: find.byKey(const ValueKey('mini-player-shell')),
          ),
          findsOneWidget,
          reason: '$size 主页播放条在根级浮层，不再局限在内容列内');
      expect(
        HomeFloatingMiniInset.of(tester.element(find.byType(LocalLibraryPage))),
        kHomeDesktopMiniReserve,
        reason: '$size 桌面非紧凑主页为悬浮播放条保留了底部滚动占位',
      );
      await _teardownWidget(tester);
      homeFixture.dispose();

      final detailFixture = _HomeFixture(source: source);
      unawaited(detailFixture.player.playQueue([song], 0));
      await tester.pumpWidget(detailFixture.buildDetail(_playlist()));
      await _settleFrames(tester);
      expect(tester.takeException(), isNull, reason: '$size 歌单详情无溢出');
      expect(find.byKey(const ValueKey('mini-player-shell')), findsOneWidget);

      final detailMiniRect =
          tester.getRect(find.byKey(const ValueKey('mini-player-shell')));
      expect(detailMiniRect.center.dx, closeTo(size.width / 2, 0.5),
          reason: '$size 歌单详情播放条按整窗居中');
      expect(homeMiniRect.center.dx, closeTo(detailMiniRect.center.dx, 0.5),
          reason: '$size 主页与歌单详情 MiniPlayer 水平中心必须一致');
      expect(homeMiniRect.bottom, closeTo(detailMiniRect.bottom, 0.5),
          reason: '$size 主页浮层与 PushedMiniPlayerBar 底部间距/安全区一致');
      await _teardownWidget(tester);
      detailFixture.dispose();
    }

    // 手机横屏 rail：播放条避开 rail，不覆盖导航；移动密度不回归。
    tester.view.physicalSize = const Size(740, 360);
    PluginHost.instance.debugSetReadyEntriesForTest(_makePlugins(1));
    final landscape = _HomeFixture(source: _DemoSource(tracks: [song]));
    unawaited(landscape.player.playQueue([song], 0));
    await tester.pumpWidget(landscape.build());
    await _settleFrames(tester);
    expect(tester.takeException(), isNull, reason: '740×360 手机横屏无溢出');
    expect(find.byKey(const ValueKey('home-sidebar')), findsNothing);
    final railRect = tester.getRect(find.byKey(const ValueKey('home-rail')));
    final landscapeMini =
        tester.getRect(find.byKey(const ValueKey('mini-player-shell')));
    expect(landscapeMini.center.dx, closeTo(740 / 2, 0.5));
    expect(landscapeMini.left, greaterThanOrEqualTo(railRect.right + 16 - 0.01),
        reason: '740×360 播放条不遮挡 rail');
    expect(landscapeMini.width,
        lessThanOrEqualTo(740 - 2 * (railRect.width + 16) + 0.01));
    expect(
      HomeFloatingMiniInset.of(tester.element(find.byType(LocalLibraryPage))),
      kHomeFloatingMiniReserve,
      reason: '手机横屏 rail 仍按移动密度保留播放条底部占位',
    );
    await _teardownWidget(tester);
    landscape.dispose();

    // 手机竖屏 compact：保持原有悬浮在底部导航上方的位置不变。
    tester.view.physicalSize = const Size(390, 844);
    PluginHost.instance.debugSetReadyEntriesForTest(_makePlugins(1));
    final portrait = _HomeFixture(source: _DemoSource(tracks: [song]));
    unawaited(portrait.player.playQueue([song], 0));
    await tester.pumpWidget(portrait.build());
    await _settleFrames(tester);
    expect(tester.takeException(), isNull, reason: '390×844 手机竖屏无溢出');
    expect(find.byKey(const ValueKey('home-sidebar')), findsNothing);
    expect(find.byKey(const ValueKey('home-bottom-nav')), findsOneWidget);
    final portraitMini =
        tester.getRect(find.byKey(const ValueKey('mini-player-shell')));
    final bottomNav =
        tester.getRect(find.byKey(const ValueKey('home-bottom-nav')));
    expect(portraitMini.center.dx, closeTo(390 / 2, 0.5));
    expect(portraitMini.bottom, lessThanOrEqualTo(bottomNav.top + 0.5),
        reason: '手机 compact 迷你播放条仍在底部导航上方');
    await _teardownWidget(tester);
    portrait.dispose();
  });
}
