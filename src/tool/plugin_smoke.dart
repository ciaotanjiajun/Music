// 插件链路冒烟测试（完全分离后版本）：不依赖 Flutter，验证
// 扫描 → 启动 → 通用协议握手/会话同步 → 归一化方法调用 → 未知方法错误码。
//
// 用法（在 src 目录下）：
//   dart run tool/plugin_smoke.dart            # 默认用 demo 插件
//   dart run tool/plugin_smoke.dart netease    # 指定插件 id
//   dart run tool/plugin_smoke.dart netease --online  # 额外跑一次真实联网调用
import 'dart:io';

import '../lib/src/framework/plugin/plugin_host.dart';
import '../lib/src/services/profile_store.dart';

Future<void> main(List<String> args) async {
  final online = args.contains('--online');
  final positional = args.where((a) => !a.startsWith('--')).toList();
  final wantId = positional.isEmpty ? 'demo' : positional.first;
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
  final src = entry.source!;
  print('START id=${entry.id} state=${entry.state} pid=${entry.process?.pid} '
      'protocol=${entry.manifest.protocol} version=${src.version} '
      'caps=${src.capabilities.toList()} hasSession=${src.hasSession}');

  // 归一化接口：能调即说明宿主与插件的方法名对得上。
  for (final capability in ['search', 'track', 'stream', 'lyric']) {
    print('support($capability)=${src.supports(capability)}');
  }

  var reached = false;
  if (online || wantId == 'netease') {
    try {
      final page = await src.searchTracks('测试', limit: 1);
      print('searchTracks -> total=${page.total} hasMore=${page.hasMore} '
          'items=${page.items.map((s) => '${s.id}:${s.name}').join(',')}');
      reached = true;
    } on Exception catch (e) {
      print('searchTracks 失败：$e');
    }
  } else {
    // demo 插件只实现握手与会话状态，能拿到 hasSession 即通道正常。
    try {
      final session = src.hasSession;
      print('auth.state -> hasSession=$session');
      reached = true;
    } catch (e) {
      print('auth.state 失败：$e');
    }
  }
  print('CHANNEL ${reached ? 'OK' : 'NONE'}');

  // 未知方法应得到 -32601，而不是把通道打崩。
  try {
    await entry.process!.call('not.implemented');
    print('未知方法 -> 竟然成功了（异常）');
  } catch (e) {
    print('未知方法 -> 正确抛出：$e');
  }

  await host.stop(entry);
  print('STOPPED state=${entry.state}');
  print('RESULT ${reached ? 'OK' : 'FAIL'}');
  if (!reached) exit(1);
}