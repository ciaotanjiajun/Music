import 'dart:io';

import 'package:music/src/framework/ipc/json_rpc.dart';
import 'package:music/src/framework/plugin/plugin_manifest.dart';
import 'package:music/src/plugins/builtin_plugins.dart';

var _failed = 0;
var _passed = 0;

void check(bool ok, String label) {
  if (ok) {
    _passed++;
    print('  ✓ $label');
  } else {
    _failed++;
    print('  ✗ $label');
  }
}

Future<void> main() async {
  print('builtin_plugins: 跨平台内置插件');
  final specs = builtinPlugins;
  check(specs.any((b) => b.manifest.id == 'netease'), '注册网易云内置插件');
  check(isBuiltinPluginId('netease'), 'netease 被识别为内置 id');
  check(!isBuiltinPluginId('demo'), '非内置 id 不受影响');

  final spec = builtinPluginById('netease')!;
  check(spec.manifest.protocol == kPluginProtocolVersion, '协议版本一致');
  check(spec.manifest.capabilities.contains('search'), '能力集包含搜索');
  check(spec.manifest.capabilities.contains('stream'), '能力集包含播放地址');

  final tmp = Directory.systemTemp.createTempSync('music_builtin_plugin_');
  final proc = spec.createProcess();
  try {
    final hello = await proc.start(dataDir: tmp.path);
    check(proc.state == PluginState.ready, '进程内插件启动进入 ready');
    check(hello['protocol'] == kPluginProtocolVersion, '握手返回协议版本');
    check(proc.pid == null, '内置插件不创建系统进程');

    final auth = await proc.call('auth.state');
    check(auth is Map && auth['hasSession'] == false, '未登录状态可查询');

    final unknown = await proc.call('nope.method').then<Object?>(
          (_) => null,
          onError: (Object e) => e,
        );
    check(
      unknown is RpcException &&
          unknown.code == RpcErrorCode.methodNotFound,
      '未知方法返回 methodNotFound',
    );

    final search = await proc.call('search.tracks', {
      'q': '周杰伦',
      'limit': 1,
      'offset': 0,
    }).then<Object?>((v) => v, onError: (Object e) => e);
    if (search is Map && search['items'] is List) {
      final items = search['items'] as List;
      check(items.length <= 1, '实时搜索返回不超过 limit 的曲目');
      print('  · 实时搜索命中 ${items.length} 条（${search['total']} 条总数）');
    } else {
      print('  · 实时搜索跳过（当前无网络或上游不可用：$search）');
    }
  } finally {
    await proc.stop();
    check(proc.state == PluginState.stopped, '停止后状态为 stopped');
    try {
      tmp.deleteSync(recursive: true);
    } catch (_) {}
  }

  print('\n结果：$_passed 通过，$_failed 失败');
  if (_failed > 0) exitCode = 1;
}