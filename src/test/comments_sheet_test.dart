import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:music/src/framework/source/music_source.dart';
import 'package:music/src/models/models.dart';
import 'package:music/src/state/auth_controller.dart';
import 'package:music/src/ui/comments_sheet.dart';

class _CommentSource implements MusicSource {
  bool failPost = false;
  int nextId = 100;
  final List<SourceComment> hot = [
    const SourceComment(
        userId: 1, nickname: '热评用户', content: '这是热门评论', likedCount: 99),
  ];
  final List<SourceComment> latest = [
    const SourceComment(
        userId: 2, nickname: '最新用户', content: '这是最新评论', likedCount: 1),
  ];

  @override
  bool get hasSession => true;

  @override
  Future<SourceCommentsPage> comments(int songId,
          {int limit = 20, int offset = 0}) async =>
      SourceCommentsPage(
        hot: hot,
        items: offset == 0 ? List.of(latest) : const [],
        total: latest.length,
      );

  @override
  Future<void> postComment(int songId, String content) async {
    if (failPost) throw Exception('模拟发送失败');
    latest.insert(
      0,
      SourceComment(
        userId: 9,
        nickname: '我',
        content: content,
        timeMs: DateTime.now().millisecondsSinceEpoch,
      ),
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

void main() {
  testWidgets('评论区：热门/最新可切换，发送成功与失败都有可见反馈', (tester) async {
    final api = _CommentSource();
    final auth = AuthController(api)
      ..profile = const UserProfile(userId: 9, nickname: '我', avatarUrl: '', vipType: 0);
    addTearDown(auth.dispose);

    Widget app() => MultiProvider(
          providers: [
            Provider<MusicSource>.value(value: api),
            ChangeNotifierProvider<AuthController>.value(value: auth),
          ],
          child: const MaterialApp(
            home: Scaffold(body: CommentsSheet(songId: 1, title: '测试歌曲')),
          ),
        );
    await tester.pumpWidget(app());
    await tester.pumpAndSettle();

    // 默认最新模式：只显示最新列表。
    expect(find.byKey(const ValueKey('comments-mode-latest')), findsOneWidget);
    expect(find.byKey(const ValueKey('comments-mode-hot')), findsOneWidget);
    expect(find.text('这是最新评论'), findsOneWidget);
    expect(find.text('这是热门评论'), findsNothing);

    // 切到热门：显示热评，最新评论隐藏。
    await tester.tap(find.byKey(const ValueKey('comments-mode-hot')));
    await tester.pump();
    expect(find.text('这是热门评论'), findsOneWidget);
    expect(find.text('这是最新评论'), findsNothing);

    // 在热门模式下发送：成功后切回最新、显示新评论，并在面板内显示成功条。
    await tester.enterText(find.byType(TextField), '新发的评论');
    await tester.pump();
    await tester.tap(find.byTooltip('发布评论'));
    await tester.pumpAndSettle();
    expect(find.text('评论发布成功'), findsOneWidget);
    expect(find.text('新发的评论'), findsOneWidget);
    expect(find.text('这是最新评论'), findsOneWidget);
    expect(find.text('这是热门评论'), findsNothing);
    expect(tester.widget<TextField>(find.byType(TextField)).controller!.text,
        isEmpty);

    // 发送失败：面板内出现错误提示，输入内容保留，列表不变。
    api.failPost = true;
    await tester.enterText(find.byType(TextField), '失败的评论');
    await tester.pump();
    await tester.tap(find.byTooltip('发布评论'));
    await tester.pumpAndSettle();
    expect(find.textContaining('模拟发送失败'), findsOneWidget);
    expect(find.byIcon(Icons.error_outline_rounded), findsOneWidget);
    expect(find.text('失败的评论'), findsOneWidget); // 仍在输入框里，可重试
    expect(tester.widget<TextField>(find.byType(TextField)).controller!.text,
        '失败的评论');
    expect(tester.takeException(), isNull);
  });
}
