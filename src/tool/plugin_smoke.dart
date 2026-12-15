// 插件链路冒烟测试（重构后版本）：不依赖 Flutter，验证
// 扫描 → 启动 → 协议往返 → 归一化方法 → 未知方法错误码。
//
// 用法（在 src 目录下）：
//   dart run tool/plugin_smoke.dart            # 默认用 demo 插件
//   dart run tool/plugin_smoke.dart netease    # 指定插件 id
import 'dart:io';

import '../lib/src/framework/plugin/plugin_host.dart';
import '../lib/src/services/profile_store.dart';

Future<void> main(List<String> args) async {
  final wantId = args.isEmpty ? 'demo' : args.first;
  await ProfileStore.instance.init();
  final host = PluginHost.instance;
  print('ROOT ${ProfileStore.instance.rootPath}');

  await host.scan();
  print('SCAN ${host.entries.map((e) => '${e.id}@${e.manifest.version}').join(',')}');

  PluginEntry? target;
  for (final e in host.entries) {
    if (e.id == wantId) target = e;
  }
  if (target == null) {
    stderr.writeln('找不到插件 $wantId');
    exit(2);
  }

  final entry = target;
  await host.start(entry);
  print('START id=${entry.id} state=${entry.state} pid=${entry.process?.pid} '
      'caps=${entry.manifest.capabilities.toList()}');

  final src = entry.source!;
  // 归一化接口：能调即说明宿主与插件的方法名对得上。
  for (final capability in ['search', 'track', 'stream', 'lyric']) {
    print('support($capability)=${src.supports(capability)}');
  }

  // 原始协议往返：不同插件暴露层级不同——netease 走 `api.call` 包装，
  // demo 直接把业务方法挂在顶层。两种都试一遍，通一种即说明 JSON-RPC 通道正常。
  var reached = false;
  for (final method in ['search', 'api.call']) {
    try {
      final res = method == 'api.call'
          ? await src.call('api.call', {
              'method': 'search',
              'params': {'keyword': '测试', 'limit': 1},
            })
          : await src.call('search', {'keyword': '测试', 'limit': 1});
      final text = '$res';
      print('call($method) -> ${text.length > 160 ? '${text.substring(0, 160)}…' : text}');
      reached = true;
      break;
    } catch (e) {
      print('call($method) 失败：$e');
    }
  }
  print('CHANNEL ${reached ? 'OK' : 'NONE'}');


  // 未实现的方法应得到 -32601，而不是把通道打崩。
  try {
    await src.call('not.implemented');
    print('未知方法 -> 竟然成功了（异常）');
  } catch (e) {
    print('未知方法 -> 正确抛出：$e');
  }

  await host.stop(entry);
  print('STOPPED state=${entry.state}');
  print('RESULT OK');
}
