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
import 'package:music/src/ui/playlists_page.dart';

Playlist _pl(int id, String name, {required bool subscribed}) => Playlist(
      id: id,
      name: name,
      coverUrl: '',
      trackCount: 1,
      creatorName: subscribed ? '其他用户' : '测试账号',
      subscribed: subscribed,
    );

Song _track(int id, String name) => Song(
      id: id,
      name: name,
      artists: const ['测试歌手'],
      album: '测试专辑',
      coverUrl: '',
      durationMs: 200000,
      sourceId: 'classify',
    );

class _ClassifySource implements MusicSource {
  _ClassifySource({
    required this.playlists,
    required this.tracksByPlaylist,
    this.failDetail = false,
  });

  @override
  final String id = 'classify';
  List<Playlist> playlists;
  final Map<int, List<Song>> tracksByPlaylist;
  bool failDetail;

  @override
  Set<String> get capabilities => const {'auth', 'playlist'};
  @override
  String get displayName => '归类测试音源';
  @override
  String get version => '1.0.0';
  @override
  bool get hasSession => true;
  @override
  bool supports(String capability) => capabilities.contains(capability);

  @override
  Future<List<Playlist>> userPlaylists(int uid,
          {int limit = 30, int offset = 0}) async =>
      List<Playlist>.of(playlists);

  @override
  Future<SourcePlaylistDetail> playlistDetail(int id) async {
    if (failDetail) throw Exception('模拟详情接口失败');
    final info = playlists.firstWhere((p) => p.id == id);
    return SourcePlaylistDetail(
        info: info, tracks: tracksByPlaylist[id] ?? const []);
  }

  @override
  Future<List<int>> likedSongIds(int uid) async => const [];

  @override
  Future<List<Song>> songsDetail(List<int> ids) async => const [];

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

Future<LikedController> _pump(
  WidgetTester tester,
  _ClassifySource api,
) async {
  tester.view.physicalSize = const Size(430, 900);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final auth = AuthController(api)
    ..profile = const UserProfile(
        userId: 7, nickname: '测试账号', avatarUrl: '', vipType: 0);
  final liked = LikedController(api);
  final player = PlayerController(api);
  addTearDown(auth.dispose);
  addTearDown(liked.dispose);
  addTearDown(player.dispose);
  await tester.pumpWidget(MultiProvider(
    providers: [
      Provider<MusicSource>.value(value: api),
      ChangeNotifierProvider<AuthController>.value(value: auth),
      ChangeNotifierProvider<PlayerController>.value(value: player),
      ChangeNotifierProvider<LikedController>.value(value: liked),
    ],
    child: const MaterialApp(home: Scaffold(body: PlaylistsPage())),
  ));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 50));
  return liked;
}

Future<void> _tapTab(WidgetTester tester, String label) async {
  await tester.tap(find.text(label));
  await tester.pump();
  // 二级页签切换保留 240ms 横向过渡；等动画结束再校验目标页内容。
  await tester.pump(const Duration(milliseconds: 260));
  await tester.pump();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => PlatformShell.debugOverride(NoopShell()));
  tearDown(() => PlatformShell.debugOverride(null));

  testWidgets('酷狗「我喜欢」subscribed=true/false 只归入我喜欢的，优先本人歌单', (tester) async {
    // 两个同名「我喜欢」：subscribed=false 是本人歌单，subscribed=true 是别人收藏的同名歌单。
    final api = _ClassifySource(
      playlists: [
        _pl(1, '我喜欢', subscribed: true),
        _pl(2, '普通自建歌单', subscribed: false),
        _pl(3, '我喜欢', subscribed: false),
        _pl(4, '收藏的他人歌单', subscribed: true),
      ],
      tracksByPlaylist: {
        1: [_track(101, '别人同名收藏曲目')],
        2: [_track(102, '普通自建歌单曲目')],
        3: [_track(103, '本人喜欢歌单曲目')],
        4: [_track(104, '收藏他人歌单曲目')],
      },
    );
    await _pump(tester, api);

    // 默认页签「我喜欢的」：取 subscribed=false 的本人「我喜欢」歌单。
    expect(find.text('本人喜欢歌单曲目'), findsOneWidget);
    expect(find.text('别人同名收藏曲目'), findsNothing);
    expect(find.text('普通自建歌单曲目'), findsNothing);
    expect(find.text('收藏他人歌单曲目'), findsNothing);

    await _tapTab(tester, '创建的歌单');
    expect(find.text('普通自建歌单'), findsOneWidget);
    // 两条「我喜欢」（无论 subscribed 真假）都不得出现在创建列表。
    expect(find.text('我喜欢'), findsNothing);
    expect(find.text('收藏的他人歌单'), findsNothing);

    await _tapTab(tester, '收藏的歌单');
    expect(find.text('收藏的他人歌单'), findsOneWidget);
    expect(find.text('我喜欢'), findsNothing);
    expect(find.text('普通自建歌单'), findsNothing);
  });

  testWidgets('网易云「xxx喜欢的音乐」subscribed 被误标 true 时仍归入喜欢且不落入创建/收藏',
      (tester) async {
    final api = _ClassifySource(
      playlists: [
        _pl(11, '测试账号喜欢的音乐', subscribed: true),
        _pl(12, '我的原创歌单', subscribed: false),
        _pl(13, '我收藏的好歌', subscribed: true),
      ],
      tracksByPlaylist: {
        11: [_track(201, '网易云喜欢歌单曲目')],
        12: [_track(202, '原创歌单曲目')],
        13: [_track(203, '收藏好歌曲目')],
      },
    );
    await _pump(tester, api);
    expect(find.text('网易云喜欢歌单曲目'), findsOneWidget);
    expect(find.text('原创歌单曲目'), findsNothing);

    await _tapTab(tester, '创建的歌单');
    expect(find.text('我的原创歌单'), findsOneWidget);
    expect(find.text('测试账号喜欢的音乐'), findsNothing);
    expect(find.text('我收藏的好歌'), findsNothing);

    await _tapTab(tester, '收藏的歌单');
    expect(find.text('我收藏的好歌'), findsOneWidget);
    expect(find.text('测试账号喜欢的音乐'), findsNothing);
    expect(find.text('我的原创歌单'), findsNothing);
  });

  testWidgets('网易云「我喜欢的歌单」归入我喜欢的且创建/收藏均排除', (tester) async {
    final api = _ClassifySource(
      playlists: [
        _pl(21, '我喜欢的歌单', subscribed: false),
        _pl(22, '另一个自建歌单', subscribed: false),
        _pl(23, '另一个收藏歌单', subscribed: true),
      ],
      tracksByPlaylist: {
        21: [_track(301, '我喜欢的歌单曲目')],
        22: [_track(302, '另一个自建曲目')],
        23: [_track(303, '另一个收藏曲目')],
      },
    );
    await _pump(tester, api);
    expect(find.text('我喜欢的歌单曲目'), findsOneWidget);
    expect(find.text('另一个自建曲目'), findsNothing);

    await _tapTab(tester, '创建的歌单');
    expect(find.text('另一个自建歌单'), findsOneWidget);
    expect(find.text('我喜欢的歌单'), findsNothing);

    await _tapTab(tester, '收藏的歌单');
    expect(find.text('另一个收藏歌单'), findsOneWidget);
    expect(find.text('我喜欢的歌单'), findsNothing);
    expect(find.text('另一个自建歌单'), findsNothing);
  });

  testWidgets('找不到喜欢歌单时报错可重试，不回退普通歌单也不显示空态', (tester) async {
    final api = _ClassifySource(
      playlists: [
        _pl(31, '第一个普通自建歌单', subscribed: false),
        _pl(32, '某个收藏歌单', subscribed: true),
      ],
      tracksByPlaylist: {
        31: [_track(401, '普通歌单曲目不应被当成喜欢')],
        32: [_track(402, '收藏歌单曲目不应被当成喜欢')],
      },
    );
    await _pump(tester, api);

    expect(find.text('普通歌单曲目不应被当成喜欢'), findsNothing);
    expect(find.text('收藏歌单曲目不应被当成喜欢'), findsNothing);
    expect(find.textContaining('未找到我喜欢的歌单'), findsOneWidget);
    expect(find.text('还没有喜欢的歌曲'), findsNothing);
    expect(find.text('重试'), findsOneWidget);

    // 修复：服务端返回喜欢歌单后，点重试恢复展示。
    api.playlists = [
      _pl(33, '测试账号喜欢的音乐', subscribed: false),
      ...api.playlists,
    ];
    api.tracksByPlaylist[33] = [_track(403, '重试后喜欢歌单曲目')];
    await tester.tap(find.text('重试'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.text('重试后喜欢歌单曲目'), findsOneWidget);
    expect(find.textContaining('未找到我喜欢的歌单'), findsNothing);
  });

  testWidgets('喜欢歌单详情加载失败时显示错误与重试，不显示空态', (tester) async {
    final api = _ClassifySource(
      playlists: [_pl(41, '我喜欢', subscribed: false)],
      tracksByPlaylist: {
        41: [_track(501, '详情恢复后的喜欢曲目')]
      },
      failDetail: true,
    );
    await _pump(tester, api);

    expect(find.textContaining('加载失败'), findsOneWidget);
    expect(find.text('还没有喜欢的歌曲'), findsNothing);
    expect(find.text('重试'), findsOneWidget);

    api.failDetail = false;
    await tester.tap(find.text('重试'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.text('详情恢复后的喜欢曲目'), findsOneWidget);
    expect(find.textContaining('加载失败'), findsNothing);
  });
}