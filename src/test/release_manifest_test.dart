import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:music/src/services/release_manifest.dart';
import 'package:music/src/services/rust_core.dart';
import 'package:music/src/services/update_service.dart';

void main() {
  setUpAll(RustCore.ensureCoreAvailable);
  const version = '2026.12.24.2';

  test('发布清单固定为五类包 + SHA256SUMS.txt，名称大写 Music 并显式架构', () {
    final expected = ReleaseManifest.expectedPackageNames(version);
    expect(expected, [
      'Music-Setup-2026.12.24.2-x64.exe',
      'Music-Portable-2026.12.24.2-x64.zip',
      'Music-Android-2026.12.24.2-arm64.apk',
      'Music-Linux-2026.12.24.2-amd64.deb',
      'Music-Linux-Portable-2026.12.24.2-amd64.tar.gz',
    ]);
    expect(expected.every((n) => n.startsWith('Music-')), isTrue);
    expect(expected.every((n) => RegExp(r'-(x64|arm64|amd64)').hasMatch(n)),
        isTrue);
    expect(expected.where((n) => n.contains('Android')), hasLength(1));
    expect(expected.any((n) => n.contains('Android-Portable')), isFalse);
  });

  test('缺任意一个预期资产或 SHA256SUMS.txt 都判定清单不齐全', () {
    final all = [
      ...ReleaseManifest.expectedPackageNames(version),
      ReleaseManifest.checksumFileName,
    ];
    expect(ReleaseManifest.validateAssetNames(version, all), isEmpty);
    for (final missing in all) {
      final remaining = all.where((n) => n != missing).toList();
      final problems =
          ReleaseManifest.validateAssetNames(version, remaining);
      expect(problems, [missing], reason: '缺少 $missing 必须拒绝发布');
    }
    // 允许附带其它说明文件，但预期清单本身必须完整。
    expect(
      ReleaseManifest.validateAssetNames(
          version, [...all, 'notes-2026.12.24.2.md']),
      isEmpty,
    );
  });

  test('SHA256SUMS 必须覆盖五个包且哈希与实际文件一致', () {
    final packages = ReleaseManifest.expectedPackageNames(version);
    final hashes = <String, String>{
      for (var i = 0; i < packages.length; i++)
        packages[i]: i.toRadixString(16).padLeft(64, 'a'),
    };
    final sums = hashes.entries
        .map((e) => '${e.value}  ${e.key}')
        .join('\n');
    final parsed = ReleaseManifest.parseSha256Sums(sums);
    expect(parsed.keys.toList(), packages);
    expect(
      ReleaseManifest.validateSha256Sums(version, hashes, sums),
      isEmpty,
    );

    // 缺一行
    final missingLine = sums.split('\n').where((l) => !l.endsWith(packages[3])).join('\n');
    expect(
      ReleaseManifest.validateSha256Sums(version, hashes, missingLine),
      contains('${ReleaseManifest.checksumFileName} 未包含 ${packages[3]} 的 SHA256'),
    );
    // 哈希不一致
    final wrong = hashes[packages.first]!.replaceFirst('a', 'b');
    final wrongSums = sums.replaceFirst(hashes[packages.first]!, wrong);
    expect(
      ReleaseManifest.validateSha256Sums(version, hashes, wrongSums),
      contains('${ReleaseManifest.checksumFileName} 中 ${packages.first} 哈希与文件不一致'),
    );
  });

  test('Linux 应用内更新只识别 Linux deb，不把便携 tar.gz 当作更新包', () {
    final info = UpdateInfo(
      tag: 'v2026.12.24.2',
      version: version,
      title: '音乐 2026.12.24.2',
      notes: '',
      pageUrl: 'https://example.com',
      publishedAt: null,
      assets: [
        for (final name in ReleaseManifest.expectedPackageNames(version))
          UpdateAsset(name: name, url: 'https://example.com/$name', size: 1),
      ],
    );
    expect(info.linuxDeb?.name, 'Music-Linux-2026.12.24.2-amd64.deb');
    expect(info.assetFor(UpdatePlatform.linux)?.name,
        'Music-Linux-2026.12.24.2-amd64.deb');
    expect(info.assetFor(UpdatePlatform.linux)?.name.endsWith('.tar.gz'),
        isFalse);
    expect(info.setup?.name, 'Music-Setup-2026.12.24.2-x64.exe');
    expect(info.portable?.name, 'Music-Portable-2026.12.24.2-x64.zip');
    expect(info.androidApk?.name, 'Music-Android-2026.12.24.2-arm64.apk');
  });

  test('README 下载表使用新资产命名且清除旧文件名', () {
    final file = File('../README.md');
    expect(file.existsSync(), isTrue, reason: '应从 src 目录运行测试找到仓库根 README');
    final text = file.readAsStringSync();
    for (final required in const [
      'Music-Setup-<version>-x64.exe',
      'Music-Portable-<version>-x64.zip',
      'Music-Android-<version>-arm64.apk',
      'Music-Linux-<version>-amd64.deb',
      'Music-Linux-Portable-<version>-amd64.tar.gz',
      'SHA256SUMS.txt',
      'Linux 便携版解压运行',
      '应用内 Linux 更新',
    ]) {
      expect(text.contains(required), isTrue, reason: 'README 缺少 $required');
    }
    for (final stale in const [
      'music-setup-<version>.exe',
      'music-win64-',
      'music-android-<version>-arm64.apk',
      'music-linux-<version>-amd64.deb',
    ]) {
      expect(text.contains(stale), isFalse, reason: 'README 仍含旧资产名 $stale');
    }
  });
}