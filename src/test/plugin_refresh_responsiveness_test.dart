import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:music/src/framework/platform/noop_shell.dart';
import 'package:music/src/framework/platform/platform_shell.dart';
import 'package:music/src/framework/plugin/plugin_host.dart';
import 'package:music/src/framework/plugin/plugin_manifest.dart';
import 'package:music/src/framework/plugin/plugin_update_center.dart';
import 'package:music/src/ui/plugins_page.dart';

PluginEntry _entry(String id, String name, {String version = '2026.12.27'}) {
  final entry = PluginEntry(PluginManifest(
    id: id,
    name: name,
    version: version,
    entry: 'plugin.js',
    updateUrl: 'https://$id.example/plugin.js',
  ));
  entry.state = PluginState.ready;
  return entry;
}

String _script(String id, String name, String version) =>
    '/* @id $id\n @name $name\n @version $version */\n'
    'module.exports = { dispatch() {} };';

void _setViewSize(WidgetTester tester, Size size) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

Future<void> _flingDown(WidgetTester tester) async {
  await tester.fling(find.byType(ListView).first, const Offset(0, 360), 1100);
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 250));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    PlatformShell.debugOverride(NoopShell());
    final host = PluginHost.instance;
    host.debugSetRefreshHooksForTest();
    host.debugSetReadyEntriesForTest([]);
  });

  tearDown(() {
    final host = PluginHost.instance;
    host.debugSetRefreshHooksForTest();
    host.debugSetReadyEntriesForTest([]);
    PlatformShell.debugOverride(null);
  });

  test('批量检查更新时单个插件超时记为失败，其余插件继续检查', () async {
    final host = PluginHost.instance;
    host.debugSetRefreshHooksForTest(refreshCatalog: (_) async => true);
    final slow = _entry('slow', '慢插件');
    final fast = _entry('fast', '快插件');
    host.debugSetReadyEntriesForTest([slow, fast]);

    final client = MockClient((req) async {
      if (req.url.host == 'slow.example') {
        await Future<void>.delayed(const Duration(milliseconds: 120));
      }
      return http.Response(
        _script(req.url.host.split('.').first, 'Plugin', '2026.12.27'),
        200,
      );
    });

    final summary = await http.runWithClient(
      () => host.checkAllPluginUpdates(
        perPluginTimeout: const Duration(milliseconds: 30),
      ),
      () => client,
    );

    expect(summary.checked, 2);
    expect(summary.failedNames, contains('慢插件'));
    expect(slow.updateCheckFailed, isTrue);
    expect(slow.lastUpdateError, '检查超时');
    expect(fast.updateCheckFailed, isFalse,
        reason: '${fast.lastUpdateError} | ${fast.lastUpdateResult}');
    expect(fast.lastUpdateResult, '已是最新版本');

    // 等待慢插件底层请求收尾，避免测试残留计时器。
    await Future<void>.delayed(const Duration(milliseconds: 150));
  });

  testWidgets('下拉刷新在扫描完成后立即结束，不被全部插件更新检查阻塞，按钮保持可用', (tester) async {
    _setViewSize(tester, const Size(390, 800));
    final host = PluginHost.instance;
    final entry = _entry('demo', '演示插件');
    final pendingUpdateCheck = Completer<PluginUpdateSummary>();
    addTearDown(() {
      if (!pendingUpdateCheck.isCompleted) {
        pendingUpdateCheck.complete(
          const PluginUpdateSummary(checked: 1, updates: []),
        );
      }
    });
    var scanCalls = 0;
    host.debugSetRefreshHooksForTest(
      refreshCatalog: (_) async => true,
      scan: () async {
        scanCalls++;
        host.debugSetReadyEntriesForTest([entry], notify: true);
      },
      checkAllUpdates: () => pendingUpdateCheck.future,
    );

    await tester.pumpWidget(const MaterialApp(home: PluginsPage()));
    await tester.pumpAndSettle();
    expect(find.text('演示插件'), findsOneWidget);
    expect(scanCalls, 1);

    await _flingDown(tester);
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump();
    expect(scanCalls, 2,
        reason:
            'refresh=${find.byType(RefreshProgressIndicator).evaluate().length}');
    expect(find.byType(RefreshProgressIndicator), findsNothing,
        reason: '刷新指示器应在扫描完成后结束，而不是等待全部更新检查');

    final refreshButton = tester.widget<IconButton>(
      find.ancestor(
        of: find.byIcon(Icons.refresh_rounded),
        matching: find.byType(IconButton),
      ),
    );
    expect(refreshButton.onPressed, isNotNull, reason: '刷新按钮不应保持置灰');
    final popup = tester.widget(find.byWidgetPredicate(
      (w) => w is PopupMenuButton,
    )) as PopupMenuButton;
    expect(popup.enabled, isTrue, reason: '右上角添加插件入口不应保持置灰');

    final checkButton = tester.widget<ButtonStyleButton>(
      find.ancestor(
        of: find.text('一键检查更新'),
        matching: find.byWidgetPredicate((w) => w is ButtonStyleButton),
      ),
    );
    expect(checkButton.onPressed, isNull, reason: '后台更新检查进行中应禁用重复检查');

    pendingUpdateCheck.complete(
      const PluginUpdateSummary(checked: 1, updates: []),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.text('全部已是最新'), findsOneWidget);
    expect(find.byType(RefreshProgressIndicator), findsNothing);
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const SizedBox());
  });
}
