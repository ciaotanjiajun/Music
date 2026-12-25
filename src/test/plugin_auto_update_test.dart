import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';

import 'package:music/src/app_version.dart';
import 'package:music/src/framework/platform/noop_shell.dart';
import 'package:music/src/framework/platform/platform_shell.dart';
import 'package:music/src/framework/plugin/plugin_host.dart';
import 'package:music/src/framework/plugin/plugin_manifest.dart';
import 'package:music/src/framework/plugin/plugin_release.dart';
import 'package:music/src/framework/plugin/plugin_update_center.dart';
import 'package:music/src/framework/source/music_source.dart';
import 'package:music/src/services/app_settings.dart';
import 'package:music/src/services/profile_store.dart';
import 'package:music/src/state/auth_controller.dart';
import 'package:music/src/state/liked_controller.dart';
import 'package:music/src/state/lyric_controller.dart';
import 'package:music/src/state/monet_controller.dart';
import 'package:music/src/state/player_controller.dart';
import 'package:music/src/state/sleep_timer_controller.dart';
import 'package:music/src/ui/home_page.dart';
import 'package:music/src/ui/plugins_page.dart';

PluginEntry _entry(
  String id,
  String name, {
  String version = '2026.12.24',
  String? updateUrl = 'https://example.com/plugin.js',
  String description = '演示插件说明',
}) {
  final entry = PluginEntry(PluginManifest(
    id: id,
    name: name,
    version: version,
    entry: 'plugin.js',
    updateUrl: updateUrl,
    description: description,
  ));
  entry.state = PluginState.ready;
  return entry;
}

Future<void> _seedCatalogFresh() async {
  final store = ProfileStore.instance;
  await store.remove('official_plugin_catalog_json');
  await store.setInt(
      'official_plugin_catalog_at', DateTime.now().millisecondsSinceEpoch);
  await store.flush();
}

Future<void> _resetProfileKeys() async {
  final store = ProfileStore.instance;
  await store.remove('plugin.demo.auto_update');
  await store.remove('plugin.demo.enabled');
  await store.flush();
}

void _setViewSize(WidgetTester tester, Size size) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

class _AutoHomeSource implements MusicSource {
  @override
  String get id => 'auto-demo';
  @override
  String get displayName => '自动更新测试音源';
  @override
  Set<String> get capabilities => const {};
  @override
  bool get hasSession => false;
  @override
  bool supports(String capability) => false;
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _AutoHomeHarness {
  _AutoHomeHarness() {
    player = PlayerController(source);
    auth = AuthController(source);
    liked = LikedController(source);
    timer = SleepTimerController(player);
    lyric = LyricController(source, player);
    monet = MonetController(player);
  }

  final _AutoHomeSource source = _AutoHomeSource();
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

void main() {
  setUp(() async {
    PlatformShell.debugOverride(NoopShell());
    final host = PluginHost.instance;
    PluginHost.debugSetOfficialPluginsForTest(null);
    host.debugResetAutoSyncForTest();
    host.debugSetReadyEntriesForTest([]);
    await AppSettings.instance
        .setUpdateChannel(AppSettings.updateChannelStable);
    await _seedCatalogFresh();
    await _resetProfileKeys();
    await ProfileStore.instance.flush();
  });

  tearDown(() async {
    final host = PluginHost.instance;
    host.debugResetAutoSyncForTest();
    host.debugSetReadyEntriesForTest([]);
    PluginHost.debugSetOfficialPluginsForTest(null);
    await AppSettings.instance
        .setUpdateChannel(AppSettings.updateChannelStable);
    await _resetProfileKeys();
    await ProfileStore.instance.flush();
  });

  group('未来版本与结果文案', () {
    test('未来日期版本识别，修正后的当天版本不误判', () {
      expect(pluginVersionHasFutureDate('2026.12.25', '2026.12.24'), isTrue);
      expect(pluginVersionHasFutureDate('2026.12.26', '2026.12.24'), isTrue);
      expect(pluginVersionHasFutureDate('2026.12.27', '2026.12.24'), isTrue);
      expect(pluginVersionHasFutureDate('2026.12.24', '2026.12.24'), isFalse);
      expect(
          pluginVersionHasFutureDate('2026.12.24.2', '2026.12.24'), isFalse);
      expect(pluginVersionHasFutureDate('2026.12.23.9', '2026.12.24'), isFalse);
    });

    test('自动更新结果文案：成功 / 已是最新 / 失败带具体原因', () {
      expect(PluginUpdateResult.updated('2026.12.24.3').message, '已更新到 2026.12.24.3');
      expect(PluginUpdateResult.upToDate().message, '已是最新版本');
      final failed = PluginUpdateResult.failed('GitHub API HTTP 403');
      expect(failed.action, PluginUpdateAction.failed);
      expect(failed.message, '自动更新失败：GitHub API HTTP 403');
      expect(failed.error, 'GitHub API HTTP 403');
    });

    test('已安装未来版本不自动降级，提示手动卸载重装当天修正版', () async {
      final today = AppVersion.date.split('.').map(int.parse).toList();
      final tomorrow =
          DateTime.utc(today[0], today[1], today[2]).add(const Duration(days: 1));
      final futureVersion = '${tomorrow.year}.'
          '${tomorrow.month.toString().padLeft(2, '0')}.'
          '${tomorrow.day.toString().padLeft(2, '0')}';
      final entry = _entry('demo', '演示插件', version: futureVersion);
      final result = await PluginHost.instance.autoUpdatePlugin(entry);
      expect(result.action, PluginUpdateAction.blocked);
      expect(result.message, contains('已安装未来版本'));
      expect(result.message, contains('请手动卸载后重装 ${AppVersion.date}.x'));
      expect(entry.lastUpdateError, contains('${AppVersion.date}.x'));
      expect(entry.lastUpdateCheckAt, isNotNull);
      expect(entry.availableUpdate, isNull);
    });

    test('测试版渠道检查失败时记录原因，不静默回退旧稳定版地址', () async {
      const official = OfficialPluginInfo(
        id: 'demo',
        name: '演示插件',
        repo: 'ciaotanjiajun/Music-Plugin-Demo',
        asset: 'demo.js',
      );
      PluginHost.debugSetOfficialPluginsForTest(const [official]);
      await AppSettings.instance
          .setUpdateChannel(AppSettings.updateChannelBeta);
      await ProfileStore.instance.flush();
      final entry = _entry('demo', '演示插件',
          updateUrl: 'https://example.com/old-plugin.js');
      final requests = <String>[];
      final client = MockClient((req) async {
        requests.add(req.url.toString());
        if (req.url.path.contains('/repos/')) {
          return http.Response('server error', 500);
        }
        if (req.url.path.endsWith('releases.atom')) {
          return http.Response('atom error', 500);
        }
        // 稳定版 latest 地址若被请求，会返回看似可用的脚本；测试断言它没被访问。
        return http.Response(
          '/* @id demo\n @name 演示插件\n @version 2026.12.25 */\n'
          'module.exports = { dispatch() {} };',
          200,
        );
      });
      final remote = await http.runWithClient(
        () => PluginHost.instance.checkUpdate(entry),
        () => client,
      );
      expect(remote, isNull);
      expect(entry.updateCheckFailed, isTrue);
      expect(entry.lastUpdateError, contains('GitHub API HTTP 500'));
      expect(entry.lastUpdateError, contains('releases.atom HTTP 500'));
      expect(entry.availableUpdate, isNull);
      expect(
        requests.where((u) => u.contains('/releases/latest/download/')),
        isEmpty,
        reason: '测试版检查失败不得静默回退稳定版 latest 地址',
      );
    });
  });

  group('启动同步与前台恢复节流', () {
    test('宿主 ready 后立即同步；1 小时内跳过，超过 1 小时再检查', () async {
      final host = PluginHost.instance;
      var now = DateTime(2026, 12, 24, 9);
      host.debugSetAutoSyncNowForTest(() => now);
      final entry = _entry('demo', '演示插件');
      await ProfileStore.instance.setBool('plugin.demo.auto_update', true);
      await ProfileStore.instance.flush();
      host.debugSetReadyEntriesForTest([entry]);
      final calls = <String>[];
      host.debugSetAutoUpdateRunnerForTest((e) async {
        calls.add(e.id);
        return PluginUpdateResult.upToDate();
      });

      await host.onPluginsReady();
      expect(calls, ['demo']);
      expect(host.lastAutoSyncAt, now);
      expect(entry.lastUpdateResult, '已是最新版本');

      now = now.add(const Duration(minutes: 30));
      await host.syncOfficialPlugin();
      expect(calls, ['demo'], reason: '距上次检查不足 1 小时应跳过');

      now = now.add(const Duration(minutes: 31));
      await host.syncOfficialPlugin();
      expect(calls, ['demo', 'demo'], reason: '超过 1 小时后应再次检查');
      expect(entry.lastUpdateResult, '已是最新版本');
    });

    test('关闭自动更新的插件启动同步跳过', () async {
      final host = PluginHost.instance;
      host.debugSetAutoSyncNowForTest(() => DateTime(2026, 12, 24, 9));
      final entry = _entry('demo', '演示插件');
      await ProfileStore.instance.setBool('plugin.demo.auto_update', false);
      await ProfileStore.instance.flush();
      host.debugSetReadyEntriesForTest([entry]);
      var calls = 0;
      host.debugSetAutoUpdateRunnerForTest((e) async {
        calls++;
        return PluginUpdateResult.upToDate();
      });
      await host.onPluginsReady();
      expect(calls, 0);
    });

    test('并发同步防重入，复用同一个进行中的 Future', () async {
      final host = PluginHost.instance;
      host.debugSetAutoSyncNowForTest(() => DateTime(2026, 12, 24, 9));
      final entry = _entry('demo', '演示插件');
      await ProfileStore.instance.setBool('plugin.demo.auto_update', true);
      await ProfileStore.instance.flush();
      host.debugSetReadyEntriesForTest([entry]);
      var calls = 0;
      host.debugSetAutoUpdateRunnerForTest((e) async {
        calls++;
        await Future<void>.delayed(const Duration(milliseconds: 20));
        return PluginUpdateResult.upToDate();
      });
      final f1 = host.syncOfficialPlugin(force: true);
      final f2 = host.syncOfficialPlugin(force: true);
      await Future.wait([f1, f2]);
      expect(calls, 1);
    });
  });

  group('插件卡自动更新开关与错误提示', () {
    testWidgets('开启自动更新立即检查并更新，刷新插件卡版本号与状态',
        (tester) async {
      _setViewSize(tester, const Size(900, 1600));
      final host = PluginHost.instance;
      final entry = _entry('demo', '演示插件');
      await ProfileStore.instance.setBool('plugin.demo.auto_update', false);
      await ProfileStore.instance.flush();
      host.debugSetReadyEntriesForTest([entry]);
      var calls = 0;
      host.debugSetAutoUpdateRunnerForTest((e) async {
        calls++;
        final updated = _entry('demo', '演示插件', version: '2026.12.24.3');
        host.debugSetReadyEntriesForTest([updated], notify: true);
        return PluginUpdateResult.updated('2026.12.24.3');
      });
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(body: PluginsPage(debugEntries: [entry])),
      ));
      await tester.pump();
      expect(find.text('v2026.12.24'), findsOneWidget);
      expect(find.text('自动更新'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('plugin-auto-update-demo')));
      await tester.pump();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      expect(calls, 1);
      expect(find.text('v2026.12.24.3'), findsOneWidget);
      expect(find.textContaining('已更新到 2026.12.24.3'), findsOneWidget);
      expect(find.text('运行中'), findsOneWidget);

      await ProfileStore.instance.flush();
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('开启自动更新已是最新显示「已是最新版本」', (tester) async {
      _setViewSize(tester, const Size(900, 1600));
      final host = PluginHost.instance;
      final entry = _entry('demo', '演示插件');
      await ProfileStore.instance.setBool('plugin.demo.auto_update', false);
      await ProfileStore.instance.flush();
      host.debugSetReadyEntriesForTest([entry]);
      host.debugSetAutoUpdateRunnerForTest(
          (e) async => PluginUpdateResult.upToDate());
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(body: PluginsPage(debugEntries: [entry])),
      ));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('plugin-auto-update-demo')));
      await tester.pump();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.text('已是最新版本'), findsOneWidget);
      expect(find.text('v2026.12.24'), findsOneWidget);
      await ProfileStore.instance.flush();
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('自动更新失败显示具体原因，详情可看最近检查与失败',
        (tester) async {
      _setViewSize(tester, const Size(900, 1600));
      final host = PluginHost.instance;
      final entry = _entry('demo', '演示插件', description: '演示插件说明');
      await ProfileStore.instance.setBool('plugin.demo.auto_update', false);
      await ProfileStore.instance.flush();
      host.debugSetReadyEntriesForTest([entry]);
      host.debugSetAutoUpdateRunnerForTest((e) async =>
          PluginUpdateResult.failed('GitHub API HTTP 403'));
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(body: PluginsPage(debugEntries: [entry])),
      ));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('plugin-auto-update-demo')));
      await tester.pump();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      expect(
          find.textContaining('自动更新失败：GitHub API HTTP 403'), findsOneWidget);
      expect(find.textContaining('最近失败：GitHub API HTTP 403'), findsOneWidget);

      await tester.tap(find.text('演示插件').first);
      await tester.pumpAndSettle();
      expect(find.text('自动更新：已开启'), findsOneWidget);
      expect(find.text('启动时自动升级到新版本\n关闭后仅手动检查更新'),
          findsOneWidget);
      expect(find.textContaining('最近检查：'), findsOneWidget);
      expect(find.textContaining('最近失败：GitHub API HTTP 403'), findsWidgets);
      await tester.tap(find.text('知道了'));
      await tester.pumpAndSettle();
      await ProfileStore.instance.flush();
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('主播放页回到前台触发节流同步，超过 1 小时再检查',
        (tester) async {
      _setViewSize(tester, const Size(390, 844));
      final host = PluginHost.instance;
      var now = DateTime(2026, 12, 24, 9);
      host.debugSetAutoSyncNowForTest(() => now);
      final entry = _entry('demo', '演示插件');
      await ProfileStore.instance.setBool('plugin.demo.auto_update', true);
      await ProfileStore.instance.flush();
      host.debugSetReadyEntriesForTest([entry]);
      var calls = 0;
      host.debugSetAutoUpdateRunnerForTest((e) async {
        calls++;
        return PluginUpdateResult.upToDate();
      });
      await host.onPluginsReady();
      expect(calls, 1);
      final h = _AutoHomeHarness();
      await tester.pumpWidget(h.build());
      await tester.pump();

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      await tester.pump();
      expect(calls, 1);

      now = now.add(const Duration(hours: 1, minutes: 1));
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(calls, 2);

      await tester.pumpWidget(const SizedBox());
      h.dispose();
      await ProfileStore.instance.flush();
    });

    testWidgets('插件更新成功后主导航标题立即刷新', (tester) async {
      _setViewSize(tester, const Size(1200, 800));
      final host = PluginHost.instance;
      final entry = _entry('demo', '演示插件');
      host.debugSetReadyEntriesForTest([entry]);
      host.debugSetAutoUpdateRunnerForTest((e) async {
        final updated = _entry('demo', '演示插件新版', version: '2026.12.24.3');
        host.debugSetReadyEntriesForTest([updated], notify: true);
        return PluginUpdateResult.updated('2026.12.24.3');
      });
      final h = _AutoHomeHarness();
      await tester.pumpWidget(h.build());
      await tester.pump();
      expect(find.text('演示插件'), findsOneWidget);

      await host.autoUpdatePlugin(entry);
      await tester.pump();
      await tester.pump();
      expect(find.text('演示插件新版'), findsOneWidget);
      expect(find.text('演示插件'), findsNothing);

      await tester.pumpWidget(const SizedBox());
      h.dispose();
      await ProfileStore.instance.flush();
    });
  });
}