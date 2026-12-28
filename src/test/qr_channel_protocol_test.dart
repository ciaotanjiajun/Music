import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:qr_flutter/qr_flutter.dart';

import 'package:music/src/framework/plugin/plugin_process.dart';
import 'package:music/src/framework/source/music_source.dart';
import 'package:music/src/framework/source/plugin_music_source.dart';
import 'package:music/src/state/auth_controller.dart';
import 'package:music/src/ui/login_page.dart';

class _FakePluginProcess implements PluginProcessHandle {
  _FakePluginProcess(this.onCall);

  final Future<Object?> Function(String method, Map<String, Object?>? params)
      onCall;

  @override
  Future<Object?> call(
    String method, [
    Map<String, Object?>? params,
    Duration timeout = const Duration(seconds: 30),
  ]) =>
      onCall(method, params);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _QrChannelFakeSource implements MusicSource {
  _QrChannelFakeSource({
    this.id = 'demo',
    this.displayName = '演示音乐',
  });

  @override
  final String id;

  @override
  final String displayName;

  @override
  String get version => '1.0.0';

  @override
  bool get hasSession => false;

  @override
  bool supports(String capability) => true;

  final List<String?> createQrChannels = [];
  final List<String> qrCheckKeys = [];
  int accountCalls = 0;

  Future<QrSession> Function(String? channel, int callIndex)? onCreateQr;
  Future<QrPollResult> Function(String key)? onQrCheck;

  @override
  Future<QrSession> createQr({String? channel}) async {
    createQrChannels.add(channel);
    final callIndex = createQrChannels.length;
    if (onCreateQr != null) return onCreateQr!(channel, callIndex);
    return QrSession(
      key: 'key-$callIndex',
      url: 'https://example.com/qr-$callIndex',
    );
  }

  @override
  Future<QrPollResult> qrCheck(String key) async {
    qrCheckKeys.add(key);
    if (onQrCheck != null) return onQrCheck!(key);
    return const QrPollResult(QrStatus.waiting);
  }

  @override
  Future<SourceAccount> account() async {
    accountCalls++;
    return SourceAccount.anonymous;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

const _wechatChannel = QrChannel(id: 'wechat', label: '微信扫码');
const _qqChannel = QrChannel(id: 'qq', label: 'QQ 扫码');
const _channels = [_wechatChannel, _qqChannel];

Future<_QrChannelFakeSource> _pumpQrTab(
  WidgetTester tester,
  _QrChannelFakeSource api,
) async {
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

String? _qrData(WidgetTester tester) {
  final finder = find.byType(QrImageView);
  if (finder.evaluate().isEmpty) return null;
  final key = tester.widget<QrImageView>(finder.first).key;
  if (key is ValueKey<String> && key.value.startsWith('qr-image-')) {
    return key.value.substring('qr-image-'.length);
  }
  return null;
}

void main() {
  group('PluginMusicSource auth.qr.create 协议', () {
    test('不传 channel 时保持旧调用，解析 hint/channel/channels', () async {
      final calls = <(String, Map<String, Object?>?)>[];
      final process = _FakePluginProcess((method, params) async {
        calls.add((method, params == null ? null : Map.of(params)));
        return {
          'key': 'key-1',
          'url': 'https://example.com/qr-1',
          'hint': ' 请使用微信扫码登录 ',
          'channel': ' wechat ',
          'channels': [
            {'id': 'wechat', 'label': '微信扫码'},
            {'id': 'qq', 'label': 'QQ 扫码'},
          ],
        };
      });
      final source = PluginMusicSource(
        manifestId: 'demo',
        displayName: '演示音乐',
        version: '1.0.0',
        capabilities: const {'auth.qr'},
        process: process,
      );

      final session = await source.createQr();
      expect(calls.single.$1, 'auth.qr.create');
      expect(calls.single.$2, isNull);
      expect(session.key, 'key-1');
      expect(session.url, 'https://example.com/qr-1');
      expect(session.hint, '请使用微信扫码登录');
      expect(session.channel, 'wechat');
      expect(session.channels.map((c) => c.id), ['wechat', 'qq']);
      expect(session.channels.map((c) => c.label), ['微信扫码', 'QQ 扫码']);

      await source.createQr(channel: 'qq');
      expect(calls.last.$2, {'channel': 'qq'});
    });

    test('旧插件只返回 key/url 时可选字段为空', () async {
      final process = _FakePluginProcess((method, params) async => {
            'key': 'legacy-key',
            'url': 'https://example.com/legacy-qr',
          });
      final source = PluginMusicSource(
        manifestId: 'legacy',
        displayName: '旧插件',
        version: '1.0.0',
        capabilities: const {'auth.qr'},
        process: process,
      );

      final session = await source.createQr();
      expect(session.key, 'legacy-key');
      expect(session.url, 'https://example.com/legacy-qr');
      expect(session.hint, isNull);
      expect(session.channel, isNull);
      expect(session.channels, isEmpty);
    });
  });

  group('扫码登录页多通道', () {
    testWidgets('旧插件只返回 key/url 时保留兜底文案且不显示通道切换', (tester) async {
      final api = _QrChannelFakeSource(id: 'netease', displayName: '网易云音乐')
        ..onCreateQr = (channel, callIndex) async {
          return const QrSession(
            key: 'legacy-key',
            url: 'https://example.com/legacy-qr',
          );
        };
      await _pumpQrTab(tester, api);

      expect(find.text('请使用网易云音乐 App 扫码登录'), findsOneWidget);
      expect(find.text('正在获取二维码…'), findsNothing);
      expect(_qrData(tester), 'https://example.com/legacy-qr');
      expect(find.byKey(const ValueKey('qr-channel-switch')), findsNothing);
      expect(api.createQrChannels, [null]);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('优先显示插件 hint 而不使用宿主兜底文案', (tester) async {
      final api = _QrChannelFakeSource(displayName: 'QQ 音乐')
        ..onCreateQr = (channel, callIndex) async {
          return const QrSession(
            key: 'wechat-key',
            url: 'https://example.com/wechat-qr',
            hint: '请使用微信扫码登录',
            channel: 'wechat',
            channels: _channels,
          );
        };
      await _pumpQrTab(tester, api);

      expect(find.text('请使用微信扫码登录'), findsOneWidget);
      expect(find.text('请使用QQ 音乐 App 扫码登录'), findsNothing);
      expect(find.byKey(const ValueKey('qr-channel-switch')), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('插件未返回 hint 时回退为现有兜底文案', (tester) async {
      final api = _QrChannelFakeSource(displayName: '演示音乐')
        ..onCreateQr = (channel, callIndex) async {
          return const QrSession(
            key: 'wechat-key',
            url: 'https://example.com/wechat-qr',
            channel: 'wechat',
            channels: _channels,
          );
        };
      await _pumpQrTab(tester, api);

      expect(find.text('请使用演示音乐 App 扫码登录'), findsOneWidget);
      expect(find.byKey(const ValueKey('qr-channel-switch')), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('切换通道重新创建二维码并传入 channel，刷新沿用当前通道', (tester) async {
      final api = _QrChannelFakeSource(displayName: 'QQ 音乐')
        ..onCreateQr = (channel, callIndex) async {
          if (channel == 'qq') {
            return const QrSession(
              key: 'qq-key',
              url: 'https://example.com/qq-qr',
              hint: '请使用 QQ 扫码登录',
              channel: 'qq',
              channels: _channels,
            );
          }
          return const QrSession(
            key: 'wechat-key',
            url: 'https://example.com/wechat-qr',
            hint: '请使用微信扫码登录',
            channel: 'wechat',
            channels: _channels,
          );
        };
      await _pumpQrTab(tester, api);

      expect(_qrData(tester), 'https://example.com/wechat-qr');
      expect(find.text('请使用微信扫码登录'), findsOneWidget);
      await tester.tap(find.text('QQ 扫码'));
      await tester.pump();
      await tester.pump();

      expect(api.createQrChannels, [null, 'qq']);
      expect(_qrData(tester), 'https://example.com/qq-qr');
      expect(find.text('请使用 QQ 扫码登录'), findsOneWidget);
      expect(find.text('请使用微信扫码登录'), findsNothing);
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('qr-channel-switch')),
          matching: find.byType(TabBar),
        ),
        findsOneWidget,
      );
      expect(
        find.byWidgetPredicate((w) => w is SegmentedButton),
        findsNothing,
      );

      await tester.tap(find.text('刷新二维码'));
      await tester.pump();
      await tester.pump();

      expect(api.createQrChannels, [null, 'qq', 'qq']);
      expect(_qrData(tester), 'https://example.com/qq-qr');
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('切换通道后旧轮询结果不回写当前页面', (tester) async {
      final oldPoll = Completer<QrPollResult>();
      final api = _QrChannelFakeSource(displayName: 'QQ 音乐')
        ..onCreateQr = (channel, callIndex) async {
          if (channel == 'qq') {
            return const QrSession(
              key: 'qq-key',
              url: 'https://example.com/qq-qr',
              hint: '请使用 QQ 扫码登录',
              channel: 'qq',
              channels: _channels,
            );
          }
          return const QrSession(
            key: 'wechat-key',
            url: 'https://example.com/wechat-qr',
            hint: '请使用微信扫码登录',
            channel: 'wechat',
            channels: _channels,
          );
        }
        ..onQrCheck = (key) {
          if (key == 'wechat-key') return oldPoll.future;
          return Future.value(const QrPollResult(QrStatus.waiting));
        };
      await _pumpQrTab(tester, api);

      await tester.pump(const Duration(seconds: 3));
      expect(api.qrCheckKeys, ['wechat-key']);

      await tester.tap(find.byKey(const ValueKey('qr-channel-qq')));
      await tester.pumpAndSettle();
      expect(api.createQrChannels, [null, 'qq']);
      expect(_qrData(tester), 'https://example.com/qq-qr');

      oldPoll.complete(const QrPollResult(QrStatus.authorized));
      await tester.pump();
      await tester.pump();

      expect(find.text('登录成功，正在同步账号…'), findsNothing);
      expect(find.text('已扫描，请在手机上点击确认'), findsNothing);
      expect(api.accountCalls, 0);
      expect(find.text('请使用 QQ 扫码登录'), findsOneWidget);
      expect(_qrData(tester), 'https://example.com/qq-qr');
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('通道列表只有一项时不显示切换控件', (tester) async {
      final api = _QrChannelFakeSource(displayName: '演示音乐')
        ..onCreateQr = (channel, callIndex) async {
          return const QrSession(
            key: 'single-key',
            url: 'https://example.com/single-qr',
            channel: 'wechat',
            channels: [_wechatChannel],
          );
        };
      await _pumpQrTab(tester, api);

      expect(find.text('请使用演示音乐 App 扫码登录'), findsOneWidget);
      expect(find.byKey(const ValueKey('qr-channel-switch')), findsNothing);
      expect(find.text('微信扫码'), findsNothing);
      await tester.pumpWidget(const SizedBox());
    });
  });
}
