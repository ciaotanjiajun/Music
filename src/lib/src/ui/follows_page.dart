import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import 'source_image.dart';
import '../framework/source/music_source.dart';
import 'page_chrome.dart';

/// “我的关注”页：列出关注的人。
class FollowsPage extends StatefulWidget {
  const FollowsPage({super.key, required this.uid});

  final int uid;

  @override
  State<FollowsPage> createState() => _FollowsPageState();
}

class _FollowsPageState extends State<FollowsPage> {
  List<SourceUserInfo> _follows = [];
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final list =
          await context.read<MusicSource>().userFollows(widget.uid, limit: 100);
      if (mounted) _follows = list;
    } catch (e) {
      if (mounted) _error = '加载失败：$e';
    }
    if (mounted) setState(() => _loading = false);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('我的关注')),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _error != null
              ? Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(_error!),
                      const SizedBox(height: 12),
                      FilledButton(onPressed: _load, child: const Text('重试')),
                    ],
                  ),
                )
              : _follows.isEmpty
                  ? const Center(child: Text('还没有关注任何人'))
                  : RefreshIndicator(
                      onRefresh: _load,
                      child: ListView.separated(
                        padding: EdgeInsets.fromLTRB(
                            16, 8, 16, pageBottomInset(context, 24)),
                        itemCount: _follows.length,
                        separatorBuilder: (_, __) => const SizedBox(height: 4),
                        itemBuilder: (context, i) {
                          final f = _follows[i];
                          final name = f.nickname;
                          final avatar = f.avatarUrl;
                          final sign = f.signature;
                          return ListTile(
                            leading: CircleAvatar(
                              backgroundImage: avatar.isNotEmpty
                                  ? sourceImageProvider(avatar)
                                  : null,
                              child: avatar.isNotEmpty
                                  ? null
                                  : const Icon(Icons.person),
                            ),
                            title: Text(name,
                                maxLines: 1, overflow: TextOverflow.ellipsis),
                            subtitle: Text(sign,
                                maxLines: 1, overflow: TextOverflow.ellipsis),
                            trailing: const Icon(Icons.chevron_right_rounded),
                            onTap: () => showDialog<void>(
                              context: context,
                              builder: (ctx) => AlertDialog(
                                title: Text(name),
                                content: Column(
                                  mainAxisSize: MainAxisSize.min,
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text('签名：${sign.isEmpty ? '无' : sign}'),
                                    Text('关注 ${f.follows} | 粉丝 ${f.followeds}'),
                                  ],
                                ),
                                actions: [
                                  TextButton(
                                      onPressed: () => Navigator.pop(ctx),
                                      child: const Text('关闭')),
                                ],
                              ),
                            ),
                          );
                        },
                      ),
                    ),
    );
  }
}
