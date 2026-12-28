import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:music/src/framework/source/music_source.dart';
import 'package:music/src/models/models.dart';
import 'package:music/src/state/auth_controller.dart';
import 'package:music/src/ui/comments_sheet.dart';

class _CommentSource implements MusicSource {
  bool failPost = false;
  bool failDelete = false;
  int nextId = 100;
  final List<String> deleted = [];
  final List<SourceComment> hot = [
    const SourceComment(
        commentId: 'c-hot',
        userId: 1,
        nickname: '热评用户',
        content: '这是热门评论',
        likedCount: 99),
  ];
  final List<SourceComment> latest = [
    const SourceComment(
        commentId: 'c-other',
        userId: 2,
        nickname: '最新用户',
        content: '这是最新评论',
        likedCount: 1),
    const SourceComment(
        commentId: 'c-9',
        userId: 9,
        nickname: '我',
        content: '我之前的评论',
        likedCount: 0),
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
  Future<SourceComment?> postComment(int songId, String content) async {
    if (failPost) throw Exception('模拟发送失败');
    final created = SourceComment(
      commentId: 'c${nextId++}',
      userId: 9,
      nickname: '我',
      content: content,
      timeMs: DateTime.now().millisecondsSinceEpoch,
    );
    latest.insert(0, created);
    return created;
  }

  @override
  Future<void> deleteComment(int songId, String commentId) async {
    if (failDelete) throw Exception('模拟撤回失败');
    deleted.add(commentId);
    latest.removeWhere((e) => e.commentId == commentId);
    hot.removeWhere((e) => e.commentId == commentId);
  }

  @override
  @override
  bool supports(String capability) => true;

  dynamic noSuchMethod(Invocation invocation) => null;
}

void main() {
  testWidgets('评论区：热门/最新可切换，发送成功与失败都有可见反馈', (tester) async {
    final api = _CommentSource();
    final auth = AuthController(api)
      ..profile = const UserProfile(
          userId: 9, nickname: '我', avatarUrl: '', vipType: 0);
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

    // 默认最新模式：只显示最新列表；模式切换是官方 TabBar 胶囊，不再使用 SegmentedButton。
    expect(find.byKey(const ValueKey('comments-mode-latest')), findsOneWidget);
    expect(find.byKey(const ValueKey('comments-mode-hot')), findsOneWidget);
    expect(
      find.byWidgetPredicate((w) => w is SegmentedButton),
      findsNothing,
    );
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('comments-mode-toggle')),
        matching: find.byType(TabBar),
      ),
      findsOneWidget,
    );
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

    // 不再常显「撤回」按钮：自己/别人的评论元信息行都没有常驻入口。
    expect(find.byKey(const ValueKey('comment-withdraw-c-9')), findsNothing);
    expect(find.byKey(const ValueKey('comment-withdraw-c100')), findsNothing);

    // 长按别人的评论：官方式操作卡含复制/分享/回复，但绝不出现删除。
    await tester.longPress(find.text('这是最新评论'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('comment-action-copy')), findsOneWidget);
    expect(find.byKey(const ValueKey('comment-action-share')), findsOneWidget);
    expect(find.byKey(const ValueKey('comment-action-reply')), findsOneWidget);
    expect(find.byKey(const ValueKey('comment-action-delete')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('comment-action-reply')));
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(find.byType(TextField)).controller!.text,
        startsWith('回复 @最新用户：'));
    await tester.enterText(find.byType(TextField), '');
    await tester.pump();

    // 长按自己的评论：多出删除；确认后调用 deleteComment，列表移除并提示已删除。
    await tester.longPress(find.text('新发的评论'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('comment-action-copy')), findsOneWidget);
    expect(find.byKey(const ValueKey('comment-action-share')), findsOneWidget);
    expect(find.byKey(const ValueKey('comment-action-reply')), findsOneWidget);
    expect(find.byKey(const ValueKey('comment-action-delete')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('comment-action-delete')));
    await tester.pumpAndSettle();
    expect(find.text('删除评论'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('comment-withdraw-confirm')));
    await tester.pumpAndSettle();
    expect(api.deleted, contains('c100'));
    expect(find.text('新发的评论'), findsNothing);
    expect(find.text('评论已删除'), findsOneWidget);

    // 删除失败：评论保留，并在面板内显示错误提示。
    api.failDelete = true;
    await tester.longPress(find.text('我之前的评论'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('comment-action-delete')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('comment-withdraw-confirm')));
    await tester.pumpAndSettle();
    expect(find.textContaining('模拟撤回失败'), findsOneWidget);
    expect(find.text('我之前的评论'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
