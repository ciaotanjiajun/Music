import 'dart:math' as math;

import 'source_image.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../framework/ipc/json_rpc.dart';
import '../framework/source/music_source.dart';
import '../state/auth_controller.dart';
import 'login_page.dart';

/// 歌曲评论区：热门评论 + 最新评论，滑到底自动加载更多。
class CommentsSheet extends StatefulWidget {
  const CommentsSheet({super.key, required this.songId, required this.title});

  final int songId;
  final String title;

  static void show(BuildContext context, int songId, String title) {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Theme.of(context).colorScheme.surfaceContainerHigh,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
      ),
      builder: (_) => CommentsSheet(songId: songId, title: title),
    );
  }

  @override
  State<CommentsSheet> createState() => _CommentsSheetState();
}

class _CommentsSheetState extends State<CommentsSheet> {
  final _scroll = ScrollController();
  final _input = TextEditingController();
  final List<SourceComment> _comments = [];
  List<SourceComment> _hot = [];
  int _total = 0;
  int _offset = 0;
  bool _loading = true;
  bool _loadingMore = false;
  bool _sending = false;

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_onScroll);
    _load();
  }

  @override
  void dispose() {
    _scroll.dispose();
    _input.dispose();
    super.dispose();
  }

  void _openLogin() {
    Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => const LoginPage()),
    );
  }

  Future<void> _submit() async {
    if (_sending) return;
    final text = _input.text.trim();
    if (text.isEmpty) return;
    final api = context.read<MusicSource>();
    final profile = context.read<AuthController>().profile;
    FocusScope.of(context).unfocus();
    setState(() => _sending = true);
    try {
      await api.postComment(widget.songId, text);
      if (!mounted) return;
      _input.clear();
      setState(() {
        _sending = false;
        _total += 1;
        _comments.insert(
          0,
          SourceComment(
            userId: profile?.userId ?? 0,
            nickname: profile?.nickname ?? '我',
            avatarUrl: profile?.avatarUrl ?? '',
            content: text,
            timeMs: DateTime.now().millisecondsSinceEpoch,
          ),
        );
        _offset = _comments.length;
      });
      // 再从服务端刷新一次，拿到真实楼层/时间与所在位置；失败则保留本地乐观插入。
      try {
        final page = await api.comments(widget.songId);
        if (!mounted) return;
        setState(() {
          _hot = page.hot;
          if (page.items.isNotEmpty) {
            _comments
              ..clear()
              ..addAll(page.items);
            _offset = _comments.length;
          }
          if (page.total > 0) _total = page.total;
        });
      } catch (_) {}
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('评论已发布')),
      );
    } catch (e) {
      if (!mounted) return;
      setState(() => _sending = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(_postErrorText(e))),
      );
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

  void _onScroll() {
    if (_loadingMore ||
        !_scroll.hasClients ||
        _scroll.position.pixels < _scroll.position.maxScrollExtent - 300) {
      return;
    }
    if (_comments.length >= _total && _total > 0) return;
    _loadMore();
  }

  Future<void> _load() async {
    try {
      final api = context.read<MusicSource>();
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
      final api = context.read<MusicSource>();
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
    final loggedIn = context.watch<AuthController>().isLoggedIn;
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
                padding: const EdgeInsets.fromLTRB(20, 8, 8, 8),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        _total > 0 ? '评论（$_total）' : '评论 · ${widget.title}',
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
              Expanded(
                child: _loading
                    ? const Center(child: CircularProgressIndicator())
                    : ListView(
                        controller: _scroll,
                        padding: const EdgeInsets.fromLTRB(20, 4, 20, 32),
                        children: [
                          if (_hot.isNotEmpty) ...[
                            Text('热门评论',
                                style: TextStyle(
                                    color: scheme.primary,
                                    fontWeight: FontWeight.w700)),
                            const SizedBox(height: 8),
                            for (final c in _hot) _commentTile(c),
                            const SizedBox(height: 20),
                          ],
                          Text('最新评论',
                              style: TextStyle(
                                  color: scheme.primary,
                                  fontWeight: FontWeight.w700)),
                          const SizedBox(height: 8),
                          if (_comments.isEmpty && _hot.isEmpty)
                            Padding(
                              padding: const EdgeInsets.all(32),
                              child: Center(
                                child: Text('还没有评论，来抢沙发～',
                                    style: TextStyle(
                                        color: scheme.onSurfaceVariant)),
                              ),
                            ),
                          for (final c in _comments) _commentTile(c),
                          if (_loadingMore)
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
                        readOnly: !loggedIn || _sending,
                        minLines: 1,
                        maxLines: 4,
                        maxLength: 140,
                        keyboardType: TextInputType.multiline,
                        textInputAction: TextInputAction.newline,
                        onTap: () {
                          if (!loggedIn) _openLogin();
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
                          hintText: loggedIn ? '说点什么…' : '登录后发表评论',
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

  Widget _commentTile(SourceComment c) {
    final scheme = Theme.of(context).colorScheme;
    final nick = c.nickname;
    final avatar = c.avatarUrl;
    final userId = c.userId;
    final content = c.content;
    final liked = c.likedCount;
    final timeMs = c.timeMs;
    final ipLoc = c.ipLocation;
    final dt = timeMs > 0 ? DateTime.fromMillisecondsSinceEpoch(timeMs) : null;
    final timeText = dt == null
        ? ''
        : '${dt.year}-${dt.month.toString().padLeft(2, '0')}-${dt.day.toString().padLeft(2, '0')}';
    void openUser() => showUserInfo(context,
        userId: userId, nickname: nick, avatarUrl: avatar);
    return Padding(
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
              child:
                  Icon(Icons.person, size: 20, color: scheme.onSurfaceVariant),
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
                    if (timeText.isNotEmpty)
                      Text('$timeText${ipLoc.isNotEmpty ? ' · $ipLoc' : ''}',
                          style: TextStyle(
                              color: scheme.onSurfaceVariant, fontSize: 11)),
                    const Spacer(),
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
    );
  }
}

/// 打开某位用户的资料卡片（评论区点击头像/昵称时调用）。
void showUserInfo(BuildContext context,
    {required int userId,
    required String nickname,
    required String avatarUrl}) {
  showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Theme.of(context).colorScheme.surfaceContainerHigh,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
    ),
    builder: (_) => _UserInfoSheet(
        userId: userId, nickname: nickname, avatarUrl: avatarUrl),
  );
}

class _UserInfoSheet extends StatefulWidget {
  const _UserInfoSheet(
      {required this.userId, required this.nickname, required this.avatarUrl});
  final int userId;
  final String nickname;
  final String avatarUrl;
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
      final api = context.read<MusicSource>();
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
