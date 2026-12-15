/// 插件自动更新真实链路自检（续67，需要网络 + GitHub 仓库上已有 `netease-v0.1.2`）。
///
/// 用法（在 src 目录）：`dart run tool\verify_plugin_update_live.dart`
///
/// 流程：扫描本机已装插件（应为 netease 0.1.1）→ `checkUpdate` 走真实 GitHub
/// Release 列表筛出插件自己的发布 → `updatePlugin` 下载 / 校体积与 sha256 /
/// 核对包内清单版本 / 热替换正在用的插件目录 → 打印更新后的版本、状态、PID、
/// 落盘清单版本，再查一次应当「已是最新」→ 停进程。
library;

import 'dart:io';

import '../lib/src/framework/plugin/plugin_host.dart';
import '../lib/src/services/profile_store.dart';
import '../lib/src/services/update_service.dart';

Future<void> main() async {
  await ProfileStore.instance.init();
  final host = PluginHost.instance;
  await host.scan();
  final before = host.entries.where((e) => e.id == 'netease').toList();
  if (before.isEmpty) {
    stdout.writeln('RESULT NO_NETEASE');
    return;
  }
  final entry = before.first;
  stdout.writeln('BEFORE id=${entry.id} v=${entry.manifest.version} '
      'state=${entry.state} pid=${entry.process?.pid}');

  final v = await host.checkUpdate(entry);
  final rel = entry.availableRelease;
  stdout.writeln('CHECK available=$v tag=${rel?.tag} asset=${rel?.assetName} '
      'size=${rel?.sizeBytes} hasDigest=${rel?.digest != null}');
  if (v == null) {
    stdout.writeln('RESULT NO_UPDATE');
    await host.stop(entry);
    return;
  }

  final updated = await host.updatePlugin(entry);
  if (updated == null) {
    stdout.writeln('RESULT UPDATE_FAILED');
    await host.stop(entry);
    return;
  }
  stdout.writeln('AFTER id=${updated.id} v=${updated.manifest.version} '
      'state=${updated.state} pid=${updated.process?.pid}');

  final dir = updated.manifest.dir;
  final mf = dir == null ? null : File('${dir.path}${Platform.pathSeparator}manifest.json');
  final text = mf != null && mf.existsSync() ? mf.readAsStringSync() : '';
  final onDisk = RegExp(r'"version"\s*:\s*"([^"]+)"').firstMatch(text)?.group(1);
  stdout.writeln('ONDISK manifest_version=$onDisk');

  final again = await host.checkUpdate(updated);
  stdout.writeln('RECHECK available=$again');

  await host.stop(updated);
  stdout.writeln('STOPPED state=${updated.state}');

  // 顺带验主程序更新通道：仓库里刚发过插件 release，fetchLatest 仍应只挑主程序那条。
  try {
    final info = await UpdateService.instance.fetchLatest();
    stdout.writeln('APP_UPDATE tag=${info?.tag} version=${info?.version} '
        'setup=${info?.setup?.name} portable=${info?.portable?.name}');
  } catch (e) {
    stdout.writeln('APP_UPDATE error=$e');
  }

  final ok = updated.manifest.version == v && onDisk == v && again == null;
  stdout.writeln('RESULT ${ok ? 'OK' : 'FAIL'}');
}