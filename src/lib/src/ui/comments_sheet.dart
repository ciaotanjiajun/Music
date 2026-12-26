import 'dart:async';
import 'dart:io' show Platform;
import 'dart:math' as math;

import 'source_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../framework/ipc/json_rpc.dart';
import '../framework/source/music_source.dart';
import '../state/auth_controller.dart';
import 'auth_route.dart';
import 'motion.dart';
import 'song_source_route.dart';
import 'adaptive.dart';
import 'touch_feedback.dart';

/// 歌曲评论区：热门评论 + 最新评论，滑到底自动加载更多。
class CommentsSheet extends StatefulWidget {
  const CommentsSheet({
    super.key,
    required this.songId,
    required this.title,
    this.source,
    this.sourceId = '',
  });

  final int songId;
  final String title;

  /// 指定发起方的在线源；多插件并存时避免模态路由落回全局 active 源。
  final MusicSource? source;

  /// 歌曲所属插件 id；未显式传 [source] 时按它路由。
  final String sourceId;

  static void show(BuildContext context, int songId, String title,
      {MusicSource? source, String sourceId = ''}) {
    final resolved = source ??
        resolveSongSourceIdOrNull(context, songId, sourceId, action: '评论');
    showAdaptiveSheet<void>(
      context: context,
      isScrollControlled: true,
      desktopScrollable: false,
      desktopSidePanel: true,
      desktopMaxWidth: 480,
      backgroundColor: Theme.of(context).colorScheme.surfaceContainerHigh,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
      ),
      builder: (_) => CommentsSheet(
        songId: songId,
        title: title,
        source: resolved,
        sourceId: sourceId,
      ),
    );
  }

  @override
  State<CommentsSheet> createState() => _CommentsSheetState();
}

class _CommentsSheetState extends State<CommentsSheet> {
  final _scroll = ScrollController();
  final _input = TextEditingController();
  final _inputFocus = FocusNode();

  MusicSource _api(BuildContext context) =>
      widget.source ??
      resolveSongSourceId(context, widget.songId, widget.sourceId,
          action: '评论');
  final List<SourceComment> _comments = [];
  List<SourceComment> _hot = [];
  int _total = 0;
  int _offset = 0;
  bool _loading = true;
  bool _loadingMore = false;
  bool _sending = false;
  final Set<String> _withdrawing = <String>{};
  _CommentMode _mode = _CommentMode.latest;
  String? _feedback;
  bool _feedbackError = false;
  Timer? _feedbackTimer;

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_onScroll);
    _load();
  }

  @override
  void dispose() {
    _feedbackTimer?.cancel();
    _scroll.dispose();
    _input.dispose();
    _inputFocus.dispose();
    super.dispose();
  }

  void _showFeedback(String message, {bool error = false}) {
    _feedbackTimer?.cancel();
    if (!mounted) return;
    setState(() {
      _feedback = message;
      _feedbackError = error;
    });
    _feedbackTimer = Timer(
      Duration(milliseconds: error ? 4200 : 2800),
      () {
        if (mounted) setState(() => _feedback = null);
      },
    );
  }

  Future<void> _refreshAfterPost(SourceComment optimistic) async {
    try {
      final api = _api(context);
      final page = await api.comments(widget.songId);
      if (!mounted) return;
      setState(() {
        _hot = page.hot;
        final merged = [...page.items];
        final exists = merged.any((c) =>
            c.userId == optimistic.userId && c.content == optimistic.content);
        if (!exists) merged.insert(0, optimistic);
        _comments
          ..clear()
          ..addAll(merged);
        _offset = _comments.length;
        if (page.total > 0) _total = page.total;
      });
    } catch (_) {
      // 刷新失败保留本地乐观插入，不抹掉用户刚发出去的评论。
    }
  }

  void _openLogin() {
    openLoginForAuth(context, context.read<AuthController>());
  }

  Future<void> _submit() async {
    if (_sending) return;
    final text = _input.text.trim();
    if (text.isEmpty) return;
    final api = _api(context);
    if (!api.supports('comment')) {
      _showFeedback('当前音源仅支持浏览评论');
      return;
    }
    final profile = context.read<AuthController>().profile;
    FocusScope.of(context).unfocus();
    _feedbackTimer?.cancel();
    setState(() {
      _sending = true;
      _feedback = null;
    });
    try {
      final posted = await api.postComment(widget.songId, text);
      if (!mounted) return;
      final optimistic = SourceComment(
        commentId: posted?.commentId ?? '',
        userId: posted != null && posted.userId > 0
            ? posted.userId
            : (profile?.userId ?? 0),
        nickname: posted != null &&
                posted.nickname.isNotEmpty &&
                posted.nickname != '匿名用户'
            ? posted.nickname
            : (profile?.nickname ?? '我'),
        avatarUrl: posted != null && posted.avatarUrl.isNotEmpty
            ? posted.avatarUrl
            : (profile?.avatarUrl ?? ''),
        content:
            posted != null && posted.content.isNotEmpty ? posted.content : text,
        ipLocation: posted?.ipLocation ?? '',
        likedCount: posted?.likedCount ?? 0,
        timeMs: posted != null && posted.timeMs > 0
            ? posted.timeMs
            : DateTime.now().millisecondsSinceEpoch,
      );
      _input.clear();
      setState(() {
        _sending = false;
        _mode = _CommentMode.latest;
        _total += 1;
        _comments.insert(0, optimistic);
        _offset = _comments.length;
      });
      _showFeedback('评论发布成功');
      // 服务端刷新放到后台：提示先出现，失败也不影响本地已发出的评论。
      unawaited(_refreshAfterPost(optimistic));
    } catch (e) {
      if (!mounted) return;
      setState(() => _sending = false);
      _showFeedback(_postErrorText(e), error: true);
    }
  }

  String _postErrorText(Object e) {
    if (e is RpcException) {
      if (e.code == RpcErrorCode.methodNotFound ||
          e.message.contains('comments.add')) {
        return '当前网易云插件版本过旧，暂不支持发表评论，请先更新插件后重试';
      }
      if (e.isNotLoggedIn) return '请先登录网易云账号后再发表评论';
      if (e.code == RpcErrorCode.rateLimited) return '操作太频繁，请稍后再试';
      if (e.message.trim().isNotEmpty) return e.message;
    }
    final text = e.toString().trim();
    return text.isEmpty ? '发布失败，请重试' : text;
  }

  String _deleteErrorText(Object e) {
    if (e is RpcException) {
      if (e.code == RpcErrorCode.methodNotFound ||
          e.message.contains('comments.delete')) {
        return '当前网易云插件版本过旧，暂不支持撤回评论，请先更新插件后重试';
      }
      if (e.isNotLoggedIn) return '请先登录网易云账号后再撤回评论';
      if (e.code == RpcErrorCode.rateLimited) return '操作太频繁，请稍后再试';
      if (e.message.trim().isNotEmpty) return e.message;
    }
    final text = e.toString().trim();
    return text.isEmpty ? '撤回失败，请重试' : text;
  }

  Future<void> _withdraw(SourceComment c) async {
    if (c.commentId.isEmpty || _withdrawing.contains(c.commentId)) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('删除评论'),
        content: const Text('删除后这条评论会从歌曲下移除\n且无法恢复。'),
        actions: [
          TextButton(
            onPressed: TouchFeedback.onTap(
                () => Navigator.of(ctx).pop(false)),
            child: const Text('取消'),
          ),
          FilledButton(
            key: const ValueKey('comment-withdraw-confirm'),
            onPressed: TouchFeedback.onTap(
                () => Navigator.of(ctx).pop(true),
                haptic: TouchHaptic.heavy),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    final api = _api(context);
    setState(() => _withdrawing.add(c.commentId));
    try {
      await api.deleteComment(widget.songId, c.commentId);
      if (!mounted) return;
      setState(() {
        _withdrawing.remove(c.commentId);
        _comments.removeWhere((e) => e.commentId == c.commentId);
        _hot.removeWhere((e) => e.commentId == c.commentId);
        _total = math.max(0, _total - 1);
        _offset = _comments.length;
      });
      _showFeedback('评论已删除');
    } catch (e) {
      if (!mounted) return;
      setState(() => _withdrawing.remove(c.commentId));
      _showFeedback(_deleteErrorText(e), error: true);
    }
  }

  /// 长按评论弹出官方样式操作卡：复制 / 分享 / 回复 / 删除（仅自己）。
  Future<void> _showCommentActions(SourceComment c, bool own) async {
    final scheme = Theme.of(context).colorScheme;
    final busy = _withdrawing.contains(c.commentId);
    final action = await showAdaptiveSheet<String>(
      context: context,
      backgroundColor: Colors.transparent,
      elevation: 0,
      builder: (ctx) {
        Widget item(String id, IconData icon, String label,
            {bool destructive = false, bool enabled = true}) {
          final color = destructive ? scheme.error : scheme.onSurface;
          return Expanded(
            child: InkWell(
              key: ValueKey('comment-action-$id'),
              borderRadius: BorderRadius.circular(16),
              onTap: enabled ? () => Navigator.of(ctx).pop(id) : null,
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 10),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(icon,
                        size: 24,
                        color: enabled ? color : color.withValues(alpha: 0.35)),
                    const SizedBox(height: 6),
                    Text(
                      label,
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w500,
                        color: enabled ? color : color.withValues(alpha: 0.35),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          );
        }

        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(24, 0, 24, 18),
            child: Material(
              color: scheme.surfaceContainerHigh,
              elevation: 2,
              shadowColor: Colors.black.withValues(alpha: 0.18),
              borderRadius: BorderRadius.circular(20),
              clipBehavior: Clip.antiAlias,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
                child: Row(
                  children: [
                    item('copy', Icons.copy_rounded, '复制'),
                    item('share', Icons.ios_share_rounded, '分享'),
                    item('reply', Icons.reply_rounded, '回复'),
                    if (own)
                      item('delete', Icons.delete_outline_rounded, '删除',
                          destructive: true, enabled: !busy),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
    if (!mounted || action == null) return;
    if (action == 'copy') {
      await Clipboard.setData(ClipboardData(text: c.content));
      if (mounted) _showFeedback('已复制评论内容');
    } else if (action == 'share') {
      final text = '「${widget.title}」 | ${c.nickname}：${c.content}';
      var shared = false;
      if (Platform.isAndroid) {
        try {
          const channel = MethodChannel('music/platform');
          shared =
              await channel.invokeMethod<bool>('shareText', {'text': text}) ??
                  false;
        } catch (_) {
          shared = false;
        }
      }
      if (!shared) {
        await Clipboard.setData(ClipboardData(text: text));
      }
      if (mounted) {
        _showFeedback(shared ? '已打开系统分享' : '分享内容已复制，可粘贴发送');
      }
    } else if (action == 'reply') {
      _startReply(c);
    } else if (action == 'delete') {
      await _withdraw(c);
    }
  }

  void _startReply(SourceComment c) {
    if (!_api(context).supports('comment')) {
      _showFeedback('当前音源仅支持浏览评论');
      return;
    }
    if (!context.read<AuthController>().isLoggedIn) {
      _openLogin();
      return;
    }
    final prefix = '回复 @${c.nickname}：';
    var rest = _input.text;
    if (rest.startsWith('回复 @')) {
      final idx = rest.indexOf('：');
      if (idx >= 0 && idx + 1 <= rest.length) rest = rest.substring(idx + 1);
    }
    final next = '$prefix$rest';
    _input.value = TextEditingValue(
      text: next,
      selection: TextSelection.collapsed(offset: next.length),
    );
    _inputFocus.requestFocus();
    setState(() {});
  }

  void _onScroll() {
    if (_mode != _CommentMode.latest ||
        _loadingMore ||
        !_scroll.hasClients ||
        _scroll.position.pixels < _scroll.position.maxScrollExtent - 300) {
      return;
    }
    if (_comments.length >= _total && _total > 0) return;
    _loadMore();
  }

  Future<void> _load() async {
    try {
      final api = _api(context);
      final page = await api.comments(widget.songId);
      if (!mounted) return;
      setState(() {
        _hot = page.hot;
        _comments
          ..clear()
          ..addAll(page.items);
        _total = page.total;
        _offset = _comments.length;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _loading = false);
    }
  }

  Future<void> _loadMore() async {
    setState(() => _loadingMore = true);
    try {
      final api = _api(context);
      final page = await api.comments(widget.songId, offset: _offset);
      if (!mounted) return;
      setState(() {
        _comments.addAll(page.items);
        _offset = _comments.length;
        _loadingMore = false;
      });
    } catch (_) {
      if (mounted) setState(() => _loadingMore = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final media = MediaQuery.of(context);
    final inset = media.viewInsets.bottom;
    final sheetH =
        math.min(media.size.height * 0.82, (media.size.height - inset) * 0.95);
    final auth = context.watch<AuthController>();
    final api = _api(context);
    final canComment = api.supports('comment');
    final loggedIn = canComment && auth.isLoggedIn;
    final myId = auth.profile?.userId ?? 0;
    final canSend = loggedIn && !_sending && _input.text.trim().isNotEmpty;
    return Padding(
      padding: EdgeInsets.only(bottom: inset),
      child: SizedBox(
        height: sheetH,
        child: SafeArea(
          top: false,
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 8, 8, 4),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        _total > 0 ? '评论 | $_total' : '评论 | ${widget.title}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                            fontSize: 18, fontWeight: FontWeight.w800),
                      ),
                    ),
                    IconButton(
                      onPressed: () => Navigator.of(context).maybePop(),
                      icon: const Icon(Icons.close_rounded),
                    ),
                  ],
                ),
              ),
              _modeToggle(scheme),
              Expanded(
                child: _loading
                    ? const Center(child: CircularProgressIndicator())
                    : Builder(
                        builder: (context) {
                          final items =
                              _mode == _CommentMode.hot ? _hot : _comments;
                          if (items.isEmpty) {
                            return Center(
                              child: Padding(
                                padding: const EdgeInsets.all(32),
                                child: Text(
                                  _mode == _CommentMode.hot
                                      ? '还没有热门评论'
                                      : '还没有评论，来抢沙发～',
                                  style:
                                      TextStyle(color: scheme.onSurfaceVariant),
                                ),
                              ),
                            );
                          }
                          return ListView(
                            controller: _scroll,
                            padding: const EdgeInsets.fromLTRB(20, 4, 20, 32),
                            children: [
                              for (final c in items) _commentTile(c, myId),
                              if (_mode == _CommentMode.latest && _loadingMore)
                                const Padding(
                                  padding: EdgeInsets.all(16),
                                  child: Center(
                                      child: SizedBox(
                                          width: 20,
                                          height: 20,
                                          child: CircularProgressIndicator(
                                              strokeWidth: 2))),
                                ),
                            ],
                          );
                        },
                      ),
              ),
              AnimatedSize(
                duration: AppMotion.smallState,
                curve: AppCurve.decelerate,
                child: _feedback == null
                    ? const SizedBox(width: double.infinity)
                    : Padding(
                        padding: const EdgeInsets.fromLTRB(16, 6, 12, 0),
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 12, vertical: 9),
                          decoration: BoxDecoration(
                            color: _feedbackError
                                ? scheme.errorContainer
                                : scheme.secondaryContainer,
                            borderRadius: BorderRadius.circular(12),
                          ),
                          child: Row(
                            children: [
                              Icon(
                                _feedbackError
                                    ? Icons.error_outline_rounded
                                    : Icons.check_circle_outline_rounded,
                                size: 18,
                                color: _feedbackError
                                    ? scheme.onErrorContainer
                                    : scheme.onSecondaryContainer,
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  _feedback!,
                                  style: TextStyle(
                                    fontSize: 12.5,
                                    fontWeight: FontWeight.w600,
                                    color: _feedbackError
                                        ? scheme.onErrorContainer
                                        : scheme.onSecondaryContainer,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
              ),
              Container(
                padding: const EdgeInsets.fromLTRB(16, 8, 12, 8),
                decoration: BoxDecoration(
                  border: Border(
                    top: BorderSide(
                      color: scheme.outlineVariant.withValues(alpha: 0.45),
                    ),
                  ),
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    Expanded(
                      child: TextField(
                        controller: _input,
                        focusNode: _inputFocus,
                        readOnly: !canComment || !loggedIn || _sending,
                        minLines: 1,
                        maxLines: 4,
                        maxLength: 140,
                        keyboardType: TextInputType.multiline,
                        textInputAction: TextInputAction.newline,
                        onTap: () {
                          if (!canComment) {
                            _showFeedback('当前音源仅支持浏览评论');
                          } else if (!loggedIn) {
                            _openLogin();
                          }
                        },
                        onChanged: (_) => setState(() {}),
                        buildCounter: (
                          context, {
                          required int currentLength,
                          required bool isFocused,
                          int? maxLength,
                        }) =>
                            currentLength >= 120
                                ? Text(
                                    '$currentLength/140',
                                    style: TextStyle(
                                      fontSize: 10,
                                      color: scheme.onSurfaceVariant,
                                    ),
                                  )
                                : null,
                        style: const TextStyle(fontSize: 14, height: 1.35),
                        decoration: InputDecoration(
                          hintText: !canComment
                              ? '当前音源仅支持浏览评论'
                              : (loggedIn ? '说点什么…' : '登录后发表评论'),
                          isDense: true,
                          filled: true,
                          fillColor: scheme.surfaceContainerHighest,
                          contentPadding: const EdgeInsets.symmetric(
                              horizontal: 14, vertical: 10),
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(20),
                            borderSide: BorderSide.none,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    IconButton.filled(
                      tooltip: '发布评论',
                      onPressed: canSend ? _submit : null,
                      icon: _sending
                          ? const SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.send_rounded, size: 20),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _modeToggle(ColorScheme scheme) {
    return Container(
      margin: const EdgeInsets.fromLTRB(20, 0, 20, 8),
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(999),
      ),
      child: _CommentModeToggle(
        mode: _mode,
        onSelected: (mode) {
          if (_mode == mode) return;
          setState(() => _mode = mode);
          if (_scroll.hasClients) _scroll.jumpTo(0);
        },
      ),
    );
  }

  Widget _commentTile(SourceComment c, int myId) {
    final scheme = Theme.of(context).colorScheme;
    final nick = c.nickname;
    final avatar = c.avatarUrl;
    final userId = c.userId;
    final content = c.content;
    final liked = c.likedCount;
    final timeMs = c.timeMs;
    final ipLoc = c.ipLocation;
    final own = myId > 0 && userId == myId && c.commentId.isNotEmpty;
    final dt = timeMs > 0 ? DateTime.fromMillisecondsSinceEpoch(timeMs) : null;
    final timeText = dt == null
        ? ''
        : '${dt.year}-${dt.month.toString().padLeft(2, '0')}-${dt.day.toString().padLeft(2, '0')}';
    void openUser() => showUserInfo(context,
        userId: userId,
        nickname: nick,
        avatarUrl: avatar,
        source: widget.source ?? _api(context));
    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onLongPress: () => _showCommentActions(c, own),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 10),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            GestureDetector(
              onTap: openUser,
              child: CircleAvatar(
                radius: 18,
                backgroundColor: scheme.surfaceContainerHighest,
                foregroundImage:
                    avatar.isNotEmpty ? sourceImageProvider(avatar) : null,
                child: Icon(Icons.person,
                    size: 20, color: scheme.onSurfaceVariant),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  GestureDetector(
                    onTap: openUser,
                    child: Text(nick,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                            color: scheme.onSurfaceVariant,
                            fontSize: 13,
                            fontWeight: FontWeight.w600)),
                  ),
                  const SizedBox(height: 4),
                  Text(content,
                      style: TextStyle(
                          color: scheme.onSurface, fontSize: 14, height: 1.5)),
                  const SizedBox(height: 6),
                  Row(
                    children: [
                      Expanded(
                        child: timeText.isEmpty
                            ? const SizedBox.shrink()
                            : Text(
                                '$timeText${ipLoc.isNotEmpty ? ' | $ipLoc' : ''}',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                    color: scheme.onSurfaceVariant,
                                    fontSize: 11)),
                      ),
                      Icon(Icons.thumb_up_alt_outlined,
                          size: 14, color: scheme.onSurfaceVariant),
                      const SizedBox(width: 4),
                      Text(liked > 0 ? '$liked' : '',
                          style: TextStyle(
                              color: scheme.onSurfaceVariant, fontSize: 11)),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 打开某位用户的资料卡片（评论区点击头像/昵称时调用）。
void showUserInfo(BuildContext context,
    {required int userId,
    required String nickname,
    required String avatarUrl,
    MusicSource? source}) {
  showAdaptiveSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Theme.of(context).colorScheme.surfaceContainerHigh,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
    ),
    builder: (_) => _UserInfoSheet(
        userId: userId,
        nickname: nickname,
        avatarUrl: avatarUrl,
        source: source),
  );
}

class _UserInfoSheet extends StatefulWidget {
  const _UserInfoSheet(
      {required this.userId,
      required this.nickname,
      required this.avatarUrl,
      this.source});
  final int userId;
  final String nickname;
  final String avatarUrl;
  final MusicSource? source;
  @override
  State<_UserInfoSheet> createState() => _UserInfoSheetState();
}

class _UserInfoSheetState extends State<_UserInfoSheet> {
  SourceUserInfo? _profile;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    if (widget.userId <= 0) {
      if (mounted) setState(() => _loading = false);
      return;
    }
    try {
      final api = widget.source ?? context.read<MusicSource>();
      final p = await api.userDetail(widget.userId);
      if (!mounted) return;
      setState(() {
        _profile = p;
        _loading = false;
      });
    } catch (_) {
      if (mounted) setState(() => _loading = false);
    }
  }

  Widget _stat(String label, int value) {
    final scheme = Theme.of(context).colorScheme;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text('$value',
            style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800)),
        const SizedBox(height: 2),
        Text(label,
            style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant)),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final p = _profile;
    final nickname =
        p?.nickname.isNotEmpty == true ? p!.nickname : widget.nickname;
    final avatar =
        p?.avatarUrl.isNotEmpty == true ? p!.avatarUrl : widget.avatarUrl;
    final signature = p?.signature ?? '';
    final follows = p?.follows ?? 0;
    final followeds = p?.followeds ?? 0;
    final listenSongs = p?.listenSongs ?? 0;
    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 24, 24, 28),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              CircleAvatar(
                radius: 32,
                backgroundColor: scheme.surfaceContainerHighest,
                foregroundImage:
                    avatar.isNotEmpty ? sourceImageProvider(avatar) : null,
                child: const Icon(Icons.person, size: 32),
              ),
              const SizedBox(width: 16),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(nickname,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                            fontSize: 18, fontWeight: FontWeight.w800)),
                    const SizedBox(height: 4),
                    Text(signature.isEmpty ? '这个人很酷，什么都没写' : signature,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                            color: scheme.onSurfaceVariant, fontSize: 13)),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 20),
          if (_loading)
            const Center(
              child: Padding(
                padding: EdgeInsets.all(16),
                child: SizedBox(
                    width: 22,
                    height: 22,
                    child: CircularProgressIndicator(strokeWidth: 2)),
              ),
            )
          else
            Row(
              children: [
                _stat('关注', follows),
                const SizedBox(width: 28),
                _stat('粉丝', followeds),
                const SizedBox(width: 28),
                _stat('听歌', listenSongs),
              ],
            ),
          const SizedBox(height: 22),
          Align(
            alignment: Alignment.centerRight,
            child: FilledButton(
              onPressed: () => Navigator.of(context).maybePop(),
              child: const Text('关闭'),
            ),
          ),
        ],
      ),
    );
  }
}

class _CommentModeToggle extends StatefulWidget {
  const _CommentModeToggle({required this.mode, required this.onSelected});

  final _CommentMode mode;
  final ValueChanged<_CommentMode> onSelected;

  @override
  State<_CommentModeToggle> createState() => _CommentModeToggleState();
}

class _CommentModeToggleState extends State<_CommentModeToggle>
    with SingleTickerProviderStateMixin {
  late final AnimationController _anim;
  double _from = 0;
  double _to = 0;
  bool _disableAnimations = false;

  double _targetOf(_CommentMode mode) => mode == _CommentMode.hot ? 1.0 : 0.0;

  double get _current {
    final base = _from + (_to - _from) * AppCurve.decelerate.transform(_anim.value);
    return base.clamp(0.0, 1.0);
  }

  @override
  void initState() {
    super.initState();
    _anim = AnimationController(
      vsync: this,
      duration: AppMotion.smallState,
      value: 1.0,
    );
    _from = _to = _targetOf(widget.mode);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _disableAnimations = MediaQuery.maybeOf(context)?.disableAnimations ?? false;
    if (_disableAnimations) {
      _anim.stop();
      _anim.value = 1.0;
      _from = _to = _targetOf(widget.mode);
    }
  }

  @override
  void didUpdateWidget(covariant _CommentModeToggle oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.mode == oldWidget.mode) return;
    final target = _targetOf(widget.mode);
    if (_disableAnimations) {
      _anim.stop();
      _anim.value = 1.0;
      _from = _to = target;
      return;
    }
    final current = _current;
    _from = current;
    _to = target;
    _anim.forward(from: 0.0);
  }

  @override
  void dispose() {
    _anim.dispose();
    super.dispose();
  }

  Widget _pill(BuildContext context, ColorScheme scheme, String label,
      _CommentMode mode, String keyName, double highlight) {
    final style = TextStyle.lerp(
      TextStyle(
        fontSize: 13,
        fontWeight: FontWeight.w500,
        color: scheme.onSurfaceVariant,
      ),
      TextStyle(
        fontSize: 13,
        fontWeight: FontWeight.w700,
        color: scheme.onSurface,
      ),
      highlight.clamp(0.0, 1.0),
    )!;
    return Expanded(
      child: InkWell(
        key: ValueKey(keyName),
        borderRadius: BorderRadius.circular(999),
        // 白色滑块与文字高亮由同一进度驱动，禁用默认按压/splash 覆盖。
        overlayColor: selfDrawnSelectionOverlayWithFocus(
          scheme.primary.withValues(alpha: 0.14),
        ),
        splashFactory: NoSplash.splashFactory,
        splashColor: Colors.transparent,
        highlightColor: Colors.transparent,
        hoverColor: Colors.transparent,
        focusColor: scheme.primary.withValues(alpha: 0.14),
        onTap: () => widget.onSelected(mode),
        child: SizedBox(
          height: 34,
          child: Center(child: Text(label, style: style)),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return LayoutBuilder(
      builder: (context, constraints) {
        final slot = constraints.maxWidth / 2;
        return SizedBox(
          height: 34,
          child: AnimatedBuilder(
            animation: _anim,
            builder: (context, _) {
              final t = _disableAnimations ? _to : _current;
              final bgColor =
                  Color.lerp(Colors.transparent, scheme.surface, t)!;
              return Stack(
                children: [
                  Positioned(
                    left: slot * t,
                    top: 0,
                    bottom: 0,
                    width: slot,
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: bgColor,
                        borderRadius: BorderRadius.circular(999),
                        boxShadow: [
                          BoxShadow(
                            color: Colors.black.withValues(alpha: 0.08 * t),
                            blurRadius: 6,
                            offset: const Offset(0, 1),
                          ),
                        ],
                      ),
                    ),
                  ),
                  Row(
                    children: [
                      _pill(context, scheme, '最新', _CommentMode.latest,
                          'comments-mode-latest', 1 - t),
                      _pill(context, scheme, '热门', _CommentMode.hot,
                          'comments-mode-hot', t),
                    ],
                  ),
                ],
              );
            },
          ),
        );
      },
    );
  }
}

enum _CommentMode { latest, hot }
