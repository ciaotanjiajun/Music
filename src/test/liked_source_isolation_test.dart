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
import 'package:music/src/state/player_controller.dart';
import 'package:music/src/ui/like_button.dart';
import 'package:music/src/ui/playlists_page.dart';

const _likedPlaylist = Playlist(
  id: 12,
  name: '测试账号喜欢的音乐',
  coverUrl: '',
  trackCount: 2,
  creatorName: '测试账号',
  subscribed: false,
);

Song _song(int id, String name, String sourceId) => Song(
      id: id,
      name: name,
      artists: const ['测试歌手'],
      album: '测试专辑',
      coverUrl: '',
      durationMs: 200000,
      sourceId: sourceId,
    );

class _FakeLikedSource implements MusicSource {
  _FakeLikedSource({
    required this.id,
    this.likedIds = const [],
    this.uidLiked = const {},
    this.tracks = const [],
    this.failLiked = false,
    this.likedPending,
    this.detailPending,
  });

  @override
  final String id;

  List<int> likedIds;
  final Map<int, List<int>> uidLiked;
  final List<Song> tracks;
  bool failLiked;
  Completer<List<int>>? likedPending;
  Completer<void>? detailPending;
  int likedCalls = 0;
  int likeCalls = 0;
  final List<(int, bool)> likeLog = [];

  @override
  Set<String> get capabilities => const {'auth', 'playlist'};

  @override
  String get displayName => '测试音源$id';
  @override
  String get version => '1.0.0';
  @override
  bool get hasSession => true;
  @override
  bool supports(String capability) => capabilities.contains(capability);

  @override
  Future<List<Playlist>> userPlaylists(int uid,
          {int limit = 30, int offset = 0}) async =>
      const [_likedPlaylist];

  @override
  Future<SourcePlaylistDetail> playlistDetail(int id) async {
    if (detailPending != null) await detailPending!.future;
    return SourcePlaylistDetail(info: _likedPlaylist, tracks: tracks);
  }

  @override
  Future<List<int>> likedSongIds(int uid) {
    likedCalls++;
    if (likedPending != null) return likedPending!.future;
    if (failLiked) return Future<List<int>>.error(Exception('模拟网络失败'));
    return Future.value(uidLiked[uid] ?? likedIds);
  }

  @override
  Future<List<Song>> songsDetail(List<int> ids) async =>
      tracks.where((s) => ids.contains(s.id)).toList();

  @override
  Future<void> likeSong(int id, {bool like = true}) async {
    likeCalls++;
    likeLog.add((id, like));
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

Future<void> _pumpPlaylists(
  WidgetTester tester, {
  required MusicSource api,
  required LikedController liked,
  int uid = 7,
}) async {
  tester.view.physicalSize = const Size(392, 873);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final auth = AuthController(api)
    ..profile = UserProfile(
        userId: uid, nickname: '测试账号', avatarUrl: '', vipType: 0);
  final player = PlayerController(api);
  addTearDown(auth.dispose);
  addTearDown(player.dispose);
  await tester.pumpWidget(MultiProvider(
    key: ValueKey(api.id),
    providers: [
      Provider<MusicSource>.value(value: api),
      ChangeNotifierProvider<AuthController>.value(value: auth),
      ChangeNotifierProvider<PlayerController>.value(value: player),
      ChangeNotifierProvider<LikedController>.value(value: liked),
    ],
    child: const MaterialApp(home: Scaffold(body: PlaylistsPage())),
  ));
  await tester.pump();
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 50));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => PlatformShell.debugOverride(NoopShell()));
  tearDown(() => PlatformShell.debugOverride(null));

  test('两个音源相同歌曲 id 的喜欢集合按 sourceId + uid 隔离', () async {
    final a = _FakeLikedSource(id: 'alpha', uidLiked: {7: [42], 8: [99]});
    final b = _FakeLikedSource(id: 'beta', likedIds: []);
    final liked = LikedController(a, sourceFor: (id) => id == 'beta' ? b : a);
    addTearDown(liked.dispose);

    await liked.load(7, sourceId: 'alpha');
    await liked.load(7, sourceId: 'beta');
    expect(liked.loadedFor(sourceId: 'alpha', uid: 7), isTrue);
    expect(liked.loadedFor(sourceId: 'beta', uid: 7), isTrue);
    expect(liked.isLiked(42, sourceId: 'alpha', uid: 7), isTrue);
    expect(liked.isLiked(42, sourceId: 'beta', uid: 7), isFalse);

    await liked.load(8, sourceId: 'alpha');
    expect(liked.isLiked(42, sourceId: 'alpha', uid: 7), isTrue);
    expect(liked.isLiked(42, sourceId: 'alpha', uid: 8), isFalse);
    expect(liked.isLiked(99, sourceId: 'alpha', uid: 8), isTrue);

    // 在 beta 红心 42 只改 beta，不影响 alpha；alpha 取消也不影响 beta。
    await liked.toggle(42, sourceId: 'beta', uid: 7);
    expect(liked.isLiked(42, sourceId: 'beta', uid: 7), isTrue);
    expect(liked.isLiked(42, sourceId: 'alpha', uid: 7), isTrue);
    expect(b.likeLog, [(42, true)]);
    await liked.toggle(42, sourceId: 'alpha', uid: 7);
    expect(liked.isLiked(42, sourceId: 'alpha', uid: 7), isFalse);
    expect(liked.isLiked(42, sourceId: 'beta', uid: 7), isTrue);
    expect(a.likeLog, [(42, false)]);
  });

  test('加载失败不标 loaded 并暴露错误，重试成功后恢复', () async {
    final a = _FakeLikedSource(id: 'alpha', likedIds: [1], failLiked: true);
    final liked = LikedController(a);
    addTearDown(liked.dispose);

    await liked.load(7, sourceId: 'alpha');
    expect(liked.loadedFor(sourceId: 'alpha', uid: 7), isFalse);
    expect(liked.loadingFor(sourceId: 'alpha', uid: 7), isFalse);
    expect(liked.errorFor(sourceId: 'alpha', uid: 7), isNotNull);

    a.failLiked = false;
    await liked.load(7, sourceId: 'alpha', force: true);
    expect(liked.loadedFor(sourceId: 'alpha', uid: 7), isTrue);
    expect(liked.errorFor(sourceId: 'alpha', uid: 7), isNull);
    expect(liked.isLiked(1, sourceId: 'alpha', uid: 7), isTrue);
  });

  test('切账号与退出登录清理对应来源缓存', () async {
    final a = _FakeLikedSource(id: 'alpha', uidLiked: {7: [42], 8: [99]});
    final liked = LikedController(a);
    addTearDown(liked.dispose);
    await liked.load(7, sourceId: 'alpha');
    expect(liked.loadedFor(sourceId: 'alpha', uid: 7), isTrue);

    await liked.syncAccount('alpha', 8);
    expect(liked.loadedFor(sourceId: 'alpha', uid: 7), isFalse);
    expect(liked.isLiked(42, sourceId: 'alpha', uid: 7), isFalse);
    expect(liked.loadedFor(sourceId: 'alpha', uid: 8), isTrue);
    expect(liked.isLiked(99, sourceId: 'alpha', uid: 8), isTrue);

    await liked.syncAccount('alpha', null);
    expect(liked.loadedFor(sourceId: 'alpha', uid: 8), isFalse);
    expect(liked.loadedFor(sourceId: 'alpha'), isFalse);
  });

  testWidgets('喜欢集合未加载完成时仍展示已拉取歌曲，不被过滤成空', (tester) async {
    final pending = Completer<List<int>>();
    final api = _FakeLikedSource(
      id: 'alpha',
      tracks: [_song(101, '已拉取歌曲一', 'alpha'), _song(102, '已拉取歌曲二', 'alpha')],
      likedPending: pending,
    );
    final liked = LikedController(api);
    addTearDown(liked.dispose);
    await _pumpPlaylists(tester, api: api, liked: liked);

    expect(liked.loadedFor(sourceId: 'alpha', uid: 7), isFalse);
    expect(liked.loadingFor(sourceId: 'alpha', uid: 7), isTrue);
    expect(find.text('已拉取歌曲一'), findsOneWidget);
    expect(find.text('已拉取歌曲二'), findsOneWidget);
    expect(find.text('还没有喜欢的歌曲'), findsNothing);

    pending.complete([101]);
    await tester.pump();
    await tester.pump();
    expect(liked.loadedFor(sourceId: 'alpha', uid: 7), isTrue);
    expect(find.text('已拉取歌曲一'), findsOneWidget);
    expect(find.text('已拉取歌曲二'), findsNothing);
  });

  testWidgets('喜欢集合加载失败时展示已拉取歌曲与失败重试，不显示空态', (tester) async {
    final detail = Completer<void>();
    final api = _FakeLikedSource(
      id: 'alpha',
      tracks: [_song(101, '失败仍展示歌曲', 'alpha')],
      failLiked: true,
      detailPending: detail,
    );
    final liked = LikedController(api);
    addTearDown(liked.dispose);
    await _pumpPlaylists(tester, api: api, liked: liked);

    // 帧后同步已触发独立接口失败；此时曲目详情才返回，不能把错误回填掩盖。
    expect(liked.loadedFor(sourceId: 'alpha', uid: 7), isFalse);
    expect(liked.errorFor(sourceId: 'alpha', uid: 7), isNotNull);
    detail.complete();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.text('失败仍展示歌曲'), findsOneWidget);
    expect(find.text('还没有喜欢的歌曲'), findsNothing);
    expect(find.text('喜欢状态同步失败，当前展示已拉取的歌曲'), findsOneWidget);
    expect(find.text('重试'), findsOneWidget);

    // 手动重试：修复网络后点重试，失败提示消失且歌曲仍在。
    api.failLiked = false;
    await tester.tap(find.text('重试'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(liked.loadedFor(sourceId: 'alpha', uid: 7), isTrue);
    expect(liked.errorFor(sourceId: 'alpha', uid: 7), isNull);
    expect(find.text('失败仍展示歌曲'), findsOneWidget);
    expect(find.text('喜欢状态同步失败，当前展示已拉取的歌曲'), findsNothing);
  });

  testWidgets('拉取为空且喜欢接口失败时显示失败重试而非空态', (tester) async {
    final api = _FakeLikedSource(id: 'alpha', tracks: const [], failLiked: true);
    final liked = LikedController(api);
    addTearDown(liked.dispose);
    await _pumpPlaylists(tester, api: api, liked: liked);

    expect(find.text('还没有喜欢的歌曲'), findsNothing);
    expect(find.textContaining('加载失败'), findsWidgets);
    expect(find.text('重试'), findsOneWidget);
  });

  testWidgets('确实没有喜欢歌曲时才显示空态', (tester) async {
    final api = _FakeLikedSource(id: 'alpha', tracks: const [], likedIds: const []);
    final liked = LikedController(api);
    addTearDown(liked.dispose);
    await _pumpPlaylists(tester, api: api, liked: liked);

    expect(liked.loadedFor(sourceId: 'alpha', uid: 7), isTrue);
    expect(find.text('还没有喜欢的歌曲'), findsOneWidget);
    expect(find.text('喜欢歌曲加载失败'), findsNothing);
  });

  testWidgets('LikeButton 按 sourceId 读写喜欢状态，同 id 不互相影响', (tester) async {
    final a = _FakeLikedSource(id: 'alpha', likedIds: [42]);
    final b = _FakeLikedSource(id: 'beta', likedIds: []);
    final liked = LikedController(a, sourceFor: (id) => id == 'beta' ? b : a);
    final auth = AuthController(a)
      ..profile = const UserProfile(
          userId: 7, nickname: '测试账号', avatarUrl: '', vipType: 0);
    addTearDown(liked.dispose);
    addTearDown(auth.dispose);
    await liked.syncAccount('alpha', 7);
    await liked.syncAccount('beta', 7);

    await tester.pumpWidget(MultiProvider(
      providers: [
        Provider<MusicSource>.value(value: a),
        ChangeNotifierProvider<AuthController>.value(value: auth),
        ChangeNotifierProvider<LikedController>.value(value: liked),
      ],
      child: const MaterialApp(
        home: Scaffold(
          body: Row(
            children: [
              LikeButton(key: ValueKey('like-alpha'), songId: 42, sourceId: 'alpha'),
              LikeButton(key: ValueKey('like-beta'), songId: 42, sourceId: 'beta'),
            ],
          ),
        ),
      ),
    ));
    await tester.pump();
    Icon iconOf(String key) => tester.widget<Icon>(find.descendant(
        of: find.byKey(ValueKey(key)), matching: find.byType(Icon)));
    expect(iconOf('like-alpha').icon, Icons.favorite_rounded);
    expect(iconOf('like-beta').icon, Icons.favorite_outline_rounded);

    await tester.tap(find.byKey(const ValueKey('like-beta')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    expect(iconOf('like-alpha').icon, Icons.favorite_rounded);
    expect(iconOf('like-beta').icon, Icons.favorite_rounded);
    expect(b.likeLog, [(42, true)]);
    expect(a.likeLog, isEmpty);

    await tester.tap(find.byKey(const ValueKey('like-alpha')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    expect(iconOf('like-alpha').icon, Icons.favorite_outline_rounded);
    expect(iconOf('like-beta').icon, Icons.favorite_rounded);
    expect(a.likeLog, [(42, false)]);
  });

  testWidgets('切换音源后各自喜欢列表正常且同 id 不互串', (tester) async {
    final a = _FakeLikedSource(
      id: 'alpha',
      likedIds: [1],
      tracks: [_song(1, 'A来源喜欢的歌', 'alpha')],
    );
    final b = _FakeLikedSource(
      id: 'beta',
      likedIds: [1, 2],
      tracks: [_song(2, 'B来源喜欢的歌', 'beta'), _song(3, 'B未喜欢歌曲', 'beta')],
    );
    final liked = LikedController(a, sourceFor: (id) => id == 'beta' ? b : a);
    addTearDown(liked.dispose);

    await _pumpPlaylists(tester, api: a, liked: liked);
    expect(find.text('A来源喜欢的歌'), findsOneWidget);
    expect(find.text('B来源喜欢的歌'), findsNothing);

    await _pumpPlaylists(tester, api: b, liked: liked);
    expect(find.text('B来源喜欢的歌'), findsOneWidget);
    expect(find.text('B未喜欢歌曲'), findsNothing);
    expect(find.text('A来源喜欢的歌'), findsNothing);

    // 回到 alpha 仍显示 alpha 自己的集合，不受 beta 同 id 状态影响。
    await _pumpPlaylists(tester, api: a, liked: liked);
    expect(find.text('A来源喜欢的歌'), findsOneWidget);
    expect(liked.isLiked(1, sourceId: 'alpha', uid: 7), isTrue);
    expect(liked.isLiked(2, sourceId: 'beta', uid: 7), isTrue);
  });
}