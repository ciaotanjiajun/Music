// 插件安装自检（纯 Dart）。把 plugins 目录下的 demo zip 装回来并启停一次。
// 用法（在 src 目录）：dart run tool/verify_plugin_install.dart
import 'dart:io';

import '../lib/src/framework/plugin/plugin_host.dart';
import '../lib/src/services/profile_store.dart';

Future<void> main() async {
  await ProfileStore.instance.init();
  final host = PluginHost.instance;
  await host.scan();

  final zip = File(
      '${host.pluginsDir}${Platform.pathSeparator}demo-plugin-0.1.0.zip');
  if (!zip.existsSync()) {
    print('RESULT NO_ZIP ${zip.path}');
    return;
  }
  final entry = await host.installZip(zip);
  print('INSTALL id=${entry.id} v=${entry.manifest.version} '
      'state=${entry.state} dirExists=${entry.manifest.dir!.existsSync()}');
  await host.stop(entry);
  print('STOPPED state=${entry.state}');
  print('RESULT OK');
}
