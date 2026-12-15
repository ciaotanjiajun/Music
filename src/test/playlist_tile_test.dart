// 本地歌单行 UI 自检（Flutter widget test）。
//
// 为什么需要它：这一行现在承担两类信息——「几首」和「几首暂时打不开」。
// 后者是用户会追问的那条（挪了目录、删了文件），以前和「几首」同色，扫一眼
// 分不出来；而且行尾从 chevron 换成了「⋯」，release 下 `ListTile.trailing`
// 只画第一个孩子（红线 27/32），没有像素证据就不敢说它真的画出来了。
//
// 断言的是**生产代码里的 PlaylistTile**，不是仿制品：
// - 缺曲时出现「N 首暂不可用」，且用 error 色；不缺曲时整句不出现；
// - 行尾只放一个控件：有 onMenu 就没有箭头，没有 onMenu 就没有「⋯」；
// - 点「⋯」真的会回调（widget test 里点击是有效的，这是真机注入不了的补充）；
// - 固定一张 golden，改样式时能看出差异。
//
// 跑法：
//   cd src && flutter test --update-goldens test\playlist_tile_test.dart   （首次/改样式）
//   cd src && flutter test test\playlist_tile_test.dart                     （回归）

import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:music/src/ui/playlist_tile.dart';

/// 测试环境默认只有 Ahem 字体（中文变方块）；字体缺失直接报错，不静默退化。
Future<void> _loadFont(String family, String path) async {
  final f = File(path);
  if (!f.existsSync()) {
    throw StateError('字体不存在：$path');
  }
  final bytes = await f.readAsBytes();
  final loader = FontLoader(family)
    ..addFont(Future.value(ByteData.sublistView(bytes)));
  await loader.load();
}

Widget _harness(List<Widget> rows) => MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        useMaterial3: true,
        fontFamily: 'TestCN',
        colorSchemeSeed: const Color(0xFF6750A4),
      ),
      home: Scaffold(body: ListView(children: rows)),
    );

/// 取出 Text.rich 里「暂不可用」那一段的颜色。
Color? _missingColor(WidgetTester tester, String plain) {
  final t = tester.widget<Text>(find.text(plain));
  final span = t.textSpan as TextSpan;
  final last = span.children!.last as TextSpan;
  return last.style?.color;
}

void main() {
  setUpAll(() async {
    await _loadFont('TestCN', r'C:\Windows\Fonts\Deng.ttf');
    await _loadFont(
      'MaterialIcons',
      r'C:\Users\Admin\Downloads\music\程序\data\flutter_assets\fonts\MaterialIcons-Regular.otf',
    );
  });

  testWidgets('缺曲提示只在真缺曲时出现，且用 error 色', (tester) async {
    await tester.pumpWidget(_harness([
      PlaylistTile(name: '全部都在', count: 12, onTap: () {}, onMenu: () {}),
      PlaylistTile(name: '少了两首', count: 7, missing: 2, onTap: () {}, onMenu: () {}),
    ]));

    expect(find.text('12 首'), findsOneWidget);
    expect(find.text('7 首 · 2 首暂不可用'), findsOneWidget);

    final scheme = Theme.of(tester.element(find.byType(PlaylistTile).first)).colorScheme;
    expect(_missingColor(tester, '7 首 · 2 首暂不可用'), scheme.error);
    expect(tester.takeException(), isNull);
  });

  testWidgets('行尾只放一个控件，点「⋯」真的回调', (tester) async {
    var menus = 0;
    await tester.pumpWidget(_harness([
      PlaylistTile(name: '有菜单', count: 3, onTap: () {}, onMenu: () => menus++),
      PlaylistTile(name: '没菜单', count: 4, onTap: () {}),
    ]));

    // 有菜单：只有「⋯」，没有箭头；没菜单：只有箭头。
    expect(find.byIcon(Icons.more_vert_rounded), findsOneWidget);
    expect(find.byIcon(Icons.chevron_right_rounded), findsOneWidget);

    await tester.tap(find.byIcon(Icons.more_vert_rounded));
    await tester.pump();
    expect(menus, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('golden：正常 / 缺曲 / 无菜单 三态同屏', (tester) async {
    await tester.binding.setSurfaceSize(const Size(900, 300));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(_harness([
      PlaylistTile(name: '通勤', count: 42, onTap: () {}, onMenu: () {}),
      PlaylistTile(
        name: '外置盘上的老歌',
        count: 18,
        missing: 18,
        onTap: () {},
        onMenu: () {},
      ),
      PlaylistTile(name: '从 M3U 导入的歌单', count: 0, onTap: () {}),
    ]));
    await tester.pumpAndSettle();
    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile('goldens/playlist_tiles.png'),
    );
  });
}