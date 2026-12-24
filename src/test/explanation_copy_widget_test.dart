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

  testWidgets('账号页 Cookie 提示按语义拆两行且无竖线/末尾换行', (tester) async {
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

    const expected = '尚未保存 Cookie\n登录成功后会自动保存当前账号 Cookie';
    final prompt = tester.widget<Text>(find.text(expected));
    expect(prompt.data, expected);
    expect(prompt.data!.split('\n').length, 2);
    expect(prompt.data!.contains('|'), isFalse);
    expect(prompt.data!.endsWith('\n'), isFalse);
    expect(prompt.data!.endsWith(' '), isFalse);
    // 保存失败提示也按两行展示，真实失败原因完整保留。
    expect(find.byKey(const ValueKey('cookie-save-error')), findsOneWidget);
    expect(find.textContaining('Cookie 保存失败\n'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
    auth.dispose();
  });

  testWidgets('下载目录说明两行完整，Android 无权限提示分行且无孤立标点',
      (tester) async {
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

    const desc = '下载的歌曲、同名封面与歌词会保存到这个文件夹\n并自动加入本地曲库。';
    final descText = tester.widget<Text>(find.text(desc));
    expect(descText.data, desc);
    expect(descText.data!.split('\n').length, 2);
    expect(descText.data!.endsWith('\n'), isFalse);
    expect(descText.data!.split('\n').last, isNot(anyOf('。', '，', '、', '；')));

    await tester.enterText(find.byType(TextField), '/storage/emulated/0/Music');
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();

    const denied = '未授予「所有文件访问权限」\n无法写入该文件夹，请授权后重试或改用默认位置';
    final error = tester.widget<Text>(find.text(denied));
    expect(error.data!.split('\n').length, 2);
    expect(error.data!.contains('|'), isFalse);
    expect(error.data!.endsWith('\n'), isFalse);
    expect(error.data!.split('\n').last.contains('，请授权后重试或改用默认位置'), isTrue);
    expect(tester.takeException(), isNull);
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('设置子页悬浮歌词说明按桌面/Android 各自精确两行且无末尾空行',
      (tester) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final settings = AppSettings.instance;
    Widget app({required TargetPlatform platform}) => MaterialApp(
          theme: ThemeData(platform: platform),
          home: const LyricsSettingsPage(),
        );
    await tester.pumpWidget(ChangeNotifierProvider<AppSettings>.value(
      value: settings,
      child: app(platform: TargetPlatform.windows),
    ));
    await tester.pumpAndSettle();

    const desktop = '透明无底框，拖动松手自动吸附边缘与中线\n'
        '锁定后鼠标穿透，可在悬停工具条「解锁」或在此关闭';
    final desktopText = tester.widget<Text>(find.text(desktop));
    expect(desktopText.data!.split('\n').length, 2);
    expect(desktopText.data!.endsWith('\n'), isFalse);
    expect(desktopText.maxLines, 2);
    expect(desktopText.overflow, TextOverflow.ellipsis);
    expect(find.textContaining('；锁定后'), findsNothing);

    await tester.pumpWidget(ChangeNotifierProvider<AppSettings>.value(
      value: settings,
      child: app(platform: TargetPlatform.android),
    ));
    await tester.pumpAndSettle();
    const android = '透明无底框，拖动松手自动吸附边缘与中线\n'
        '锁定后不拦截触摸，可穿透操作下方界面';
    final androidText = tester.widget<Text>(find.text(android));
    expect(androidText.data!.split('\n').length, 2);
    expect(androidText.data!.endsWith('\n'), isFalse);
    expect(tester.takeException(), isNull);
  });
}