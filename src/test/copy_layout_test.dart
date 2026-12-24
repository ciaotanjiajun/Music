import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:music/src/framework/source/music_source.dart';
import 'package:music/src/framework/source/source_exception.dart';
import 'package:music/src/state/auth_controller.dart';
import 'package:music/src/ui/copy_layout.dart';
import 'package:music/src/ui/login_page.dart';

class _CopyCookieSource implements MusicSource, CookieAuthSource {
  @override
  String get id => 'netease';
  @override
  String get displayName => '网易云音乐';
  @override
  Set<String> get capabilities => const {'auth', 'auth.cookie'};
  @override
  bool get hasSession => false;
  @override
  bool supports(String capability) => capabilities.contains(capability);

  @override
  Future<SourceAccount> account() async => SourceAccount.anonymous;

  @override
  Future<CookieHelp?> cookieHelp() async => const CookieHelp(
        mode: 'single',
        fields: ['MUSIC_U'],
        summary: '填写 MUSIC_U 值即可 | 也可以粘贴整串 Cookie',
        steps:
            '登录 music.163.com → F12 → 应用 / Application → Cookies → 复制 / Copy MUSIC_U 的值',
        placeholder: 'MUSIC_U 值 | 整串 Cookie',
      );

  @override
  Future<String> exportCookie() async =>
      throw const SourceException('当前未登录，无法导出 Cookie');

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

void main() {
  group('说明文案排版工具', () {
    test('summary 按竖线精确拆两行，去掉竖线和末尾空白', () {
      final text = cookieSummaryText('  填写 MUSIC_U 值即可 | 也可以粘贴整串 Cookie  ');
      expect(text, '填写 MUSIC_U 值即可\n也可以粘贴整串 Cookie');
      expect(text.endsWith('\n'), isFalse);
      expect(text.endsWith(' '), isFalse);
      expect(text.contains('|'), isFalse);
      expect(text.split('\n').length, 2);
      expect(text.split('\n').every((e) => e.trim() == e && e.isNotEmpty),
          isTrue);
    });

    test('steps 先按换行再按箭头拆，逐项 trim 并去掉空项', () {
      final lines = cookieStepLines(
          '\n登录 music.163.com → F12 →\n应用 / Application → Cookies → 复制 / Copy 的值 → \n');
      expect(lines, [
        '登录 music.163.com',
        'F12',
        '应用 / Application',
        'Cookies',
        '复制 / Copy 的值',
      ]);
      expect(lines.any((e) => e.contains('→')), isFalse);
      expect(lines.every((e) => e.trim() == e && e.isNotEmpty), isTrue);
    });

    test('网易云/酷狗/哔哩哔哩/YouTube 的箭头说明逐项分行且链接标签完整', () {
      final samples = <String>[
        '登录 music.163.com → F12 → 应用 / Application → Cookies → 复制 / Copy MUSIC_U 的值',
        '打开 kugou.com → F12 → 网络 / Network → 应用 / Application → Cookies → 复制 / Copy KuGoo 的值',
        '登录 bilibili.com → F12 → 应用 / Application → Cookies → 复制 / Copy SESSDATA 的值',
        '登录 https://music.youtube.com → F12 → 应用 / Application → Cookies → 复制 / Copy 的值',
      ];
      for (final raw in samples) {
        final lines = cookieStepLines(raw);
        expect(lines.length, greaterThanOrEqualTo(5), reason: raw);
        expect(lines.any((e) => e.contains('→')), isFalse, reason: raw);
        expect(lines, contains('应用 / Application'), reason: raw);
        expect(lines.any((e) => e.startsWith('应用 /') && e != '应用 / Application'),
            isFalse,
            reason: raw);
      }
      final yt = cookieStepLines(samples.last);
      expect(yt.first, '登录 https://music.youtube.com');
      expect(yt.first.contains('music.youtube.com'), isTrue);
    });

    test('QQ 音乐数组 steps 解析后保持一项一行，不合并成整段', () {
      final help = CookieHelp.tryParse({
        'mode': 'multi',
        'fields': ['uin', 'qm_keyst'],
        'summary': '需要 uin 与 qm_keyst | 也可以粘贴整串 Cookie',
        'steps': [
          '打开 QQ 音乐网页版 https://y.qq.com',
          '登录后按 F12 打开开发者工具',
          '在 应用 / Application → Cookies 复制 / Copy 对应字段',
        ],
        'placeholder': 'uin=...; qm_keyst=...',
      });
      expect(help, isNotNull);
      final lines = cookieStepLines(help!.steps);
      expect(lines.first, '打开 QQ 音乐网页版 https://y.qq.com');
      expect(lines.any((e) => e == '登录后按 F12 打开开发者工具'), isTrue);
      // 数组里的箭头项继续拆开，不再整段自动折行。
      expect(lines.any((e) => e.contains('应用 / Application')), isTrue);
      expect(lines, contains('Cookies 复制 / Copy 对应字段'));
      expect(lines.any((e) => e.contains('→')), isFalse);
    });
  });

  testWidgets('登录页 Cookie 帮助卡片：summary 精确两行，获取方法独立成行',
      (tester) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final api = _CopyCookieSource();
    final auth = AuthController(api);
    await tester.pumpWidget(MultiProvider(
      providers: [
        Provider<MusicSource>.value(value: api),
        ChangeNotifierProvider<AuthController>.value(value: auth),
      ],
      child: const MaterialApp(home: LoginPage()),
    ));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('login-tab-cookie')));
    await tester.pumpAndSettle();

    final summary = tester.widget<Text>(
        find.byKey(const ValueKey('cookie-help-summary')));
    expect(summary.data, '填写 MUSIC_U 值即可\n也可以粘贴整串 Cookie');
    expect(summary.maxLines, 2);
    expect(summary.overflow, TextOverflow.ellipsis);
    expect(summary.data!.split('\n').length, 2);
    expect(summary.data!.endsWith('\n'), isFalse);

    expect(find.text('获取方法：'), findsOneWidget);
    expect(find.textContaining('获取方法：登录'), findsNothing);
    const expectedSteps = [
      '登录 music.163.com',
      'F12',
      '应用 / Application',
      'Cookies',
      '复制 / Copy MUSIC_U 的值',
    ];
    for (var i = 0; i < expectedSteps.length; i++) {
      final step = tester
          .widget<Text>(find.byKey(ValueKey('cookie-help-step-$i')));
      expect(step.data, expectedSteps[i]);
      expect(step.data!.contains('\n'), isFalse);
      expect(step.style?.fontSize, 12.5);
      expect(step.style?.height, 1.45);
      expect(step.style?.color, isNotNull);
      expect(find.byKey(ValueKey('cookie-help-step-bullet-$i')), findsOneWidget);
    }
    expect(find.byKey(const ValueKey('cookie-help-step-5')), findsNothing);
    await tester.pumpWidget(const SizedBox());
    auth.dispose();
  });
}