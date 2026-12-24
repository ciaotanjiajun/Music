import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:music/src/framework/ipc/json_rpc.dart';
import 'package:music/src/framework/platform/noop_shell.dart';
import 'package:music/src/framework/platform/platform_shell.dart';
import 'package:music/src/framework/source/music_source.dart';
import 'package:music/src/framework/source/source_exception.dart';
import 'package:music/src/models/models.dart';
import 'package:music/src/services/saved_cookie_store.dart';
import 'package:music/src/state/auth_controller.dart';
import 'package:music/src/ui/account_page.dart';
import 'package:music/src/ui/follows_page.dart';
import 'package:music/src/ui/source_image.dart';

class _SocialSource implements MusicSource, CookieAuthSource {
  _SocialSource({
    Set<String>? capabilities,
    this.followers = const [],
    this.events = const [],
    this.exportError,
  }) : capabilities = capabilities ?? {'user.follows'};

  Set<String> capabilities;
  List<SourceUserInfo> follows = const [];
  List<SourceUserInfo> followers;
  List<SourceEvent> events;
  Object? followsError;
  Object? followersError;
  Object? eventsError;
  Object? exportError;

  int followsCalls = 0;
  int followersCalls = 0;
  int eventsCalls = 0;

  @override
  String get id => 'netease';
  @override
  String get displayName => '网易云音乐';
  @override
  String get version => '1.0.0';
  @override
  bool get hasSession => true;
  @override
  bool supports(String capability) => capabilities.contains(capability);

  @override
  Future<SourceAccount> account() async => const SourceAccount(
      loggedIn: true, userId: 7, nickname: '账号昵称');

  @override
  Future<SourceUserInfo> userDetail(int uid) async => const SourceUserInfo(
        userId: 7,
        nickname: '账号昵称',
        avatarUrl: '',
        follows: 11,
        followeds: 4,
        eventCount: 5,
      );

  @override
  Future<SourceUserLevel> userLevel() async =>
      const SourceUserLevel(level: 6, listenSongs: 321);

  @override
  Future<String> exportCookie() async {
    if (exportError != null) throw exportError!;
    return 'MUSIC_U=abcdef1234567890';
  }

  @override
  Future<List<SourceUserInfo>> userFollows(int uid,
      {int limit = 30, int offset = 0}) async {
    followsCalls++;
    if (followsError != null) throw followsError!;
    return follows;
  }

  @override
  Future<List<SourceUserInfo>> userFollowers(int uid,
      {int limit = 30, int offset = 0}) async {
    followersCalls++;
    if (followersError != null) throw followersError!;
    return followers;
  }

  @override
  Future<List<SourceEvent>> userEvents(int uid,
      {int limit = 30, int offset = 0}) async {
    eventsCalls++;
    if (eventsError != null) throw eventsError!;
    return events;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

Future<void> _pumpPage(
  WidgetTester tester,
  _SocialSource source,
  Widget page, {
  Size size = const Size(392, 873),
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(Provider<MusicSource>.value(
    value: source,
    child: MaterialApp(home: page),
  ));
  await tester.pumpAndSettle();
}

Future<AuthController> _pumpAccount(
  WidgetTester tester,
  _SocialSource source, {
  Size size = const Size(392, 873),
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final auth = AuthController(source)
    ..profile = const UserProfile(
        userId: 7, nickname: '账号昵称', avatarUrl: '', vipType: 0);
  addTearDown(auth.dispose);
  await tester.pumpWidget(MultiProvider(
    providers: [
      Provider<MusicSource>.value(value: source),
      ChangeNotifierProvider<AuthController>.value(value: auth),
    ],
    child: const MaterialApp(home: AccountPage()),
  ));
  await tester.pumpAndSettle();
  return auth;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() async {
    PlatformShell.debugOverride(NoopShell());
    await SavedCookieStore.clear('netease');
  });
  tearDown(() async {
    await SavedCookieStore.clear('netease');
  });

  testWidgets('关注 expectedCount=11 但返回空：显示拉取失败与重试，不显示空态',
      (tester) async {
    final source = _SocialSource(capabilities: {'user.follows'});
    await _pumpPage(tester, source, const FollowsPage(uid: 7, expectedCount: 11));
    expect(find.text('暂时拉不到关注列表'), findsOneWidget);
    expect(find.byKey(const ValueKey('follows-error')), findsOneWidget);
    expect(find.textContaining('11'), findsOneWidget);
    expect(find.byKey(const ValueKey('follows-retry')), findsOneWidget);
    expect(find.text('还没有关注任何人'), findsNothing);

    source.follows = const [
      SourceUserInfo(userId: 101, nickname: '关注的歌手'),
    ];
    await tester.tap(find.byKey(const ValueKey('follows-retry')));
    await tester.pumpAndSettle();
    expect(source.followsCalls, 2);
    expect(find.text('关注的歌手'), findsOneWidget);
  });

  testWidgets('关注 expectedCount=0 且返回空：显示还没有关注任何人',
      (tester) async {
    final source = _SocialSource(capabilities: {'user.follows'});
    await _pumpPage(tester, source, const FollowsPage(uid: 7, expectedCount: 0));
    expect(find.text('还没有关注任何人'), findsOneWidget);
    expect(find.byKey(const ValueKey('follows-retry')), findsNothing);
    expect(find.text('暂时拉不到关注列表'), findsNothing);
  });

  testWidgets('关注接口异常/未登录/unsupported 均显示明确提示与重试',
      (tester) async {
    final source = _SocialSource(capabilities: {'user.follows'});
    source.followsError = const SourceException('网络异常');
    await _pumpPage(tester, source, const FollowsPage(uid: 7));
    expect(find.textContaining('加载关注失败：网络异常'), findsOneWidget);
    expect(find.byKey(const ValueKey('follows-retry')), findsOneWidget);
    expect(find.text('还没有关注任何人'), findsNothing);

    source.followsError = const SourceException('未登录',
        code: RpcErrorCode.notLoggedIn);
    await tester.pumpWidget(Provider<MusicSource>.value(
      value: source,
      child: const MaterialApp(
          home: FollowsPage(key: ValueKey('not-login'), uid: 7)),
    ));
    await tester.pumpAndSettle();
    expect(find.text('登录状态已失效，请重新登录后再查看关注'), findsOneWidget);
    expect(find.byKey(const ValueKey('follows-retry')), findsOneWidget);

    source.followsError = const SourceException('not supported',
        code: RpcErrorCode.notSupported);
    await tester.pumpWidget(Provider<MusicSource>.value(
      value: source,
      child: const MaterialApp(
          home: FollowsPage(key: ValueKey('unsupported-rpc'), uid: 7)),
    ));
    await tester.pumpAndSettle();
    expect(find.text('当前音源暂不支持查看关注'), findsOneWidget);
    expect(find.byKey(const ValueKey('follows-retry')), findsOneWidget);

    source.followsError = null;
    source.capabilities = {};
    await tester.pumpWidget(Provider<MusicSource>.value(
      value: source,
      child: const MaterialApp(
          home: FollowsPage(key: ValueKey('unsupported-cap'), uid: 7)),
    ));
    await tester.pumpAndSettle();
    expect(find.text('当前音源暂不支持查看关注'), findsOneWidget);
    expect(find.text('还没有关注任何人'), findsNothing);
    expect(find.byKey(const ValueKey('follows-retry')), findsOneWidget);
  });

  testWidgets('粉丝 4 条正常展示；详情弹窗不显示空的签名和 0 统计',
      (tester) async {
    final source = _SocialSource(
      capabilities: {'user.followers'},
      followers: const [
        SourceUserInfo(userId: 201, nickname: '粉丝甲'),
        SourceUserInfo(
          userId: 202,
          nickname: '粉丝乙',
          signature: '真实签名',
          followeds: 3,
        ),
        SourceUserInfo(userId: 203, nickname: '粉丝丙'),
        SourceUserInfo(userId: 204, nickname: '粉丝丁'),
      ],
    );
    await _pumpPage(
        tester, source, const FollowersPage(uid: 7, expectedCount: 4));
    expect(find.text('粉丝甲'), findsOneWidget);
    expect(find.text('粉丝乙'), findsOneWidget);
    expect(source.followersCalls, 1);

    await tester.tap(find.text('粉丝甲'));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsOneWidget);
    expect(find.textContaining('签名：'), findsNothing);
    expect(find.textContaining('关注 0'), findsNothing);
    expect(find.textContaining('粉丝 0'), findsNothing);
    expect(find.textContaining(' | '), findsNothing);
    await tester.tapAt(const Offset(5, 5));
    await tester.pumpAndSettle();

    await tester.tap(find.text('粉丝乙'));
    await tester.pumpAndSettle();
    expect(find.text('签名：真实签名'), findsOneWidget);
    expect(find.text('粉丝 3'), findsOneWidget);
    expect(find.textContaining('关注 0'), findsNothing);
  });

  testWidgets('粉丝与动态：expectedCount>0 返回空显示拉取失败；成功空列表显示空态',
      (tester) async {
    final source = _SocialSource(
      capabilities: {'user.followers', 'user.events'},
    );
    await _pumpPage(
        tester, source, const FollowersPage(uid: 7, expectedCount: 4));
    expect(find.text('暂时拉不到粉丝列表'), findsOneWidget);
    expect(find.byKey(const ValueKey('followers-retry')), findsOneWidget);

    await _pumpPage(tester, source, const UserEventsPage(uid: 7));
    expect(find.text('还没有动态'), findsOneWidget);
    expect(find.text('暂时拉不到动态'), findsNothing);

    await tester.pumpWidget(Provider<MusicSource>.value(
      value: source,
      child: const MaterialApp(
          home: UserEventsPage(key: ValueKey('ev-fail'), uid: 7, expectedCount: 5)),
    ));
    await tester.pumpAndSettle();
    expect(find.text('暂时拉不到动态'), findsOneWidget);
    expect(find.byKey(const ValueKey('events-retry')), findsOneWidget);
    expect(find.text('还没有动态'), findsNothing);

    source.eventsError = const SourceException('接口超时');
    await tester.pumpWidget(Provider<MusicSource>.value(
      value: source,
      child: const MaterialApp(
          home: UserEventsPage(key: ValueKey('ev-err'), uid: 7)),
    ));
    await tester.pumpAndSettle();
    expect(find.textContaining('加载动态失败'), findsOneWidget);
    expect(find.byKey(const ValueKey('events-retry')), findsOneWidget);
  });

  testWidgets('动态页卡片展示时间、文本与真实 URL 图片', (tester) async {
    final t = DateTime(2026, 12, 24, 9, 30);
    final source = _SocialSource(
      capabilities: {'user.events'},
      events: [
        SourceEvent(
          id: 'e1',
          type: 'pic',
          text: '今天分享了这首歌',
          timeMs: t.millisecondsSinceEpoch,
          imageUrls: const ['https://example.com/cover.jpg'],
        ),
      ],
    );
    await _pumpPage(tester, source, const UserEventsPage(uid: 7, expectedCount: 1));
    expect(find.byKey(const ValueKey('user-event-0')), findsOneWidget);
    expect(find.text('今天分享了这首歌'), findsOneWidget);
    expect(find.text('2026-12-24 09:30'), findsOneWidget);
    expect(find.byKey(const ValueKey('user-event-image-0-0')), findsOneWidget);
    final image = tester.widget<Image>(find.descendant(
      of: find.byKey(const ValueKey('user-event-image-0-0')),
      matching: find.byType(Image),
    ));
    final provider = image.image is ResizeImage
        ? (image.image as ResizeImage).imageProvider
        : image.image;
    expect((provider as SourceImageProvider).url,
        'https://example.com/cover.jpg');
    expect(tester.takeException(), isNull);
  });

  testWidgets('账号页按能力显示可点击统计块并传 expectedCount；无能力整行隐藏',
      (tester) async {
    final source = _SocialSource(capabilities: {'user.follows'});
    final auth = await _pumpAccount(tester, source);
    expect(find.text('关注'), findsOneWidget);
    expect(find.text('11'), findsOneWidget);
    expect(find.text('粉丝'), findsNothing);
    expect(find.text('动态'), findsNothing);
    expect(find.byIcon(Icons.chevron_right_rounded), findsOneWidget);
    expect(source.followsCalls, 0);
    expect(source.followersCalls, 0);
    expect(source.eventsCalls, 0);

    await tester.tap(find.text('关注'));
    await tester.pumpAndSettle();
    expect(find.byType(FollowsPage), findsOneWidget);
    expect(tester.widget<FollowsPage>(find.byType(FollowsPage)).expectedCount, 11);
    expect(tester.widget<FollowsPage>(find.byType(FollowsPage)).uid, 7);
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(source.followsCalls, 1);
    expect(source.followersCalls, 0);
    expect(source.eventsCalls, 0);

    source.capabilities = {
      'user.follows',
      'user.followers',
      'user.events',
    };
    await tester.pumpWidget(MultiProvider(
      providers: [
        Provider<MusicSource>.value(value: source),
        ChangeNotifierProvider<AuthController>.value(value: auth),
      ],
      child: const MaterialApp(home: AccountPage(key: ValueKey('all-caps'))),
    ));
    await tester.pumpAndSettle();
    expect(find.text('关注'), findsOneWidget);
    expect(find.text('粉丝'), findsOneWidget);
    expect(find.text('动态'), findsOneWidget);
    expect(find.byIcon(Icons.chevron_right_rounded), findsNWidgets(3));

    await tester.tap(find.text('粉丝'));
    await tester.pumpAndSettle();
    expect(find.byType(FollowersPage), findsOneWidget);
    expect(
        tester.widget<FollowersPage>(find.byType(FollowersPage)).expectedCount, 4);
    await tester.pageBack();
    await tester.pumpAndSettle();

    await tester.tap(find.text('动态'));
    await tester.pumpAndSettle();
    expect(find.byType(UserEventsPage), findsOneWidget);
    expect(
        tester.widget<UserEventsPage>(find.byType(UserEventsPage)).expectedCount,
        5);
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(source.followsCalls, 1);
    expect(source.followersCalls, 1);
    expect(source.eventsCalls, 1);

    source.capabilities = {};
    await tester.pumpWidget(MultiProvider(
      providers: [
        Provider<MusicSource>.value(value: source),
        ChangeNotifierProvider<AuthController>.value(value: auth),
      ],
      child: const MaterialApp(home: AccountPage(key: ValueKey('no-caps'))),
    ));
    await tester.pumpAndSettle();
    expect(find.text('关注'), findsNothing);
    expect(find.text('粉丝'), findsNothing);
    expect(find.text('动态'), findsNothing);
    expect(find.byIcon(Icons.chevron_right_rounded), findsNothing);
    expect(source.followsCalls, 1);
    expect(source.followersCalls, 1);
    expect(source.eventsCalls, 1);
  });

  testWidgets('账号页只支持部分能力时仅显示对应统计块且不请求其他接口',
      (tester) async {
    final source = _SocialSource(capabilities: {'user.followers'});
    await _pumpAccount(tester, source);
    expect(find.text('关注'), findsNothing);
    expect(find.text('粉丝'), findsOneWidget);
    expect(find.text('动态'), findsNothing);
    expect(find.byIcon(Icons.chevron_right_rounded), findsOneWidget);
    expect(source.followsCalls, 0);
    expect(source.followersCalls, 0);
    expect(source.eventsCalls, 0);

    await tester.tap(find.text('粉丝'));
    await tester.pumpAndSettle();
    expect(find.byType(FollowersPage), findsOneWidget);
    expect(source.followersCalls, 1);
    expect(source.followsCalls, 0);
    expect(source.eventsCalls, 0);
  });

  testWidgets('账号页 Cookie 卡片：保存前后窄屏/宽屏按钮全部等宽且无溢出',
      (tester) async {
    final source = _SocialSource(
      capabilities: {},
      exportError: const SourceException('当前未登录，无法导出 Cookie'),
    );
    await _pumpAccount(tester, source, size: const Size(320, 900));
    Future<void> expectWidths(List<String> keys) async {
      final widths = <double>[];
      for (final k in keys) {
        final finder = find.byKey(ValueKey(k));
        expect(finder, findsOneWidget, reason: k);
        widths.add(tester.getSize(finder).width);
      }
      for (final w in widths) {
        expect(w, closeTo(widths.first, 0.01));
      }
      expect(widths.first, greaterThan(200));
      expect(tester.takeException(), isNull);
    }

    await expectWidths(['save-current-cookie', 'export-cookie']);
    expect(find.byKey(const ValueKey('copy-saved-cookie')), findsNothing);
    expect(find.byKey(const ValueKey('clear-saved-cookie')), findsNothing);

    // 宽屏 + 保存 Cookie 后按钮数量变为 4 个。
    tester.view.physicalSize = const Size(900, 1200);
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
    await SavedCookieStore.save(SavedCookie(
      sourceId: 'netease',
      accountId: '7',
      nickname: '账号昵称',
      cookie: 'MUSIC_U=abcdef1234567890',
      savedAt: DateTime(2026, 12, 24, 10),
    ));
    await _pumpAccount(tester, source, size: const Size(900, 1200));
    await expectWidths([
      'save-current-cookie',
      'export-cookie',
      'copy-saved-cookie',
      'clear-saved-cookie',
    ]);
  });

  testWidgets('320 窄屏：四个 Cookie 按钮与退出登录等宽同高、图标左对齐且文字不裁切',
      (tester) async {
    final source = _SocialSource(capabilities: {});
    await SavedCookieStore.save(SavedCookie(
      sourceId: 'netease',
      accountId: '7',
      nickname: '账号昵称',
      cookie: 'MUSIC_U=abcdef1234567890',
      savedAt: DateTime(2026, 12, 24, 10),
    ));
    final auth =
        await _pumpAccount(tester, source, size: const Size(320, 1400));

    final keys = [
      'save-current-cookie',
      'export-cookie',
      'copy-saved-cookie',
      'clear-saved-cookie',
      'logout-account',
    ];
    final rects = <String, Rect>{
      for (final k in keys) k: tester.getRect(find.byKey(ValueKey(k))),
    };
    final first = rects['save-current-cookie']!;
    for (final k in keys) {
      final rect = rects[k]!;
      expect(rect.left, closeTo(first.left, 0.01), reason: '$k left');
      expect(rect.right, closeTo(first.right, 0.01), reason: '$k right');
      expect(rect.height, closeTo(52, 0.01), reason: '$k height');
    }

    final icons = [
      Icons.save_alt_rounded,
      Icons.ios_share_rounded,
      Icons.copy_rounded,
      Icons.delete_outline_rounded,
      Icons.logout_rounded,
    ];
    final firstIcon = tester.getTopLeft(find.byIcon(icons.first));
    for (final icon in icons) {
      final finder = find.byIcon(icon);
      expect(finder, findsOneWidget, reason: '$icon');
      expect(tester.getTopLeft(finder).dx, closeTo(firstIcon.dx, 0.01),
          reason: '$icon left');
      expect(tester.getSize(finder), const Size(20, 20), reason: '$icon size');
    }

    for (final label in [
      '保存当前账号 Cookie',
      '导出 Cookie',
      '复制完整 Cookie',
      '清除已保存 Cookie',
      '退出登录',
    ]) {
      final paragraph =
          tester.renderObject<RenderParagraph>(find.text(label));
      expect(paragraph.didExceedMaxLines, isFalse, reason: label);
    }
    expect(tester.takeException(), isNull);

    auth.loading = true;
    auth.notifyListeners();
    await tester.pump();
    final logout = tester.widget<OutlinedButton>(
        find.byKey(const ValueKey('logout-account')));
    expect(logout.onPressed, isNull);
  });
}