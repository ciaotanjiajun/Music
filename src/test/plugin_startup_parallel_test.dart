import 'dart:async';

import 'package:flutter_test/flutter_test.dart';

import 'package:music/src/framework/plugin/plugin_host.dart';
import 'package:music/src/framework/plugin/plugin_manifest.dart';
import 'package:music/src/framework/plugin/plugin_process.dart';
import 'package:music/src/framework/source/plugin_music_source.dart';

class _FakePluginProcess implements PluginProcessHandle {
  _FakePluginProcess({
    this.startDelay = Duration.zero,
    this.startError,
    this.authStateHandler,
  });

  final Duration startDelay;
  final Object? startError;
  final Future<Object?> Function()? authStateHandler;

  PluginState _state = PluginState.discovered;
  String? _lastError;

  @override
  PluginState get state => _state;

  @override
  String? get lastError => _lastError;

  @override
  bool get isRunning => _state == PluginState.ready;

  @override
  int? get pid => null;

  @override
  Future<Map<String, Object?>> start({
    Duration timeout = const Duration(seconds: 20),
    String? dataDir,
  }) async {
    _state = PluginState.starting;
    if (startDelay > Duration.zero) {
      await Future<void>.delayed(startDelay);
    }
    if (startError != null) {
      _state = PluginState.failed;
      _lastError = '$startError';
      throw startError!;
    }
    _state = PluginState.ready;
    return const <String, Object?>{};
  }

  @override
  Future<Object?> call(
    String method, [
    Map<String, Object?>? params,
    Duration timeout = const Duration(seconds: 30),
  ]) async {
    if (method == 'auth.state') {
      final handler = authStateHandler;
      if (handler != null) return handler();
      return <String, Object?>{'hasSession': true};
    }
    return <String, Object?>{};
  }

  @override
  Future<void> stop({bool graceful = true}) async {
    _state = PluginState.stopped;
  }
}

PluginEntry _entry(String id, String name) => PluginEntry(PluginManifest(
      id: id,
      name: name,
      version: '1.0.0',
      entry: 'plugin.js',
    ));

void main() {
  final host = PluginHost.instance;

  setUp(() {
    PluginMusicSource.syncSessionTimeout = const Duration(seconds: 2);
    host.debugSetProcessFactoryForTest(null);
    host.debugSetEntriesForTest(const []);
  });

  tearDown(() {
    PluginMusicSource.syncSessionTimeout = const Duration(seconds: 2);
    host.debugSetProcessFactoryForTest(null);
    host.debugSetEntriesForTest(const []);
  });

  test('startEnabled 并行启动，总耗时接近最慢插件而不是各插件耗时之和', () async {
    final entries = [
      _entry('parallel_a', '并行 A'),
      _entry('parallel_b', '并行 B'),
      _entry('parallel_c', '并行 C'),
    ];
    host.debugSetEntriesForTest(entries);
    host.debugSetProcessFactoryForTest(
      (_) => _FakePluginProcess(startDelay: const Duration(milliseconds: 150)),
    );

    final sw = Stopwatch()..start();
    await host.startEnabled();
    sw.stop();

    expect(sw.elapsedMilliseconds, lessThan(350),
        reason: '三个 150ms 插件串行需要 450ms；并行应接近 150ms');
    expect(host.ready, hasLength(3));
    for (final entry in entries) {
      expect(entry.state, PluginState.ready);
      expect(entry.source, isNotNull);
    }
  });

  test('syncSession 永久挂起时插件仍立即 ready 且不阻塞其他插件', () async {
    PluginMusicSource.syncSessionTimeout = const Duration(milliseconds: 40);
    final never = Completer<Object?>();
    final hanging = _entry('hang_a', '挂起 A');
    final normal = _entry('hang_b', '正常 B');
    host.debugSetEntriesForTest([hanging, normal]);
    host.debugSetProcessFactoryForTest((manifest) {
      if (manifest.id == 'hang_a') {
        return _FakePluginProcess(authStateHandler: () => never.future);
      }
      return _FakePluginProcess();
    });

    final sw = Stopwatch()..start();
    await host.startEnabled();
    sw.stop();

    expect(sw.elapsedMilliseconds, lessThan(200));
    expect(hanging.state, PluginState.ready);
    expect(hanging.source, isNotNull);
    expect(hanging.source!.hasSession, isFalse);
    expect(normal.state, PluginState.ready);
    expect(normal.source, isNotNull);

    // 等过短超时窗口，确认挂起会话同步结束后状态仍是 ready，且正常插件会话已同步。
    await Future<void>.delayed(const Duration(milliseconds: 120));
    expect(hanging.state, PluginState.ready);
    expect(normal.source!.hasSession, isTrue);
  });

  test('单个插件启动抛错不影响其他插件 ready', () async {
    final broken = _entry('throw_a', '抛错 A');
    final healthy = _entry('throw_b', '正常 B');
    host.debugSetEntriesForTest([broken, healthy]);
    host.debugSetProcessFactoryForTest((manifest) {
      if (manifest.id == 'throw_a') {
        return _FakePluginProcess(startError: StateError('boom'));
      }
      return _FakePluginProcess(startDelay: const Duration(milliseconds: 20));
    });

    final sw = Stopwatch()..start();
    await host.startEnabled();
    sw.stop();

    expect(sw.elapsedMilliseconds, lessThan(200));
    expect(broken.state, PluginState.failed);
    expect(broken.error, contains('boom'));
    expect(broken.source, isNull);
    expect(healthy.state, PluginState.ready);
    expect(healthy.source, isNotNull);
  });

  test('starting / ready / failed 状态切换过程中插件顺序始终固定', () async {
    final entries = [
      _entry('stable_yt', 'YouTube Music'),
      _entry('stable_wy', '网易云音乐'),
      _entry('stable_qq', 'QQ音乐'),
      _entry('stable_kg', '酷狗音乐'),
      _entry('stable_bl', '哔哩哔哩'),
    ];
    const expected = ['stable_bl', 'stable_kg', 'stable_qq', 'stable_wy', 'stable_yt'];
    host.debugSetEntriesForTest(entries);
    expect(host.entries.map((e) => e.id).toList(), expected);

    host.debugSetEntryStateForTest('stable_wy', PluginState.starting);
    expect(host.entries.map((e) => e.id).toList(), expected);
    host.debugSetEntryStateForTest('stable_qq', PluginState.failed);
    expect(host.entries.map((e) => e.id).toList(), expected);
    host.debugSetEntryStateForTest('stable_yt', PluginState.ready);
    expect(host.entries.map((e) => e.id).toList(), expected);
    host.debugSetEntryStateForTest('stable_qq', PluginState.ready);
    expect(host.entries.map((e) => e.id).toList(), expected);
  });
}
