// 复现用户场景的自检：插件进程「正在运行」时点卸载，目录必须真的删掉。
//
// 用法（在 src 目录）：dart run tool/verify_plugin_uninstall_running.dart
import 'dart:io';

import '../lib/src/framework/plugin/plugin_host.dart';
import '../lib/src/services/profile_store.dart';

Future<bool> _alive(String exeName) async {
  if (!Platform.isWindows) {
    final r = await Process.run('pgrep', ['-f', exeName]);
    return (r.stdout as String).trim().isNotEmpty;
  }
  final r = await Process.run('tasklist', ['/FI', 'IMAGENAME eq $exeName', '/NH']);
  return (r.stdout as String).contains(exeName);
}

Future<void> main() async {
  await ProfileStore.instance.init();
  final host = PluginHost.instance;
  print('ROOT ${ProfileStore.instance.rootPath}');

  await host.scan();
  print('SCAN ${host.entries.map((e) => '${e.id}@${e.manifest.version}').join(',')}');

  PluginEntry? demo;
  for (final e in host.entries) {
    if (e.id == 'demo') demo = e;
  }
  if (demo == null) {
    final zip = File('${host.pluginsDir}${Platform.pathSeparator}demo-plugin-0.1.0.zip');
    print('NO_DEMO zipExists=${zip.existsSync()}');
    if (!zip.existsSync()) {
      print('RESULT NO_DEMO_NO_ZIP');
      return;
    }
    demo = await host.installZip(zip);
    await host.scan();
    for (final e in host.entries) {
      if (e.id == 'demo') demo = e;
    }
  }
  final entry = demo!;
  final dir = entry.manifest.dir!;
  final exe = entry.manifest.entry.split(RegExp(r'[\\/]')).last;
  print('BEFORE dirExists=${dir.existsSync()} exe=$exe running=${await _alive(exe)}');

  // 关键：先真启动，让 exe 进入内存、握住映像锁，再卸载。
  await host.start(entry);
  final pid = entry.process?.pid;
  print('STARTED state=${entry.state} pid=$pid running=${await _alive(exe)}');

  await host.uninstall(entry, purgeData: true);
  final dirGone = !dir.existsSync();
  final stillRunning = await _alive(exe);
  final listed = host.entries.map((e) => e.id).toList();
  print('UNINSTALL dirGone=$dirGone stillRunning=$stillRunning entries=$listed '
      'pref=${ProfileStore.instance.getBool('plugin.demo.enabled')}');
  print('RESULT ${dirGone && !stillRunning ? 'OK' : 'FAIL'}');

  // 收尾：把示例插件装回去（不影响用户功能，仅供下次自检）。
  final zip = File('${host.pluginsDir}${Platform.pathSeparator}demo-plugin-0.1.0.zip');
  if (dirGone && zip.existsSync()) {
    final again = await host.installZip(zip);
    print('RESTORE id=${again.id} v=${again.manifest.version} dirExists=${again.manifest.dir!.existsSync()}');
  }
}
