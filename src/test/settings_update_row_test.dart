import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:music/src/app_version.dart';
import 'package:music/src/framework/platform/noop_shell.dart';
import 'package:music/src/framework/platform/platform_shell.dart';
import 'package:music/src/framework/source/music_source.dart';
import 'package:music/src/services/app_settings.dart';
import 'package:music/src/services/update_service.dart';
import 'package:music/src/state/auth_controller.dart';
import 'package:music/src/state/player_controller.dart';
import 'package:music/src/ui/settings_page.dart';

class _FakeSource implements MusicSource {
  @override
  String get id => 'netease';

  @override
  String get displayName => '网易云音乐';

  @override
  bool get hasSession => false;

  @override
  bool supports(String capability) => false;

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _FakeUpdateService extends UpdateService {
  _FakeUpdateService() : super.forTesting();

  final Completer<File> downloadCompleter = Completer<File>();
  final Completer<bool?> verifyCompleter = Completer<bool?>();
  final Completer<LinuxDebInstallOutcome> installCompleter =
      Completer<LinuxDebInstallOutcome>();

  void Function(int received, int total)? onProgress;

  @override
  Future<File> download(
    UpdateAsset asset, {
    UpdateInfo? info,
    String? expectedSha256,
    void Function(int received, int total)? onProgress,
    Duration timeout = const Duration(minutes: 10),
  }) {
    this.onProgress = onProgress;
    return downloadCompleter.future;
  }

  @override
  Future<bool?> verifyChecksum(File file, UpdateInfo info) {
    return verifyCompleter.future;
  }

  @override
  Future<LinuxDebInstallOutcome> installLinuxDeb(File deb) {
    return installCompleter.future;
  }
}

UpdateInfo _updateInfo({int size = 20 * 1024 * 1024}) {
  return UpdateInfo(
    tag: 'v2099.12.31',
    version: '2099.12.31',
    title: '音乐 2099.12.31',
    notes: '',
    pageUrl: 'https://github.com/ciaotanjiajun/Music/releases/tag/v2099.12.31',
    publishedAt: null,
    assets: [
      UpdateAsset(
        name: 'Music-Linux-2099.12.31-amd64.deb',
        url: 'https://example.invalid/music.deb',
        size: size,
      ),
    ],
  );
}

void main() {
  group('formatUpdateRowValue', () {
    test('按待更新、下载、校验、安装、重新检查状态切换右侧值', () {
      final info = _updateInfo();
      expect(
        formatUpdateRowValue(
          latest: info,
          platform: UpdatePlatform.linux,
          currentVersion: AppVersion.full,
          checking: false,
          downloading: false,
          verifying: false,
          installing: false,
        ),
        '20.0 MB | 点击更新',
      );
      expect(
        formatUpdateRowValue(
          latest: info,
          platform: UpdatePlatform.linux,
          currentVersion: AppVersion.full,
          checking: false,
          downloading: true,
          verifying: false,
          installing: false,
        ),
        '20.0 MB | 下载中',
      );
      expect(
        formatUpdateRowValue(
          latest: info,
          platform: UpdatePlatform.linux,
          currentVersion: AppVersion.full,
          checking: false,
          downloading: false,
          verifying: true,
          installing: false,
        ),
        '20.0 MB | 校验中',
      );
      expect(
        formatUpdateRowValue(
          latest: info,
          platform: UpdatePlatform.linux,
          currentVersion: AppVersion.full,
          checking: false,
          downloading: false,
          verifying: false,
          installing: true,
        ),
        '20.0 MB | 安装中',
      );
      expect(
        formatUpdateRowValue(
          latest: info,
          platform: UpdatePlatform.linux,
          currentVersion: AppVersion.full,
          checking: true,
          downloading: false,
          verifying: false,
          installing: false,
        ),
        '20.0 MB | 检查中',
      );
    });

    test('没有新版本时保持当前版本，大小为空时只显示状态词', () {
      expect(
        formatUpdateRowValue(
          latest: null,
          platform: UpdatePlatform.linux,
          currentVersion: AppVersion.full,
          checking: true,
          downloading: false,
          verifying: false,
          installing: false,
        ),
        'v${AppVersion.full}',
      );
      final noSize = _updateInfo(size: 0);
      for (final state in [
        (false, false, false, '点击更新'),
        (true, false, false, '下载中'),
        (false, true, false, '校验中'),
        (false, false, true, '安装中'),
      ]) {
        final value = formatUpdateRowValue(
          latest: noSize,
          platform: UpdatePlatform.linux,
          currentVersion: AppVersion.full,
          checking: false,
          downloading: state.$1,
          verifying: state.$2,
          installing: state.$3,
        );
        expect(value, state.$4);
        expect(value, isNot(contains('|')));
      }
    });
  });

  testWidgets('更新行在下载、校验、安装期间显示对应状态词，结束后恢复待更新', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    PlatformShell.debugOverride(NoopShell());
    addTearDown(() => PlatformShell.debugOverride(null));
    await tester.binding.setSurfaceSize(const Size(900, 2600));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final tempDir =
        Directory.systemTemp.createTempSync('music-update-row-test');
    addTearDown(() => tempDir.deleteSync(recursive: true));
    final downloadedFile = File('${tempDir.path}/music.deb');
    final updates = _FakeUpdateService();

    final source = _FakeSource();
    final player = PlayerController(source);
    final auth = AuthController(source);
    addTearDown(player.dispose);
    addTearDown(auth.dispose);

    await tester.pumpWidget(MultiProvider(
      providers: [
        ChangeNotifierProvider<AppSettings>.value(value: AppSettings.instance),
        ChangeNotifierProvider<PlayerController>.value(value: player),
        ChangeNotifierProvider<AuthController>.value(value: auth),
      ],
      child: MaterialApp(
        home: Scaffold(
          body: SettingsPage(
            pendingUpdate: _updateInfo(),
            updateService: updates,
            updatePlatform: UpdatePlatform.linux,
          ),
        ),
      ),
    ));
    await tester.pump();

    expect(find.text('发现新版本 2099.12.31'), findsOneWidget);
    expect(find.text('20.0 MB | 点击更新'), findsOneWidget);

    await tester.tap(find.text('发现新版本 2099.12.31'));
    await tester.pump();
    expect(find.text('正在下载…'), findsOneWidget);
    expect(find.text('20.0 MB | 下载中'), findsOneWidget);
    expect(find.textContaining('点击更新'), findsNothing);

    updates.onProgress?.call(10, 20);
    await tester.pump();
    expect(find.text('正在下载 50%'), findsOneWidget);
    expect(find.text('20.0 MB | 下载中'), findsOneWidget);
    expect(find.textContaining('点击更新'), findsNothing);

    updates.downloadCompleter.complete(downloadedFile);
    await tester.pump();
    expect(find.text('正在校验安装包…'), findsOneWidget);
    expect(find.text('20.0 MB | 校验中'), findsOneWidget);
    expect(find.textContaining('点击更新'), findsNothing);

    updates.verifyCompleter.complete(true);
    await tester.pump();
    expect(find.text('正在安装更新…'), findsOneWidget);
    expect(find.text('20.0 MB | 安装中'), findsOneWidget);
    expect(find.textContaining('点击更新'), findsNothing);

    updates.installCompleter.complete(LinuxDebInstallOutcome.manualPath);
    await tester.pump();
    expect(find.text('发现新版本 2099.12.31'), findsOneWidget);
    expect(find.text('20.0 MB | 点击更新'), findsOneWidget);
    expect(find.textContaining('下载中'), findsNothing);

    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
  });
}
