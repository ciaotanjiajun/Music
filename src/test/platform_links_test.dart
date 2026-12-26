import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:music/src/framework/platform/linux_shell.dart';
import 'package:music/src/framework/platform/noop_shell.dart';
import 'package:music/src/framework/platform/platform_links.dart';
import 'package:music/src/framework/platform/platform_shell.dart';
import 'package:music/src/framework/source/music_source.dart';
import 'package:music/src/services/app_settings.dart';
import 'package:music/src/services/update_service.dart';
import 'package:music/src/state/auth_controller.dart';
import 'package:music/src/state/player_controller.dart';
import 'package:music/src/ui/brand_mark.dart';
import 'package:music/src/ui/settings_page.dart';
import 'package:music/src/ui/settings_widgets.dart';

class _RecordingShell extends NoopShell {
  final List<String> urls = <String>[];
  bool result = true;

  @override
  String get id => 'linux';

  @override
  Future<bool> openExternalUrl(String url) async {
    urls.add(url);
    return result;
  }
}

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

void main() {
  tearDown(() {
    platformLinkProcessStart = Process.start;
  });

  test('Linux 打开 GitHub 仓库走 openExternalUrl，不调用 explorer.exe', () async {
    final shell = _RecordingShell();
    var explorerCalls = 0;
    final result = await openPlatformLink(
      UpdateService.repoUrl,
      platform: TargetPlatform.linux,
      shell: shell,
      processStart: (exe, args) async {
        if (exe == 'explorer.exe') explorerCalls++;
        throw StateError('Linux 不应启动 $exe');
      },
    );
    expect(result.ok, isTrue);
    expect(shell.urls, [UpdateService.repoUrl]);
    expect(explorerCalls, 0);
  });

  test('LinuxShell xdg-open 不可用时回退 gio open', () async {
    final attempts = <String>[];
    final shell = LinuxShell(startDetached: (exe, args) async {
      attempts.add('$exe ${args.join(' ')}');
      if (exe == 'xdg-open') {
        throw ProcessException('xdg-open', args, 'not found');
      }
    });
    final ok = await shell.openExternalUrl(UpdateService.repoUrl);
    expect(ok, isTrue);
    expect(attempts, [
      'xdg-open ${UpdateService.repoUrl}',
      'gio open ${UpdateService.repoUrl}',
    ]);
  });

  testWidgets('设置页 About 行使用 38dp 圆形 BrandMark，不含通用音乐图标',
      (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    PlatformShell.debugOverride(NoopShell());
    await tester.binding.setSurfaceSize(const Size(900, 2600));
    addTearDown(() => tester.binding.setSurfaceSize(null));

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
      child: const MaterialApp(home: Scaffold(body: SettingsPage())),
    ));
    await tester.pump();

    final aboutCard = find.ancestor(
      of: find.text('关于与更新'),
      matching: find.byType(SettingsSectionCard),
    );
    expect(aboutCard, findsOneWidget);
    final musicIcon = find.descendant(
      of: aboutCard,
      matching: find.byWidgetPredicate(
        (w) => w is BrandMark && w.shape == BrandMarkShape.circle,
      ),
    );
    expect(musicIcon, findsOneWidget);
    final brand = tester.widget<BrandMark>(musicIcon);
    expect(brand.size, 38);
    expect(brand.shape, BrandMarkShape.circle);
    expect(brand.square, isFalse);
    expect(tester.getSize(musicIcon), const Size(38, 38));
    final scheme = Theme.of(tester.element(musicIcon)).colorScheme;
    expect(brand.resolveBackground(scheme), scheme.surfaceContainerHighest,
        reason: '设置页音乐行应使用与其他 SettingsIconBox 一致的灰圆底');
    expect(brand.resolveForeground(scheme), scheme.primary,
        reason: '设置页音乐行音符应使用与其他 SettingsIconBox 一致的 primary');
    expect(brand.resolveBackground(scheme), isNot(scheme.primaryContainer));
    expect(brand.resolveForeground(scheme), isNot(scheme.onPrimaryContainer));
    expect(brand.background, isNull);
    expect(brand.foreground, isNull);
    expect(find.descendant(of: aboutCard, matching: find.byType(BrandMark)),
        findsOneWidget);
    expect(find.byIcon(Icons.music_note_rounded), findsNothing);
    expect(find.byIcon(Icons.music_note), findsNothing);
    expect(find.byType(BrandMark), findsOneWidget);
    final rowIcon = find.descendant(
      of: aboutCard,
      matching: find.byType(SettingsIconBox),
    );
    expect(rowIcon, findsWidgets);
    for (final element in rowIcon.evaluate()) {
      expect((element.widget as SettingsIconBox).size, 38);
    }
    // 其他位置的 BrandMark 仍保持默认圆角方形，不随设置页变圆。
    const defaultBrand = BrandMark();
    expect(defaultBrand.shape, BrandMarkShape.square);
    expect(defaultBrand.square, isTrue);
    expect(defaultBrand.resolveBackground(scheme), scheme.primaryContainer,
        reason: '登录页、空封面等默认 BrandMark 仍保持原品牌底色');
    expect(defaultBrand.resolveForeground(scheme), scheme.onPrimaryContainer,
        reason: '登录页、空封面等默认 BrandMark 仍保持原品牌音符色');
  });

  testWidgets('设置页点击 GitHub 仓库在 Linux 走 PlatformShell.openExternalUrl',
      (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final shell = _RecordingShell();
    PlatformShell.debugOverride(shell);
    var explorerCalls = 0;
    platformLinkProcessStart = (exe, args) async {
      if (exe == 'explorer.exe') explorerCalls++;
      throw StateError('Linux 不得启动 $exe');
    };

    await tester.binding.setSurfaceSize(const Size(900, 2600));
    addTearDown(() => tester.binding.setSurfaceSize(null));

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
      child: const MaterialApp(home: Scaffold(body: SettingsPage())),
    ));
    await tester.pump();

    final row = find.text('GitHub 仓库');
    await tester.ensureVisible(row);
    await tester.pumpAndSettle();
    await tester.tap(row);
    await tester.pump();
    expect(shell.urls, [UpdateService.repoUrl]);
    expect(explorerCalls, 0);
  });
}