import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:music/src/framework/platform/android_shell.dart';
import 'package:music/src/framework/platform/noop_shell.dart';
import 'package:music/src/framework/platform/platform_shell.dart';

class _SinglePathShell extends NoopShell {
  @override
  String? takeOpenPath() => 'D:\\Music\\sample.mp3';
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('music/platform');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  tearDown(() {
    messenger.setMockMethodCallHandler(channel, null);
  });

  test('桌面默认批量接口兼容 takeOpenPath 单路径', () async {
    final shell = _SinglePathShell();
    expect(await shell.takeOpenPaths(), <String>['D:\\Music\\sample.mp3']);
    expect(shell.takeOpenErrors(), isEmpty);
    expect(shell.hasSystemEqualizer, isFalse);
  });

  test('AndroidShell 拉取批量路径与错误并保持顺序', () async {
    final calls = <String>[];
    var takes = 0;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call.method);
      if (call.method == 'takeIncomingAudio') {
        takes++;
        if (takes == 1) {
          return <Object?, Object?>{
            'paths': <String>['/cache/incoming/a.mp3', '/cache/incoming/b.flac'],
            'errors': <String>['不是支持的音频格式'],
          };
        }
        return <Object?, Object?>{'paths': <String>[], 'errors': <String>[]};
      }
      return null;
    });
    final shell = AndroidShell();
    expect(await shell.takeOpenPaths(),
        <String>['/cache/incoming/a.mp3', '/cache/incoming/b.flac']);
    expect(shell.takeOpenErrors(), <String>['不是支持的音频格式']);
    expect(await shell.takeOpenPaths(), isEmpty);
    expect(shell.takeOpenErrors(), isEmpty);
    expect(calls.where((m) => m == 'takeIncomingAudio').length, 2);
  });

  test('AndroidShell 收到原生 incomingAudioReady 推送后自动拉取', () async {
    var round = 0;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'takeIncomingAudio') {
        round++;
        if (round == 1) {
          return <Object?, Object?>{
            'paths': <String>['/cache/incoming/pushed.m4a'],
            'errors': <String>[],
          };
        }
        return <Object?, Object?>{'paths': <String>[], 'errors': <String>[]};
      }
      return null;
    });
    final shell = AndroidShell();
    final codec = const StandardMethodCodec();
    final done = Completer<void>();
    messenger.handlePlatformMessage(
      'music/platform',
      codec.encodeMethodCall(const MethodCall('incomingAudioReady')),
      (ByteData? _) {
        if (!done.isCompleted) done.complete();
      },
    );
    await done.future;
    await Future<void>.delayed(Duration.zero);
    final paths = await shell.takeOpenPaths();
    expect(paths, <String>['/cache/incoming/pushed.m4a']);
  });

  test('AndroidShell 均衡器成功结果解析', () async {
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'setEqualizer') {
        final args = call.arguments as Map;
        expect(args['sessionId'], 42);
        expect(args['enabled'], true);
        expect((args['gains'] as List).length, 10);
        expect((args['frequencies'] as List).length, 10);
        return <Object?, Object?>{
          'ok': true,
          'sessionId': 42,
          'nativeBandCount': 5,
          'minMb': -1500,
          'maxMb': 1500,
          'bandLevels': <int>[0, 100, 200, 300, 400],
          'detail': 'applied',
        };
      }
      return null;
    });
    final shell = AndroidShell();
    final r = await shell.applySystemEqualizer(
      sessionId: 42,
      enabled: true,
      gains: List<int>.filled(10, 0),
      frequencies: const <int>[31, 62, 125, 250, 500, 1000, 2000, 4000, 8000, 16000],
    );
    expect(r.ok, isTrue);
    expect(r.sessionId, 42);
    expect(r.nativeBandCount, 5);
    expect(r.minMb, -1500);
    expect(r.maxMb, 1500);
    expect(r.bandLevels, <int>[0, 100, 200, 300, 400]);
  });

  test('AndroidShell 均衡器失败返回中文提示且不抛异常', () async {
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'setEqualizer') {
        return <Object?, Object?>{
          'ok': false,
          'error': '当前设备不支持系统均衡器',
          'sessionId': 7,
          'nativeBandCount': 0,
          'minMb': 0,
          'maxMb': 0,
          'bandLevels': <int>[],
          'detail': 'UnsupportedOperationException',
        };
      }
      return null;
    });
    final shell = AndroidShell();
    final r = await shell.applySystemEqualizer(
      sessionId: 7,
      enabled: true,
      gains: List<int>.filled(10, 0),
      frequencies: const <int>[31, 62, 125, 250, 500, 1000, 2000, 4000, 8000, 16000],
    );
    expect(r.ok, isFalse);
    expect(r.error, '当前设备不支持系统均衡器');
  });
}
