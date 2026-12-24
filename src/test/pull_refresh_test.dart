import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:music/src/framework/platform/noop_shell.dart';
import 'package:music/src/framework/platform/platform_shell.dart';
import 'package:music/src/framework/source/music_source.dart';
import 'package:music/src/models/models.dart';
import 'package:music/src/state/auth_controller.dart';
import 'package:music/src/state/player_controller.dart';
import 'package:music/src/ui/discovery_page.dart';
import 'package:music/src/ui/follows_page.dart';
import 'package:music/src/ui/pull_refresh.dart';

Playlist _playlist(int id, String name) => Playlist(
      id: id,
      name: name,
      coverUrl: '',
      trackCount: 1,
      creatorName: '测试',
      subscribed: false,
    );

class _RefreshSource implements MusicSource {
  _RefreshSource({this.capabilities = const {'recommend.daily', 'recommend.public'}});

  @override
  String get id => 'test-source';
  @override
  String get displayName => '测试音源';
  @override
  String get version => '1.0.0';
  @override
  final Set<String> capabilities;
  @override
  bool get hasSession => false;
  @override
  bool supports(String capability) => capabilities.contains(capability);

  int dailyCalls = 0;
  int hotCalls = 0;
  int followersCalls = 0;

  Future<List<Song>> Function()? dailyHandler;
  Future<List<Playlist>> Function()? hotHandler;
  Future<List<SourceUserInfo>> Function()? followersHandler;

  @override
  Future<List<Song>> dailySongs() {
    dailyCalls++;
    return dailyHandler?.call() ?? Future.value(const []);
  }

  @override
  Future<List<Playlist>> hotPlaylists({int limit = 30, int offset = 0}) {
    hotCalls++;
    return hotHandler?.call() ?? Future.value(const []);
  }

  @override
  Future<List<Playlist>> recommendPlaylists({int limit = 30, int offset = 0}) {
    hotCalls++;
    return hotHandler?.call() ?? Future.value(const []);
  }

  @override
  Future<List<SourceUserInfo>> userFollowers(int uid,
      {int limit = 30, int offset = 0}) {
    followersCalls++;
    return followersHandler?.call() ?? Future.value(const []);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _DiscoveryHarness {
  _DiscoveryHarness(this.source) {
    auth = AuthController(source);
    player = PlayerController(source);
  }

  final _RefreshSource source;
  late final AuthController auth;
  late final PlayerController player;

  Widget build() => MultiProvider(
        providers: [
          Provider<MusicSource>.value(value: source),
          ChangeNotifierProvider<AuthController>.value(value: auth),
          ChangeNotifierProvider<PlayerController>.value(value: player),
        ],
        child: const MaterialApp(home: Scaffold(body: DiscoveryPage())),
      );

  void dispose() {
    auth.dispose();
    player.dispose();
  }
}

Future<void> _pullToRefresh(WidgetTester tester, Finder scrollable) async {
  await tester.fling(scrollable, const Offset(0, 360), 1100);
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 250));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() {
    PlatformShell.debugOverride(NoopShell());
  });
  tearDown(() {
    PlatformShell.debugOverride(null);
  });

  testWidgets('短内容也能下拉刷新，加载中不提前结束，完成后替换数据', (tester) async {
    final source = _RefreshSource();
    source.dailyHandler = () async => const [];
    source.hotHandler = () async => [_playlist(1, '旧歌单')];
    final harness = _DiscoveryHarness(source);
    addTearDown(harness.dispose);

    await tester.pumpWidget(harness.build());
    await tester.pumpAndSettle();
    expect(find.text('旧歌单'), findsOneWidget);
    expect(source.hotCalls, 1);

    final pending = Completer<List<Playlist>>();
    source.hotHandler = () => pending.future;
    await _pullToRefresh(tester, find.byType(ListView).first);
    expect(source.hotCalls, 2);

    // 请求还没完成时刷新指示器应仍在转，旧数据保留。
    expect(
      find.byType(RefreshProgressIndicator),
      findsOneWidget,
    );
    expect(find.text('旧歌单'), findsOneWidget);

    pending.complete([_playlist(2, '新歌单')]);
    await tester.pumpAndSettle();
    expect(find.text('新歌单'), findsOneWidget);
    expect(find.byType(RefreshProgressIndicator), findsNothing);
  });

  testWidgets('空态可下拉刷新，并从空态更新到真实列表', (tester) async {
    final source = _RefreshSource(capabilities: const {'user.followers'});
    var calls = 0;
    source.followersHandler = () async {
      calls++;
      return const <SourceUserInfo>[];
    };
    await tester.pumpWidget(
      MaterialApp(
        home: Provider<MusicSource>.value(
          value: source,
          child: const FollowersPage(uid: 42),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('还没有粉丝'), findsOneWidget);
    expect(calls, 1);

    final pending = Completer<List<SourceUserInfo>>();
    source.followersHandler = () {
      calls++;
      return pending.future;
    };
    await _pullToRefresh(tester, find.byType(SingleChildScrollView).first);
    expect(calls, 2);

    pending.complete(const [
      SourceUserInfo(
        userId: 7,
        nickname: '新粉丝',
        avatarUrl: '',
        signature: '',
      ),
    ]);
    await tester.pumpAndSettle();
    expect(find.text('新粉丝'), findsOneWidget);
    expect(find.text('还没有粉丝'), findsNothing);
  });

  testWidgets('连续下拉不会并发重复请求，刷新失败保留旧数据并提示', (tester) async {
    final source = _RefreshSource();
    source.dailyHandler = () async => const [];
    source.hotHandler = () async => [_playlist(1, '保留的歌单')];
    final harness = _DiscoveryHarness(source);
    addTearDown(harness.dispose);

    await tester.pumpWidget(harness.build());
    await tester.pumpAndSettle();
    expect(source.hotCalls, 1);

    final pending = Completer<List<Playlist>>();
    source.hotHandler = () => pending.future;
    await _pullToRefresh(tester, find.byType(ListView).first);
    expect(source.hotCalls, 2);

    // 第一个刷新还没结束时再次下拉，不应再发请求。
    await _pullToRefresh(tester, find.byType(ListView).first);
    expect(source.hotCalls, 2);

    pending.completeError(StateError('网络断开'));
    await tester.pumpAndSettle();
    expect(find.text('保留的歌单'), findsOneWidget);
    expect(find.textContaining('刷新失败'), findsOneWidget);
  });

  testWidgets('RefreshGate 同一时间只执行一个任务且复用同一 Future', (tester) async {
    final gate = RefreshGate();
    var runs = 0;
    final pending = Completer<void>();
    final first = gate.run(() {
      runs++;
      return pending.future;
    });
    final second = gate.run(() async {
      runs++;
    });
    expect(runs, 1);
    expect(gate.isRefreshing, isTrue);
    var done = false;
    second.then((_) => done = true);
    await tester.pump();
    expect(done, isFalse);

    pending.complete();
    await first;
    await tester.pump();
    expect(done, isTrue);
    expect(gate.isRefreshing, isFalse);
  });
}