import 'net_image.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../framework/source/music_source.dart';

/// “我的关注”页：列出关注的人。
class FollowsPage extends StatefulWidget {
  const FollowsPage({super.key, required this.uid});

  final int uid;

  @override
  State<FollowsPage> createState() => _FollowsPageState();
}

class _FollowsPageState extends State<FollowsPage> {
  List<dynamic> _follows = [];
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
      final res = await context.read<MusicSource>().raw('userFollows', {
        'uid': widget.uid,
        'limit': 100,
      });
      final list = res is List ? res : const [];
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
                        padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
                        itemCount: _follows.length,
                        separatorBuilder: (_, __) => const SizedBox(height: 4),
                        itemBuilder: (context, i) {
                          final f =
                              Map<String, dynamic>.from(_follows[i] as Map);
                          final name = (f['nickname'] ?? '').toString();
                          final avatar = (f['avatarUrl'] ?? '').toString();
                          final sign = (f['signature'] ?? '').toString();
                          return ListTile(
                            leading: CircleAvatar(
                              backgroundImage:
                                  avatar.isNotEmpty ? ncmImageProvider(avatar) : null,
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
                                    Text(
                                        '关注 ${(f['follows'] as num?)?.toInt() ?? 0}'
                                        ' · 粉丝 ${(f['followeds'] as num?)?.toInt() ?? 0}'),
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

