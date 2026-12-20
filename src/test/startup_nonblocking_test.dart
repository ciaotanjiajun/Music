import 'dart:async';

import 'package:flutter_test/flutter_test.dart';

import 'package:music/src/framework/source/music_source.dart';
import 'package:music/src/state/auth_controller.dart';

class _HangingAccountSource implements MusicSource {
  final Completer<SourceAccount> accountCompleter =
      Completer<SourceAccount>();

  @override
  String get id => 'hanging-account';

  @override
  String get displayName => '挂起账号源';

  @override
  String get version => '1.0.0';

  @override
  bool get hasSession => true;

  @override
  Future<SourceAccount> account() => accountCompleter.future;

  @override
  @override
  bool supports(String capability) => true;

  dynamic noSuchMethod(Invocation invocation) => null;
}

void main() {
  test('AuthController.init 不等网络：立刻 initialized，资料迟到后补齐', () async {
    final source = _HangingAccountSource();
    final auth = AuthController(source);
    var notified = 0;
    auth.addListener(() => notified++);

    // 启动闸门不能在 `api.account()` 挂起时卡住首屏。
    unawaited(auth.init());
    expect(auth.initialized, isTrue);
    expect(auth.phase, AuthPhase.offline);
    expect(notified, 1);

    source.accountCompleter.complete(const SourceAccount(
      loggedIn: true,
      userId: 42,
      nickname: '迟到昵称',
    ));
    await Future<void>.delayed(Duration.zero);

    expect(auth.isLoggedIn, isTrue);
    expect(auth.profile?.nickname, '迟到昵称');
    expect(auth.phase, AuthPhase.online);
    expect(notified, 2);
  });
}