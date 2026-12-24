import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:music/src/framework/plugin/plugin_nav_order.dart';
import 'package:music/src/framework/source/music_source.dart';
import 'package:music/src/framework/source/source_exception.dart';
import 'package:music/src/models/models.dart';
import 'package:music/src/services/saved_cookie_store.dart';
import 'package:music/src/state/auth_controller.dart';
import 'package:music/src/state/player_controller.dart';
import 'package:music/src/ui/discovery_page.dart';
import 'package:music/src/ui/login_page.dart';

class _FakeSource implements MusicSource, CookieAuthSource {
  _FakeSource({
    this.id = 'bilibili',
    this.displayName = '哔哩哔哩',
    this.capabilities = const {
      'auth',
      'auth.qr',
      'auth.cookie',
      'recommend',
      'recommend.daily',
      'recommend.public',
      'chart',
    },
    this.daily = const [],
    this.cookieHelpResult,
    this.exportCookieValue = '',
  });

  @override
  final String id;

  @override
  final String displayName;

  @override
  final Set<String> capabilities;
  final List<Song> daily;
  final List<(String, String)> phoneLogins = [];
  final List<String> cookieLogins = [];
  final List<String> exportedCookies = [];
  int cookieHelpCalls = 0;
  int exportCalls = 0;
  int dailyCalls = 0;
  int personalFmCalls = 0;
  CookieHelp? cookieHelpResult;
  String exportCookieValue;
  bool loggedIn = false;
  bool cookieLoginShouldFail = false;

  @override
  bool get hasSession => loggedIn;

  @override
  bool supports(String capability) => capabilities.contains(capability);

  @override
  Future<SourceAccount> account() async => loggedIn
      ? SourceAccount(
          loggedIn: true,
          userId: 7,
          nickname: id == 'netease' ? '密码登录用户' : '测试用户',
        )
      : SourceAccount.anonymous;

  @override
  Future<void> loginPhone(String phone, String password) async {
    phoneLogins.add((phone, password));
    loggedIn = true;
  }

  @override
  Future<void> loginWithCookie(String raw) async {
    cookieLogins.add(raw);
    if (cookieLoginShouldFail) {
      throw const SourceException('Cookie 无效或已过期');
    }
    loggedIn = true;
  }

  @override
  Future<CookieHelp?> cookieHelp() async {
    cookieHelpCalls++;
    return cookieHelpResult;
  }

  @override
  Future<String> exportCookie() async {
    exportCalls++;
    if (!loggedIn || exportCookieValue.isEmpty) {
      throw const SourceException('当前未登录，无法导出 Cookie');
    }
    exportedCookies.add(exportCookieValue);
    return exportCookieValue;
  }

  @override
  Future<SourceUserInfo> userDetail(int uid) async =>
      const SourceUserInfo();
  @override
  Future<SourceUserLevel> userLevel() async => const SourceUserLevel();

  @override
  Future<QrSession> createQr() async {
    createQrCalls++;
    return const QrSession(key: 'test-key', url: 'https://example.com/qr');
  }

  int createQrCalls = 0;

  @override
  Future<QrPollResult> qrCheck(String key) async =>
      const QrPollResult(QrStatus.waiting);

  @override
  Future<List<Song>> dailySongs() async {
    dailyCalls++;
    return daily;
  }

  @override
  Future<List<Song>> personalFm() async {
    personalFmCalls++;
    return const [];
  }

  @override
  Future<List<Playlist>> hotPlaylists({int limit = 30, int offset = 0}) async =>
      const [];

  @override
  Future<List<Playlist>> recommendPlaylists() async => const [];

  @override
  Future<void> logout() async {
    loggedIn = false;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

void main() {
  setUp(() async {
    await SavedCookieStore.clear('bilibili');
    await SavedCookieStore.clear('netease');
    await SavedCookieStore.clear('qqmusic');
  });

  group('主导航插件排序', () {
    test('按插件 id 首字母排序，哔哩哔哩排在网易云音乐前', () {
      expect(
        comparePluginNavOrder(
          idA: 'bilibili',
          nameA: '哔哩哔哩',
          idB: 'netease',
          nameB: '网易云音乐',
        ),
        lessThan(0),
      );
    });

    test('首字母相同按名称字数从少到多，再按名称字典序稳定排序', () {
      final sorted = sortPluginNavOrder(
        const [
          ('apple', '苹果音乐'),
          ('pear', '苹果'),
          ('peach', '葡萄'),
        ],
        idOf: (e) => e.$1,
        nameOf: (e) => e.$2,
      );
      expect(sorted.map((e) => e.$1).toList(), ['pear', 'peach', 'apple']);
    });

    test('不同首字母优先于字数', () {
      expect(
        comparePluginNavOrder(
          idA: 'qqmusic',
          nameA: 'QQ音乐',
          idB: 'kugou',
          nameB: '酷狗音乐概念版',
        ),
        greaterThan(0),
      );
    });
  });

  group('登录方式能力门控', () {
    test('旧插件只声明 auth 时保留三个页签', () {
      final legacy = _FakeSource(capabilities: const {'auth'});
      expect(
        loginMethodsForCapabilities(legacy.supports),
        [LoginMethod.qr, LoginMethod.sms, LoginMethod.cookie],
      );
    });

    test('哔哩哔哩只声明扫码与 Cookie 时只显示两个页签', () {
      const caps = {'auth', 'auth.qr', 'auth.cookie'};
      expect(
        loginMethodsForCapabilities(caps.contains),
        [LoginMethod.qr, LoginMethod.cookie],
      );
    });

    test('CookieHelp 解析 multi/single 与 steps 数组，空对象返回 null', () {
      final qq = CookieHelp.tryParse({
        'mode': 'multi',
        'fields': ['uin', 'qm_keyst'],
        'summary': '需要整串 Cookie · 必须包含 uin 和 qm_keyst',
        'steps': ['登录 y.qq.com', '网络 / Network'],
        'placeholder': '整串 Cookie，包含 uin 和 qm_keyst',
      });
      expect(qq, isNotNull);
      expect(qq!.isMulti, isTrue);
      expect(qq.fields, ['uin', 'qm_keyst']);
      expect(qq.steps, '登录 y.qq.com\n网络 / Network');
      expect(CookieHelp.tryParse(const {}), isNull);

      final single = CookieHelp.tryParse({
        'mode': 'single',
        'fields': ['MUSIC_U'],
        'summary': '填写 MUSIC_U 值即可 | 也可以粘贴整串 Cookie',
        'steps': '登录 music.163.com → F12 → 应用 / Application → Cookies → 复制 / Copy MUSIC_U 的值',
        'placeholder': 'MUSIC_U 值 | 整串 Cookie',
      });
      expect(single!.isMulti, isFalse);
      expect(single.fields, ['MUSIC_U']);
    });

    test('细粒度声明 auth.password 时增加密码页签，并保留已有登录方式', () {
      const caps = {
        'auth',
        'auth.sms',
        'auth.password',
        'auth.qr',
        'auth.cookie',
      };
      expect(
        loginMethodsForCapabilities(caps.contains),
        [
          LoginMethod.qr,
          LoginMethod.sms,
          LoginMethod.password,
          LoginMethod.cookie,
        ],
      );
      const onlyPassword = {'auth', 'auth.password'};
      expect(
        loginMethodsForCapabilities(onlyPassword.contains),
        [LoginMethod.password],
      );
    });
  });

  testWidgets('哔哩哔哩登录页 Cookie 页签按 auth.cookie.help 动态展示且不写死字段', (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final api = _FakeSource(
      cookieHelpResult: const CookieHelp(
        mode: 'single',
        fields: ['SESSDATA'],
        summary: '填写 SESSDATA 值即可 | 也可以粘贴整串 Cookie',
        steps: '登录 bilibili.com → F12 → 应用 / Application → Cookies → 复制 / Copy SESSDATA 的值',
        placeholder: 'SESSDATA 值 | 整串 Cookie',
      ),
    );
    final auth = AuthController(api);
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          Provider<MusicSource>.value(value: api),
          ChangeNotifierProvider<AuthController>.value(value: auth),
        ],
        child: const MaterialApp(home: LoginPage()),
      ),
    );
    await tester.pump();
    expect(find.text('扫码'), findsOneWidget);
    expect(find.text('Cookie'), findsOneWidget);
    expect(find.text('验证码'), findsNothing);
    // 未打开 Cookie 页签时不请求获取说明。
    expect(api.cookieHelpCalls, 0);

    await tester.tap(find.text('Cookie'));
    await tester.pumpAndSettle();
    expect(api.cookieHelpCalls, 1);
    expect(find.text('填写 SESSDATA 值即可\n也可以粘贴整串 Cookie'), findsOneWidget);
    expect(find.text('应用 / Application'), findsOneWidget);
    expect(find.text('获取方法：'), findsOneWidget);
    expect(find.textContaining('→'), findsNothing);
    expect(find.textContaining('MUSIC_U'), findsNothing);
    final field = tester.widget<TextField>(
        find.byKey(const ValueKey('cookie-input')));
    expect(field.decoration?.hintText, 'SESSDATA 值 | 整串 Cookie');
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('Cookie 登录页按 multi 帮助动态展示，整串多行 Cookie 只清理首尾并原样提交',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final api = _FakeSource(
      id: 'newmusic',
      displayName: '新音源',
      capabilities: const {'auth', 'auth.cookie'},
      cookieHelpResult: const CookieHelp(
        mode: 'multi',
        fields: ['uid', 'token'],
        summary: '必须粘贴包含 uid 与 token 的整串 Cookie',
        steps: '打开开发者工具 → 应用 / Application → Cookies → 复制 / Copy 整行',
        placeholder: '整串 Cookie | 含 uid 与 token',
      ),
    );
    final auth = AuthController(api);
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          Provider<MusicSource>.value(value: api),
          ChangeNotifierProvider<AuthController>.value(value: auth),
        ],
        child: const MaterialApp(home: LoginPage()),
      ),
    );
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('login-tab-cookie')));
    await tester.pumpAndSettle();
    expect(find.text('必须粘贴包含 uid 与 token 的整串 Cookie'), findsOneWidget);
    expect(find.text('应用 / Application'), findsOneWidget);
    expect(find.text('获取方法：'), findsOneWidget);
    expect(find.textContaining('MUSIC_U'), findsNothing);
    expect(find.textContaining('SESSDATA'), findsNothing);
    final field = tester.widget<TextField>(
        find.byKey(const ValueKey('cookie-input')));
    expect(field.decoration?.hintText, '整串 Cookie | 含 uid 与 token');

    const multiline = '\n uid=42; token=abc=def;\n extra=line2 \n ';
    await tester.enterText(
        find.byKey(const ValueKey('cookie-input')), multiline);
    await tester.tap(find.byKey(const ValueKey('cookie-submit')));
    await tester.pumpAndSettle();
    expect(api.cookieLogins, ['uid=42; token=abc=def;\n extra=line2']);
    expect(auth.isLoggedIn, isTrue);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('Cookie help 失败或旧插件回退通用提示，多行粘贴只清理首尾且自动保存导出 Cookie',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final api = _FakeSource(
      id: 'qqmusic',
      displayName: 'QQ音乐',
      capabilities: const {'auth', 'auth.cookie', 'auth.qr'},
      cookieHelpResult: null,
      exportCookieValue: 'uin=10001; qm_keyst=abcdef123456; extra=tail',
    );
    final auth = AuthController(api);
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          Provider<MusicSource>.value(value: api),
          ChangeNotifierProvider<AuthController>.value(value: auth),
        ],
        child: const MaterialApp(home: LoginPage()),
      ),
    );
    await tester.pump();
    await tester.tap(find.text('Cookie'));
    await tester.pumpAndSettle();
    expect(find.text(kCookieHelpFallbackSummary), findsOneWidget);
    expect(find.textContaining('网络 / Network'), findsOneWidget);

    const multiline =
        '\n  uin=10001; qm_keyst=abcdef\nsecond-line=保留内部换行  \n ';
    await tester.enterText(
        find.byKey(const ValueKey('cookie-input')), multiline);
    await tester.tap(find.byKey(const ValueKey('cookie-submit')));
    await tester.pumpAndSettle();
    expect(api.cookieLogins, ['uin=10001; qm_keyst=abcdef\nsecond-line=保留内部换行']);
    expect(auth.isLoggedIn, isTrue);
    final saved = SavedCookieStore.load('qqmusic');
    expect(saved, isNotNull);
    expect(saved!.cookie, 'uin=10001; qm_keyst=abcdef123456; extra=tail');
    expect(saved.accountId, '7');
    expect(maskCookie(saved.cookie), isNot(contains('abcdef123456')));
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('登录页检测到本机已保存 Cookie 时显示并使用已保存 Cookie 登录', (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await SavedCookieStore.save(SavedCookie(
      sourceId: 'bilibili',
      accountId: '7',
      nickname: '已保存用户',
      cookie: 'SESSDATA=secret-value-123456',
      savedAt: DateTime(2026, 12, 24, 9, 30),
    ));
    final api = _FakeSource(id: 'bilibili', displayName: '哔哩哔哩');
    final auth = AuthController(api);
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          Provider<MusicSource>.value(value: api),
          ChangeNotifierProvider<AuthController>.value(value: auth),
        ],
        child: const MaterialApp(home: LoginPage()),
      ),
    );
    await tester.pump();
    await tester.tap(find.text('Cookie'));
    await tester.pumpAndSettle();
    expect(find.text('使用已保存 Cookie 登录'), findsOneWidget);
    expect(find.textContaining('已保存用户'), findsOneWidget);
    expect(find.textContaining('secret-value-123456'), findsNothing);
    await tester.tap(find.byKey(const ValueKey('cookie-use-saved')));
    await tester.pumpAndSettle();
    expect(api.cookieLogins, ['SESSDATA=secret-value-123456']);
    expect(auth.isLoggedIn, isTrue);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('声明 auth.password 时显示密码页签并调用 auth.login.phone', (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final api = _FakeSource(
      id: 'netease',
      displayName: '网易云音乐',
      capabilities: const {
        'auth',
        'auth.qr',
        'auth.sms',
        'auth.password',
        'auth.cookie',
      },
    );
    final auth = AuthController(api);
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          Provider<MusicSource>.value(value: api),
          ChangeNotifierProvider<AuthController>.value(value: auth),
        ],
        child: const MaterialApp(home: LoginPage()),
      ),
    );
    await tester.pump();
    expect(find.text('扫码'), findsOneWidget);
    expect(find.text('验证码'), findsOneWidget);
    expect(find.text('密码'), findsOneWidget);
    expect(find.text('Cookie'), findsOneWidget);

    await tester.tap(find.text('密码'));
    await tester.pump();
    await tester.enterText(
        find.byKey(const ValueKey('password-phone')), '13800138000');
    await tester.enterText(
        find.byKey(const ValueKey('password-value')), 'secret-pass');
    await tester.tap(find.byKey(const ValueKey('password-submit')));
    await tester.pumpAndSettle();

    expect(api.phoneLogins, [('13800138000', 'secret-pass')]);
    expect(auth.profile?.nickname, '密码登录用户');
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  group('登录方式分段滑块', () {
    Future<_FakeSource> pumpLogin(
      WidgetTester tester,
      Set<String> capabilities, {
      Size size = const Size(360, 844),
    }) async {
      await tester.binding.setSurfaceSize(size);
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final api = _FakeSource(
        id: 'netease',
        displayName: '网易云音乐',
        capabilities: capabilities,
      );
      final auth = AuthController(api);
      await tester.pumpWidget(
        MultiProvider(
          providers: [
            Provider<MusicSource>.value(value: api),
            ChangeNotifierProvider<AuthController>.value(value: auth),
          ],
          child: const MaterialApp(home: LoginPage()),
        ),
      );
      await tester.pump();
      await tester.pump();
      return api;
    }

    testWidgets('点击切换后滑块动画存在、目标页签选中且扫码组件状态保留', (tester) async {
      final api = await pumpLogin(tester, const {
        'auth',
        'auth.qr',
        'auth.sms',
        'auth.password',
        'auth.cookie',
      });
      expect(api.createQrCalls, 1);
      final qrStateBefore =
          tester.state<State>(find.byType(QrLoginTab, skipOffstage: false));

      final indicator = tester.widget<AnimatedAlign>(
          find.byKey(const ValueKey('login-tab-indicator')));
      expect(indicator.duration, const Duration(milliseconds: 240));
      expect(indicator.curve, AppCurve.decelerate);
      expect(indicator.alignment, Alignment.centerLeft);
      final tabBar = find
          .ancestor(
            of: find.byKey(const ValueKey('login-tab-indicator')),
            matching: find.byType(Stack),
          )
          .first;
      expect(
        tester
            .widgetList<AnimatedDefaultTextStyle>(
              find.descendant(
                of: tabBar,
                matching: find.byType(AnimatedDefaultTextStyle),
              ),
            )
            .length,
        4,
      );

      // 点击第 3 个「密码」页签：立即构建新目标，但滑块在 240ms 内移动。
      await tester.tap(find.byKey(const ValueKey('login-tab-password')));
      await tester.pump(const Duration(milliseconds: 100));
      final mid = tester.widget<AnimatedAlign>(
          find.byKey(const ValueKey('login-tab-indicator')));
      expect((mid.alignment as Alignment).x, closeTo(1 / 3, 0.001));
      expect(tester.binding.transientCallbackCount, greaterThan(0));
      final midCenter = tester
          .getRect(find.byKey(const ValueKey('login-tab-indicator-block')))
          .center
          .dx;

      await tester.pumpAndSettle();
      final finalCenter = tester
          .getRect(find.byKey(const ValueKey('login-tab-indicator-block')))
          .center
          .dx;
      final passwordCenter = tester
          .getRect(find.byKey(const ValueKey('login-tab-password')))
          .center
          .dx;
      expect(midCenter, lessThan(finalCenter));
      expect(finalCenter, closeTo(passwordCenter, 0.5));
      final passwordTab = tester
          .widget<Semantics>(find.byKey(const ValueKey('login-tab-password')));
      expect(passwordTab.properties.selected, isTrue);
      final qrTab =
          tester.widget<Semantics>(find.byKey(const ValueKey('login-tab-qr')));
      expect(qrTab.properties.selected, isFalse);

      // 切到 Cookie 再切回扫码：IndexedStack 中扫码组件未被销毁/重建。
      await tester.tap(find.byKey(const ValueKey('login-tab-cookie')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('login-tab-qr')));
      await tester.pumpAndSettle();
      expect(find.byType(IndexedStack), findsOneWidget);
      expect(
        tester.state<State>(find.byType(QrLoginTab, skipOffstage: false)),
        same(qrStateBefore),
      );
      expect(api.createQrCalls, 1);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('2 / 3 / 4 个登录方式时滑块与文字中心对齐且无缝不溢出', (tester) async {
      const cases = <Set<String>>[
        {'auth', 'auth.qr', 'auth.cookie'},
        {'auth', 'auth.qr', 'auth.sms', 'auth.cookie'},
        {'auth', 'auth.qr', 'auth.sms', 'auth.password', 'auth.cookie'},
      ];
      for (final caps in cases) {
        await pumpLogin(tester, caps, size: const Size(320, 760));
        final methods = loginMethodsForCapabilities(caps.contains);
        final total = methods.length;
        for (var i = 0; i < total; i++) {
          final m = methods[i];
          await tester.tap(find.byKey(ValueKey('login-tab-${m.name}')));
          await tester.pumpAndSettle();
          final tabRect =
              tester.getRect(find.byKey(ValueKey('login-tab-${m.name}')));
          final blockRect = tester
              .getRect(find.byKey(const ValueKey('login-tab-indicator-block')));
          expect(blockRect.width, closeTo(tabRect.width, 0.5));
          expect(blockRect.center.dx, closeTo(tabRect.center.dx, 0.5));
          expect(blockRect.left, greaterThanOrEqualTo(tabRect.left - 0.5));
          expect(blockRect.right, lessThanOrEqualTo(tabRect.right + 0.5));
          final indicator = tester.widget<AnimatedAlign>(
              find.byKey(const ValueKey('login-tab-indicator')));
          final expectedX = total <= 1 ? 0.0 : -1 + 2 * i / (total - 1);
          final align = indicator.alignment as Alignment;
          expect(align.x, closeTo(expectedX, 0.001));
          expect(align.y, 0);
        }
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
      }
    });
  });

  testWidgets('声明 recommend.public 的插件未登录也加载每日推荐', (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final api = _FakeSource(
      daily: const [
        Song(
          id: 1,
          name: 'B站每日推荐视频',
          artists: ['测试UP主'],
          album: 'B站视频 BV1test',
          coverUrl: '',
          durationMs: 180000,
        ),
      ],
    );
    final auth = AuthController(api);
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          Provider<MusicSource>.value(value: api),
          ChangeNotifierProvider<AuthController>.value(value: auth),
          ChangeNotifierProvider<PlayerController>(
            create: (_) => PlayerController(api),
          ),
        ],
        child: const MaterialApp(home: Scaffold(body: DiscoveryPage())),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('B站每日推荐视频'), findsOneWidget);
    expect(find.text('去登录'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('登录态晚于发现页初始化恢复后自动补拉每日推荐并显示播放按钮', (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final api = _FakeSource(
      id: 'netease',
      displayName: '网易云音乐',
      capabilities: const {'auth', 'recommend', 'recommend.daily'},
      daily: const [
        Song(
          id: 11,
          name: '登录后补拉的每日推荐',
          artists: ['测试歌手'],
          album: '测试专辑',
          coverUrl: '',
          durationMs: 200000,
        ),
      ],
    );
    final auth = AuthController(api)..initialized = true;
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          Provider<MusicSource>.value(value: api),
          ChangeNotifierProvider<AuthController>.value(value: auth),
          ChangeNotifierProvider<PlayerController>(
            create: (_) => PlayerController(api),
          ),
        ],
        child: const MaterialApp(home: Scaffold(body: DiscoveryPage())),
      ),
    );
    await tester.pumpAndSettle();
    // 首屏挂载时还没登录：每日推荐为空，只显示「去登录」。
    expect(find.text('去登录'), findsOneWidget);
    expect(find.text('登录后补拉的每日推荐'), findsNothing);
    expect(find.text('播放'), findsNothing);

    // 模拟插件/账号初始化晚一步完成：AuthController 恢复登录态并通知界面。
    auth.profile = const UserProfile(
      userId: 1,
      nickname: '测试用户',
      avatarUrl: '',
      vipType: 0,
    );
    auth.notifyListeners();
    await tester.pumpAndSettle();
    expect(find.text('登录后补拉的每日推荐'), findsOneWidget);
    expect(find.text('播放'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('未声明 recommend.daily 时不请求、不渲染每日推荐卡、不显示每日推荐错误',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final api = _FakeSource(
      id: 'netease',
      displayName: '网易云音乐',
      capabilities: const {'auth', 'recommend'},
      daily: const [
        Song(
          id: 21,
          name: '不应出现的每日推荐',
          artists: ['测试歌手'],
          album: '测试专辑',
          coverUrl: '',
          durationMs: 200000,
        ),
      ],
    );
    final auth = AuthController(api);
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          Provider<MusicSource>.value(value: api),
          ChangeNotifierProvider<AuthController>.value(value: auth),
          ChangeNotifierProvider<PlayerController>(
            create: (_) => PlayerController(api),
          ),
        ],
        child: const MaterialApp(home: Scaffold(body: DiscoveryPage())),
      ),
    );
    await tester.pumpAndSettle();
    expect(api.dailyCalls, 0);
    expect(find.text('每日推荐'), findsNothing);
    expect(find.text('不应出现的每日推荐'), findsNothing);
    expect(find.textContaining('每日推荐加载失败'), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('快捷入口按 fm / fm.public 能力门控且不支持时不占位', (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    const cases = <(Set<String>, bool, bool)>[
      ({'recommend.daily'}, false, false),
      ({'recommend.daily', 'fm'}, true, false),
      ({'recommend.daily', 'fm.public'}, false, true),
      ({'recommend.daily', 'fm', 'fm.public'}, true, true),
      ({'recommend.daily', 'chart'}, false, false),
    ];
    for (final c in cases) {
      final api = _FakeSource(
        id: 'netease',
        displayName: '网易云音乐',
        capabilities: c.$1,
      );
      final auth = AuthController(api);
      await tester.pumpWidget(
        MultiProvider(
          providers: [
            Provider<MusicSource>.value(value: api),
            ChangeNotifierProvider<AuthController>.value(value: auth),
            ChangeNotifierProvider<PlayerController>(
              create: (_) => PlayerController(api),
            ),
          ],
          child: const MaterialApp(home: Scaffold(body: DiscoveryPage())),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('私人FM'), c.$2 ? findsOneWidget : findsNothing,
          reason: 'capabilities=${c.$1}');
      expect(find.text('FM推荐'), c.$3 ? findsOneWidget : findsNothing,
          reason: 'capabilities=${c.$1}');
      expect(find.text('排行榜'), c.$1.contains('chart') ? findsOneWidget : findsNothing);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    }
  });
}
