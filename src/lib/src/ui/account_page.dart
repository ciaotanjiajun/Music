import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import 'source_image.dart';
import '../framework/source/music_source.dart';
import '../framework/source/source_exception.dart';
import '../models/models.dart';
import '../services/saved_cookie_store.dart';
import '../state/auth_controller.dart';
import '../state/player_controller.dart';
import 'mini_player.dart';
import '../utils/region_codes.dart';
import 'brand_mark.dart';
import 'follows_page.dart';
import 'page_chrome.dart';
import 'pull_refresh.dart';
import 'touch_feedback.dart';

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
  final _refreshGate = RefreshGate();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _ensureCookieOnOpen());
    _load();
  }

  /// 打开账号页时若当前已登录但仍没有有效已保存 Cookie，自动补保存一次并刷新卡片。
  Future<void> _ensureCookieOnOpen() async {
    if (!mounted) return;
    final auth = context.read<AuthController>();
    if (!auth.isLoggedIn) return;
    await auth.ensureCurrentAccountCookieSaved();
    _reloadSavedCookie();
  }

  void _reloadSavedCookie() {
    if (!mounted) return;
    setState(() {});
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

  Future<void> _onRefresh() => _refreshGate.run(() async {
        final auth = context.read<AuthController>();
        final api = context.read<MusicSource>();
        try {
          await auth.refreshProfile();
          final uid = auth.profile?.userId ?? 0;
          if (uid == 0) {
            throw const SourceException('当前未登录，无法刷新账号信息');
          }
          final results = await Future.wait<Object?>([
            api.userDetail(uid),
            api.userLevel(),
          ]);
          if (!mounted) return;
          setState(() {
            _detail = results[0] as SourceUserInfo;
            _level = results[1] as SourceUserLevel;
            _loading = false;
          });
          if (auth.cookieSaveError != null) {
            showRefreshFailure(context, '刷新失败：${auth.cookieSaveError}');
          }
        } on SourceException catch (e) {
          if (mounted) showRefreshFailure(context, '刷新失败：${e.message}');
        } catch (e) {
          if (mounted) showRefreshFailure(context, '刷新失败：$e');
        }
      });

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
    return '$pName | $cName';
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
    final canViewFollows = sourceSupportsFollows(auth.api);
    final canViewFollowers = sourceSupportsFollowers(auth.api);
    final canViewEvents = sourceSupportsEvents(auth.api);
    final hasAnyStat = canViewFollows || canViewFollowers || canViewEvents;

    return Scaffold(
      bottomNavigationBar: const PushedMiniPlayerBar(),
      appBar: AppBar(title: const Text('账号信息')),
      body: _loading
          ? RefreshableStateView(
              refreshKey: const ValueKey('account-refresh'),
              onRefresh: _onRefresh,
              child: const CircularProgressIndicator(),
            )
          : RefreshIndicator(
              key: const ValueKey('account-refresh'),
              onRefresh: _onRefresh,
              child: LayoutBuilder(builder: (context, constraints) {
                final wide = constraints.maxWidth >= 840;
                return SingleChildScrollView(
                  physics: const AlwaysScrollableScrollPhysics(),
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
                                        color: Theme.of(context)
                                            .colorScheme
                                            .primary,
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
                          if (wide && hasAnyStat) ...[
                            const SizedBox(width: 28),
                            _statsRow(follows, followeds, eventCount,
                                profile?.userId ?? 0,
                                fill: false,
                                canViewFollows: canViewFollows,
                                canViewFollowers: canViewFollowers,
                                canViewEvents: canViewEvents),
                          ],
                        ],
                      ),
                      if (!wide && hasAnyStat) ...[
                        const SizedBox(height: 16),
                        _statsRow(follows, followeds, eventCount,
                            profile?.userId ?? 0,
                            fill: true,
                            canViewFollows: canViewFollows,
                            canViewFollowers: canViewFollowers,
                            canViewEvents: canViewEvents),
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
                                      fontSize: 16,
                                      fontWeight: FontWeight.w800)),
                            ),
                            SizedBox(width: 20),
                            Expanded(
                              flex: 3,
                              child: Text('最近在听',
                                  style: TextStyle(
                                      fontSize: 16,
                                      fontWeight: FontWeight.w800)),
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
                                child:
                                    _profileCard(detail, profile?.userId ?? 0),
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
                                            if (r > 0)
                                              const SizedBox(height: 12),
                                            Expanded(
                                              child: Row(
                                                crossAxisAlignment:
                                                    CrossAxisAlignment.stretch,
                                                children: [
                                                  for (int c = 0;
                                                      c < 3;
                                                      c++) ...[
                                                    if (c > 0)
                                                      const SizedBox(width: 12),
                                                    Expanded(
                                                      child: (r * 3 + c) <
                                                              recent.length
                                                          ? _songTile(
                                                              recent[r * 3 + c],
                                                              recent)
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
                      const SizedBox(height: 20),
                      _cookieCard(auth),
                      const SizedBox(height: 16),
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 16),
                        child: _actionButton(
                          key: const ValueKey('logout-account'),
                          icon: Icons.logout_rounded,
                          label: '退出登录',
                          onPressed: auth.loading ? null : _confirmLogout,
                        ),
                      ),
                    ],
                  ),
                );
              }),
            ),
    );
  }

  /// 关注 / 粉丝 / 动态统计块：只有插件声明对应能力才展示，且都可点击进入
  /// 对应列表页；三项都不支持时整行不渲染。fill=true 时均分整行宽度（窄屏用）。
  Widget _statsRow(int follows, int followeds, int eventCount, int uid,
      {required bool fill,
      required bool canViewFollows,
      required bool canViewFollowers,
      required bool canViewEvents}) {
    final uidSafe =
        uid > 0 ? uid : (context.read<AuthController>().profile?.userId ?? 0);
    final blocks = <Widget>[
      if (canViewFollows)
        _statBlock(
          '关注',
          follows,
          tappable: true,
          fill: fill,
          onTap: () {
            final source = context.read<MusicSource>();
            Navigator.push(
              context,
              MaterialPageRoute(
                  builder: (_) => Provider<MusicSource>.value(
                        value: source,
                        child: FollowsPage(
                          uid: uidSafe,
                          expectedCount: follows,
                        ),
                      )),
            );
          },
        ),
      if (canViewFollowers)
        _statBlock(
          '粉丝',
          followeds,
          tappable: true,
          fill: fill,
          onTap: () {
            final source = context.read<MusicSource>();
            Navigator.push(
              context,
              MaterialPageRoute(
                  builder: (_) => Provider<MusicSource>.value(
                        value: source,
                        child: FollowersPage(
                          uid: uidSafe,
                          expectedCount: followeds,
                        ),
                      )),
            );
          },
        ),
      if (canViewEvents)
        _statBlock(
          '动态',
          eventCount,
          tappable: true,
          fill: fill,
          onTap: () {
            final source = context.read<MusicSource>();
            Navigator.push(
              context,
              MaterialPageRoute(
                  builder: (_) => Provider<MusicSource>.value(
                        value: source,
                        child: UserEventsPage(
                          uid: uidSafe,
                          expectedCount: eventCount,
                        ),
                      )),
            );
          },
        ),
    ];
    if (blocks.isEmpty) return const SizedBox.shrink();
    if (!fill) {
      return Row(mainAxisSize: MainAxisSize.min, children: [
        for (var i = 0; i < blocks.length; i++) ...[
          if (i > 0) const SizedBox(width: 12),
          blocks[i],
        ],
      ]);
    }
    return Row(children: [
      for (var i = 0; i < blocks.length; i++) ...[
        if (i > 0) const SizedBox(width: 12),
        Expanded(child: blocks[i]),
      ],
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
                      ? _songTile(recent[r * columns + c], recent)
                      : const SizedBox.shrink(),
                ),
              ],
            ],
          ),
        ],
      ],
    );
  }

  Widget _songTile(Song s, List<Song> queue) {
    return Material(
      color: Theme.of(context).colorScheme.surfaceContainerLow,
      borderRadius: BorderRadius.circular(12),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: TouchFeedback.onTap(() {
          final index = queue.indexWhere((e) => identical(e, s));
          context
              .read<PlayerController>()
              .playQueue(queue, index < 0 ? 0 : index);
        }),
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Row(
            children: [
              const BrandMarkMono(size: 20),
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
                            color: Theme.of(context)
                                .colorScheme
                                .onSurfaceVariant)),
                  ],
                ),
              ),
              Icon(Icons.play_arrow_rounded,
                  size: 20,
                  color: Theme.of(context).colorScheme.onSurfaceVariant),
            ],
          ),
        ),
      ),
    );
  }

  Widget _cookieCard(AuthController auth) {
    final saved = SavedCookieStore.load(auth.api.id);
    final scheme = Theme.of(context).colorScheme;
    final cookieButtons = _cookieButtons(auth, saved);
    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Icon(Icons.key_rounded, size: 20),
                const SizedBox(width: 10),
                const Expanded(
                  child: Text('已保存账号 Cookie',
                      style:
                          TextStyle(fontSize: 15, fontWeight: FontWeight.w800)),
                ),
                if (saved != null)
                  Text(
                    saved.nickname.isEmpty ? '已保存' : '已保存 · ${saved.nickname}',
                    style:
                        TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
                  ),
              ],
            ),
            if (auth.cookieSaveError != null) ...[
              const SizedBox(height: 10),
              Container(
                key: const ValueKey('cookie-save-error'),
                width: double.infinity,
                padding: const EdgeInsets.fromLTRB(10, 8, 6, 8),
                decoration: BoxDecoration(
                  color: scheme.errorContainer,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Row(
                  children: [
                    Icon(Icons.error_outline_rounded,
                        size: 18, color: scheme.onErrorContainer),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'Cookie 保存失败\n${auth.cookieSaveError}'.trim(),
                        style: TextStyle(
                            fontSize: 12.5,
                            height: 1.35,
                            color: scheme.onErrorContainer),
                      ),
                    ),
                    TextButton(
                      key: const ValueKey('retry-save-cookie'),
                      onPressed:
                          auth.loading ? null : () => _saveCurrentCookie(auth),
                      child: const Text('重试保存'),
                    ),
                  ],
                ),
              ),
            ],
            const SizedBox(height: 10),
            if (saved == null)
              Text(
                '尚未保存 Cookie\n登录成功后会自动保存当前账号 Cookie',
                style: TextStyle(
                    color: scheme.onSurfaceVariant,
                    fontSize: 12.5,
                    height: 1.35),
              )
            else ...[
              Text(
                maskCookie(saved.cookie),
                key: const ValueKey('saved-cookie-masked'),
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                    fontSize: 12.5, fontWeight: FontWeight.w600, height: 1.4),
              ),
              const SizedBox(height: 6),
              Text(
                '保存时间：${formatSavedCookieTime(saved.savedAt)}',
                key: const ValueKey('saved-cookie-time'),
                style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 12),
              ),
            ],
            const SizedBox(height: 12),
            Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (var i = 0; i < cookieButtons.length; i++) ...[
                  if (i > 0) const SizedBox(height: 10),
                  cookieButtons[i],
                ],
              ],
            ),
          ],
        ),
      ),
    );
  }

  /// 账号页操作按钮统一尺寸与左对齐：Cookie 卡片按钮和退出登录共用同一套
  /// 高度、圆角、水平内边距、图标尺寸与图标间距，文字占满剩余宽度且不溢出。
  ButtonStyle _accountActionStyle() {
    final shape =
        RoundedRectangleBorder(borderRadius: BorderRadius.circular(14));
    return ButtonStyle(
      minimumSize: const WidgetStatePropertyAll(Size.fromHeight(52)),
      padding: const WidgetStatePropertyAll(
          EdgeInsets.symmetric(horizontal: 20, vertical: 0)),
      shape: WidgetStatePropertyAll(shape),
      alignment: Alignment.centerLeft,
      iconSize: const WidgetStatePropertyAll(20),
      textStyle: const WidgetStatePropertyAll(
          TextStyle(fontSize: 14, fontWeight: FontWeight.w600, height: 1.2)),
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
    );
  }

  Widget _actionIcon(IconData icon) => Padding(
        padding: const EdgeInsets.only(right: 4),
        child: Icon(icon, size: 20),
      );

  Widget _actionLabel(String label) => FittedBox(
        fit: BoxFit.scaleDown,
        alignment: Alignment.centerLeft,
        child: Text(
          label,
          maxLines: 1,
          softWrap: false,
        ),
      );

  Widget _actionButton({
    Key? key,
    required IconData icon,
    required String label,
    required VoidCallback? onPressed,
    bool tonal = false,
  }) {
    final style = _accountActionStyle();
    final button = tonal
        ? FilledButton.tonalIcon(
            key: key,
            style: style,
            onPressed: onPressed,
            icon: _actionIcon(icon),
            label: _actionLabel(label),
          )
        : OutlinedButton.icon(
            key: key,
            style: style,
            onPressed: onPressed,
            icon: _actionIcon(icon),
            label: _actionLabel(label),
          );
    return SizedBox(width: double.infinity, height: 52, child: button);
  }

  /// Cookie 卡片的操作按钮：每个按钮外层占满整行，统一高度、圆角、内边距、
  /// 图标间距并左对齐，窄屏/宽屏都保持等宽且不裁切文字。
  List<Widget> _cookieButtons(AuthController auth, SavedCookie? saved) {
    return [
      _actionButton(
        key: const ValueKey('save-current-cookie'),
        icon: Icons.save_alt_rounded,
        label: '保存当前账号 Cookie',
        tonal: true,
        onPressed: auth.loading ? null : () => _saveCurrentCookie(auth),
      ),
      _actionButton(
        key: const ValueKey('export-cookie'),
        icon: Icons.ios_share_rounded,
        label: '导出 Cookie',
        onPressed: auth.loading ? null : () => _exportCookie(auth),
      ),
      if (saved != null) ...[
        _actionButton(
          key: const ValueKey('copy-saved-cookie'),
          icon: Icons.copy_rounded,
          label: '复制完整 Cookie',
          onPressed: () => _copyCookie(saved.cookie),
        ),
        _actionButton(
          key: const ValueKey('clear-saved-cookie'),
          icon: Icons.delete_outline_rounded,
          label: '清除已保存 Cookie',
          onPressed: () => _clearSavedCookie(auth),
        ),
      ],
    ];
  }

  Future<void> _saveCurrentCookie(AuthController auth) async {
    final ok = await auth.saveCurrentAccountCookie();
    if (!mounted) return;
    _reloadSavedCookie();
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(ok
          ? '已保存当前账号 Cookie'
          : (auth.cookieSaveError ?? auth.error ?? '保存 Cookie 失败')),
    ));
  }

  Future<void> _exportCookie(AuthController auth) async {
    try {
      final cookie = await auth.exportCookie();
      if (!mounted) return;
      await _copyCookie(cookie);
    } on SourceException catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(redactCookieText(e.message))));
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(redactCookieText('导出 Cookie 失败：$e'))));
    }
  }

  Future<void> _copyCookie(String cookie) async {
    try {
      await Clipboard.setData(ClipboardData(text: cookie));
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('已复制完整 Cookie')));
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('复制失败，请重试')));
    }
  }

  Future<void> _clearSavedCookie(AuthController auth) async {
    await SavedCookieStore.clear(auth.api.id);
    _reloadSavedCookie();
    if (!mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(const SnackBar(content: Text('已清除已保存 Cookie')));
  }

  void _confirmLogout() {
    final auth = context.read<AuthController>();
    final profile = auth.profile;
    final hasSavedCookie = SavedCookieStore.load(auth.api.id) != null;
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('退出登录'),
        content: Text(hasSavedCookie
            ? '确定退出「${profile?.nickname ?? ''}」吗？\n已保存的 Cookie 仍会保留，需要时可在账号页清除。'
            : '确定退出「${profile?.nickname ?? ''}」吗？'),
        actions: [
          TextButton(
              onPressed: TouchFeedback.onTap(() => Navigator.pop(ctx)),
              child: const Text('取消')),
          FilledButton(
            onPressed: TouchFeedback.onTap(() {
              Navigator.pop(ctx);
              auth.logout();
              Navigator.pop(context);
            }),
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
      onTap: tappable ? TouchFeedback.onTap(onTap) : null,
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
