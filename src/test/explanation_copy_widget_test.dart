import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:music/src/framework/platform/noop_shell.dart';
import 'package:music/src/framework/platform/platform_shell.dart';
import 'package:music/src/framework/source/music_source.dart';
import 'package:music/src/framework/source/source_exception.dart';
import 'package:music/src/models/models.dart';
import 'package:music/src/services/app_settings.dart';
import 'package:music/src/services/saved_cookie_store.dart';
import 'package:music/src/state/auth_controller.dart';
import 'package:music/src/ui/account_page.dart';
import 'package:music/src/ui/download_dir_sheet.dart';
import 'package:music/src/ui/settings_subpages.dart';

class _CopyPromptSource implements MusicSource, CookieAuthSource {
  @override
  String get id => 'netease';
  @override
  String get displayName => '网易云音乐';
  @override
  Set<String> get capabilities => const {'auth', 'auth.cookie'};
  @override
  bool get hasSession => true;
  @override
  bool supports(String capability) => capabilities.contains(capability);

  @override
  Future<SourceAccount> account() async => const SourceAccount(
      loggedIn: true, userId: 7, nickname: '账号昵称');

  @override
  Future<String> exportCookie() async =>
      throw const SourceException('当前未登录，无法导出 Cookie');

  @override
  Future<SourceUserInfo> userDetail(int uid) async =>
      const SourceUserInfo(userId: 7, nickname: '账号昵称', follows: 3);

  @override
  Future<SourceUserLevel> userLevel() async =>
      const SourceUserLevel(level: 5, listenSongs: 100);

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _DenyAllFilesShell extends NoopShell {
  @override
  Future<bool> hasAllFilesAccess() async => false;

  @override
  Future<bool> requestAllFilesAccess() async => false;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    PlatformShell.debugOverride(NoopShell());
    await SavedCookieStore.clear('netease');
  });

  tearDown(() {
    PlatformShell.debugOverride(null);
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('账号页 Cookie 空状态仅保留必要提示，保存失败原因仍可见', (tester) async {
    tester.view.physicalSize = const Size(900, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final api = _CopyPromptSource();
    final auth = AuthController(api)
      ..profile = const UserProfile(
          userId: 7, nickname: '账号昵称', avatarUrl: '', vipType: 0);
    await tester.pumpWidget(MultiProvider(
      providers: [
        Provider<MusicSource>.value(value: api),
        ChangeNotifierProvider<AuthController>.value(value: auth),
      ],
      child: const MaterialApp(home: AccountPage()),
    ));
    await tester.pumpAndSettle();

    expect(find.text('尚未保存 Cookie'), findsOneWidget);
    expect(find.textContaining('登录成功后会自动保存当前账号 Cookie'), findsNothing);
    expect(find.byKey(const ValueKey('cookie-save-error')), findsOneWidget);
    expect(find.textContaining('Cookie 保存失败'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
    auth.dispose();
  });

  testWidgets('下载目录面板不再显示说明小字，权限错误保持可读', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    PlatformShell.debugOverride(_DenyAllFilesShell());
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(const MaterialApp(
      home: Scaffold(body: DownloadDirSheet()),
    ));
    await tester.pump();

    expect(find.textContaining('下载的歌曲、同名封面与歌词会保存到这个文件夹'), findsNothing);
    expect(find.textContaining('并自动加入本地曲库'), findsNothing);

    await tester.enterText(find.byType(TextField), '/storage/emulated/0/Music');
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();

    const denied = '未授予「所有文件访问权限」\n无法写入该文件夹，请授权后重试或改用默认位置';
    expect(find.text(denied), findsOneWidget);
    expect(tester.takeException(), isNull);
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('设置子页悬浮歌词说明小字已清除，控件仍可正常显示', (tester) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final settings = AppSettings.instance;
    Widget app({required TargetPlatform platform}) => MaterialApp(
          theme: ThemeData(platform: platform),
          home: const LyricsSettingsPage(),
        );
    for (final platform in [TargetPlatform.windows, TargetPlatform.android]) {
      await tester.pumpWidget(ChangeNotifierProvider<AppSettings>.value(
        value: settings,
        child: app(platform: platform),
      ));
      await tester.pumpAndSettle();
      expect(find.textContaining('透明无底框'), findsNothing);
      expect(find.textContaining('悬浮字号独立于'), findsNothing);
      expect(find.textContaining('首次开启悬浮歌词需授予'), findsNothing);
      expect(find.text('悬浮歌词样式'), findsOneWidget);
      expect(tester.takeException(), isNull);
    }
  });
}
