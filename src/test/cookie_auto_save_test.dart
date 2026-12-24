import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:music/src/framework/source/music_source.dart';
import 'package:music/src/framework/source/source_exception.dart';
import 'package:music/src/models/models.dart';
import 'package:music/src/services/saved_cookie_store.dart';
import 'package:music/src/state/auth_controller.dart';
import 'package:music/src/ui/account_page.dart';

class _AutoSaveSource implements MusicSource, CookieAuthSource {
  _AutoSaveSource({
    this.exportValue = 'MUSIC_U=auto-save-secret-cookie',
    this.failMessage,
  });

  @override
  String get id => 'netease';
  @override
  String get displayName => '网易云音乐';
  @override
  Set<String> get capabilities => const {'auth', 'auth.cookie'};

  int userId = 7;
  String nickname = '账号昵称';
  String exportValue;
  String? failMessage;
  int exportCalls = 0;

  @override
  bool get hasSession => true;
  @override
  bool supports(String capability) => capabilities.contains(capability);

  @override
  Future<SourceAccount> account() async => SourceAccount(
        loggedIn: true,
        userId: userId,
        nickname: nickname,
      );

  @override
  Future<String> exportCookie() async {
    exportCalls++;
    final fail = failMessage;
    if (fail != null) throw SourceException(fail);
    return exportValue;
  }

  @override
  Future<SourceUserInfo> userDetail(int uid) async =>
      const SourceUserInfo(follows: 3, followeds: 4, eventCount: 5);
  @override
  Future<SourceUserLevel> userLevel() async => const SourceUserLevel(level: 6);

  @override
  Future<void> logout() async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

UserProfile _profile({int userId = 7, String nickname = '账号昵称'}) =>
    UserProfile(
      userId: userId,
      nickname: nickname,
      avatarUrl: '',
      vipType: 0,
    );

void _setViewSize(WidgetTester tester, Size size) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

Widget _accountApp(_AutoSaveSource api, AuthController auth) => MultiProvider(
      providers: [
        Provider<MusicSource>.value(value: api),
        ChangeNotifierProvider<AuthController>.value(value: auth),
      ],
      child: const MaterialApp(home: AccountPage()),
    );

void main() {
  setUp(() async {
    await SavedCookieStore.clear('netease');
  });

  test('已有登录态启动时自动补保存当前账号 Cookie', () async {
    final api = _AutoSaveSource();
    final auth = AuthController(api);
    await auth.init();

    expect(auth.isLoggedIn, isTrue);
    expect(api.exportCalls, 1);
    final saved = SavedCookieStore.load('netease');
    expect(saved, isNotNull);
    expect(saved!.sourceId, 'netease');
    expect(saved.accountId, '7');
    expect(saved.nickname, '账号昵称');
    expect(saved.cookie, 'MUSIC_U=auto-save-secret-cookie');
    expect(auth.cookieSaveError, isNull);
    expect(auth.cookieSaveAt, isNotNull);
  });

  test('重复启动不重复覆盖已保存 Cookie，账号变化时才重新保存', () async {
    await SavedCookieStore.save(SavedCookie(
      sourceId: 'netease',
      accountId: '7',
      nickname: '旧昵称',
      cookie: 'MUSIC_U=already-saved-cookie',
      savedAt: DateTime(2026, 12, 23, 8, 15),
    ));
    final api = _AutoSaveSource(exportValue: 'MUSIC_U=new-export-cookie');

    final first = AuthController(api);
    await first.init();
    await first.init();
    expect(api.exportCalls, 0, reason: '已有当前账号有效 Cookie 不应重复导出覆盖');
    expect(SavedCookieStore.load('netease')!.cookie,
        'MUSIC_U=already-saved-cookie');
    expect(SavedCookieStore.load('netease')!.savedAt,
        DateTime(2026, 12, 23, 8, 15));

    // 同一音源切换到另一个账号：accountId 不匹配，应补保存新账号 Cookie。
    api.userId = 8;
    api.nickname = '新账号';
    final second = AuthController(api);
    await second.init();
    expect(api.exportCalls, 1);
    final saved = SavedCookieStore.load('netease')!;
    expect(saved.accountId, '8');
    expect(saved.nickname, '新账号');
    expect(saved.cookie, 'MUSIC_U=new-export-cookie');
  });

  testWidgets('自动补保存失败记录脱敏日志，在账号页显示原因并可重试', (tester) async {
    _setViewSize(tester, const Size(900, 1000));
    const secret = 'MUSIC_U=super-secret-auto-cookie';
    final logs = <String>[];
    final originalDebugPrint = debugPrint;
    debugPrint = (String? message, {int? wrapWidth}) {
      if (message != null) logs.add(message);
    };
    addTearDown(() => debugPrint = originalDebugPrint);

    final api = _AutoSaveSource(failMessage: '导出手动账号 Cookie 失败 $secret');
    final auth = AuthController(api)..profile = _profile();
    await tester.pumpWidget(_accountApp(api, auth));
    await tester.pumpAndSettle();

    expect(SavedCookieStore.load('netease'), isNull);
    expect(auth.cookieSaveError, isNotNull);
    expect(auth.cookieSaveError, isNot(contains('super-secret-auto-cookie')));
    expect(auth.cookieSaveError, contains('••••'));
    expect(logs.any((line) => line.contains('自动补保存失败')), isTrue);
    expect(logs.join('\n'), isNot(contains('super-secret-auto-cookie')));

    expect(find.byKey(const ValueKey('cookie-save-error')), findsOneWidget);
    expect(find.textContaining('Cookie 保存失败\n导出手动账号 Cookie 失败'),
        findsOneWidget);
    expect(
        find.byKey(const ValueKey('retry-save-cookie')), findsOneWidget);
    expect(find.textContaining('super-secret-auto-cookie'), findsNothing);

    // 点击重试后复用同一保存逻辑，成功后刷新卡片并清除错误提示。
    api.failMessage = null;
    api.exportValue = 'MUSIC_U=retry-success-cookie';
    await tester.ensureVisible(
        find.byKey(const ValueKey('retry-save-cookie')));
    await tester.tap(find.byKey(const ValueKey('retry-save-cookie')));
    await tester.pumpAndSettle();

    expect(SavedCookieStore.load('netease')?.cookie,
        'MUSIC_U=retry-success-cookie');
    expect(auth.cookieSaveError, isNull);
    expect(find.byKey(const ValueKey('cookie-save-error')), findsNothing);
    expect(find.byKey(const ValueKey('saved-cookie-masked')), findsOneWidget);
    expect(find.text('已保存当前账号 Cookie'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('账号页打开时已登录但无已保存 Cookie，自动补保存并立即刷新卡片',
      (tester) async {
    _setViewSize(tester, const Size(900, 1000));
    final api = _AutoSaveSource(exportValue: 'MUSIC_U=opened-page-cookie');
    final auth = AuthController(api)..profile = _profile();
    expect(SavedCookieStore.load('netease'), isNull);

    await tester.pumpWidget(_accountApp(api, auth));
    await tester.pumpAndSettle();

    expect(api.exportCalls, 1);
    expect(SavedCookieStore.load('netease')?.cookie,
        'MUSIC_U=opened-page-cookie');
    expect(find.textContaining('尚未保存 Cookie'), findsNothing);
    expect(find.byKey(const ValueKey('saved-cookie-masked')), findsOneWidget);
    expect(find.text('已保存 · 账号昵称'), findsOneWidget);
    expect(find.textContaining('保存时间：'), findsOneWidget);

    // 页面保持打开时再触发一次补保存也不会覆盖已有 Cookie。
    await auth.ensureCurrentAccountCookieSaved();
    expect(api.exportCalls, 1);
    expect(SavedCookieStore.load('netease')?.cookie,
        'MUSIC_U=opened-page-cookie');
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });
}