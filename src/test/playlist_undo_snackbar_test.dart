// 歌单页「撤销」SnackBar 构建器自检（续60）。
//
// 为什么需要它：歌单页的「从歌单移除 → 撤销」是 SnackBar 里的一个动作按钮，
// 页面本身拖着播放器与平台插件、进不了 widget test（红线 65）。把纯构建抽进
// `playlist_undo_snackbar.dart` 后，这里用真实的 ScaffoldMessenger 泵出来：
// - 可撤销提示真的画出「撤销」，点它真的回调；
// - `canUndo` 但没给回调不挂按钮（不给点了没反应的假按钮）；
// - 被动提示没有「撤销」；
// - 停留时长：可撤销 8 秒（SnackBar 不能像清单内提示条那样常驻），被动 4 秒。
//
// 跑法：
//   cd src && flutter test --no-pub test\playlist_undo_snackbar_test.dart

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:music/src/services/rust_core.dart';
import 'package:music/src/library/relink_flow.dart';
import 'package:music/src/ui/playlist_undo_snackbar.dart';

Widget _harness(Widget child) => MaterialApp(
      debugShowCheckedModeBanner: false,
      home: Scaffold(body: child),
    );

/// 一个按钮：点它把给定 SnackBar 交给最近的真实 ScaffoldMessenger。
Widget _trigger(SnackBar Function() build, {String label = 'show'}) => Builder(
      builder: (context) => Center(
        child: TextButton(
          onPressed: () => ScaffoldMessenger.of(context).showSnackBar(build()),
          child: Text(label),
        ),
      ),
    );

void main() {
  setUpAll(RustCore.ensureCoreAvailable);
  testWidgets('可撤销提示：文案 + 「撤销」按钮，点它真的回调（只回调一次）', (tester) async {
    var undoCalls = 0;
    await tester.pumpWidget(_harness(_trigger(
      () => playlistUndoSnackBar(removeNoticeFor(2), onUndo: () => undoCalls++),
    )));
    await tester.tap(find.text('show'));
    await tester.pumpAndSettle();

    expect(find.text('已移除 2 首'), findsOneWidget);
    expect(find.text('撤销'), findsOneWidget);
    final bar = tester.widget<SnackBar>(find.byType(SnackBar));
    expect(bar.duration, const Duration(seconds: 8));
    expect(bar.behavior, SnackBarBehavior.floating);

    await tester.tap(find.text('撤销'));
    await tester.pumpAndSettle();
    expect(undoCalls, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('canUndo 却没给回调：只显示文案，不挂点了没反应的「撤销」', (tester) async {
    await tester.pumpWidget(_harness(_trigger(
      () => playlistUndoSnackBar(removeNoticeFor(3)),
    )));
    await tester.tap(find.text('show'));
    await tester.pump();
    expect(find.text('已移除 3 首'), findsOneWidget);
    expect(find.text('撤销'), findsNothing);
  });

  testWidgets('一条都没移掉：被动提示「没有条目被移除」、无撤销、4 秒收起', (tester) async {
    await tester.pumpWidget(_harness(_trigger(
      () => playlistUndoSnackBar(removeNoticeFor(0), onUndo: () {}),
    )));
    await tester.tap(find.text('show'));
    await tester.pump();
    expect(find.text('没有条目被移除'), findsOneWidget);
    expect(find.text('撤销'), findsNothing);
    final bar = tester.widget<SnackBar>(find.byType(SnackBar));
    expect(bar.duration, const Duration(seconds: 4));
  });

  testWidgets('撤销后回执（恢复 N 首）：只有文案、不再带撤销、4 秒收起', (tester) async {
    await tester.pumpWidget(_harness(_trigger(
      () => playlistUndoSnackBar(undoRemoveNoticeFor(const ['a', 'b'])),
      label: 'restored',
    )));
    await tester.tap(find.text('restored'));
    await tester.pump();
    expect(find.text('已撤销移除，恢复 2 首'), findsOneWidget);
    expect(find.text('撤销'), findsNothing);
    expect(tester.widget<SnackBar>(find.byType(SnackBar)).duration,
        const Duration(seconds: 4));
  });

  testWidgets('撤销后回执（没撤回）：明说没撤成、不再带撤销', (tester) async {
    await tester.pumpWidget(_harness(_trigger(
      () => playlistUndoSnackBar(undoRemoveNoticeFor(const <String>[])),
      label: 'none',
    )));
    await tester.tap(find.text('none'));
    await tester.pump();
    expect(find.text('没撤回：这些条目已经不在歌单里了'), findsOneWidget);
    expect(find.text('撤销'), findsNothing);
  });
}