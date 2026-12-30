import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:music/src/framework/platform/noop_shell.dart';
import 'package:music/src/framework/platform/platform_shell.dart';
import 'package:music/src/framework/source/music_source.dart';
import 'package:music/src/services/app_settings.dart';
import 'package:music/src/services/source_hub.dart';
import 'package:music/src/state/player_controller.dart';
import 'package:music/src/ui/settings_page.dart';

class _UnusedSource implements MusicSource {
  @override
  String get id => 'test';

  @override
  String get displayName => '测试源';

  @override
  String get version => '1.0.0';

  @override
  Set<String> get capabilities => const <String>{};

  @override
  bool get hasSession => false;

  @override
  bool supports(String capability) => false;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  testWidgets('选择无损不做会员预判、不弹降级提示，播放时再逐档尝试', (tester) async {
    PlatformShell.debugOverride(NoopShell());
    addTearDown(() => PlatformShell.debugOverride(null));

    final originalBr = AppSettings.instance.qualityBr;
    SourceHub.instance.setOnline(true);
    addTearDown(() async {
      SourceHub.instance.setOnline(false);
      await AppSettings.instance.setQualityBr(originalBr);
    });
    await AppSettings.instance.setQualityBr(320000);

    final source = _UnusedSource();
    final player = PlayerController(source);
    addTearDown(player.dispose);

    await tester.binding.setSurfaceSize(const Size(900, 1600));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(MultiProvider(
      providers: [
        ChangeNotifierProvider<AppSettings>.value(value: AppSettings.instance),
        ChangeNotifierProvider<PlayerController>.value(value: player),
      ],
      child: const MaterialApp(
        home: Scaffold(body: SettingsPage()),
      ),
    ));
    await tester.pump();

    await tester.tap(find.text('播放音质'));
    await tester.pumpAndSettle();
    expect(find.text('无损 FLAC'), findsOneWidget);

    await tester.tap(find.text('无损 FLAC'));
    await tester.pumpAndSettle();

    expect(AppSettings.instance.qualityBr, 999000);
    expect(find.textContaining('未开通会员'), findsNothing);
    expect(find.byType(SnackBar), findsNothing);
    expect(find.text('无损 FLAC'), findsOneWidget);
  });
}