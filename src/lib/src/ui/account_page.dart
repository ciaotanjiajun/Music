import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import 'source_image.dart';
import '../framework/source/music_source.dart';
import '../models/models.dart';
import '../state/auth_controller.dart';
import '../utils/region_codes.dart';
import 'follows_page.dart';
import 'page_chrome.dart';

/// 账号信息页（PC / 横屏样式）：左「资料」右「最近在听」两栏，
/// 顶部为头像 / 昵称 / 等级 / 关注统计横向铺开，适配宽屏。
/// 窄窗口（< 840）自动改为竖向堆叠，防止文字被挤成竖排。
class AccountPage extends StatefulWidget {
  const AccountPage({super.key});

  @override
  State<AccountPage> createState() => _AccountPageState();
}

class _AccountPageState extends State<AccountPage> {
  SourceUserInfo? _detail;
  SourceUserLevel? _level;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final auth = context.read<AuthController>();
    final uid = auth.profile?.userId ?? 0;
    if (uid == 0) {
      if (mounted) setState(() => _loading = false);
      return;
    }
    final api = context.read<MusicSource>();
    final results = await Future.wait<Object?>([
      api.userDetail(uid).catchError((_) => const SourceUserInfo()),
      api.userLevel().catchError((_) => const SourceUserLevel()),
    ]);
    if (mounted) {
      setState(() {
        _detail = results[0] as SourceUserInfo;
        _level = results[1] as SourceUserLevel;
        _loading = false;
      });
    }
  }

  // ------------------------------------------------------------ 小工具

  static String _formatBirthday(int ms) {
    if (ms <= 0) return '-';
    final dt = DateTime.fromMillisecondsSinceEpoch(ms);
    final m = dt.month.toString().padLeft(2, '0');
    final d = dt.day.toString().padLeft(2, '0');
    return '${dt.year}-$m-$d';
  }

  static String _region(int province, int city) {
    final p = province.toString().padLeft(6, '0');
    final c = city.toString().padLeft(6, '0');
    final pName = kProvinceNames[p.substring(0, 2)] ?? '';
    final cName = kCityNames[c.substring(0, 4)] ?? '';
    if (pName.isEmpty && cName.isEmpty) return '-';
    if (cName.isEmpty || cName == '市辖区') return pName;
    return '$pName · $cName';
  }

  @override
  Widget build(BuildContext context) {
    final auth = context.watch<AuthController>();
    final profile = auth.profile;
    final phase = auth.phase;
    // 离线时资料拿不到是「暂时确认不了」，不是「你被登出了」——文案必须区分开。
    final nameText =
        profile?.nickname ?? (phase == AuthPhase.offline ? '离线' : '未登录');
    final detail = _detail ?? const SourceUserInfo();
    final level = _level ?? const SourceUserLevel();

    final int follows = detail.follows;
    final int followeds = detail.followeds;
    final int eventCount = detail.eventCount;
    final recent = detail.recentSongs;

    return Scaffold(
      appBar: AppBar(title: const Text('账号信息')),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : LayoutBuilder(builder: (context, constraints) {
              final wide = constraints.maxWidth >= 840;
              return SingleChildScrollView(
                padding: EdgeInsets.fromLTRB(
                    24, 24, 24, pageBottomInset(context, 24)),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.center,
                      children: [
                        avatarImage(
                          profile?.avatarUrl ?? '',
                          size: 92,
                          iconSize: 46,
                          iconColor:
                              Theme.of(context).colorScheme.onSurfaceVariant,
                          backgroundColor: Theme.of(context)
                              .colorScheme
                              .surfaceContainerHighest,
                        ),
                        const SizedBox(width: 24),
                        Expanded(
                          flex: 3,
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  Flexible(
                                    child: Text(nameText,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: const TextStyle(
                                            fontSize: 26,
                                            fontWeight: FontWeight.w800)),
                                  ),
                                  const SizedBox(width: 12),
                                  Container(
                                    padding: const EdgeInsets.symmetric(
                                        horizontal: 12, vertical: 5),
                                    decoration: BoxDecoration(
                                      color:
                                          Theme.of(context).colorScheme.primary,
                                      borderRadius: BorderRadius.circular(20),
                                    ),
                                    child: Text('Lv.${level.level}',
                                        style: TextStyle(
                                            fontWeight: FontWeight.w800,
                                            color: Theme.of(context)
                                                .colorScheme
                                                .onPrimary)),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 8),
                              Text(
                                detail.signature.isEmpty
                                    ? '这个人很酷，什么都没写'
                                    : detail.signature,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                    color: Theme.of(context)
                                        .colorScheme
                                        .onSurfaceVariant),
                              ),
                              const SizedBox(height: 14),
                              Row(
                                children: [
                                  Expanded(
                                    child: ClipRRect(
                                      borderRadius: BorderRadius.circular(6),
                                      child: LinearProgressIndicator(
                                        value: level.progress
                                            .clamp(0, 1)
                                            .toDouble(),
                                        minHeight: 6,
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 14),
                                  Text('听歌量 ${level.listenSongs}',
                                      style: const TextStyle(
                                          fontWeight: FontWeight.w700)),
                                ],
                              ),
                              const SizedBox(height: 6),
                              Text(
                                level.nextPlayCount > level.listenSongs
                                    ? '再听 ${level.nextPlayCount - level.listenSongs} 首可升级'
                                    : '听歌等级',
                                style: TextStyle(
                                    fontSize: 12,
                                    color: Theme.of(context)
                                        .colorScheme
                                        .onSurfaceVariant),
                              ),
                            ],
                          ),
                        ),
                        if (wide) ...[
                          const SizedBox(width: 28),
                          _statsRow(follows, followeds, eventCount,
                              profile?.userId ?? 0,
                              fill: false),
                        ],
                      ],
                    ),
                    if (!wide) ...[
                      const SizedBox(height: 16),
                      _statsRow(
                          follows, followeds, eventCount, profile?.userId ?? 0,
                          fill: true),
                    ],
                    const SizedBox(height: 24),
                    if (wide) ...[
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.baseline,
                        textBaseline: TextBaseline.alphabetic,
                        children: const [
                          Expanded(
                            flex: 2,
                            child: Text('基本资料',
                                style: TextStyle(
                                    fontSize: 16, fontWeight: FontWeight.w800)),
                          ),
                          SizedBox(width: 20),
                          Expanded(
                            flex: 3,
                            child: Text('最近在听',
                                style: TextStyle(
                                    fontSize: 16, fontWeight: FontWeight.w800)),
                          ),
                        ],
                      ),
                      const SizedBox(height: 12),
                      IntrinsicHeight(
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Expanded(
                              flex: 2,
                              child: _profileCard(detail, profile?.userId ?? 0),
                            ),
                            const SizedBox(width: 20),
                            Expanded(
                              flex: 3,
                              child: recent.isEmpty
                                  ? Center(
                                      child: Text('暂无记录',
                                          style: TextStyle(
                                              color: Theme.of(context)
                                                  .colorScheme
                                                  .onSurfaceVariant)),
                                    )
                                  : Column(
                                      children: [
                                        for (int r = 0;
                                            r < (recent.length / 3).ceil();
                                            r++) ...[
                                          if (r > 0) const SizedBox(height: 12),
                                          Expanded(
                                            child: Row(
                                              crossAxisAlignment:
                                                  CrossAxisAlignment.stretch,
                                              children: [
                                                for (int c = 0; c < 3; c++) ...[
                                                  if (c > 0)
                                                    const SizedBox(width: 12),
                                                  Expanded(
                                                    child: (r * 3 + c) <
                                                            recent.length
                                                        ? _songTile(
                                                            recent[r * 3 + c])
                                                        : const SizedBox
                                                            .shrink(),
                                                  ),
                                                ],
                                              ],
                                            ),
                                          ),
                                        ],
                                      ],
                                    ),
                            ),
                          ],
                        ),
                      ),
                    ] else ...[
                      const Text('基本资料',
                          style: TextStyle(
                              fontSize: 16, fontWeight: FontWeight.w800)),
                      const SizedBox(height: 12),
                      _profileCard(detail, profile?.userId ?? 0),
                      const SizedBox(height: 20),
                      const Text('最近在听',
                          style: TextStyle(
                              fontSize: 16, fontWeight: FontWeight.w800)),
                      const SizedBox(height: 12),
                      if (recent.isEmpty)
                        Center(
                          child: Padding(
                            padding: const EdgeInsets.symmetric(vertical: 24),
                            child: Text('暂无记录',
                                style: TextStyle(
                                    color: Theme.of(context)
                                        .colorScheme
                                        .onSurfaceVariant)),
                          ),
                        )
                      else
                        _recentGrid(recent,
                            columns: constraints.maxWidth >= 560 ? 3 : 2),
                    ],
                    const SizedBox(height: 16),
                    OutlinedButton.icon(
                      onPressed: _confirmLogout,
                      icon: const Icon(Icons.logout_rounded),
                      label: const Text('退出登录'),
                    ),
                  ],
                ),
              );
            }),
    );
  }

  /// 关注 / 粉丝 / 动态 三个统计块。fill=true 时均分整行宽度（窄屏用）。
  Widget _statsRow(int follows, int followeds, int eventCount, int uid,
      {required bool fill}) {
    final blocks = [
      _statBlock('关注', follows, tappable: true, fill: fill, onTap: () {
        Navigator.push(
          context,
          MaterialPageRoute(builder: (_) => FollowsPage(uid: uid)),
        );
      }),
      _statBlock('粉丝', followeds, fill: fill),
      _statBlock('动态', eventCount, fill: fill),
    ];
    if (!fill) {
      return Row(children: [
        blocks[0],
        const SizedBox(width: 12),
        blocks[1],
        const SizedBox(width: 12),
        blocks[2],
      ]);
    }
    return Row(children: [
      Expanded(child: blocks[0]),
      const SizedBox(width: 12),
      Expanded(child: blocks[1]),
      const SizedBox(width: 12),
      Expanded(child: blocks[2]),
    ]);
  }

  /// 「基本资料」卡片（宽/窄屏共用）。
  Widget _profileCard(SourceUserInfo detail, int uid) {
    return Card(
      margin: EdgeInsets.zero,
      child: Column(
        children: [
          _infoTile(Icons.badge_outlined, '账号 UID', '$uid'),
          _infoTile(
              Icons.cake_outlined, '生日', _formatBirthday(detail.birthdayMs)),
          _infoTile(Icons.place_outlined, '地区',
              _region(detail.province, detail.city)),
        ],
      ),
    );
  }

  /// 「最近在听」网格（窄屏用，columns 列自适应）。
  Widget _recentGrid(List<Song> recent, {required int columns}) {
    final rows = (recent.length / columns).ceil();
    return Column(
      children: [
        for (int r = 0; r < rows; r++) ...[
          if (r > 0) const SizedBox(height: 12),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              for (int c = 0; c < columns; c++) ...[
                if (c > 0) const SizedBox(width: 12),
                Expanded(
                  child: (r * columns + c) < recent.length
                      ? _songTile(recent[r * columns + c])
                      : const SizedBox.shrink(),
                ),
              ],
            ],
          ),
        ],
      ],
    );
  }

  Widget _songTile(Song s) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        children: [
          const Icon(Icons.music_note_rounded, size: 20),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Text(s.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontWeight: FontWeight.w600)),
                Text(s.artistText,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                        fontSize: 12,
                        color: Theme.of(context).colorScheme.onSurfaceVariant)),
              ],
            ),
          ),
        ],
      ),
    );
  }

  void _confirmLogout() {
    final auth = context.read<AuthController>();
    final profile = auth.profile;
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('退出登录'),
        content: Text('确定退出「${profile?.nickname ?? ''}」吗？'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx), child: const Text('取消')),
          FilledButton(
            onPressed: () {
              Navigator.pop(ctx);
              auth.logout();
              Navigator.pop(context);
            },
            child: const Text('退出'),
          ),
        ],
      ),
    );
  }

  Widget _statBlock(String label, int value,
      {bool tappable = false, VoidCallback? onTap, bool fill = false}) {
    return InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: tappable ? onTap : null,
      child: Container(
        width: fill ? null : 92,
        padding: const EdgeInsets.symmetric(vertical: 14, horizontal: 8),
        decoration: BoxDecoration(
          color: Theme.of(context).colorScheme.surfaceContainerLow,
          borderRadius: BorderRadius.circular(12),
        ),
        child: Column(
          children: [
            Text('$value',
                style:
                    const TextStyle(fontSize: 18, fontWeight: FontWeight.w800)),
            const SizedBox(height: 4),
            // 「关注 >」的箭头不参与宽度居中：让两字标签与上方数字保持同一中轴，
            // 箭头悬浮在标签右侧，避免整行被箭头挤得视觉偏左。
            Stack(
              clipBehavior: Clip.none,
              alignment: Alignment.center,
              children: [
                Text(label,
                    style: TextStyle(
                        fontSize: 12,
                        color: Theme.of(context).colorScheme.onSurfaceVariant)),
                if (tappable)
                  Positioned(
                    right: -15,
                    top: 0,
                    bottom: 0,
                    child: Transform.translate(
                      // Material chevron 字形光学中心略偏上：下移 1dp 对齐汉字视觉中线。
                      offset: const Offset(0, 1),
                      child: Center(
                        child: Icon(Icons.chevron_right_rounded,
                            size: 14,
                            color:
                                Theme.of(context).colorScheme.onSurfaceVariant),
                      ),
                    ),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _infoTile(IconData icon, String label, String value) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 13),
      child: Row(
        children: [
          Icon(icon, size: 20),
          const SizedBox(width: 12),
          Text(label),
          const SizedBox(width: 12),
          Expanded(
            child: Text(value,
                textAlign: TextAlign.end,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                    color: Theme.of(context).colorScheme.onSurfaceVariant)),
          ),
        ],
      ),
    );
  }
}
