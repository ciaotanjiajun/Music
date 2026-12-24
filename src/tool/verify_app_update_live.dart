/// 主程序自动更新真实链路自检（续68，需要网络 + 仓库已有主程序 Release）。
///
/// 用法（在 src 目录）：`dart run tool\verify_app_update_live.dart`
///
/// 流程：`fetchLatest` 走真实 GitHub Release 列表（只认 `v<CalVer>`）→ 下载安装包
/// （边下边报进度）→ 核对体积 → `verifyChecksum` 拉 SHA256SUMS.txt 比对 sha256 →
/// `launchInstaller` 以 `/VERYSILENT /SUPPRESSMSGBOXES /NORESTART` 静默安装并等退出码 →
/// 把装机目录与 `程序\` 逐文件（长度 + SHA256）比对 → 删除下载的安装包。
/// 末行输出 `RESULT OK` 才算整条链通。
///
/// 注意：会真的重装当前最新版（同版本覆盖安装，不丢数据根）；运行前先关掉 music.exe。
library;

import 'dart:io';

import 'package:crypto/crypto.dart';

import '../lib/src/app_version.dart';
import '../lib/src/services/profile_store.dart';
import '../lib/src/services/update_service.dart';

Future<String> _sha256Of(File f) async =>
    (await sha256.bind(f.openRead()).first).toString().toLowerCase();

String _rel(Directory base, File f) {
  var p = f.path.substring(base.path.length);
  if (p.startsWith(r'\') || p.startsWith('/')) p = p.substring(1);
  return p.replaceAll(r'\', '/').toLowerCase();
}

Future<void> main() async {
  await ProfileStore.instance.init();
  final svc = UpdateService.instance;
  stdout.writeln('CURRENT version=${AppVersion.full}');

  final UpdateInfo? info;
  try {
    info = await svc.fetchLatest();
  } catch (e) {
    stdout.writeln('FETCH error=$e');
    stdout.writeln('RESULT FETCH_FAILED');
    return;
  }
  if (info == null) {
    stdout.writeln('RESULT NO_RELEASE');
    return;
  }
  final setup = info.setup;
  final sums = info.sums;
  stdout.writeln('LATEST tag=${info.tag} version=${info.version} '
      'newer=${UpdateService.isNewer(info.version, AppVersion.full)} '
      'setup=${setup?.name} size=${setup?.size} sums=${sums?.name}');
  if (setup == null || setup.url.isEmpty) {
    stdout.writeln('RESULT NO_SETUP');
    return;
  }

  // 1) 下载（真实网络；进度 0/25/50/75/100 各报一行）
  var lastBucket = -1;
  final File file;
  try {
    file = await svc.download(setup, info: info, onProgress: (received, total) {
      if (total <= 0) return;
      final bucket = (received * 100 ~/ total) ~/ 25 * 25;
      if (bucket > lastBucket) {
        lastBucket = bucket;
        stdout.writeln('DOWNLOAD $bucket% ($received/$total)');
      }
    });
  } catch (e) {
    stdout.writeln('DOWNLOAD error=$e');
    stdout.writeln('RESULT DOWNLOAD_FAILED');
    return;
  }
  final bytes = file.lengthSync();
  final sha = await _sha256Of(file);
  final sizeOk = setup.size <= 0 || bytes == setup.size;
  stdout.writeln('DOWNLOADED ${file.path} bytes=$bytes '
      'sizeMatch=$sizeOk sha256=$sha');

  // 2) SHA256SUMS.txt 校验
  final ok = await svc.verifyChecksum(file, info);
  stdout.writeln('CHECKSUM ok=$ok');
  if (ok != true) {
    try {
      file.deleteSync();
    } catch (_) {}
    stdout.writeln('RESULT CHECKSUM_FAILED');
    return;
  }

  // 3) 静默安装（走宿主同一个 launchInstaller，只是换成同步等退出码的参数）
  final Future<Process> started;
  try {
    started = svc.launchInstaller(
      file,
      args: const ['/VERYSILENT', '/SUPPRESSMSGBOXES', '/NORESTART'],
      mode: ProcessStartMode.normal,
    );
  } catch (e) {
    stdout.writeln('INSTALL start error=$e');
    stdout.writeln('RESULT INSTALL_FAILED');
    return;
  }
  final proc = await started;
  final code = await proc.exitCode;
  stdout.writeln('INSTALL exit=$code');

  // 4) 装机目录 vs 程序\ 逐文件比对（长度 + SHA256）
  final cwd = Directory.current.path;
  final root = File('$cwd${Platform.pathSeparator}pubspec.yaml').existsSync()
      ? Directory(cwd).parent.path
      : cwd;
  final built = Directory('$root${Platform.pathSeparator}程序');
  final localApp = Platform.environment['LOCALAPPDATA'] ?? '';
  final installed =
      Directory('$localApp${Platform.pathSeparator}Programs${Platform.pathSeparator}音乐');
  final problems = <String>[];
  var installedCount = 0;
  var expectedCount = 0;
  if (!built.existsSync() || !installed.existsSync()) {
    problems.add('目录缺失 built=${built.existsSync()} installed=${installed.existsSync()}');
  } else {
    final expected = <String, File>{};
    for (final e in built.listSync(recursive: true).whereType<File>()) {
      expected[_rel(built, e)] = e;
    }
    final actual = <String, File>{};
    for (final e in installed.listSync(recursive: true).whereType<File>()) {
      actual[_rel(installed, e)] = e;
    }
    expectedCount = expected.length;
    installedCount = actual.length;
    for (final name in expected.keys) {
      final a = actual[name];
      if (a == null) {
        problems.add('missing $name');
        continue;
      }
      final b = expected[name]!;
      if (a.lengthSync() != b.lengthSync()) {
        problems.add('size $name actual=${a.lengthSync()} expected=${b.lengthSync()}');
        continue;
      }
      if (await _sha256Of(a) != await _sha256Of(b)) {
        problems.add('hash $name');
      }
    }
    for (final name in actual.keys) {
      if (expected.containsKey(name)) continue;
      // 安装器自带的卸载器文件不属于 `程序\` 清单，不算多出。
      if (RegExp(r'^unins\d+\.(dat|exe|msg)$').hasMatch(name)) continue;
      problems.add('extra $name');
    }
  }
  final match = problems.isEmpty;
  stdout.writeln('INSTALLED files=$installedCount expected=$expectedCount '
      'match=$match${match ? '' : ' problems=${problems.take(5).toList()}'}');

  // 5) 清理下载的安装包（不留在 update 目录里占 17 MB）
  try {
    file.deleteSync();
  } catch (_) {}

  final pass = code == 0 && match && sizeOk;
  stdout.writeln('RESULT ${pass ? 'OK' : 'FAIL'}');
}