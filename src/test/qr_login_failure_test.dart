import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:music/src/framework/ipc/json_rpc.dart';
import 'package:music/src/framework/source/music_source.dart';
import 'package:music/src/framework/source/source_exception.dart';
import 'package:music/src/state/auth_controller.dart';
import 'package:music/src/ui/login_page.dart';

class _QrFakeSource implements MusicSource {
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

  int createQrCalls = 0;
  int qrCheckCalls = 0;
  Object? createError;
  Object? checkError;
  QrPollResult result = const QrPollResult(QrStatus.waiting);

  @override
  Future<QrSession> createQr() async {
    createQrCalls++;
    if (createError != null) throw createError!;
    return const QrSession(key: 'qr-key', url: 'https://example.com/qr');
  }

  @override
  Future<QrPollResult> qrCheck(String key) async {
    qrCheckCalls++;
    if (checkError != null) throw checkError!;
    return result;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

Future<_QrFakeSource> _pumpQrTab(WidgetTester tester, _QrFakeSource api) async {
  tester.view.physicalSize = const Size(390, 844);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final auth = AuthController(api);
  addTearDown(auth.dispose);
  await tester.pumpWidget(
    MultiProvider(
      providers: [
        Provider<MusicSource>.value(value: api),
        ChangeNotifierProvider<AuthController>.value(value: auth),
      ],
      child: const MaterialApp(home: Scaffold(body: QrLoginTab())),
    ),
  );
  await tester.pump();
  await tester.pump();
  return api;
}

void main() {
  testWidgets('扫码轮询返回 failed 时显示服务端原因、停止轮询并保留刷新按钮', (tester) async {
    const message = '当前客户端触发版本限制，请刷新后再试';
    final api = _QrFakeSource()
      ..result = const QrPollResult(QrStatus.failed, message: message);
    await _pumpQrTab(tester, api);
    expect(api.createQrCalls, 1);

    await tester.pump(const Duration(seconds: 3));
    await tester.pump();
    expect(api.qrCheckCalls, 1);
    expect(find.text(message), findsOneWidget);
    expect(find.text('网易风控拦截，请稍后再试或改用其他登录方式。'), findsOneWidget);
    expect(find.textContaining('网络异常'), findsNothing);
    expect(find.textContaining('升级'), findsNothing);
    expect(find.text('刷新二维码'), findsOneWidget);

    // 失败后定时轮询已经取消，不会继续请求。
    await tester.pump(const Duration(seconds: 9));
    expect(api.qrCheckCalls, 1);

    await tester.tap(find.text('刷新二维码'));
    await tester.pump();
    await tester.pump();
    expect(api.createQrCalls, 2);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('安全风险/风控/行为验证/8821/8822/版本限制均显示网易风控拦截而非网络异常',
      (tester) async {
    final cases = <String, String>{
      '安全风险': '登录请求存在安全风险，请稍后再试',
      '风控': '扫码登录触发风控',
      '行为验证': '需要完成行为验证',
      '8812': '扫码登录失败 8812',
      '8821': '扫码登录失败 8821',
      '8822': '扫码登录失败 8822',
      '版本限制': '当前版本限制扫码登录',
    };
    for (final entry in cases.entries) {
      final api = _QrFakeSource()
        ..result = QrPollResult(QrStatus.failed, message: entry.value);
      await _pumpQrTab(tester, api);
      await tester.pump(const Duration(seconds: 3));
      await tester.pump();
      expect(api.qrCheckCalls, 1, reason: entry.key);
      expect(find.text(entry.value), findsOneWidget, reason: entry.key);
      expect(find.text('网易风控拦截，请稍后再试或改用其他登录方式。'), findsOneWidget,
          reason: entry.key);
      expect(find.textContaining('网络异常'), findsNothing, reason: entry.key);
      expect(find.textContaining('升级'), findsNothing, reason: entry.key);
      await tester.pump(const Duration(seconds: 6));
      expect(api.qrCheckCalls, 1, reason: '${entry.key} 失败后不应继续轮询');
      expect(find.text('刷新二维码'), findsOneWidget, reason: entry.key);
      await tester.pumpWidget(const SizedBox());
    }
  });

  testWidgets('createQr 抛出 SourceException 时优先展示源错误，空原因回退默认提示',
      (tester) async {
    final api = _QrFakeSource()
      ..createError = const SourceException('该账号暂不支持扫码，请改用 Cookie 登录');
    await _pumpQrTab(tester, api);
    expect(find.text('该账号暂不支持扫码，请改用 Cookie 登录'), findsOneWidget);
    expect(find.text('获取二维码失败，请检查网络后重试'), findsNothing);
    expect(find.text('刷新二维码'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());

    final emptyApi = _QrFakeSource()
      ..createError = const SourceException('   ');
    await _pumpQrTab(tester, emptyApi);
    expect(find.text('获取二维码失败，请检查网络后重试'), findsOneWidget);
    expect(find.text('刷新二维码'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('qrCheck 抛出 SourceException 时展示具体原因，不误报网络异常', (tester) async {
    final api = _QrFakeSource()
      ..checkError = const SourceException('版本限制：当前客户端版本过低');
    await _pumpQrTab(tester, api);
    await tester.pump(const Duration(seconds: 3));
    await tester.pump();
    expect(find.text('版本限制：当前客户端版本过低'), findsOneWidget);
    expect(find.text('网易风控拦截，请稍后再试或改用其他登录方式。'), findsOneWidget);
    expect(find.textContaining('网络异常'), findsNothing);
    expect(find.textContaining('升级'), findsNothing);
    expect(find.text('刷新二维码'), findsOneWidget);
    await tester.pump(const Duration(seconds: 6));
    expect(api.qrCheckCalls, 1);
    await tester.pumpWidget(const SizedBox());

    final unsupportedApi = _QrFakeSource()
      ..checkError = const SourceException('当前音源不支持扫码登录',
          code: RpcErrorCode.notSupported);
    await _pumpQrTab(tester, unsupportedApi);
    await tester.pump(const Duration(seconds: 3));
    await tester.pump();
    expect(find.text('当前音源不支持扫码登录'), findsOneWidget);
    expect(find.textContaining('网络异常'), findsNothing);
    expect(find.text('刷新二维码'), findsOneWidget);
    await tester.pump(const Duration(seconds: 6));
    expect(unsupportedApi.qrCheckCalls, 1);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('短信登录页使用中性安全提示，不写死 8821 风控话术', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final api = _QrFakeSource();
    final auth = AuthController(api);
    addTearDown(auth.dispose);
    await tester.pumpWidget(MultiProvider(
      providers: [
        Provider<MusicSource>.value(value: api),
        ChangeNotifierProvider<AuthController>.value(value: auth),
      ],
      child: const MaterialApp(home: Scaffold(body: SmsLoginTab())),
    ));
    await tester.pump();
    expect(
        find.text('若提示安全风险，请稍后再试或改用扫码、Cookie 等方式登录'),
        findsOneWidget);
    expect(find.textContaining('8821'), findsNothing);
    expect(find.textContaining('用短信验证码登录最稳'), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });
}