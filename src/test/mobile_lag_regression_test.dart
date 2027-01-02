import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:music/src/framework/platform/noop_shell.dart';
import 'package:music/src/framework/platform/platform_shell.dart';
import 'package:music/src/framework/source/music_source.dart';
import 'package:music/src/state/player_controller.dart';
import 'package:music/src/state/sleep_timer_controller.dart';

class _FakeSource implements MusicSource {
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

Map<String, dynamic> _snap({
  String mode = 'off',
  int remainingMs = 0,
  int countdownTotalMs = 0,
  bool fadeActive = false,
  double fadeGain = 1.0,
}) {
  return {
    'ok': true,
    'mode': mode,
    'panelMode': 'manual',
    'showTimeCard': true,
    'showSmartGuide': false,
    'showFinishOption': true,
    'panelHintText': '',
    'countdownTotalMs': countdownTotalMs,
    'remainingMs': remainingMs,
    'finishCurrentTrack': false,
    'pendingFinishCurrentTrack': false,
    'autoSleepEnabled': false,
    'micMonitorActive': false,
    'useSleepSound': false,
    'idleThresholdMs': 1200000,
    'idleTriggered': false,
    'smartRemainingMs': 0,
    'smartCalmSeconds': 0,
    'noiseBaseline': 0.0,
    'smartStatusText': '',
    'statusCapsuleText': '',
    'lastAction': null,
    'fadeActive': fadeActive,
    'fadeGain': fadeGain,
    'active': mode == 'countdown' || fadeActive,
    'effects': <Map<String, dynamic>>[],
  };
}

class _CountingBridge implements SleepTimerBridge {
  Map<String, dynamic> current = _snap();
  int snapshotCalls = 0;

  @override
  Map<String, dynamic> command(Map<String, dynamic> command) => current;

  @override
  Map<String, dynamic> snapshot() {
    snapshotCalls++;
    return current;
  }
}

String _readRepoFile(String relative) {
  // flutter test 的工作目录是工程根 `src`，README 与 lib 分处工程内不同目录。
  final file = File(relative);
  if (file.existsSync()) return file.readAsStringSync();
  return File('../$relative').readAsStringSync();
}

void main() {
  setUp(() {
    PlatformShell.debugOverride(NoopShell());
  });

  testWidgets('睡眠定时：空闲不轮询，活跃倒计时最多 1 秒一次，淡出 50ms 且结束后停止', (tester) async {
    final bridge = _CountingBridge();
    final player = PlayerController(_FakeSource());
    final timer = SleepTimerController(player, bridge: bridge);
    addTearDown(() {
      timer.dispose();
      player.dispose();
    });

    // 空闲且没有淡出：不能留下任何 200ms 常驻轮询。
    await tester.pump(const Duration(seconds: 3));
    expect(bridge.snapshotCalls, 0);

    // 活跃倒计时：测试注入桥按 1 秒低频读取快照，不再是 200ms。
    bridge.current = _snap(
      mode: 'countdown',
      countdownTotalMs: 60000,
      remainingMs: 60000,
    );
    timer.startCountdown(const Duration(minutes: 1));
    bridge.snapshotCalls = 0;
    await tester.pump(const Duration(milliseconds: 3200));
    expect(bridge.snapshotCalls, greaterThanOrEqualTo(2));
    expect(bridge.snapshotCalls, lessThanOrEqualTo(4));

    // 淡出阶段：后台按 50ms 读取，不做 16ms 每帧 FFI 序列化。
    bridge.current = _snap(
      mode: 'countdown',
      countdownTotalMs: 5000,
      remainingMs: 4000,
      fadeActive: true,
      fadeGain: 0.6,
    );
    timer.debugPollSnapshot();
    bridge.snapshotCalls = 0;
    await tester.pump(const Duration(milliseconds: 195));
    expect(bridge.snapshotCalls, greaterThanOrEqualTo(3));
    expect(bridge.snapshotCalls, lessThanOrEqualTo(5));

    // 定时结束回到空闲：观察器必须停止，不能在后台继续空转。
    bridge.current = _snap();
    timer.debugPollSnapshot();
    bridge.snapshotCalls = 0;
    await tester.pump(const Duration(seconds: 2));
    expect(bridge.snapshotCalls, 0);
  });

  test('主线程高频轮询回归约束：rust_http 无 UI 定时器，改为后台事件等待', () {
    final source = _readRepoFile('lib/src/services/rust_http.dart');
    expect(source.contains('Timer.periodic'), isFalse);
    expect(source.contains('Duration(milliseconds: 8)'), isFalse);
    expect(source.contains('httpWaitEvents(60000)'), isTrue);
    expect(source.contains('ReceivePort'), isTrue);
    // 图片与普通 HTTP 请求改为常驻后台 worker 池，不再每个请求 Isolate.run 新建 isolate。
    expect(source.contains('Isolate.run'), isFalse);
    expect(source.contains('_PersistentWorkerPool'), isTrue);
    expect(source.contains('kRustHttpRequestWorkers'), isTrue);
  });

  test('主线程高频轮询回归约束：Android 入口使用原生事件，播放器音量刷新为 50ms', () {
    final mainSource = _readRepoFile('lib/main.dart');
    expect(mainSource.contains('mediaActions.listen(handleMediaAction)'), isTrue);
    expect(mainSource.contains('openPathsReady'), isTrue);
    final androidBranch = mainSource.substring(
      mainSource.indexOf('if (io.Platform.isAndroid)'),
      mainSource.indexOf('if (io.Platform.isAndroid)') + 900,
    );
    expect(androidBranch.contains('Timer.periodic'), isFalse);

    final playerSource = _readRepoFile('lib/src/state/player_controller.dart');
    expect(playerSource.contains('Duration(milliseconds: 16)'), isFalse);
    expect(playerSource.contains('_kVolumeRampPeriod = Duration(milliseconds: 50)'),
        isTrue);
  });

  test('主线程高频轮询回归约束：睡眠定时生产桥走后台 isolate', () {
    final source = _readRepoFile('lib/src/state/sleep_timer_controller.dart');
    expect(source.contains('Duration(milliseconds: 16)'), isFalse);
    expect(source.contains('Duration(milliseconds: 200)'), isFalse);
    expect(source.contains('Isolate.spawn(_sleepTimerWatchMain'), isTrue);
    expect(source.contains('if (fadeActive) return 50;'), isTrue);
  });
}
