import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:music/src/framework/plugin/js_plugin_process.dart';
import 'package:music/src/framework/plugin/plugin_manifest.dart';

void main() {
  final testDll = Platform.environment['LIBQUICKJSC_TEST_PATH'] ?? '';
  final runtimeReady = testDll.isNotEmpty && File(testDll).existsSync();

  test('plugins/netease/plugin.js 可在 QuickJS 运行时加载并完成真实搜索与取流', () async {
    final scriptFile = File('../plugins/netease/plugin.js');
    expect(scriptFile.existsSync(), isTrue,
        reason: '仓库根目录下应按源分文件夹存放 plugins/netease/plugin.js');

    final tmp = Directory.systemTemp.createTempSync('music_js_plugin_test_');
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

    final meta = PluginManifest.parseScript(
      scriptFile.readAsStringSync(),
      fileName: 'plugin.js',
    );
    expect(meta, isNotNull);
    expect(meta!.id, 'netease');
    expect(meta.isScript, isTrue);
    expect(meta.capabilities, contains('search'));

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

    await process.stop();
    expect(process.isRunning, isFalse);
  },
      timeout: const Timeout(Duration(minutes: 2)),
      skip: runtimeReady
          ? false
          : '未设置 LIBQUICKJSC_TEST_PATH（需先构建 Windows quickjs_c_bridge_plugin.dll）');

  test('PluginManifest.parseScript 拒绝普通脚本和 HTML 错误页', () {
    expect(PluginManifest.parseScript('<html><body>404</body></html>'), isNull);
    expect(PluginManifest.parseScript('console.log("hello");'), isNull);
    final missingVersion = '''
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
