import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:music/src/framework/plugin/js_plugin_process.dart';
import 'package:music/src/framework/plugin/plugin_manifest.dart';

/// 独立插件仓库（与主程序仓库分开）的本地检出路径；可用环境变量覆盖。
File? _locateNeteasePlugin() {
  final fromEnv = Platform.environment['MUSIC_NETEASE_PLUGIN_PATH'] ?? '';
  final candidates = <String>[
    if (fromEnv.trim().isNotEmpty) fromEnv.trim(),
    '../../Music-Plugin-Netease/plugins/netease/plugin.js',
    '../plugins/netease/plugin.js',
  ];
  for (final p in candidates) {
    final f = File(p);
    if (f.existsSync()) return f;
  }
  return null;
}

Future<JsPluginProcess> _startFixture(String script, String id) async {
  final tmp = Directory.systemTemp.createTempSync('music_js_plugin_test_');
  addTearDown(() {
    try {
      tmp.deleteSync(recursive: true);
    } catch (_) {}
  });
  final pluginDir = Directory(
      '${tmp.path}${Platform.pathSeparator}plugins${Platform.pathSeparator}$id');
  pluginDir.createSync(recursive: true);
  final scriptFile = File('${pluginDir.path}${Platform.pathSeparator}plugin.js');
  scriptFile.writeAsStringSync(script);
  final meta = PluginManifest.parseScript(script, fileName: 'plugin.js')!;
  final manifest = PluginManifest(
    id: meta.id,
    name: meta.name,
    version: meta.version,
    entry: 'plugin.js',
    kind: 'js',
    capabilities: meta.capabilities,
    description: meta.description,
    dir: pluginDir,
  );
  final logs = <String>[];
  final process = JsPluginProcess(manifest, onLog: logs.add);
  addTearDown(() async {
    await process.stop();
  });
  final hello = await process.start(
    dataDir: tmp.path,
    timeout: const Duration(seconds: 25),
  );
  expect(hello['protocol'], 1, reason: '日志: $logs');
  return process;
}

void main() {
  final testDll = Platform.environment['LIBQUICKJSC_TEST_PATH'] ?? '';
  final runtimeReady = testDll.isNotEmpty && File(testDll).existsSync();
  final skipReason = runtimeReady
      ? false
      : '未设置 LIBQUICKJSC_TEST_PATH（需先构建 Windows quickjs_c_bridge_plugin.dll）';

  test('QuickJS 运行时能加载协议 v1 插件并完成 dispatch', () async {
    const script = '''
/**
 * @id fixture
 * @name 测试占位
 * @version 2026.12.18.1
 * @capabilities search
 */
module.exports = {
  dispatch: function(method, params) {
    if (method === 'handshake') return { protocol: 1, name: '测试占位' };
    if (method === 'ping') return { pong: true, echo: params && params.v || '' };
    throw new Error('unknown ' + method);
  }
};
''';
    final process = await _startFixture(script, 'fixture');
    final r = await process.call('ping', {'v': 'ok'}) as Map;
    expect(r['pong'], isTrue);
    expect(r['echo'], 'ok');
    await process.stop();
    expect(process.isRunning, isFalse);
  },
      timeout: const Timeout(Duration(minutes: 1)), skip: skipReason);

  test('独立插件仓库的网易云脚本可在 QuickJS 加载并完成真实搜索与取流', () async {
    final scriptFile = _locateNeteasePlugin();
    expect(scriptFile, isNotNull,
        reason: '未找到独立插件仓库脚本；可设置 MUSIC_NETEASE_PLUGIN_PATH 或检出到 ../../Music-Plugin-Netease');
    final script = scriptFile!.readAsStringSync();
    final meta = PluginManifest.parseScript(script, fileName: 'plugin.js');
    expect(meta, isNotNull);
    expect(meta!.id, 'netease');
    expect(meta.isScript, isTrue);
    expect(meta.capabilities, contains('search'));

    final tmp = Directory.systemTemp.createTempSync('music_js_netease_test_');
    addTearDown(() {
      try {
        tmp.deleteSync(recursive: true);
      } catch (_) {}
    });
    final pluginDir = Directory(
        '${tmp.path}${Platform.pathSeparator}plugins${Platform.pathSeparator}netease');
    pluginDir.createSync(recursive: true);
    final scriptPath = '${pluginDir.path}${Platform.pathSeparator}plugin.js';
    scriptFile.copySync(scriptPath);
    final manifest = PluginManifest(
      id: meta.id,
      name: meta.name,
      version: meta.version,
      entry: 'plugin.js',
      kind: 'js',
      capabilities: meta.capabilities,
      description: meta.description,
      dir: pluginDir,
    );
    final logs = <String>[];
    final process = JsPluginProcess(manifest, onLog: logs.add);
    addTearDown(() async {
      await process.stop();
    });
    final hello = await process.start(
      dataDir: tmp.path,
      timeout: const Duration(seconds: 25),
    );
    expect(hello['protocol'], 1, reason: '日志: $logs');

    final auth = await process.call('auth.state') as Map;
    expect(auth['hasSession'] ?? auth['loggedIn'], isFalse);

    final search = await process.call(
      'search.tracks',
      {'q': '周杰伦 晴天', 'limit': 6, 'offset': 0},
      const Duration(seconds: 30),
    ) as Map;
    expect((search['total'] as num).toInt(), greaterThan(0),
        reason: '日志: $logs');
    final items = search['items'] as List;
    expect(items, isNotEmpty);
    final first = items.first as Map;
    expect((first['id'] as num).toInt(), greaterThan(0));
    expect((first['name'] as String).isNotEmpty, isTrue);
    expect(first['artists'], isA<List>());
    expect((first['coverUrl'] as String?) ?? '', isNotEmpty,
        reason: 'search.tracks 应补齐专辑封面，日志: $logs');

    // 播放链路：至少有一首能解析出可播放的 HTTPS 地址（Android 明文拦截回归）。
    String? streamUrl;
    for (final raw in items) {
      final id = ((raw as Map)['id'] as num).toInt();
      final resolved = await process.call(
        'stream.resolve',
        {
          'ids': [id],
          'br': 320000
        },
        const Duration(seconds: 30),
      ) as Map;
      final one = resolved['$id'];
      if (one is Map && ((one['url'] as String?) ?? '').isNotEmpty) {
        streamUrl = one['url'] as String;
        break;
      }
    }
    expect(streamUrl, isNotNull, reason: 'stream.resolve 应返回播放地址，日志: $logs');
    expect(streamUrl!.startsWith('https://'), isTrue,
        reason: '播放地址应升级为 HTTPS，避免 Android 明文拦截：$streamUrl');

    // 歌曲百科：weapi 加密请求真实接口并映射为分栏结构。
    final wiki = await process.call(
      'track.wiki',
      {'id': 1330348068},
      const Duration(seconds: 30),
    ) as Map;
    expect(wiki['title'], '音乐百科');
    expect(wiki['sections'], isA<List>());
    expect((wiki['sections'] as List), isNotEmpty,
        reason: 'track.wiki 应返回百科栏目，日志: $logs');

    await process.stop();
    expect(process.isRunning, isFalse);
  },
      timeout: const Timeout(Duration(minutes: 2)),
      skip: skipReason != false
          ? skipReason
          : (_locateNeteasePlugin() == null
              ? '未检出独立插件仓库（Music-Plugin-Netease）'
              : false));

  test('PluginManifest.parseScript 拒绝普通脚本和 HTML 错误页', () {
    expect(PluginManifest.parseScript('<html><body>404</body></html>'), isNull);
    expect(PluginManifest.parseScript('console.log("hello");'), isNull);
    const missingVersion = '''
/**
 * @name 测试
 */
module.exports = { dispatch: function() { return {}; } };
''';
    expect(PluginManifest.parseScript(missingVersion), isNull);
    const ok = '''
/**
 * @id demo
 * @name 示例
 * @version 2026.12.18.1
 * @capabilities search,stream
 */
module.exports = { dispatch: function() { return {}; } };
''';
    final parsed = PluginManifest.parseScript(ok, fileName: 'demo.js');
    expect(parsed, isNotNull);
    expect(parsed!.id, 'demo');
    expect(parsed.version, '2026.12.18.1');
    expect(parsed.capabilities, {'search', 'stream'});
  });
}