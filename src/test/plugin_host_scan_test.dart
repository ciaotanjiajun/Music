// PluginHost.scan() 竞态回归：
// 插件处于 starting 状态时，进程已创建但 start 仍在 await；
// 此时扫描必须复用旧条目，不能重建条目让插件从宿主表里掉出去。
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:music/src/framework/plugin/plugin_host.dart';
import 'package:music/src/framework/plugin/plugin_manifest.dart';
import 'package:music/src/framework/plugin/plugin_process.dart';

class _FakeStartingProcess implements PluginProcessHandle {
  @override
  PluginState get state => PluginState.starting;

  @override
  String? get lastError => null;

  @override
  bool get isRunning => false;

  @override
  int? get pid => null;

  @override
  Future<Map<String, Object?>> start({
    Duration timeout = const Duration(seconds: 20),
    String? dataDir,
  }) async =>
      const <String, Object?>{};

  @override
  Future<Object?> call(
    String method, [
    Map<String, Object?>? params,
    Duration timeout = const Duration(seconds: 20),
  ]) async =>
      null;

  @override
  Future<void> stop({bool graceful = true}) async {}
}

void main() {
  test('scan 扫描到 starting 状态的插件时复用旧条目，不重建导致掉运行', () async {
    final tmp = Directory.systemTemp.createTempSync('music-plugin-scan-');
    final host = PluginHost.instance;
    addTearDown(() {
      host.debugSetPluginsDirForTest(null);
      host.debugSetReadyEntriesForTest([]);
      if (tmp.existsSync()) tmp.deleteSync(recursive: true);
    });

    final pluginDir = Directory('${tmp.path}${Platform.pathSeparator}demo')
      ..createSync(recursive: true);
    final manifest = PluginManifest(
      id: 'demo',
      name: '演示插件',
      version: '2026.12.27',
      entry: 'plugin.js',
      updateUrl: 'https://example.com/demo.js',
    );
    File('${pluginDir.path}${Platform.pathSeparator}manifest.json')
        .writeAsStringSync(jsonEncode(manifest.toJson()));
    File('${pluginDir.path}${Platform.pathSeparator}plugin.js')
        .writeAsStringSync('module.exports = { dispatch() {} };');

    host.debugSetPluginsDirForTest(tmp.path);
    final old = PluginEntry(manifest.copyWith(dir: pluginDir))
      ..process = _FakeStartingProcess()
      ..state = PluginState.starting;
    host.debugSetReadyEntriesForTest([old]);
    host.debugSetEntryStateForTest('demo', PluginState.starting, notify: false);

    await host.scan();

    expect(host.entries, hasLength(1));
    final scanned = host.entries.single;
    expect(identical(scanned, old), isTrue,
        reason: 'starting 条目必须复用，不能重建为 discovered 新条目');
    expect(scanned.state, PluginState.starting);
    expect(identical(scanned.process, old.process), isTrue);
  });
}
