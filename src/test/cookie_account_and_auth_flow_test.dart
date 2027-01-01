import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:music/src/framework/source/music_source.dart';
import 'package:music/src/framework/source/source_exception.dart';
import 'package:music/src/models/models.dart';
import 'package:music/src/services/saved_cookie_store.dart';
import 'package:music/src/state/auth_controller.dart';
import 'package:music/src/ui/account_page.dart';

class _CookieAccountSource implements MusicSource, CookieAuthSource {
  _CookieAccountSource({this.exportValue = 'MUSIC_U=full-cookie-secret-value'});

  @override
  String get id => 'netease';
  @override
  String get displayName => '网易云音乐';
  @override
  Set<String> get capabilities => const {'auth', 'auth.cookie'};
  String exportValue;
  bool loggedIn = true;

  @override
  bool get hasSession => loggedIn;
  @override
  bool supports(String capability) => capabilities.contains(capability);

  @override
  Future<SourceAccount> account() async => loggedIn
      ? const SourceAccount(loggedIn: true, userId: 7, nickname: '账号昵称')
      : SourceAccount.anonymous;

  @override
  Future<CookieHelp?> cookieHelp() async => const CookieHelp(
        mode: 'single',
        fields: ['MUSIC_U'],
        summary: '填写 MUSIC_U 值即可 | 也可以粘贴整串 Cookie',
        steps: '登录 music.163.com → F12 → 应用 / Application → Cookies → 复制 / Copy MUSIC_U 的值',
        placeholder: 'MUSIC_U 值 | 整串 Cookie',
      );

  @override
  Future<String> exportCookie() async {
    if (!loggedIn) throw const SourceException('当前未登录，无法导出 Cookie');
    return exportValue;
  }

  @override
  Future<SourceUserInfo> userDetail(int uid) async =>
      const SourceUserInfo(follows: 3, followeds: 4, eventCount: 5);
  @override
  Future<SourceUserLevel> userLevel() async => const SourceUserLevel(level: 6);

  @override
  Future<void> logout() async {
    loggedIn = false;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

Future<void> _clearSnackBars(WidgetTester tester) async {
  tester
      .state<ScaffoldMessengerState>(find.byType(ScaffoldMessenger))
      .clearSnackBars();
  await tester.pumpAndSettle();
}

void _setViewSize(WidgetTester tester, Size size) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

void main() {
  setUp(() async {
    await SavedCookieStore.clear('netease');
  });

  testWidgets('账号页展示脱敏 Cookie 与保存时间，可复制完整 Cookie 并清除', (tester) async {
    _setViewSize(tester, const Size(900, 1000));
    const fullCookie = 'MUSIC_U=full-cookie-secret-value';
    await SavedCookieStore.save(SavedCookie(
      sourceId: 'netease',
      accountId: '7',
      nickname: '已保存账号',
      cookie: fullCookie,
      savedAt: DateTime(2026, 12, 24, 9, 30),
    ));
    String? clipboard;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          clipboard = (call.arguments as Map)['text'] as String?;
        }
        return null;
      },
    );
    addTearDown(() => tester.binding.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, null));

    final api = _CookieAccountSource();
    final auth = AuthController(api)
      ..profile = const UserProfile(
          userId: 7, nickname: '账号昵称', avatarUrl: '', vipType: 0);
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          Provider<MusicSource>.value(value: api),
          ChangeNotifierProvider<AuthController>.value(value: auth),
        ],
        child: const MaterialApp(home: AccountPage()),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('saved-cookie-masked')), findsOneWidget);
    expect(find.textContaining('full-cookie-secret-value'), findsNothing);
    expect(find.textContaining('••••'), findsWidgets);
    expect(find.text('保存时间：2026-12-24 09:30'), findsOneWidget);

    await tester.ensureVisible(find.byKey(const ValueKey('copy-saved-cookie')));
    await tester.tap(find.byKey(const ValueKey('copy-saved-cookie')));
    await tester.pumpAndSettle();
    expect(clipboard, fullCookie);
    expect(find.text('已复制完整 Cookie'), findsOneWidget);
    await _clearSnackBars(tester);

    await tester.ensureVisible(find.byKey(const ValueKey('clear-saved-cookie')));
    await tester.tap(find.byKey(const ValueKey('clear-saved-cookie')));
    await tester.pumpAndSettle();
    expect(SavedCookieStore.load('netease'), isNull);
    expect(find.byKey(const ValueKey('saved-cookie-masked')), findsNothing);
    expect(find.text('已清除已保存 Cookie'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('账号页可保存当前 Cookie、导出复制完整 Cookie，退出登录保留已保存 Cookie',
      (tester) async {
    _setViewSize(tester, const Size(900, 1000));
    String? clipboard;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          clipboard = (call.arguments as Map)['text'] as String?;
        }
        return null;
      },
    );
    addTearDown(() => tester.binding.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, null));

    final api = _CookieAccountSource(
        exportValue: 'MUSIC_U=exported-cookie-987654');
    final auth = AuthController(api)
      ..profile = const UserProfile(
          userId: 7, nickname: '账号昵称', avatarUrl: '', vipType: 0);
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          Provider<MusicSource>.value(value: api),
          ChangeNotifierProvider<AuthController>.value(value: auth),
        ],
        child: const MaterialApp(home: AccountPage()),
      ),
    );
    await tester.pumpAndSettle();
    // 打开账号页时已登录且无已保存 Cookie，会自动补保存并立即刷新卡片。
    expect(find.textContaining('尚未保存 Cookie'), findsNothing);
    expect(find.byKey(const ValueKey('saved-cookie-masked')), findsOneWidget);
    expect(SavedCookieStore.load('netease')?.cookie,
        'MUSIC_U=exported-cookie-987654');

    await tester.ensureVisible(
        find.byKey(const ValueKey('save-current-cookie')));
    await tester.tap(find.byKey(const ValueKey('save-current-cookie')));
    await tester.pumpAndSettle();
    expect(SavedCookieStore.load('netease')?.cookie,
        'MUSIC_U=exported-cookie-987654');
    expect(find.text('已保存当前账号 Cookie'), findsOneWidget);
    expect(find.byKey(const ValueKey('saved-cookie-masked')), findsOneWidget);
    await _clearSnackBars(tester);

    await tester.ensureVisible(find.byKey(const ValueKey('export-cookie')));
    await tester.tap(find.byKey(const ValueKey('export-cookie')));
    await tester.pumpAndSettle();
    expect(clipboard, 'MUSIC_U=exported-cookie-987654');
    expect(find.text('已复制完整 Cookie'), findsOneWidget);
    await _clearSnackBars(tester);

    await tester.ensureVisible(find.text('退出登录'));
    await tester.tap(find.text('退出登录'));
    await tester.pumpAndSettle();
    expect(find.textContaining('确定退出'), findsOneWidget);
    expect(find.textContaining('已保存的 Cookie 仍会保留'), findsNothing);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();

    await auth.logout();
    expect(SavedCookieStore.load('netease'), isNotNull);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  test('maskCookie 与 redactCookieText 不泄露完整 Cookie', () {
    const cookie = 'uin=12345; qm_keyst=abcdef987654321; MUSIC_U=secret-value';
    final masked = maskCookie(cookie);
    expect(masked, contains('uin='));
    expect(masked, isNot(contains('12345')));
    expect(masked, isNot(contains('abcdef987654321')));
    expect(masked, isNot(contains('secret-value')));
    final redacted = redactCookieText(
        '登录失败 $cookie', rawCookie: 'uin=12345; qm_keyst=abcdef987654321; MUSIC_U=secret-value');
    expect(redacted, isNot(contains('secret-value')));
    expect(redacted, isNot(contains('abcdef987654321')));
  });
}