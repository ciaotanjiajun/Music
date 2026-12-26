import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../framework/ipc/json_rpc.dart';
import '../framework/source/music_source.dart';
import '../framework/source/source_exception.dart';
import 'mini_player.dart';
import 'adaptive.dart';
import 'page_chrome.dart';
import 'pull_refresh.dart';
import 'source_image.dart';
import 'touch_feedback.dart';

/// 当前音源是否声明了对应的社交列表能力。
///
/// 能力标记由插件在 `@capabilities` 中精确声明（`user.follows` /
/// `user.followers` / `user.events`）；插件升级前按未支持处理，宁可隐藏入口或
/// 显示不支持提示，也不把占位空数组伪装成真实空态。
bool sourceSupportsFollows(MusicSource api) => api.supports('user.follows');
bool sourceSupportsFollowers(MusicSource api) => api.supports('user.followers');
bool sourceSupportsEvents(MusicSource api) => api.supports('user.events');

/// “我的关注”页：列出关注的人。
class FollowsPage extends StatelessWidget {
  const FollowsPage({
    super.key,
    required this.uid,
    this.expectedCount = 0,
  });

  final int uid;

  /// 账号资料里显示的关注数。接口成功返回空数组时用来区分「真的没有关注」
  /// 与「接口失败/插件未实现却返回空」。
  final int expectedCount;

  @override
  Widget build(BuildContext context) => _SocialUserListPage(
        pageKey: 'follows',
        title: '我的关注',
        noun: '关注',
        capability: 'user.follows',
        emptyText: '还没有关注任何人',
        failureTitle: '暂时拉不到关注列表',
        unsupportedText: '当前音源暂不支持查看关注',
        uid: uid,
        expectedCount: expectedCount,
        loader: (api) => api.userFollows(uid, limit: 100),
      );
}

/// “我的粉丝”页。
class FollowersPage extends StatelessWidget {
  const FollowersPage({
    super.key,
    required this.uid,
    this.expectedCount = 0,
  });

  final int uid;
  final int expectedCount;

  @override
  Widget build(BuildContext context) => _SocialUserListPage(
        pageKey: 'followers',
        title: '我的粉丝',
        noun: '粉丝',
        capability: 'user.followers',
        emptyText: '还没有粉丝',
        failureTitle: '暂时拉不到粉丝列表',
        unsupportedText: '当前音源暂不支持查看粉丝',
        uid: uid,
        expectedCount: expectedCount,
        loader: (api) => api.userFollowers(uid, limit: 100),
      );
}

/// “我的动态”页。
class UserEventsPage extends StatelessWidget {
  const UserEventsPage({
    super.key,
    required this.uid,
    this.expectedCount = 0,
  });

  final int uid;
  final int expectedCount;

  @override
  Widget build(BuildContext context) => _SocialEventsPage(
        uid: uid,
        expectedCount: expectedCount,
      );
}

class _SocialUserListPage extends StatefulWidget {
  const _SocialUserListPage({
    required this.pageKey,
    required this.title,
    required this.noun,
    required this.capability,
    required this.emptyText,
    required this.failureTitle,
    required this.unsupportedText,
    required this.uid,
    required this.expectedCount,
    required this.loader,
  });

  final String pageKey;
  final String title;
  final String noun;
  final String capability;
  final String emptyText;
  final String failureTitle;
  final String unsupportedText;
  final int uid;
  final int expectedCount;
  final Future<List<SourceUserInfo>> Function(MusicSource api) loader;

  @override
  State<_SocialUserListPage> createState() => _SocialUserListPageState();
}

class _SocialUserListPageState extends State<_SocialUserListPage> {
  List<SourceUserInfo> _items = const [];
  bool _loading = true;
  String? _error;
  String? _errorDetail;
  final _refreshGate = RefreshGate();

  Future<void> _onRefresh() => _refreshGate.run(() async {
        final api = context.read<MusicSource>();
        if (!api.supports(widget.capability)) return;
        try {
          final list = await widget.loader(api);
          if (!mounted) return;
          if (list.isEmpty && widget.expectedCount > 0) {
            if (_items.isNotEmpty) {
              showRefreshFailure(context, widget.failureTitle);
              return;
            }
            final detail =
                '账号资料显示${widget.noun} ${widget.expectedCount} 人，但接口返回空列表';
            setState(() {
              _items = const [];
              _error = widget.failureTitle;
              _errorDetail = detail;
            });
            return;
          }
          setState(() {
            _items = list;
            _error = null;
            _errorDetail = null;
          });
        } catch (e) {
          if (!mounted) return;
          if (_items.isNotEmpty) {
            showRefreshFailure(context, _mapError(e));
          } else {
            setState(() {
              _items = const [];
              _error = _mapError(e);
              _errorDetail = null;
            });
          }
        }
      });

  @override
  void initState() {
    super.initState();
    _load();
  }

  String _mapError(Object e) {
    final raw = e is SourceException ? e.message.trim() : e.toString().trim();
    final code = e is SourceException ? e.code : null;
    final lower = raw.toLowerCase();
    if (code == RpcErrorCode.notSupported ||
        raw.contains('不支持') ||
        lower.contains('not support') ||
        lower.contains('method not found') ||
        lower.contains('未实现')) {
      return widget.unsupportedText;
    }
    if (code == RpcErrorCode.notLoggedIn ||
        raw.contains('未登录') ||
        raw.contains('需要登录') ||
        raw.contains('登录已过期') ||
        raw.contains('登录失效') ||
        (raw.toLowerCase().contains('cookie') &&
            (raw.contains('失效') || raw.contains('过期')))) {
      return '登录状态已失效，请重新登录后再查看${widget.noun}';
    }
    return raw.isEmpty ? '加载${widget.noun}失败，请重试' : '加载${widget.noun}失败：$raw';
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
      _errorDetail = null;
    });
    final api = context.read<MusicSource>();
    if (!api.supports(widget.capability)) {
      debugPrint(
          '[SocialPage:${widget.pageKey}] uid=${widget.uid} 当前音源 ${api.id} 未声明 ${widget.capability} 能力');
      if (!mounted) return;
      setState(() {
        _items = const [];
        _error = widget.unsupportedText;
        _errorDetail = null;
        _loading = false;
      });
      return;
    }
    try {
      final list = await widget.loader(api);
      if (!mounted) return;
      if (list.isEmpty && widget.expectedCount > 0) {
        final detail =
            '账号资料显示${widget.noun} ${widget.expectedCount} 人，但接口返回空列表';
        debugPrint(
            '[SocialPage:${widget.pageKey}] uid=${widget.uid} ${widget.failureTitle}：$detail source=${api.id}');
        setState(() {
          _items = const [];
          _error = widget.failureTitle;
          _errorDetail = detail;
          _loading = false;
        });
        return;
      }
      if (list.isEmpty) {
        debugPrint(
            '[SocialPage:${widget.pageKey}] uid=${widget.uid} 接口返回空列表且资料计数为 0，展示空态 source=${api.id}');
      }
      setState(() {
        _items = list;
        _loading = false;
      });
    } catch (e, st) {
      if (!mounted) return;
      final message = _mapError(e);
      debugPrint(
          '[SocialPage:${widget.pageKey}] uid=${widget.uid} 加载失败 source=${api.id}: $e\n$st');
      setState(() {
        _items = const [];
        _error = message;
        _errorDetail = null;
        _loading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      bottomNavigationBar: const PushedMiniPlayerBar(),
      appBar: AppBar(title: Text(widget.title)),
      body: _loading
          ? RefreshableStateView(
              refreshKey: ValueKey('${widget.pageKey}-refresh'),
              onRefresh: _onRefresh,
              child: const Center(child: CircularProgressIndicator()),
            )
          : _error != null
              ? _SocialStateView(
                  pageKey: widget.pageKey,
                  icon: Icons.cloud_off_rounded,
                  title: _error!,
                  detail: _errorDetail,
                  onRefresh: _onRefresh,
                  action: FilledButton.icon(
                    key: ValueKey('${widget.pageKey}-retry'),
                    onPressed: TouchFeedback.onTap(_load),
                    icon: const Icon(Icons.refresh_rounded, size: 18),
                    label: const Text('重试'),
                  ),
                )
              : _items.isEmpty
                  ? _SocialStateView(
                      pageKey: widget.pageKey,
                      icon: Icons.people_outline_rounded,
                      title: widget.emptyText,
                      onRefresh: _onRefresh,
                    )
                  : _SocialUserListView(items: _items, onRefresh: _onRefresh),
    );
  }
}

class _SocialUserListView extends StatelessWidget {
  const _SocialUserListView({required this.items, required this.onRefresh});

  final List<SourceUserInfo> items;
  final Future<void> Function() onRefresh;

  @override
  Widget build(BuildContext context) {
    final density = AppDensity.of(context);
    return RefreshIndicator(
      onRefresh: onRefresh,
      child: ListView.separated(
        padding: EdgeInsets.fromLTRB(density.pageGutter, 8, density.pageGutter,
            pageBottomInset(context, 24)),
        physics: const AlwaysScrollableScrollPhysics(),
        itemCount: items.length,
        separatorBuilder: (_, __) => SizedBox(height: density.isDesktop ? 2 : 4),
        itemBuilder: (context, i) => _SocialUserTile(user: items[i]),
      ),
    );
  }
}

class _SocialUserTile extends StatelessWidget {
  const _SocialUserTile({required this.user});

  final SourceUserInfo user;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final density = AppDensity.of(context);
    final sign = user.signature.trim();
    final tile = ListTile(
      hoverColor: scheme.surfaceContainerHighest.withValues(alpha: 0.45),
      focusColor: scheme.primary.withValues(alpha: 0.14),
      mouseCursor: SystemMouseCursors.click,
      leading: avatarImage(
        user.avatarUrl,
        size: density.isDesktop ? 38 : 44,
        backgroundColor: scheme.surfaceContainerHighest,
        iconColor: scheme.onSurfaceVariant,
      ),
      title: Text(user.nickname,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(fontSize: density.isDesktop ? 13.5 : null)),
      subtitle: sign.isEmpty
          ? null
          : Text(sign,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: density.isDesktop ? 11.5 : null)),
      trailing: const Icon(Icons.chevron_right_rounded),
      onTap: TouchFeedback.onTap(() => _showUserDetail(context, user)),
    );
    return AdaptiveContextMenuRegion(
      itemsBuilder: (_) => [
        PopupMenuItem<Object?>(
          value: 'detail',
          onTap: () => _showUserDetail(context, user),
          child: const Text('查看用户资料'),
        ),
      ],
      child: tile,
    );
  }

  void _showUserDetail(BuildContext context, SourceUserInfo f) {
    final sign = f.signature.trim();
    final stats = <String>[
      if (f.follows > 0) '关注 ${f.follows}',
      if (f.followeds > 0) '粉丝 ${f.followeds}',
    ];
    final hasContent = sign.isNotEmpty || stats.isNotEmpty;
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(f.nickname),
        content: hasContent
            ? Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (sign.isNotEmpty) Text('签名：$sign'),
                  if (stats.isNotEmpty)
                    Padding(
                      padding: EdgeInsets.only(top: sign.isNotEmpty ? 6 : 0),
                      child: Text(stats.join(' | ')),
                    ),
                ],
              )
            : null,
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx), child: const Text('关闭')),
        ],
      ),
    );
  }
}

class _SocialEventsPage extends StatefulWidget {
  const _SocialEventsPage({required this.uid, required this.expectedCount});

  final int uid;
  final int expectedCount;

  @override
  State<_SocialEventsPage> createState() => _SocialEventsPageState();
}

class _SocialEventsPageState extends State<_SocialEventsPage> {
  List<SourceEvent> _items = const [];
  bool _loading = true;
  String? _error;
  String? _errorDetail;
  final _refreshGate = RefreshGate();

  Future<void> _onRefresh() => _refreshGate.run(() async {
        final api = context.read<MusicSource>();
        if (!api.supports('user.events')) return;
        try {
          final list = await api.userEvents(widget.uid, limit: 100);
          if (!mounted) return;
          if (list.isEmpty && widget.expectedCount > 0) {
            if (_items.isNotEmpty) {
              showRefreshFailure(context, '暂时拉不到动态');
              return;
            }
            final detail = '账号资料显示动态 ${widget.expectedCount} 条，但接口返回空列表';
            setState(() {
              _items = const [];
              _error = '暂时拉不到动态';
              _errorDetail = detail;
            });
            return;
          }
          setState(() {
            _items = list;
            _error = null;
            _errorDetail = null;
          });
        } catch (e) {
          if (!mounted) return;
          if (_items.isNotEmpty) {
            showRefreshFailure(context, _mapError(e));
          } else {
            setState(() {
              _items = const [];
              _error = _mapError(e);
              _errorDetail = null;
            });
          }
        }
      });

  @override
  void initState() {
    super.initState();
    _load();
  }

  String _mapError(Object e) {
    final raw = e is SourceException ? e.message.trim() : e.toString().trim();
    final code = e is SourceException ? e.code : null;
    final lower = raw.toLowerCase();
    if (code == RpcErrorCode.notSupported ||
        raw.contains('不支持') ||
        lower.contains('not support') ||
        lower.contains('method not found') ||
        lower.contains('未实现')) {
      return '当前音源暂不支持查看动态';
    }
    if (code == RpcErrorCode.notLoggedIn ||
        raw.contains('未登录') ||
        raw.contains('需要登录') ||
        raw.contains('登录已过期') ||
        raw.contains('登录失效') ||
        (raw.toLowerCase().contains('cookie') &&
            (raw.contains('失效') || raw.contains('过期')))) {
      return '登录状态已失效，请重新登录后再查看动态';
    }
    return raw.isEmpty ? '加载动态失败，请重试' : '加载动态失败：$raw';
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
      _errorDetail = null;
    });
    final api = context.read<MusicSource>();
    if (!api.supports('user.events')) {
      debugPrint(
          '[SocialPage:events] uid=${widget.uid} 当前音源 ${api.id} 未声明 user.events 能力');
      if (!mounted) return;
      setState(() {
        _items = const [];
        _error = '当前音源暂不支持查看动态';
        _errorDetail = null;
        _loading = false;
      });
      return;
    }
    try {
      final list = await api.userEvents(widget.uid, limit: 100);
      if (!mounted) return;
      if (list.isEmpty && widget.expectedCount > 0) {
        final detail = '账号资料显示动态 ${widget.expectedCount} 条，但接口返回空列表';
        debugPrint(
            '[SocialPage:events] uid=${widget.uid} 暂时拉不到动态：$detail source=${api.id}');
        setState(() {
          _items = const [];
          _error = '暂时拉不到动态';
          _errorDetail = detail;
          _loading = false;
        });
        return;
      }
      if (list.isEmpty) {
        debugPrint(
            '[SocialPage:events] uid=${widget.uid} 接口返回空列表且资料计数为 0，展示空态 source=${api.id}');
      }
      setState(() {
        _items = list;
        _loading = false;
      });
    } catch (e, st) {
      if (!mounted) return;
      final message = _mapError(e);
      debugPrint(
          '[SocialPage:events] uid=${widget.uid} 加载失败 source=${api.id}: $e\n$st');
      setState(() {
        _items = const [];
        _error = message;
        _errorDetail = null;
        _loading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      bottomNavigationBar: const PushedMiniPlayerBar(),
      appBar: AppBar(title: const Text('我的动态')),
      body: _loading
          ? RefreshableStateView(
              refreshKey: const ValueKey('events-refresh'),
              onRefresh: _onRefresh,
              child: const Center(child: CircularProgressIndicator()),
            )
          : _error != null
              ? _SocialStateView(
                  pageKey: 'events',
                  icon: Icons.cloud_off_rounded,
                  title: _error!,
                  detail: _errorDetail,
                  onRefresh: _onRefresh,
                  action: FilledButton.icon(
                    key: const ValueKey('events-retry'),
                    onPressed: TouchFeedback.onTap(_load),
                    icon: const Icon(Icons.refresh_rounded, size: 18),
                    label: const Text('重试'),
                  ),
                )
              : _items.isEmpty
                  ? _SocialStateView(
                      pageKey: 'events',
                      icon: Icons.dynamic_feed_outlined,
                      title: '还没有动态',
                      onRefresh: _onRefresh,
                    )
                  : RefreshIndicator(
                      onRefresh: _onRefresh,
                      child: ListView.separated(
                        padding: EdgeInsets.fromLTRB(
                            16, 8, 16, pageBottomInset(context, 24)),
                        physics: const AlwaysScrollableScrollPhysics(),
                        itemCount: _items.length,
                        separatorBuilder: (_, __) => const SizedBox(height: 10),
                        itemBuilder: (context, i) =>
                            _EventCard(event: _items[i], index: i),
                      ),
                    ),
    );
  }
}

class _EventCard extends StatelessWidget {
  const _EventCard({required this.event, required this.index});

  final SourceEvent event;
  final int index;

  String _formatTime(int ms) {
    if (ms <= 0) return '';
    final t = DateTime.fromMillisecondsSinceEpoch(ms);
    String two(int v) => v.toString().padLeft(2, '0');
    return '${t.year}-${two(t.month)}-${two(t.day)} '
        '${two(t.hour)}:${two(t.minute)}';
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final time = _formatTime(event.timeMs);
    final text = event.text.trim();
    final images = event.imageUrls.where((e) => e.trim().isNotEmpty).toList();
    return Card(
      key: ValueKey('user-event-$index'),
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (time.isNotEmpty)
              Text(
                time,
                key: ValueKey('user-event-time-$index'),
                style: TextStyle(
                    fontSize: 11.5,
                    color: scheme.onSurfaceVariant,
                    fontWeight: FontWeight.w600),
              ),
            if (text.isNotEmpty) ...[
              if (time.isNotEmpty) const SizedBox(height: 6),
              Text(text,
                  key: ValueKey('user-event-text-$index'),
                  style: const TextStyle(fontSize: 14, height: 1.45)),
            ],
            if (images.isNotEmpty) ...[
              const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (var j = 0; j < images.length; j++)
                    ClipRRect(
                      key: ValueKey('user-event-image-$index-$j'),
                      borderRadius: BorderRadius.circular(10),
                      child: sourceImage(
                        images[j],
                        width: 96,
                        height: 96,
                        fit: BoxFit.cover,
                        errorBuilder: (_, __, ___) => Container(
                          width: 96,
                          height: 96,
                          color: scheme.surfaceContainerHighest,
                          alignment: Alignment.center,
                          child: Icon(Icons.image_outlined,
                              color: scheme.onSurfaceVariant),
                        ),
                      ),
                    ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// 加载失败 / 空态共用的居中可下拉刷新布局。
class _SocialStateView extends StatelessWidget {
  const _SocialStateView({
    required this.pageKey,
    required this.icon,
    required this.title,
    this.detail,
    required this.onRefresh,
    this.action,
  });

  final String pageKey;
  final IconData icon;
  final String title;
  final String? detail;
  final Future<void> Function() onRefresh;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return RefreshIndicator(
      onRefresh: onRefresh,
      child: LayoutBuilder(
        builder: (context, constraints) => SingleChildScrollView(
          physics: const AlwaysScrollableScrollPhysics(),
          child: ConstrainedBox(
            constraints: BoxConstraints(minHeight: constraints.maxHeight),
            child: Center(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(icon, size: 44, color: scheme.onSurfaceVariant),
                    const SizedBox(height: 12),
                    Text(
                      title,
                      key: ValueKey('$pageKey-error'),
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                          fontSize: 15, fontWeight: FontWeight.w600),
                    ),
                    if (detail != null) ...[
                      const SizedBox(height: 6),
                      Text(
                        detail!,
                        key: ValueKey('$pageKey-error-detail'),
                        textAlign: TextAlign.center,
                        style: TextStyle(
                            fontSize: 12.5,
                            height: 1.4,
                            color: scheme.onSurfaceVariant),
                      ),
                    ],
                    if (action != null) ...[
                      const SizedBox(height: 14),
                      action!,
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
