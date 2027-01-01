import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:provider/single_child_widget.dart';

import 'package:music/src/framework/platform/noop_shell.dart';
import 'package:music/src/framework/platform/platform_shell.dart';
import 'package:music/src/framework/source/music_source.dart';
import 'package:music/src/library/library_service.dart';
import 'package:music/src/library/local_track.dart';
import 'package:music/src/models/models.dart';
import 'package:music/src/state/lyric_controller.dart';
import 'package:music/src/state/player_controller.dart';
import 'package:music/src/ui/adaptive.dart';
import 'package:music/src/ui/local_library_page.dart';
import 'package:music/src/ui/local_track_menu.dart';
import 'package:music/src/ui/queue_sheet.dart';
import 'package:music/src/ui/song_sheets.dart';
import 'package:music/src/ui/theme.dart';

class _DummySource implements MusicSource {
  @override
  String get id => 'demo';
  @override
  String get displayName => '测试源';
  @override
  String get version => '1.0.0';
  @override
  Set<String> get capabilities => const {};
  @override
  bool get hasSession => false;
  @override
  bool supports(String capability) => false;
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

Song _onlineSong({int id = 7, String name = '在线歌曲'}) => Song(
      id: id,
      name: name,
      artists: const ['在线歌手'],
      album: '在线专辑',
      coverUrl: '',
      durationMs: 180000,
      sourceId: 'demo',
    );

LocalTrack _localTrack(String name, int i) => LocalTrack(
      path: 'C:/Music/$name.flac',
      title: name,
      artists: const ['本地歌手'],
      album: '本地专辑',
      durationMs: 180000 + i,
    );

void _setDesktop(WidgetTester tester, {Size size = const Size(1000, 700)}) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

Widget _desktopHost(Widget child,
    {List<SingleChildWidget> notifiers = const []}) {
  Widget app = MaterialApp(
    theme: AppTheme.light().copyWith(platform: TargetPlatform.windows),
    home: Scaffold(body: child),
  );
  if (notifiers.isNotEmpty) {
    app = MultiProvider(providers: notifiers, child: app);
  }
  return app;
}

Future<void> _rightClick(WidgetTester tester, Finder finder) async {
  await tester.tap(finder, buttons: kSecondaryButton);
  await tester.pumpAndSettle();
}

Future<void> _rightClickAt(WidgetTester tester, Offset offset) async {
  await tester.tapAt(offset, buttons: kSecondaryButton);
  await tester.pumpAndSettle();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    PlatformShell.debugOverride(NoopShell());
  });
  tearDown(() {
    PlatformShell.debugOverride(null);
    LibraryService.instance.debugResetForTest();
  });

  group('桌面右键菜单基础设施', () {
    testWidgets('Windows 右键在鼠标位置弹出 PopupMenu，左键不触发，点外部关闭',
        (tester) async {
      _setDesktop(tester);
      var leftTaps = 0;
      var picked = 0;
      await tester.pumpWidget(_desktopHost(Align(
        alignment: Alignment.topLeft,
        child: AdaptiveContextMenuRegion(
          menuBuilder: (_) => [
            ContextMenuItem(
              label: '操作一',
              icon: Icons.play_arrow_rounded,
              onSelected: () => picked++,
            ),
            ContextMenuItem(
              label: '删除操作',
              icon: Icons.delete_outline_rounded,
              destructive: true,
              onSelected: () => picked += 10,
            ),
          ],
          child: InkWell(
            key: const ValueKey('menu-target'),
            onTap: () => leftTaps++,
            child: const SizedBox(width: 220, height: 120),
          ),
        ),
      )));
      final target = find.byKey(const ValueKey('menu-target'));
      final center = tester.getCenter(target);
      await tester.tap(target);
      await tester.pumpAndSettle();
      expect(leftTaps, 1, reason: '左键点击必须保持原有动作');

      await _rightClickAt(tester, center);
      final menuItems = find.byType(PopupMenuItem<ContextMenuItem>);
      expect(menuItems, findsNWidgets(2));
      expect(find.text('操作一'), findsOneWidget);
      expect(find.text('删除操作'), findsOneWidget);
      expect(leftTaps, 1, reason: '右键不能触发左键动作');

      final item = find.ancestor(
        of: find.text('操作一'),
        matching: find.byWidgetPredicate((w) => w is PopupMenuItem),
      );
      final topLeft = tester.getTopLeft(item);
      expect(topLeft.dx, inInclusiveRange(center.dx - 8, center.dx + 60));
      expect(topLeft.dy, inInclusiveRange(center.dy - 8, center.dy + 60));
      final rect = tester.getRect(item);
      // 图标 + 单行文字，紧凑高度约 36，不带说明小字副标题。
      expect(rect.height, lessThanOrEqualTo(40));
      expect(find.byType(ListTile), findsNothing);

      await tester.tapAt(const Offset(820, 540));
      await tester.pumpAndSettle();
      expect(menuItems, findsNothing);

      await _rightClickAt(tester, center);
      await tester.tap(find.text('操作一'));
      await tester.pumpAndSettle();
      expect(picked, 1);
      expect(leftTaps, 1);
      expect(tester.takeException(), isNull);
    });

    testWidgets('靠近窗口右下角自动向上、向左翻转，不溢出屏幕',
        (tester) async {
      _setDesktop(tester, size: const Size(1000, 700));
      await tester.pumpWidget(_desktopHost(AdaptiveContextMenuRegion(
        menuBuilder: (_) => const [
          ContextMenuItem(label: '靠近边缘的菜单项一'),
          ContextMenuItem(label: '靠近边缘的菜单项二'),
          ContextMenuItem(label: '靠近边缘的菜单项三'),
        ],
        child: SizedBox.expand(key: ValueKey('full-target')),
      )));
      const point = Offset(988, 688);
      await _rightClickAt(tester, point);
      expect(find.text('靠近边缘的菜单项一'), findsOneWidget);
      final item = find.ancestor(
        of: find.text('靠近边缘的菜单项一'),
        matching: find.byWidgetPredicate((w) => w is PopupMenuItem),
      );
      final menuBox = tester.getRect(item);
      final menuItems = find.byType(PopupMenuItem<ContextMenuItem>);
      final menuRect = tester.getRect(menuItems.first);
      expect(menuRect.right, lessThanOrEqualTo(1000));
      expect(menuRect.bottom, lessThanOrEqualTo(700));
      expect(menuRect.left, lessThan(point.dx));
      expect(menuRect.top, lessThan(point.dy));
      expect(menuBox.width, lessThanOrEqualTo(300));
      expect(tester.takeException(), isNull);
    });

    testWidgets('Esc 关闭菜单，键盘上下与回车可选择', (tester) async {
      _setDesktop(tester);
      var picked = '';
      await tester.pumpWidget(_desktopHost(AdaptiveContextMenuRegion(
        menuBuilder: (_) => [
          ContextMenuItem(
            label: '键盘第一项',
            onSelected: () => picked = 'first',
          ),
          ContextMenuItem(
            label: '键盘第二项',
            onSelected: () => picked = 'second',
          ),
        ],
        child: const SizedBox.expand(key: ValueKey('kb-target')),
      )));
      final kbCenter = tester.getCenter(find.byKey(const ValueKey('kb-target')));
      await _rightClickAt(tester, kbCenter);
      expect(find.text('键盘第一项'), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.text('键盘第一项'), findsNothing);
      expect(picked, '');

      await _rightClickAt(tester, kbCenter);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(picked, isNotEmpty);
      expect(find.text('键盘第一项'), findsNothing);
      expect(tester.takeException(), isNull);
    });
  });

  group('统一菜单构建器', () {
    testWidgets('本地曲目：单曲含专属项，多曲目只保留批量动作', (tester) async {
      _setDesktop(tester);
      late BuildContext ctx;
      await tester.pumpWidget(_desktopHost(Builder(builder: (c) {
        ctx = c;
        return const SizedBox();
      })));
      final a = _localTrack('甲', 1);
      final b = _localTrack('乙', 2);
      final single = buildLocalTrackContextMenuItems(ctx, [a]);
      final singleLabels = single.map((e) => e.label).toList();
      expect(singleLabels, containsAll(<String>[
        '下一首播放',
        '添加到播放队列',
        '添加到歌单…',
        '歌词文件…',
        '匹配歌词与封面',
        '编辑标签',
        '歌曲百科',
        '删除本地歌曲…',
      ]));
      expect(single.where((e) => e.destructive).single.label, '删除本地歌曲…');
      final batch = buildLocalTrackContextMenuItems(ctx, [a, b]);
      expect(batch.map((e) => e.label).toList(), <String>[
        '下一首播放',
        '添加到播放队列',
        '添加到歌单…',
        '删除本地歌曲…',
      ]);
    });

    testWidgets('在线歌曲：不出现本地专属动作，按能力隐藏下载与歌单移除',
        (tester) async {
      _setDesktop(tester);
      final source = _DummySource();
      final player = PlayerController(source);
      final lyric = LyricController(source, player);
      addTearDown(() {
        lyric.dispose();
        player.dispose();
      });
      late BuildContext ctx;
      await tester.pumpWidget(MultiProvider(
        providers: [
          Provider<MusicSource>.value(value: source),
          ChangeNotifierProvider.value(value: player),
          ChangeNotifierProvider.value(value: lyric),
        ],
        child: _desktopHost(Builder(builder: (c) {
          ctx = c;
          return const SizedBox();
        })),
      ));
      final menu = buildOnlineSongContextMenuItems(ctx, _onlineSong());
      final labels = menu.map((e) => e.label).toList();
      expect(labels, containsAll(<String>[
        '下一首播放',
        '添加到播放队列',
        '下载',
        '在其他音源查找',
        '歌曲百科',
      ]));
      expect(labels, isNot(contains('歌词文件…')));
      expect(labels, isNot(contains('匹配歌词与封面')));
      expect(labels, isNot(contains('编辑标签')));
      expect(labels, isNot(contains('从歌单移除')));

      final localOnly = buildOnlineSongContextMenuItems(
        ctx,
        Song(
          id: 9,
          name: '带路径在线歌曲',
          artists: const ['歌手'],
          album: '',
          coverUrl: '',
          durationMs: 1000,
          sourceId: 'demo',
          filePath: 'D:/x.flac',
        ),
      );
      expect(localOnly.map((e) => e.label), isNot(contains('下载')));
      expect(localOnly.map((e) => e.label), isNot(contains('在其他音源查找')));
    });

    testWidgets('播放队列右键：本地曲目走本地菜单，在线曲目走在线菜单',
        (tester) async {
      _setDesktop(tester);
      final source = _DummySource();
      final player = PlayerController(source);
      final lyric = LyricController(source, player);
      addTearDown(() {
        lyric.dispose();
        player.dispose();
      });
      Widget rowFor(Song song) => QueueRow(
            song: song,
            isCurrent: false,
            playing: false,
            onTap: () {},
            onPlayNext: () async {},
            onRemove: () {},
          );
      await tester.pumpWidget(MultiProvider(
        providers: [
          Provider<MusicSource>.value(value: source),
          ChangeNotifierProvider.value(value: player),
          ChangeNotifierProvider.value(value: lyric),
        ],
        child: _desktopHost(Column(
          children: [
            rowFor(_localTrack('队列本地', 1).toSong()),
            rowFor(_onlineSong(id: 21, name: '队列在线')),
          ],
        )),
      ));
      final rows = find.byType(QueueRow);
      await _rightClick(tester, rows.at(0));
      expect(find.text('从队列移除'), findsOneWidget);
      expect(find.text('播放'), findsOneWidget);
      expect(find.text('编辑标签'), findsOneWidget);
      expect(find.text('下载'), findsNothing);
      await tester.tapAt(const Offset(10, 10));
      await tester.pumpAndSettle();

      await _rightClick(tester, rows.at(1));
      expect(find.text('从队列移除'), findsOneWidget);
      expect(find.text('下载'), findsOneWidget);
      expect(find.text('编辑标签'), findsNothing);
      expect(tester.takeException(), isNull);
    });
  });

  group('本地曲库多选右键', () {
    testWidgets('右键已选曲目作用于全部所选，右键未选曲目只作用于单曲且不清空选择',
        (tester) async {
      _setDesktop(tester, size: const Size(1000, 800));
      final source = _DummySource();
      final player = PlayerController(source);
      addTearDown(player.dispose);
      final a = _localTrack('歌曲一', 1);
      final b = _localTrack('歌曲二', 2);
      final c = _localTrack('歌曲三', 3);
      LibraryService.instance.debugSeedTracksForTest([a, b, c]);
      await tester.pumpWidget(_desktopHost(
        const LocalLibraryPage(),
        notifiers: [
          ChangeNotifierProvider<PlayerController>.value(value: player),
        ],
      ));
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.text('歌曲一'), findsOneWidget);
      expect(find.text('歌曲二'), findsOneWidget);

      await tester.longPress(find.text('歌曲一'));
      await tester.pumpAndSettle();
      expect(find.textContaining('已选 1 首'), findsOneWidget);
      await tester.longPress(find.text('歌曲二'));
      await tester.pumpAndSettle();
      expect(find.textContaining('已选 2 首'), findsOneWidget);

      // 右键未选中的第三首：只出现单曲菜单，不改变已有选择。
      await _rightClick(tester, find.text('歌曲三'));
      expect(find.text('编辑标签'), findsOneWidget);
      expect(find.text('歌词文件…'), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.textContaining('已选 2 首'), findsOneWidget);

      // 右键已选中的第一首：菜单作用于全部已选，仅显示批量动作。
      await _rightClick(tester, find.text('歌曲一'));
      expect(find.text('添加到播放队列'), findsOneWidget);
      expect(find.text('删除本地歌曲…'), findsOneWidget);
      expect(find.text('编辑标签'), findsNothing);
      expect(find.text('歌词文件…'), findsNothing);
      expect(find.text('歌曲百科'), findsNothing);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.textContaining('已选 2 首'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });
}
