import 'package:flutter_test/flutter_test.dart';

import 'package:music/src/library/app_release.dart';
import 'package:music/src/services/update_service.dart';

Map<String, dynamic> _release(
  String tag, {
  bool prerelease = false,
  List<String> assetNames = const [],
}) {
  return {
    'tag_name': tag,
    'name': tag,
    'prerelease': prerelease,
    'draft': false,
    'assets': [
      for (final name in assetNames)
        {
          'name': name,
          'browser_download_url': 'https://example.com/$name',
          'size': 100,
        },
    ],
  };
}

UpdateInfo _info(List<String> assetNames) => UpdateInfo(
      tag: 'v2026.12.24.2',
      version: '2026.12.24.2',
      title: '音乐 2026.12.24.2',
      notes: '',
      pageUrl: 'https://example.com',
      publishedAt: null,
      assets: [
        for (final name in assetNames)
          UpdateAsset(name: name, url: 'https://example.com/$name', size: 100),
      ],
    );

void main() {
  group('Linux 更新资产识别', () {
    test('匹配 Music-Linux...amd64.deb，兼容旧小写命名，不误选便携 tar.gz', () {
      final info = _info([
        'Music-Setup-2026.12.24.2-x64.exe',
        'Music-Portable-2026.12.24.2-x64.zip',
        'Music-Android-2026.12.24.2-arm64.apk',
        'Music-Linux-Portable-2026.12.24.2-amd64.tar.gz',
        'Music-Linux-2026.12.24.2-amd64.deb',
        'SHA256SUMS.txt',
      ]);
      expect(info.linuxDeb?.name, 'Music-Linux-2026.12.24.2-amd64.deb');
      expect(info.assetFor(UpdatePlatform.linux)?.name,
          'Music-Linux-2026.12.24.2-amd64.deb');

      final legacy = _info(['music-linux-2026.12.24.2-amd64.deb']);
      expect(legacy.linuxDeb?.name, 'music-linux-2026.12.24.2-amd64.deb');

      final portableOnly = _info([
        'Music-Linux-Portable-2026.12.24.2-amd64.tar.gz',
        'Music-Setup-2026.12.24.2-x64.exe',
      ]);
      expect(portableOnly.linuxDeb, isNull);

      expect(_info(['Music-Setup-2026.12.24.2-x64.exe', 'Music-Portable.zip'])
          .linuxDeb, isNull);
    });

    test('Linux 选择带 deb 的最高版本，不按列表顺序取第一条', () {
      final list = [
        _release('v2026.12.22', assetNames: [
          'music-linux-2026.12.22-amd64.deb',
        ]),
        _release('v2026.12.24', assetNames: [
          'music-linux-2026.12.24-amd64.deb',
        ]),
        _release('v2026.12.23', assetNames: [
          'music-linux-2026.12.23-amd64.deb',
        ]),
      ];
      final picked = UpdateService.pickLatestReleaseForPlatform(
        list,
        UpdatePlatform.linux,
      );
      expect(picked?['tag_name'], 'v2026.12.24');

      // 测试版渠道下继续按四段版本号取最高（两位数 .10 > .9）。
      final debugList = [
        _release('v2026.12.24.1', prerelease: true, assetNames: [
          'music-linux-2026.12.24.1-amd64.deb',
        ]),
        _release('v2026.12.24.10', prerelease: true, assetNames: [
          'music-linux-2026.12.24.10-amd64.deb',
        ]),
        _release('v2026.12.24.9', prerelease: true, assetNames: [
          'music-linux-2026.12.24.9-amd64.deb',
        ]),
      ];
      expect(
        UpdateService.pickLatestReleaseForPlatform(
          debugList,
          UpdatePlatform.linux,
          includeDebug: true,
        )?['tag_name'],
        'v2026.12.24.10',
      );
    });

    test('没有 deb 的更高版本 Release 不误报为 Linux 更新', () {
      final list = [
        _release('v2026.12.24', assetNames: [
          'music-linux-2026.12.24-amd64.deb',
        ]),
        _release('v2026.12.25', assetNames: [
          'music-setup-2026.12.25.exe',
          'music-android-2026.12.25-arm64.apk',
        ]),
      ];
      final picked = UpdateService.pickLatestReleaseForPlatform(
        list,
        UpdatePlatform.linux,
      );
      expect(picked?['tag_name'], 'v2026.12.24');
    });

    test('只有 exe/apk、没有 deb 时 Linux 返回空，不误报更新', () {
      final list = [
        _release('v2026.12.24', assetNames: [
          'music-setup-2026.12.24.exe',
          'music-win64-2026.12.24.zip',
          'music-android-2026.12.24-arm64.apk',
        ]),
      ];
      expect(
        UpdateService.pickLatestReleaseForPlatform(
          list,
          UpdatePlatform.linux,
        ),
        isNull,
      );
      expect(
        UpdateService.pickLatestReleaseForPlatform(
          list,
          UpdatePlatform.windows,
        )?['tag_name'],
        'v2026.12.24',
      );
      expect(
        UpdateService.pickLatestReleaseForPlatform(
          list,
          UpdatePlatform.android,
        )?['tag_name'],
        'v2026.12.24',
      );
    });

    test('稳定版渠道忽略 Pre-release，测试版渠道识别带 deb 的 Pre-release', () {
      final list = [
        _release('v2026.12.24', assetNames: [
          'music-linux-2026.12.24-amd64.deb',
        ]),
        _release(
          'v2026.12.24.2',
          prerelease: true,
          assetNames: ['music-linux-2026.12.24.2-amd64.deb'],
        ),
      ];
      final stable = UpdateService.pickLatestReleaseForPlatform(
        list,
        UpdatePlatform.linux,
      );
      expect(stable?['tag_name'], 'v2026.12.24');

      final beta = UpdateService.pickLatestReleaseForPlatform(
        list,
        UpdatePlatform.linux,
        includeDebug: true,
      );
      expect(beta?['tag_name'], 'v2026.12.24.2');
      expect(
        isDebugAppReleaseTag(beta?['tag_name'] as String),
        isTrue,
      );
    });

    test('测试版渠道不接受没有 deb 的更高 Pre-release', () {
      final list = [
        _release(
          'v2026.12.24.2',
          prerelease: true,
          assetNames: ['music-linux-2026.12.24.2-amd64.deb'],
        ),
        _release(
          'v2026.12.24.3',
          prerelease: true,
          assetNames: ['music-setup-2026.12.24.3.exe'],
        ),
      ];
      final beta = UpdateService.pickLatestReleaseForPlatform(
        list,
        UpdatePlatform.linux,
        includeDebug: true,
      );
      expect(beta?['tag_name'], 'v2026.12.24.2');
    });
  });

  group('Windows 与 Android 选包逻辑保持不变', () {
    test('Windows 优先 setup，再退 portable；Linux 不选 exe', () {
      final info = _info([
        'Music-Setup-2026.12.24.2-x64.exe',
        'Music-Portable-2026.12.24.2-x64.zip',
        'Music-Linux-2026.12.24.2-amd64.deb',
        'Music-Android-2026.12.24.2-arm64.apk',
      ]);
      expect(info.assetFor(UpdatePlatform.windows)?.name,
          'Music-Setup-2026.12.24.2-x64.exe');
      expect(info.assetFor(UpdatePlatform.linux)?.name,
          'Music-Linux-2026.12.24.2-amd64.deb');
      expect(info.assetFor(UpdatePlatform.windows)?.name.endsWith('.exe'),
          isTrue);
      // 新命名 portable 与旧 music-win64 都兼容。
      expect(_info(['Music-Portable-2026.12.24.2-x64.zip', 'Music-Linux-x.deb'])
              .assetFor(UpdatePlatform.windows)
              ?.name,
          'Music-Portable-2026.12.24.2-x64.zip');
      expect(_info(['music-win64-2026.12.24.2.zip', 'Music-Linux-x.deb'])
              .assetFor(UpdatePlatform.windows)
              ?.name,
          'music-win64-2026.12.24.2.zip');
      expect(_info(['Music-Setup-2026.12.24.2-x64.exe', 'Music-Linux-x-amd64.deb'])
              .assetFor(UpdatePlatform.linux)
              ?.name,
          'Music-Linux-x-amd64.deb');
    });

    test('Android 选择 Music-Android*.apk', () {
      final info = _info([
        'Music-Setup-2026.12.24.2-x64.exe',
        'Music-Linux-2026.12.24.2-amd64.deb',
        'Music-Android-2026.12.24.2-arm64.apk',
      ]);
      expect(info.assetFor(UpdatePlatform.android)?.name,
          'Music-Android-2026.12.24.2-arm64.apk');
      expect(
        _info(['Music-Setup-2026.12.24.2-x64.exe'])
            .assetFor(UpdatePlatform.android),
        isNull,
      );
    });

    test('平台过滤保持各自资产判定', () {
      final winOnly = _release('v2026.12.24.2', assetNames: [
        'music-setup-2026.12.24.2.exe',
        'music-win64-2026.12.24.2.zip',
      ]);
      final androidOnly = _release('v2026.12.24.3', assetNames: [
        'music-android-2026.12.24.3-arm64.apk',
      ]);
      final linuxOnly = _release('v2026.12.24.4', assetNames: [
        'music-linux-2026.12.24.4-amd64.deb',
      ]);
      final list = [winOnly, androidOnly, linuxOnly];
      expect(
        UpdateService.pickLatestReleaseForPlatform(
                list, UpdatePlatform.windows, includeDebug: true)?['tag_name'],
        'v2026.12.24.2',
      );
      expect(
        UpdateService.pickLatestReleaseForPlatform(
                list, UpdatePlatform.android, includeDebug: true)?['tag_name'],
        'v2026.12.24.3',
      );
      expect(
        UpdateService.pickLatestReleaseForPlatform(
                list, UpdatePlatform.linux, includeDebug: true)?['tag_name'],
        'v2026.12.24.4',
      );
    });
  });
}