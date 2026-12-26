import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:music/src/framework/platform/noop_shell.dart';
import 'package:music/src/framework/platform/platform_shell.dart';
import 'package:music/src/framework/source/music_source.dart';
import 'package:music/src/models/models.dart';
import 'package:music/src/state/auth_controller.dart';
import 'package:music/src/state/liked_controller.dart';
import 'package:music/src/ui/like_button.dart';
import 'package:music/src/ui/song_sheets.dart';

const _p1 = Playlist(
  id: 11,
  name: '我的歌单',
  coverUrl: '',
  trackCount: 3,
  creatorName: '测试账号',
  subscribed: false,
);

const _p2 = Playlist(
  id: 22,
  name: '第二个歌单',
  coverUrl: '',
  trackCount: 1,
  creatorName: '测试账号',
  subscribed: false,
);

Song _song(int id) => Song(
      id: id,
      name: '测试歌曲$id',
      artists: const ['测试歌手'],
      album: '测试专辑',
      coverUrl: '',
      durationMs: 180000,
      sourceId: 'alpha',
    );

class _FeedbackSource implements MusicSource {
  @override
  final String id = 'alpha';

  Completer<void>? likeGate;
  bool failLike = false;
  int likeCalls = 0;
  final List<(int, bool)> likeLog = [];

  Completer<void>? tracksGate;
  bool failTracks = false;
  int tracksCalls = 0;
  final List<(int, List<int>)> tracksLog = [];

  int createId = 202;
  bool failCreate = false;
  int createCalls = 0;

  @override
  Set<String> get capabilities => const {'auth', 'playlist'};
  @override
  String get displayName => '测试音源';
  @override
  String get version => '1.0.0';
  @override
  bool get hasSession => true;
  @override
  bool supports(String capability) => capabilities.contains(capability);

  @override
  Future<void> likeSong(int id, {bool like = true}) async {
    likeCalls++;
    if (likeGate != null) await likeGate!.future;
    if (failLike) throw '模拟失败';
    likeLog.add((id, like));
  }

  @override
  Future<List<Playlist>> userPlaylists(int uid,
      {int limit = 30, int offset = 0}) async => const [_p1, _p2];

  @override
  Future<void> playlistTracks(int pid, List<int> trackIds,
      {required bool add}) async {
    tracksCalls++;
    if (tracksGate != null) await tracksGate!.future;
    if (failTracks) throw '模拟失败';
    tracksLog.add((pid, List<int>.of(trackIds)));
  }

  @override
  Future<int> playlistCreate(String name) async {
    createCalls++;
    if (failCreate) throw '模拟失败';
    return createId;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

Future<void> _pumpLikeButton(
  WidgetTester tester, {
  required _FeedbackSource api,
  required LikedController liked,
  required AuthController auth,
}) async {
  addTearDown(liked.dispose);
  addTearDown(auth.dispose);
  await tester.pumpWidget(MultiProvider(
    providers: [
      Provider<MusicSource>.value(value: api),
      ChangeNotifierProvider<AuthController>.value(value: auth),
      ChangeNotifierProvider<LikedController>.value(value: liked),
    ],
    child: const MaterialApp(
      home: Scaffold(
        body: Center(
          child: LikeButton(songId: 42, sourceId: 'alpha'),
        ),
      ),
    ),
  ));
  await tester.pump();
}

Future<void> _pumpAddSheet(
  WidgetTester tester, {
  required _FeedbackSource api,
  required List<Song> songs,
  bool batch = false,
}) async {
  final auth = AuthController(api)
    ..profile = const UserProfile(
      userId: 7,
      nickname: '测试账号',
      avatarUrl: '',
      vipType: 0,
    );
  addTearDown(auth.dispose);
  await tester.pumpWidget(MultiProvider(
    providers: [
      Provider<MusicSource>.value(value: api),
      ChangeNotifierProvider<AuthController>.value(value: auth),
    ],
    child: MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (ctx) => Center(
            child: ElevatedButton(
              key: const ValueKey('open-add-sheet'),
              onPressed: () {
                if (batch) {
                  showAddToPlaylistSongs(ctx, songs, source: api);
                } else {
                  showAddToPlaylist(ctx, songs.first, source: api);
                }
              },
              child: const Text('打开'),
            ),
          ),
        ),
      ),
    ),
  ));
  await tester.pump();
  await tester.tap(find.byKey(const ValueKey('open-add-sheet')));
  await tester.pumpAndSettle();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => PlatformShell.debugOverride(NoopShell()));
  tearDown(() => PlatformShell.debugOverride(null));

  testWidgets('LikeButton 成功提示、红心即时变化且请求中禁止重复提交', (tester) async {
    final api = _FeedbackSource();
    final auth = AuthController(api)
      ..profile = const UserProfile(
          userId: 7, nickname: '测试账号', avatarUrl: '', vipType: 0);
    final liked = LikedController(api);
    final gate = Completer<void>();
    api.likeGate = gate;
    await _pumpLikeButton(tester, api: api, liked: liked, auth: auth);

    Icon icon() => tester.widget<Icon>(
        find.descendant(of: find.byType(LikeButton), matching: find.byType(Icon)));
    expect(icon().icon, Icons.favorite_outline_rounded);

    await tester.tap(find.byType(LikeButton));
    await tester.pump();
    // 180ms 图标交叉过渡中先显示新旧图标叠化，结束后落到实心红心。
    await tester.pump(const Duration(milliseconds: 200));
    expect(icon().icon, Icons.favorite_rounded, reason: '点击后红心应过渡到实心变红');
    expect(api.likeCalls, 1);

    await tester.tap(find.byType(LikeButton));
    await tester.pump();
    expect(api.likeCalls, 1, reason: '请求进行中同一按钮不能重复提交');

    gate.complete();
    await tester.pumpAndSettle();
    expect(find.text('已添加到我喜欢'), findsOneWidget);
    expect(icon().icon, Icons.favorite_rounded);
  });

  testWidgets('LikeButton 取消喜欢成功提示', (tester) async {
    final api = _FeedbackSource();
    final auth = AuthController(api)
      ..profile = const UserProfile(
          userId: 7, nickname: '测试账号', avatarUrl: '', vipType: 0);
    final liked = LikedController(api)..seed(7, [42], sourceId: 'alpha');
    await _pumpLikeButton(tester, api: api, liked: liked, auth: auth);

    await tester.tap(find.byType(LikeButton));
    await tester.pumpAndSettle();
    expect(api.likeLog, [(42, false)]);
    expect(find.text('已取消喜欢'), findsOneWidget);
    final icon = tester.widget<Icon>(
        find.descendant(of: find.byType(LikeButton), matching: find.byType(Icon)));
    expect(icon.icon, Icons.favorite_outline_rounded);
  });

  testWidgets('LikeButton 失败回滚并提示操作失败请重试', (tester) async {
    final api = _FeedbackSource()..failLike = true;
    final auth = AuthController(api)
      ..profile = const UserProfile(
          userId: 7, nickname: '测试账号', avatarUrl: '', vipType: 0);
    final liked = LikedController(api);
    await _pumpLikeButton(tester, api: api, liked: liked, auth: auth);

    await tester.tap(find.byType(LikeButton));
    await tester.pumpAndSettle();
    expect(api.likeCalls, 1);
    expect(find.text('操作失败，请重试'), findsOneWidget);
    final icon = tester.widget<Icon>(
        find.descendant(of: find.byType(LikeButton), matching: find.byType(Icon)));
    expect(icon.icon, Icons.favorite_outline_rounded);
  });

  testWidgets('添加到歌单：单项 loading、禁止重复点击、成功后关闭并提示', (tester) async {
    final api = _FeedbackSource();
    final gate = Completer<void>();
    api.tracksGate = gate;
    await _pumpAddSheet(tester, api: api, songs: [_song(101)]);

    expect(find.text('我的歌单'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('add-playlist-item-11')));
    await tester.pump();
    expect(find.byKey(const ValueKey('add-playlist-spinner')), findsOneWidget);
    expect(api.tracksCalls, 1);

    final other = tester.widget<ListTile>(
        find.byKey(const ValueKey('add-playlist-item-22')));
    expect(other.onTap, isNull, reason: '请求期间必须禁用其他歌单点击');
    await tester.tap(find.byKey(const ValueKey('add-playlist-item-22')));
    await tester.pump();
    expect(api.tracksCalls, 1, reason: '连点不能重复提交');

    gate.complete();
    await tester.pumpAndSettle();
    expect(find.text('添加到歌单'), findsNothing, reason: '成功后应关闭面板');
    expect(find.text('已添加到「我的歌单」'), findsOneWidget);
    expect(api.tracksLog.length, 1);
    expect(api.tracksLog.single.$1, 11);
    expect(api.tracksLog.single.$2, [101]);
  });

  testWidgets('添加到歌单：批量加入提示已添加 N 首', (tester) async {
    final api = _FeedbackSource();
    await _pumpAddSheet(tester, api: api, songs: [_song(101), _song(102)], batch: true);

    await tester.tap(find.byKey(const ValueKey('add-playlist-item-11')));
    await tester.pumpAndSettle();
    expect(find.text('已添加 2 首到「我的歌单」'), findsOneWidget);
    expect(api.tracksLog.length, 1);
    expect(api.tracksLog.single.$1, 11);
    expect(api.tracksLog.single.$2, [101, 102]);
  });

  testWidgets('添加到歌单失败：保留面板并提示失败原因', (tester) async {
    final api = _FeedbackSource()..failTracks = true;
    await _pumpAddSheet(tester, api: api, songs: [_song(101)]);

    await tester.tap(find.byKey(const ValueKey('add-playlist-item-11')));
    await tester.pumpAndSettle();
    expect(find.text('添加到歌单失败：模拟失败'), findsOneWidget);
    expect(find.text('添加到歌单'), findsOneWidget, reason: '失败时面板必须保留');
    expect(find.byKey(const ValueKey('add-playlist-spinner')), findsNothing);
    expect(api.tracksCalls, 1);
  });

  testWidgets('新建歌单并添加：返回 0 不提示成功', (tester) async {
    final api = _FeedbackSource()..createId = 0;
    await _pumpAddSheet(tester, api: api, songs: [_song(101)]);

    await tester.tap(find.byKey(const ValueKey('add-playlist-create')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), '不会成功');
    await tester.tap(find.text('创建'));
    await tester.pumpAndSettle();
    expect(api.createCalls, 1);
    expect(api.tracksCalls, 0);
    expect(find.text('已新建「不会成功」并添加'), findsNothing);
    expect(find.textContaining('新建失败：'), findsOneWidget);
    expect(find.text('添加到歌单'), findsOneWidget);
  });

  testWidgets('新建歌单并添加成功：关闭面板并提示已新建并添加', (tester) async {
    final api = _FeedbackSource()..createId = 202;
    await _pumpAddSheet(tester, api: api, songs: [_song(101)]);

    await tester.tap(find.byKey(const ValueKey('add-playlist-create')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), '新歌单');
    await tester.tap(find.text('创建'));
    await tester.pumpAndSettle();
    expect(find.text('已新建「新歌单」并添加'), findsOneWidget);
    expect(api.tracksLog.length, 1);
    expect(api.tracksLog.single.$1, 202);
    expect(api.tracksLog.single.$2, [101]);
    expect(find.text('添加到歌单'), findsNothing);
  });
}