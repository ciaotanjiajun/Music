// 插件生命周期自检（纯 Dart，不依赖 Flutter 运行时）。
//
// 验证：扫描 → 卸载（含目录删除与登记表移除）→ 重装 → 启动 → 停止。
// 用法（在 src 目录）：dart run tool/verify_plugin_lifecycle.dart
import 'dart:io';

import '../lib/src/framework/plugin/plugin_host.dart';
import '../lib/src/services/profile_store.dart';

Future<void> main() async {
  await ProfileStore.instance.init();
  final host = PluginHost.instance;
  final root = ProfileStore.instance.rootPath;
  print('ROOT $root');

  await host.scan();
  print('SCAN ${host.entries.map((e) => '${e.id}@${e.manifest.version}').join(',')}');

  PluginEntry? demo;
  for (final e in host.entries) {
    if (e.id == 'demo') demo = e;
  }
  if (demo == null) {
    print('RESULT NO_DEMO_PLUGIN');
    return;
  }

  final dir = demo.manifest.dir!;
  print('BEFORE dir=${dir.path} exists=${dir.existsSync()}');

  await host.uninstall(demo, purgeData: true);
  print('UNINSTALL dirExists=${dir.existsSync()} entries=${host.entries.map((e) => e.id).toList()} enabledPref=${ProfileStore.instance.getBool('plugin.demo.enabled')}');

  // 反向验证：重装同一个包，确认目录重建、登记表回来、进程能起来。
  final zip = File('${host.pluginsDir}${Platform.pathSeparator}demo-plugin-0.1.0.zip');
  print('ZIP exists=${zip.existsSync()} path=${zip.path}');
  if (!zip.existsSync()) {
    print('RESULT NO_ZIP');
    return;
  }
  final entry = await host.installZip(zip);
  print('REINSTALL id=${entry.id} v=${entry.manifest.version} state=${entry.state} dirExists=${entry.manifest.dir!.existsSync()}');
  await host.stop(entry);
  print('STOPPED state=${entry.state}');
  print('RESULT OK');
}
