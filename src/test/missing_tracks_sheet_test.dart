// 失效条目清单 UI 自检（Flutter widget test）。
//
// 为什么需要它：这个清单回答的是「到底是哪几首不见了」，而它**只有一条入口**
// （歌单页头那行红字），真机上点不进去（不能注入点击）。所以只能靠 widget test
// 把这几件事钉住：
// - 每一行给出「文件名 + 所在目录」，同一张专辑里 01.flac 撞名时还能分辨；
// - 数量文案与清单条数一致（说 3 首就必须列 3 行、按钮写「清理这 3 首」）；
// - 「重新定位」「清理」都真的回调，且重新定位成功后那一行**当场消失**、数量递减
//   （真机注入不了点击，这是唯一的可执行证据）；
// - 续57：提示画在**清单自己顶部**（SnackBar 会被 modal sheet 遮住）——成功给
//   「已重新定位 N 首 · 撤销」，点「撤销」按**原位置**把行回填；撤回 0 条明说
//   没撤成、行不回填；被拒 / 没对上 / 平台不支持给被动提示，4 秒后自动收起。
//
// 跑法：
//   cd src && flutter test --no-pub --update-goldens test\missing_tracks_sheet_test.dart
//   cd src && flutter test --no-pub test\missing_tracks_sheet_test.dart

import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:music/src/library/relink_flow.dart';
import 'package:music/src/ui/missing_tracks_sheet.dart';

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

Widget _harness(Widget child) => MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        useMaterial3: true,
        fontFamily: 'TestCN',
        colorSchemeSeed: const Color(0xFF6750A4),
      ),
      home: Scaffold(body: child),
    );

const _a = r'D:\外置盘\专辑甲\01 第一首.flac';
const _b = r'D:\外置盘\专辑甲\02 第二首.flac';
const _c = r'E:\备份\Live\某现场.mp3';
const _three = [_a, _b, _c];

const _newA = r'E:\新\专辑甲\01 第一首.flac';
const _newC = r'E:\新\Live\某现场.mp3';

const _pickedNothing = SingleRelinkResult(SingleRelinkOutcome.pickedNothing);
const _rejected = SingleRelinkResult(SingleRelinkOutcome.rejected);

SingleRelinkResult _applied(String newPath) =>
    SingleRelinkResult(SingleRelinkOutcome.applied, newPath: newPath);

/// 按「原始顺序」从上到下断言行的先后：a 必须排在 b 上面。
void _expectAbove(WidgetTester tester, String a, String b) {
  final dyA = tester.getTopLeft(find.text(a)).dy;
  final dyB = tester.getTopLeft(find.text(b)).dy;
  expect(dyA, lessThan(dyB), reason: '「$a」应排在「$b」上面（原位置回填）');
}

void main() {
  setUpAll(() async {
    await _loadFont('TestCN', r'C:\Windows\Fonts\Deng.ttf');
    await _loadFont(
      'MaterialIcons',
      r'C:\Users\Admin\Downloads\music\程序\data\flutter_assets\fonts\MaterialIcons-Regular.otf',
    );
  });

  testWidgets('每行给文件名 + 目录，按钮数量与清单一致，点它真的回调', (tester) async {
    var cleaned = 0;
    await tester.pumpWidget(_harness(MissingTracksSheet(
      paths: _three,
      onRelink: (_) async => _pickedNothing,
      onRelinkMany: () async => const RelinkResult(outcome: RelinkOutcome.cancelled),
      onClean: () async => cleaned++,
    )));

    expect(find.text('3 首暂时找不到文件'), findsOneWidget);
    expect(find.text('01 第一首.flac'), findsOneWidget);
    expect(find.text(r'D:\外置盘\专辑甲'), findsNWidgets(2)); // 同专辑两首共用目录
    expect(find.text('某现场.mp3'), findsOneWidget);
    expect(find.text(r'E:\备份\Live'), findsOneWidget);
    expect(find.text('清理这 3 首'), findsOneWidget);
    expect(find.text('批量重新定位这 3 首…'), findsOneWidget);
    expect(find.text('重新定位'), findsNWidgets(3));
    // 还没操作过：没有提示条，也没有「撤销」。
    expect(find.text('撤销'), findsNothing);

    await tester.tap(find.text('清理这 3 首'));
    await tester.pump();
    expect(cleaned, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('单条重新定位成功：该行消失、数量递减，顶部出现「已重新定位 1 首 · 撤销」',
      (tester) async {
    final asked = <String>[];
    await tester.pumpWidget(_harness(MissingTracksSheet(
      paths: _three,
      onRelink: (old) async {
        asked.add(old);
        return _applied(_newA);
      },
      onClean: () async {},
    )));

    await tester.tap(find.text('重新定位').first);
    await tester.pumpAndSettle();

    expect(asked, [_three[0]]);
    expect(find.text('01 第一首.flac'), findsNothing);
    expect(find.text('2 首暂时找不到文件'), findsOneWidget);
    expect(find.text('清理这 2 首'), findsOneWidget);
    expect(find.text('重新定位'), findsNWidgets(2));
    expect(find.text('已重新定位 1 首'), findsOneWidget);
    expect(find.text('撤销'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('点「撤销」：按原位置回填该行，提示改成「已撤销 1 首，恢复原路径」并自动收起',
      (tester) async {
    Map<String, String>? undoArg;
    await tester.pumpWidget(_harness(MissingTracksSheet(
      paths: _three,
      onRelink: (_) async => _applied(_newA),
      onUndo: (oldToNew) async {
        undoArg = Map<String, String>.from(oldToNew);
        return oldToNew.keys.toList();
      },
      onClean: () async {},
    )));

    await tester.tap(find.text('重新定位').first);
    await tester.pumpAndSettle();
    expect(find.text('01 第一首.flac'), findsNothing);

    await tester.tap(find.text('撤销'));
    await tester.pumpAndSettle();

    expect(undoArg, {_three[0]: _newA});
    // 回填到**原位置**：第一行还是第一行，不是掉到末尾。
    expect(find.text('3 首暂时找不到文件'), findsOneWidget);
    expect(find.text('01 第一首.flac'), findsOneWidget);
    _expectAbove(tester, '01 第一首.flac', '02 第二首.flac');
    expect(find.text('已撤销 1 首，恢复原路径'), findsOneWidget);
    expect(find.text('撤销'), findsNothing);

    // 被动提示 4 秒后自动收起；收起后不影响清单。
    await tester.pump(const Duration(seconds: 4));
    await tester.pumpAndSettle();
    expect(find.text('已撤销 1 首，恢复原路径'), findsNothing);
    expect(find.text('01 第一首.flac'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('撤销一条都没撤回来：行不回填，明说「没撤回」', (tester) async {
    await tester.pumpWidget(_harness(MissingTracksSheet(
      paths: _three,
      onRelink: (_) async => _applied(_newA),
      onUndo: (_) async => const <String>[],
      onClean: () async {},
    )));

    await tester.tap(find.text('重新定位').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('撤销'));
    await tester.pumpAndSettle();

    expect(find.text('01 第一首.flac'), findsNothing);
    expect(find.text('2 首暂时找不到文件'), findsOneWidget);
    expect(find.text('没撤回：这些条目已经不在新位置上了'), findsOneWidget);
    expect(find.text('撤销'), findsNothing);

    await tester.pump(const Duration(seconds: 4));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('批量重新定位：返回的 fixed 行消失，出现可撤销提示', (tester) async {
    var asked = 0;
    await tester.pumpWidget(_harness(MissingTracksSheet(
      paths: _three,
      onRelink: (_) async => _pickedNothing,
      onRelinkMany: () async {
        asked++;
        return const RelinkResult(
          outcome: RelinkOutcome.applied,
          pairs: {_a: _newA, _c: _newC},
          fixed: [_a, _c],
        );
      },
      onClean: () async {},
    )));

    await tester.tap(find.text('批量重新定位这 3 首…'));
    await tester.pumpAndSettle();

    expect(asked, 1);
    expect(find.text('01 第一首.flac'), findsNothing);
    expect(find.text('某现场.mp3'), findsNothing);
    expect(find.text('02 第二首.flac'), findsOneWidget);
    expect(find.text('1 首暂时找不到文件'), findsOneWidget);
    expect(find.text('清理这 1 首'), findsOneWidget);
    // 只剩一条时不再显示批量入口（批量没有意义）。
    expect(find.textContaining('批量重新定位'), findsNothing);
    expect(find.text('已重新定位 2 首'), findsOneWidget);
    expect(find.text('撤销'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('批量撤销：两行按原顺序回填（第一条回到最上面、第三条回到最下面）',
      (tester) async {
    Map<String, String>? undoArg;
    await tester.pumpWidget(_harness(MissingTracksSheet(
      paths: _three,
      onRelink: (_) async => _pickedNothing,
      onRelinkMany: () async => const RelinkResult(
        outcome: RelinkOutcome.applied,
        pairs: {_a: _newA, _c: _newC},
        fixed: [_a, _c],
      ),
      onUndo: (oldToNew) async {
        undoArg = Map<String, String>.from(oldToNew);
        return oldToNew.keys.toList();
      },
      onClean: () async {},
    )));

    await tester.tap(find.text('批量重新定位这 3 首…'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('撤销'));
    await tester.pumpAndSettle();

    // 只把真的改成功的两条交去撤销（不含被跳过的那条）。
    expect(undoArg, {_three[0]: _newA, _three[2]: _newC});
    expect(find.text('3 首暂时找不到文件'), findsOneWidget);
    expect(find.text('01 第一首.flac'), findsOneWidget);
    expect(find.text('某现场.mp3'), findsOneWidget);
    _expectAbove(tester, '01 第一首.flac', '02 第二首.flac');
    _expectAbove(tester, '02 第二首.flac', '某现场.mp3');
    expect(find.text('已撤销 2 首，恢复原路径'), findsOneWidget);

    await tester.pump(const Duration(seconds: 4));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('批量没对上：显示没对上提示、没有撤销，4 秒后自动收起', (tester) async {
    await tester.pumpWidget(_harness(MissingTracksSheet(
      paths: _three,
      onRelink: (_) async => _pickedNothing,
      onRelinkMany: () async => const RelinkResult(outcome: RelinkOutcome.noMatch),
      onClean: () async {},
    )));

    await tester.tap(find.text('批量重新定位这 3 首…'));
    await tester.pumpAndSettle();

    expect(find.textContaining('没对上：'), findsOneWidget);
    expect(find.text('撤销'), findsNothing);
    expect(find.text('3 首暂时找不到文件'), findsOneWidget);

    await tester.pump(const Duration(seconds: 4));
    await tester.pumpAndSettle();
    expect(find.textContaining('没对上：'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('单条被拒：保留该行、明说没改动且不给撤销', (tester) async {
    await tester.pumpWidget(_harness(MissingTracksSheet(
      paths: _three,
      onRelink: (_) async => _rejected,
      onClean: () async {},
    )));
    await tester.tap(find.text('重新定位').first);
    await tester.pumpAndSettle();
    expect(find.text('01 第一首.flac'), findsOneWidget);
    expect(find.text('3 首暂时找不到文件'), findsOneWidget);
    expect(find.text('没改动：这个路径已经指向歌单里的另一条'), findsOneWidget);
    expect(find.text('撤销'), findsNothing);

    await tester.pump(const Duration(seconds: 4));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('取消（没选文件）：什么都不提示，上一条撤销提示还挂着', (tester) async {
    var call = 0;
    await tester.pumpWidget(_harness(MissingTracksSheet(
      paths: _three,
      onRelink: (_) async {
        call++;
        return call == 1 ? _applied(_newA) : _pickedNothing;
      },
      onClean: () async {},
    )));

    await tester.tap(find.text('重新定位').first);
    await tester.pumpAndSettle();
    expect(find.text('已重新定位 1 首'), findsOneWidget);

    await tester.tap(find.text('重新定位').first);
    await tester.pumpAndSettle();
    // 取消不覆盖上一条还能用的「撤销」。
    expect(find.text('已重新定位 1 首'), findsOneWidget);
    expect(find.text('撤销'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('没有失效条目时不画清理按钮', (tester) async {
    await tester.pumpWidget(_harness(MissingTracksSheet(
      paths: const [],
      onRelink: (_) async => _pickedNothing,
      onClean: () async {},
    )));
    expect(find.text('没有失效条目'), findsOneWidget);
    expect(find.textContaining('清理这'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('golden：三条失效条目', (tester) async {
    await tester.binding.setSurfaceSize(const Size(720, 420));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(_harness(MissingTracksSheet(
      paths: _three,
      onRelink: (_) async => _pickedNothing,
      onRelinkMany: () async => const RelinkResult(outcome: RelinkOutcome.cancelled),
      onClean: () async {},
    )));
    await tester.pumpAndSettle();
    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile('goldens/missing_tracks.png'),
    );
  });

  testWidgets('golden：重新定位成功后的提示条（已重新定位 1 首 · 撤销）', (tester) async {
    await tester.binding.setSurfaceSize(const Size(720, 420));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(_harness(MissingTracksSheet(
      paths: _three,
      onRelink: (_) async => _applied(_newA),
      onRelinkMany: () async => const RelinkResult(outcome: RelinkOutcome.cancelled),
      onUndo: (oldToNew) async => oldToNew.keys.toList(),
      onClean: () async {},
    )));
    await tester.tap(find.text('重新定位').first);
    await tester.pumpAndSettle();
    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile('goldens/missing_tracks_notice.png'),
    );
  });
}