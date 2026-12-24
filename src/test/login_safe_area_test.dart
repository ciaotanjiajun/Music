import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:music/src/framework/ipc/json_rpc.dart';
import 'package:music/src/framework/source/music_source.dart';
import 'package:music/src/state/auth_controller.dart';
import 'package:music/src/ui/brand_mark.dart';
import 'package:music/src/ui/login_page.dart';

class _LoginFakeSource implements MusicSource {
  @override
  String get id => 'netease';

  @override
  String get displayName => '网易云音乐';

  @override
  String get version => '1.0.0';

  @override
  bool get hasSession => false;

  @override
  bool supports(String capability) => true;

  @override
  Future<QrSession> createQr() async =>
      const QrSession(key: 'qr-key', url: 'https://example.com/qr');

  @override
  Future<QrPollResult> qrCheck(String key) async =>
      const QrPollResult(QrStatus.waiting);

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

void main() {
  testWidgets('登录页尊重顶部 44dp 安全区，BrandMark 不进入挖孔区，底部按钮不被手势条遮挡',
      (tester) async {
    const size = Size(360, 800);
    const topInset = 44.0;
    const bottomInset = 24.0;
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final api = _LoginFakeSource();
    final auth = AuthController(api);
    addTearDown(auth.dispose);
    final media = MediaQueryData(
      size: size,
      padding: const EdgeInsets.only(top: topInset, bottom: bottomInset),
      viewPadding: const EdgeInsets.only(top: topInset, bottom: bottomInset),
    );
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          Provider<MusicSource>.value(value: api),
          ChangeNotifierProvider<AuthController>.value(value: auth),
        ],
        child: MaterialApp(
          builder: (context, child) => MediaQuery(
            data: media,
            child: child ?? const SizedBox.shrink(),
          ),
          home: const LoginPage(),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    final brandTop = tester.getTopLeft(find.byType(BrandMark)).dy;
    expect(brandTop, greaterThanOrEqualTo(topInset),
        reason: 'BrandMark 顶部不得低于状态栏 / 挖孔安全区下沿');

    // 扫码、验证码、密码、Cookie 四种方式共用外层安全区，切换后 Logo 仍在安全区内；
    // 滚到底部时游客入口必须完整落在手势条安全区之上。
    for (final method in const ['qr', 'sms', 'password', 'cookie']) {
      await tester.drag(
          find.byType(SingleChildScrollView), const Offset(0, 1600));
      await tester.pump();
      if (method != 'qr') {
        await tester.tap(find.byKey(ValueKey('login-tab-$method')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
      }
      final top = tester.getTopLeft(find.byType(BrandMark)).dy;
      expect(top, greaterThanOrEqualTo(topInset),
          reason: '$method 登录方式下 BrandMark 仍应位于安全区内');
      await tester.drag(
          find.byType(SingleChildScrollView), const Offset(0, -1600));
      await tester.pump();
      final button = tester.getRect(find.text('先逛逛，稍后登录'));
      expect(button.bottom, lessThanOrEqualTo(800 - bottomInset),
          reason: '$method 登录方式下游客入口不得被底部手势条遮挡');
    }
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });
}