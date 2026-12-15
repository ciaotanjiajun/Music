// 覆盖安装（插件热更新）自检：进程正在运行时用同 id 的 zip 覆盖，必须成功。
//
// 这是「流媒体插件不更新主程序也能更新」的落地证据：installZip → stop → 清残留 → 换目录 → 重启。
// 用法（在 src 目录，且 plugins 目录下已放好 <id>-plugin-<ver>.zip）：
//   dart run tool/verify_plugin_overwrite.dart netease netease-plugin-0.1.1.zip
import 'dart:io';

import '../lib/src/framework/plugin/plugin_host.dart';
import '../lib/src/services/profile_store.dart';

Future<void> main(List<String> args) async {
  final id = args.isEmpty ? 'netease' : args[0];
  final zipName = args.length > 1 ? args[1] : 'netease-plugin-0.1.1.zip';
  await ProfileStore.instance.init();
  final host = PluginHost.instance;
  print('ROOT ${ProfileStore.instance.rootPath}');
  await host.scan();

  PluginEntry? find() {
    for (final e in host.entries) {
      if (e.id == id) return e;
    }
    return null;
  }

  var entry = find();
  if (entry == null) {
    stderr.writeln('未安装 $id');
    exit(2);
  }
  final before = entry.manifest.version;
  await host.start(entry);
  print('BEFORE v=$before state=${entry.state} pid=${entry.process?.pid}');

  final zip = File('${host.pluginsDir}${Platform.pathSeparator}$zipName');
  if (!zip.existsSync()) {
    stderr.writeln('缺少安装包 ${zip.path}');
    exit(2);
  }
  final installed = await host.installZip(zip);
  print('OVERWRITE v=${installed.manifest.version} state=${installed.state} '
      'dirExists=${installed.manifest.dir!.existsSync()} zipStillThere=${zip.existsSync()}');

  await host.scan();
  entry = find();
  if (entry == null) {
    print('RESULT LOST_AFTER_SCAN');
    return;
  }
  await host.start(entry);
  print('AFTER v=${entry.manifest.version} state=${entry.state} pid=${entry.process?.pid}');
  final ok = entry.state.toString().endsWith('ready');
  await host.stop(entry);
  print('RESULT ${ok ? 'OK' : 'FAIL'}');
}
