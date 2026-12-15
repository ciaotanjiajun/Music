import 'net_image.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../framework/source/music_source.dart';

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
  final List<Map<String, dynamic>> _comments = [];
  List<Map<String, dynamic>> _hot = [];
  int _total = 0;
  int _offset = 0;
  bool _loading = true;
  bool _loadingMore = false;

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_onScroll);
    _load();
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  void _onScroll() {
    if (_loadingMore ||
        !_scroll.hasClients ||
        _scroll.position.pixels <
            _scroll.position.maxScrollExtent - 300) {
      return;
    }
    if (_comments.length >= _total && _total > 0) return;
    _loadMore();
  }

  Future<void> _load() async {
    try {
      final api = context.read<MusicSource>();
      final res = await api.raw('songComments', {'id': widget.songId});
      final json = res is Map
          ? Map<String, dynamic>.from(res)
          : <String, dynamic>{};
      if (!mounted) return;
      setState(() {
        _hot = ((json['hotComments'] as List?) ?? const [])
            .whereType<Map>()
            .map((e) => e.cast<String, dynamic>())
            .toList();
        _comments
          ..clear()
          ..addAll(((json['comments'] as List?) ?? const [])
              .whereType<Map>()
              .map((e) => e.cast<String, dynamic>()));
        _total = (json['total'] as int?) ?? 0;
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
      final res = await api.raw('songComments', {
        'id': widget.songId,
        'offset': _offset,
      });
      final json = res is Map
          ? Map<String, dynamic>.from(res)
          : <String, dynamic>{};
      if (!mounted) return;
      setState(() {
        _comments.addAll(((json['comments'] as List?) ?? const [])
            .whereType<Map>()
            .map((e) => e.cast<String, dynamic>()));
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
    return SizedBox(
      height: MediaQuery.of(context).size.height * 0.82,
      child: Column(
        children: [
          const SizedBox(height: 12),
          Container(
            width: 40,
            height: 4,
            decoration: BoxDecoration(
              color: scheme.outlineVariant,
              borderRadius: BorderRadius.circular(2),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 16, 8, 8),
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
                                style:
                                    TextStyle(color: scheme.onSurfaceVariant)),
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
        ],
      ),
    );
  }

  Widget _commentTile(Map<String, dynamic> c) {
    final scheme = Theme.of(context).colorScheme;
    final user = (c['user'] as Map?) ?? const {};
    final nick = (user['nickname'] ?? '匿名用户').toString();
    final avatar = (user['avatarUrl'] ?? '').toString();
    final userId = (user['userId'] as num?)?.toInt() ?? 0;
    final content = (c['content'] ?? '').toString();
    final liked = (c['likedCount'] as num?)?.toInt() ?? 0;
    final timeMs = (c['time'] as num?)?.toInt() ?? 0;
    final ipLoc = (c['ipLocation'] ?? '').toString();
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
                  avatar.isNotEmpty ? ncmImageProvider(avatar) : null,
              child: Icon(Icons.person, size: 20, color: scheme.onSurfaceVariant),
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
    {required int userId, required String nickname, required String avatarUrl}) {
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
  Map<String, dynamic>? _profile;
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
      final res = await api.raw('userDetail', {'uid': widget.userId});
      final detail = res is Map
          ? Map<String, dynamic>.from(res)
          : <String, dynamic>{};
      if (!mounted) return;
      final p = detail['profile'] is Map
          ? Map<String, dynamic>.from(detail['profile'] as Map)
          : <String, dynamic>{};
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
    final p = _profile ?? const <String, dynamic>{};
    final nickname = (p['nickname'] ?? widget.nickname).toString();
    final avatar = (p['avatarUrl'] ?? widget.avatarUrl).toString();
    final signature = (p['signature'] ?? '').toString();
    final follows = (p['follows'] as num?)?.toInt() ?? 0;
    final followeds = (p['followeds'] as num?)?.toInt() ?? 0;
    final listenSongs = (p['listenSongs'] as num?)?.toInt() ?? 0;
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
                    avatar.isNotEmpty ? ncmImageProvider(avatar) : null,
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

