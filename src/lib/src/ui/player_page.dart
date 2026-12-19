import 'dart:async';
import 'dart:io' as io;
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'source_image.dart';
import 'package:provider/provider.dart';

import '../library/ab_repeat.dart';
import '../library/lyric_font_size.dart';
import '../library/play_stats.dart';
import '../library/play_stats_service.dart';
import '../library/playback_speed.dart';
import '../library/lyric_offset.dart';
import '../library/next_preview.dart';
import '../models/models.dart';
import '../services/app_settings.dart';
import '../services/cover_resolver.dart';
import '../services/float_lyric_service.dart';
import '../state/auth_controller.dart';
import '../state/lyric_controller.dart';
import '../state/player_controller.dart';
import '../state/sleep_timer_controller.dart';
import '../utils/lrc_parser.dart';
import '../utils/quality_labels.dart';
import 'comments_sheet.dart';
import 'ab_repeat_sheet.dart';
import 'lyric_text.dart';
import 'like_button.dart';
import 'lyric_offset_sheet.dart';
import 'playback_speed_sheet.dart';
import 'volume_sheet.dart';
import 'queue_sheet.dart';
import 'song_artists_text.dart';
import 'song_sheets.dart';
import 'song_tags.dart';
import 'home_page.dart' show formatDuration;
import 'settings_subpages.dart';
import 'sleep_timer_sheet.dart';
import 'theme.dart' show AppCurve;
import 'tick.dart';

/// 封面兜底：部分接口的曲目不带封面（al.picUrl 为空），按 id 用
/// song/detail 补全并缓存；补全完成后 coverResolver 会触发界面重建。
String _coverOf(Song song) {
  if (song.coverUrl.isNotEmpty) return song.coverUrl;
  if (song.filePath == null && song.id > 0) {
    CoverResolver.instance.ensureCover(song.id);
    return CoverResolver.instance.coverFor(song.id) ?? '';
  }
  return song.coverUrl;
}

/// 全屏播放页：横屏布局（左封面右歌词），Material 3 Expressive 风格。
class PlayerPage extends StatefulWidget {
  const PlayerPage({super.key});

  @override
  State<PlayerPage> createState() => _PlayerPageState();
}

class _PlayerPageState extends State<PlayerPage> with TickerProviderStateMixin {
  double _lyricExtent = lyricLineExtent(kLyricFontSizeDefault);

  int _lastLyricIdx = -1;
  final _lyricScroll = ScrollController();
  bool _coverBound = false;

  /// 播放位置高刷外推：just_audio 的 positionStream 在 Android 上约 5Hz 才
  /// emit 一次，直接驱动卡拉 OK 填充会出现明显「一段一段跳」。这里以真实
  /// 进度为锚点，在播放中按 vsync 用墙钟外推到 ~60Hz，仅通知监听该
  /// ValueNotifier 的小控件（进度条/单行歌词/歌词页当前行），不重建整页。
  final ValueNotifier<Duration> _pos = ValueNotifier(Duration.zero);

  /// 进入完整歌词页后，底层播放页已被 Offstage 盖住；给它一个冻结的位置
  /// 通知器，避免不可见的进度条/歌词条继续每帧重建。
  final ValueNotifier<Duration> _hiddenPos = ValueNotifier(Duration.zero);

  Ticker? _posTicker;
  PlayerController? _boundPlayer;
  StreamSubscription<Duration>? _rawPosSub;
  final Stopwatch _posClock = Stopwatch();
  Duration _anchorPos = Duration.zero;
  Duration _lastRawPos = Duration.zero;
  String? _lastSongKey;

  /// 手机端是否正处于沉浸歌词视图。直接在页面内切换前景层，
  /// 不 push 新路由；背景由播放页与歌词页共享，靠同一个控制器做上推/收起的
  /// 连续过渡，不再像两个互不相干的页面硬切。
  bool _showLyrics = false;
  late final AnimationController _lyricsAnim;

  @override
  void initState() {
    super.initState();
    _posTicker = createTicker(_onPositionTick);
    _lyricsAnim = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 420),
      reverseDuration: const Duration(milliseconds: 300),
    );
  }

  void _enterLyrics() {
    if (_showLyrics) return;
    _hiddenPos.value = _pos.value;
    setState(() => _showLyrics = true);
    _lyricsAnim.forward(from: _lyricsAnim.value);
  }

  void _exitLyrics() {
    if (!_showLyrics) return;
    _hiddenPos.value = _pos.value;
    setState(() => _showLyrics = false);
    _lyricsAnim.reverse();
  }

  void _bindPlayer() {
    final player = context.read<PlayerController>();
    if (identical(player, _boundPlayer)) return;
    _boundPlayer?.removeListener(_onPlaybackStateChanged);
    _rawPosSub?.cancel();
    _boundPlayer = player;
    player.addListener(_onPlaybackStateChanged);
    _rawPosSub = player.positionStream.listen(_onRawPosition);
    _onPlaybackStateChanged();
  }

  String? _songKeyOf(PlayerController player) {
    final song = player.current;
    if (song == null) return null;
    return '${song.id}|${song.filePath ?? ''}';
  }

  void _onRawPosition(Duration pos) {
    final next = pos.isNegative ? Duration.zero : pos;
    _lastRawPos = next;
    _anchorPos = next;
    _posClock
      ..reset()
      ..start();
    _pos.value = next;
    if (_boundPlayer?.playing ?? false) _ensurePosTicker();
  }

  void _onPlaybackStateChanged() {
    final player = _boundPlayer;
    if (player == null) return;
    final key = _songKeyOf(player);
    if (key != _lastSongKey) {
      _lastSongKey = key;
      _lastRawPos = Duration.zero;
      _anchorPos = Duration.zero;
      _posClock.reset();
      _pos.value = Duration.zero;
    }
    if (player.playing) {
      // 用当前已显示进度作为新锚点，暂停/恢复或设置变化时不会往前跳。
      _anchorPos = _pos.value;
      _posClock
        ..reset()
        ..start();
      _ensurePosTicker();
    } else {
      _posTicker?.stop();
      _posClock.stop();
      _anchorPos = _lastRawPos;
      if (_pos.value != _lastRawPos) _pos.value = _lastRawPos;
    }
  }

  void _ensurePosTicker() {
    final ticker = _posTicker;
    if (ticker != null && !ticker.isActive) ticker.start();
  }

  void _onPositionTick(Duration _) {
    final player = _boundPlayer;
    if (player == null || !player.playing) {
      _posTicker?.stop();
      return;
    }
    var elapsed = _posClock.elapsed;
    // 真实进度长时间没回调时限制外推量，避免缓冲期间歌词跑飞。
    if (elapsed > const Duration(milliseconds: 400)) {
      elapsed = const Duration(milliseconds: 400);
    }
    final rate = player.playbackSpeed <= 0 ? 1.0 : player.playbackSpeed;
    var estimate = _anchorPos + elapsed * rate;
    if (estimate.isNegative) estimate = Duration.zero;
    final duration = player.player.duration;
    if (duration != null && duration > Duration.zero && estimate > duration) {
      estimate = duration;
    }
    if ((estimate - _pos.value).abs() > const Duration(milliseconds: 1)) {
      _pos.value = estimate;
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _bindPlayer();
    // 封面兜底补全完成后刷新界面（部分接口的曲目不带封面）。
    if (!_coverBound) {
      _coverBound = true;
      CoverResolver.instance.resolver.addListener(_onCoverResolved);
    }
  }

  void _onCoverResolved() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    CoverResolver.instance.resolver.removeListener(_onCoverResolved);
    _boundPlayer?.removeListener(_onPlaybackStateChanged);
    _rawPosSub?.cancel();
    _posTicker?.dispose();
    _lyricsAnim.dispose();
    _pos.dispose();
    _hiddenPos.dispose();
    _lyricScroll.dispose();
    super.dispose();
  }

  /// 歌词自动滚动到当前行（平滑居中）。
  void _autoScroll(int idx) {
    if (!_lyricScroll.hasClients || idx < 0 || idx == _lastLyricIdx) return;
    _lastLyricIdx = idx;
    final viewport = _lyricScroll.position.viewportDimension;
    final target = (idx * _lyricExtent - viewport / 2 + _lyricExtent / 2)
        .clamp(0.0, _lyricScroll.position.maxScrollExtent);
    _lyricScroll.animateTo(
      target,
      duration: const Duration(milliseconds: 480),
      curve: Curves.easeOutCubic,
    );
  }

  @override
  Widget build(BuildContext context) {
    final player = context.watch<PlayerController>();
    final auth = context.watch<AuthController>();
    final isVip = (auth.profile?.vipType ?? 0) != 0;
    // 定时状态只在计时胶囊和定时按钮内部订阅：倒计时每秒 tick 时
    // 只重建这两个小控件，不再带动整个播放页（含模糊封面）重建。
    final lyric = context.watch<LyricController>();
    final scheme = Theme.of(context).colorScheme;
    final settings = context.watch<AppSettings>();
    final coverRound = settings.coverStyle == 'round';
    final coverSpin = settings.coverSpin;
    final lyricSize = settings.lyricFontSize;
    final newExtent = lyricLineExtent(lyricSize);
    if (newExtent != _lyricExtent) {
      _lyricExtent = newExtent;
      _lastLyricIdx = -1; // 字号变→行高变：下一次位置回调重新居中
    }
    final song = player.current;
    // 本地曲目的播放统计（S1.8）：在线曲目没有这项，读到 0 就不显示。
    final localPath = song?.filePath;
    final myPlays =
        localPath == null ? 0 : PlayStatsService.instance.countOf(localPath);
    final myLastAt = localPath == null
        ? 0
        : PlayStatsService.instance.lastPlayedOf(localPath);
    final myListened =
        localPath == null ? 0 : PlayStatsService.instance.listenedOf(localPath);
    if (song == null) {
      // 播放队列被清空等导致没有正在播放的歌曲：给出明确的返回出口，避免卡死在播放页。
      return Scaffold(
        appBar: AppBar(
          leading: IconButton(
            icon: const Icon(Icons.expand_more_rounded),
            tooltip: '返回',
            onPressed: () => Navigator.of(context).maybePop(),
          ),
        ),
        body: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text('当前没有播放中的歌曲'),
              const SizedBox(height: 16),
              FilledButton.icon(
                onPressed: () => Navigator.of(context).maybePop(),
                icon: const Icon(Icons.arrow_back_rounded),
                label: const Text('返回'),
              ),
            ],
          ),
        ),
      );
    }
    final lines = lyric.lines;
    final coverUrl = _coverOf(song);
    final mqSize = MediaQuery.sizeOf(context);
    final wide = mqSize.width >= 840;
    // 手机横屏（宽 > 高 且未到 PC 双栏阈值）：左封面 + 右信息/歌词/紧凑控制。
    final landscapeCompact = !wide && mqSize.width > mqSize.height;
    final compact = !wide;
    final lyricsActive = _showLyrics && !wide;
    // 完整歌词页盖住播放页时，底层控件改听冻结通知器，不再跟着 60Hz 重建。
    final playerPos = lyricsActive ? _hiddenPos : _pos;
    // 播放页始终使用深色氛围底：由莫奈主色与深色基底调和出同色系蓝调渐变，
    // 既保留封面的朦胧纹理，又不会像纯黑遮罩那样把整页压成灰暗一块。
    final deepBase = Color.lerp(scheme.surface, Colors.black, 0.55)!;
    final washTop = Color.lerp(deepBase, scheme.primary, 0.46)!;
    final washMid = Color.lerp(deepBase, scheme.primary, 0.20)!;

    // 全屏播放页底色始终是模糊封面 + 暗色渐变遮罩，系统栏图标固定用浅色，
    // 否则浅色主题下深色状态栏图标会消失在深色封面上（edge-to-edge）。
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: const SystemUiOverlayStyle(
        statusBarColor: Colors.transparent,
        statusBarIconBrightness: Brightness.light,
        statusBarBrightness: Brightness.dark,
        systemNavigationBarColor: Colors.transparent,
        systemNavigationBarIconBrightness: Brightness.light,
        systemNavigationBarDividerColor: Colors.transparent,
        systemStatusBarContrastEnforced: false,
        systemNavigationBarContrastEnforced: false,
      ),
      child: Scaffold(
        body: Stack(
          fit: StackFit.expand,
          children: [
            // 背景：封面高斯模糊铺满全屏，播放页与完整歌词页共用同一张
            // 预先烘焙好的低分辨率模糊位图（见 _CoverBackdrop）。不再是实时
            // ImageFiltered 图层：开评论区/切歌词页时 GPU 只需贴一张静态纹理，
            // 不会每一帧重新执行全屏高斯模糊。
            Positioned.fill(
              child: _CoverBackdrop(
                coverUrl: coverUrl,
                fallback: scheme.surfaceContainerLow,
              ),
            ),
            // 播放页与完整歌词页共用同一层背景（模糊封面 + 同一条渐变压暗），
            // 切换时背景不跳色，像在同一页里把前景歌词层推上来。
            Positioned.fill(
              child: IgnorePointer(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [
                        washTop.withValues(alpha: 0.82),
                        washMid.withValues(alpha: 0.72),
                        deepBase.withValues(alpha: 0.94),
                      ],
                      stops: const [0.0, 0.52, 1.0],
                    ),
                  ),
                ),
              ),
            ),
            AnimatedBuilder(
              animation: _lyricsAnim,
              builder: (context, _) {
                final rawT = wide ? 0.0 : _lyricsAnim.value;
                final t = Curves.easeOutCubic.transform(rawT);
                final playerFade = 1 - Curves.easeInCubic.transform(rawT);
                return Stack(
                  fit: StackFit.expand,
                  children: [
                    // 动画完全收起后把播放页前景移出布局与语义树：
                    // 底层只留共享背景，避免前后两层播控/语义节点同时存在。
                    Offstage(
                      offstage: _showLyrics && rawT >= 1.0,
                      child: Opacity(
                        opacity: playerFade.clamp(0.0, 1.0),
                        child: Transform.translate(
                          offset: Offset(0, -40 * t),
                          child: IgnorePointer(
                            ignoring: _showLyrics || rawT > 0,
                            child: TickerMode(
                              enabled: !_showLyrics,
                              child: Stack(
                                fit: StackFit.expand,
                                children: [
                                  SafeArea(
                                    child: Center(
                                      child: ConstrainedBox(
                                        // PC 横版给足宽度（封面+歌词），窄屏限宽保证可读；与 AppBar 红心同一判定基准。
                                        constraints: BoxConstraints(
                                            maxWidth: wide ? 1200 : 880),
                                        child: Padding(
                                          padding: EdgeInsets.symmetric(
                                              horizontal: landscapeCompact
                                                  ? 12
                                                  : (compact ? 16 : 24)),
                                          child: Column(
                                            children: [
                                              AppBar(
                                                backgroundColor:
                                                    Colors.transparent,
                                                surfaceTintColor:
                                                    Colors.transparent,
                                                scrolledUnderElevation: 0,
                                                foregroundColor:
                                                    scheme.onSurface,
                                                toolbarHeight: compact
                                                    ? 44
                                                    : kToolbarHeight,
                                                centerTitle: false,
                                                automaticallyImplyLeading:
                                                    false,
                                                leadingWidth: 44,
                                                titleSpacing: compact ? 4 : 8,
                                                leading: IconButton(
                                                  icon: Icon(compact
                                                      ? Icons
                                                          .expand_more_rounded
                                                      : Icons
                                                          .arrow_back_rounded),
                                                  tooltip: '返回',
                                                  padding: EdgeInsets.zero,
                                                  constraints:
                                                      const BoxConstraints
                                                          .tightFor(
                                                          width: 44,
                                                          height: 44),
                                                  onPressed: () =>
                                                      Navigator.of(context)
                                                          .maybePop(),
                                                ),
                                                title: compact
                                                    ? Text(song.name,
                                                        maxLines: 1,
                                                        overflow: TextOverflow
                                                            .ellipsis,
                                                        style: TextStyle(
                                                            color: scheme
                                                                .onSurface,
                                                            fontSize: 15,
                                                            fontWeight:
                                                                FontWeight
                                                                    .w500))
                                                    : const Text('正在播放'),
                                                actions: [
                                                  Consumer<LyricController>(
                                                    builder: (context, lyricCtl,
                                                            _) =>
                                                        ListenableBuilder(
                                                      listenable:
                                                          FloatLyricService
                                                              .instance,
                                                      builder: (context, _) {
                                                        final floating =
                                                            FloatLyricService
                                                                .instance
                                                                .isOpen;
                                                        return IconButton(
                                                          tooltip: '悬浮歌词',
                                                          visualDensity: compact
                                                              ? VisualDensity
                                                                  .compact
                                                              : null,
                                                          icon: Icon(
                                                            floating
                                                                ? Icons
                                                                    .picture_in_picture_alt_rounded
                                                                : Icons
                                                                    .picture_in_picture_alt_outlined,
                                                            color: floating
                                                                ? scheme.primary
                                                                : null,
                                                          ),
                                                          onPressed: () async {
                                                            final ok =
                                                                await lyricCtl
                                                                    .setFloating(
                                                                        !floating);
                                                            if (!ok &&
                                                                context
                                                                    .mounted) {
                                                              ScaffoldMessenger
                                                                      .of(context)
                                                                  .showSnackBar(
                                                                SnackBar(
                                                                    content: Text(FloatLyricService
                                                                            .instance
                                                                            .lastError ??
                                                                        '悬浮歌词创建失败，请重试')),
                                                              );
                                                            }
                                                          },
                                                        );
                                                      },
                                                    ),
                                                  ),
                                                  // 红心 + 添加到歌单：宽屏(PC)放在 AppBar；窄屏(手机竖版)放在歌名行。
                                                  // 播放页只保留这一个「添加到歌单」入口，更多操作面板不再重复。
                                                  if (song.filePath == null &&
                                                      wide) ...[
                                                    LikeButton(
                                                        songId: song.id,
                                                        size: 26),
                                                    IconButton(
                                                      tooltip: '添加到歌单',
                                                      icon: const Icon(Icons
                                                          .playlist_add_rounded),
                                                      onPressed: () =>
                                                          showAddToPlaylist(
                                                              context, song),
                                                    ),
                                                  ],
                                                  if (wide) ...[
                                                    IconButton(
                                                      tooltip: '音量',
                                                      icon: Icon(volumeIconFor(
                                                          player.volume,
                                                          muted: player.muted)),
                                                      onPressed: () =>
                                                          showVolumeSheet(
                                                              context, player),
                                                    ),
                                                    IconButton(
                                                      tooltip: '评论',
                                                      icon: const Icon(Icons
                                                          .chat_bubble_outline_rounded),
                                                      onPressed: () =>
                                                          CommentsSheet.show(
                                                              context,
                                                              song.id,
                                                              song.name),
                                                    ),
                                                  ],
                                                  IconButton(
                                                    tooltip: '播放列表',
                                                    visualDensity: compact
                                                        ? VisualDensity.compact
                                                        : null,
                                                    icon: const Icon(Icons
                                                        .queue_music_rounded),
                                                    onPressed: () =>
                                                        showPlayQueue(context),
                                                  ),
                                                  IconButton(
                                                    tooltip: '更多操作',
                                                    visualDensity: compact
                                                        ? VisualDensity.compact
                                                        : null,
                                                    icon: const Icon(Icons
                                                        .more_vert_rounded),
                                                    onPressed: () =>
                                                        showSongActions(
                                                      context,
                                                      song,
                                                      // 在线曲目在歌名行已有独立入口；本地曲目工具行
                                                      // 没有该按钮，保留更多面板这一处入口。
                                                      includeAddToPlaylist:
                                                          song.filePath != null,
                                                    ),
                                                  ),
                                                ],
                                              ),
                                              // 主体：宽屏=PC 横版（左封面+右歌词），窄屏=手机竖版（封面+信息）。
                                              Expanded(
                                                child: LayoutBuilder(
                                                  builder:
                                                      (context, constraints) {
                                                    // 判定基准与 AppBar 红心一致（窗口宽度），避免“PC 却套移动版”。
                                                    if (wide) {
                                                      return Row(
                                                        crossAxisAlignment:
                                                            CrossAxisAlignment
                                                                .stretch,
                                                        children: [
                                                          // 左：封面与歌曲信息
                                                          Expanded(
                                                            flex: 2,
                                                            child: Padding(
                                                              padding:
                                                                  const EdgeInsets
                                                                      .symmetric(
                                                                      horizontal:
                                                                          24),
                                                              child: Column(
                                                                mainAxisAlignment:
                                                                    MainAxisAlignment
                                                                        .center,
                                                                children: [
                                                                  // 封面：可在「方形静止 / 圆形唱片旋转」间切换（点封面或右上角按钮）。
                                                                  // FittedBox 等比缩放：容器变窄/变矮时封面整体缩小，绝不拉变形。
                                                                  // Flexible + FittedBox：信息区多出「下一首」一行后，
                                                                  // 竖向空间不足时让封面整体缩小，而不是把新文字挤到进度条上。
                                                                  // FittedBox 本来就写着「容器变矮时封面等比缩小」，只是缺这层
                                                                  // Flexible —— Column 给非 flex 子项的高度上限是无限的，它永远不缩。
                                                                  Flexible(
                                                                    child:
                                                                        FittedBox(
                                                                      fit: BoxFit
                                                                          .scaleDown,
                                                                      child:
                                                                          GestureDetector(
                                                                        child:
                                                                            Stack(
                                                                          alignment:
                                                                              Alignment.center,
                                                                          children: [
                                                                            if (coverRound &&
                                                                                coverSpin)
                                                                              // 圆形唱片 + 旋转：播放时持续旋转（唱片感）。
                                                                              _SpinningCover(
                                                                                playing: player.playing,
                                                                                child: _discCover(coverUrl, scheme, 320, 300),
                                                                              )
                                                                            else if (coverRound)
                                                                              // 圆形唱片 + 静止：不旋转。
                                                                              _discCover(coverUrl, scheme, 320, 300)
                                                                            else
                                                                              // 方形（圆角）：静止不转
                                                                              Container(
                                                                                padding: const EdgeInsets.all(10),
                                                                                decoration: BoxDecoration(
                                                                                  color: scheme.outlineVariant,
                                                                                  borderRadius: BorderRadius.circular(36),
                                                                                ),
                                                                                child: ClipRRect(
                                                                                  borderRadius: BorderRadius.circular(28),
                                                                                  child: sourceImage(coverUrl,
                                                                                      gaplessPlayback: false,
                                                                                      width: 300,
                                                                                      height: 300,
                                                                                      fit: BoxFit.cover,
                                                                                      errorBuilder: (_, __, ___) => Container(
                                                                                            width: 300,
                                                                                            height: 300,
                                                                                            color: scheme.surfaceContainerHighest,
                                                                                            child: const Icon(Icons.album, size: 112),
                                                                                          )),
                                                                                ),
                                                                              ),
                                                                          ],
                                                                        ),
                                                                      ),
                                                                    ),
                                                                  ),
                                                                  const SizedBox(
                                                                      height:
                                                                          24),
                                                                  Center(
                                                                    child:
                                                                        SongTitle(
                                                                      song:
                                                                          song,
                                                                      textAlign:
                                                                          TextAlign
                                                                              .center,
                                                                      style: Theme.of(
                                                                              context)
                                                                          .textTheme
                                                                          .titleLarge
                                                                          ?.copyWith(
                                                                              fontSize: 19,
                                                                              fontWeight: FontWeight.w600),
                                                                    ),
                                                                  ),
                                                                  const SizedBox(
                                                                      height:
                                                                          12),
                                                                  // 来源 / 音质 标签（本地文件 / 在线流）。
                                                                  Wrap(
                                                                    spacing: 8,
                                                                    runSpacing:
                                                                        8,
                                                                    alignment:
                                                                        WrapAlignment
                                                                            .center,
                                                                    children: [
                                                                      _infoTag(
                                                                          scheme,
                                                                          song.filePath != null
                                                                              ? '本地'
                                                                              : '在线'),
                                                                      GestureDetector(
                                                                        onTap: song.filePath ==
                                                                                null
                                                                            ? () =>
                                                                                _showQualitySheet(settings, isVip: isVip)
                                                                            : null,
                                                                        child:
                                                                            ListenableBuilder(
                                                                          listenable:
                                                                              AppSettings.instance,
                                                                          builder: (_, __) =>
                                                                              _infoTag(
                                                                            scheme,
                                                                            song.filePath != null
                                                                                ? '本地文件'
                                                                                : qualityLabel(effectiveQualityBr(AppSettings.instance.qualityBr, isVip: isVip)),
                                                                            trailing: song.filePath == null
                                                                                ? Icons.expand_more_rounded
                                                                                : null,
                                                                          ),
                                                                        ),
                                                                      ),
                                                                      GestureDetector(
                                                                        onTap: () => showPlaybackSpeedSheet(
                                                                            context,
                                                                            player),
                                                                        child:
                                                                            _infoTag(
                                                                          scheme,
                                                                          playbackSpeedLabel(
                                                                              player.playbackSpeed),
                                                                          trailing:
                                                                              Icons.expand_more_rounded,
                                                                          highlight:
                                                                              !isDefaultPlaybackSpeed(player.playbackSpeed),
                                                                        ),
                                                                      ),
                                                                    ],
                                                                  ),
                                                                  const SizedBox(
                                                                      height:
                                                                          16),
                                                                  // 歌手 / 专辑：带图标（参考图小人 + 唱片图标）。
                                                                  Row(
                                                                    mainAxisSize:
                                                                        MainAxisSize
                                                                            .min,
                                                                    mainAxisAlignment:
                                                                        MainAxisAlignment
                                                                            .center,
                                                                    children: [
                                                                      Icon(
                                                                          Icons
                                                                              .person_outline_rounded,
                                                                          size:
                                                                              15,
                                                                          color:
                                                                              scheme.onSurfaceVariant),
                                                                      const SizedBox(
                                                                          width:
                                                                              5),
                                                                      Flexible(
                                                                        child:
                                                                            SongArtistsText(
                                                                          song,
                                                                          style:
                                                                              TextStyle(color: scheme.onSurfaceVariant),
                                                                        ),
                                                                      ),
                                                                    ],
                                                                  ),
                                                                  if (song.album
                                                                      .isNotEmpty) ...[
                                                                    const SizedBox(
                                                                        height:
                                                                            6),
                                                                    Row(
                                                                      mainAxisSize:
                                                                          MainAxisSize
                                                                              .min,
                                                                      mainAxisAlignment:
                                                                          MainAxisAlignment
                                                                              .center,
                                                                      children: [
                                                                        Icon(
                                                                            Icons
                                                                                .album_outlined,
                                                                            size:
                                                                                15,
                                                                            color:
                                                                                scheme.onSurfaceVariant),
                                                                        const SizedBox(
                                                                            width:
                                                                                5),
                                                                        Flexible(
                                                                          child: Text(
                                                                              song.album,
                                                                              maxLines: 1,
                                                                              overflow: TextOverflow.ellipsis,
                                                                              style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 12)),
                                                                        ),
                                                                      ],
                                                                    ),
                                                                  ],
                                                                  if (myPlays >
                                                                      0) ...[
                                                                    const SizedBox(
                                                                        height:
                                                                            6),
                                                                    // 单行 Text，不拼 Row + Icon：这页的图标虽然能画，
                                                                    // 但行内组合控件在 release 里有丢图前科（红线 27/32）。
                                                                    // 外面套 PeriodicRebuild：暂停久了「刚刚」也得往下走。
                                                                    PeriodicRebuild(
                                                                      builder:
                                                                          (context) =>
                                                                              Text(
                                                                        '听过 $myPlays 次 · 最近 ${relativePlayedAt(myLastAt)}'
                                                                        '${formatListenSummary(myListened).isEmpty ? '' : ' · ${formatListenSummary(myListened)}'}',
                                                                        style: TextStyle(
                                                                            fontSize:
                                                                                11,
                                                                            color:
                                                                                scheme.onSurfaceVariant),
                                                                      ),
                                                                    ),
                                                                  ],
                                                                  _nextPreviewLine(
                                                                      player,
                                                                      scheme),
                                                                ],
                                                              ),
                                                            ),
                                                          ),
                                                          // 右：滚动歌词
                                                          Expanded(
                                                            flex: 3,
                                                            child: lines.isEmpty
                                                                ? (lyric.plainLines
                                                                        .isEmpty
                                                                    ? Center(
                                                                        child:
                                                                            Column(
                                                                          mainAxisAlignment:
                                                                              MainAxisAlignment.center,
                                                                          children: [
                                                                            Icon(Icons.music_note_rounded,
                                                                                size: 72,
                                                                                color: scheme.onSurfaceVariant),
                                                                            const SizedBox(height: 16),
                                                                            Text(song.name,
                                                                                style: const TextStyle(fontSize: 26, fontWeight: FontWeight.w800)),
                                                                            const SizedBox(height: 8),
                                                                            Text(lyric.loading ? '歌词加载中…' : (lyric.error ?? '暂无歌词，享受旋律吧'),
                                                                                style: TextStyle(fontSize: 15, color: scheme.onSurfaceVariant)),
                                                                          ],
                                                                        ),
                                                                      )
                                                                    : _UnsyncedLyrics(
                                                                        lines: lyric
                                                                            .plainLines,
                                                                        scheme:
                                                                            scheme,
                                                                        fontSize:
                                                                            lyricSize))
                                                                : ShaderMask(
                                                                    shaderCallback:
                                                                        (rect) =>
                                                                            const LinearGradient(
                                                                      begin: Alignment
                                                                          .topCenter,
                                                                      end: Alignment
                                                                          .bottomCenter,
                                                                      colors: [
                                                                        Colors
                                                                            .transparent,
                                                                        Colors
                                                                            .white,
                                                                        Colors
                                                                            .white,
                                                                        Colors
                                                                            .transparent,
                                                                      ],
                                                                      stops: [
                                                                        0.0,
                                                                        0.12,
                                                                        0.88,
                                                                        1.0
                                                                      ],
                                                                    ).createShader(rect),
                                                                    blendMode:
                                                                        BlendMode
                                                                            .dstIn,
                                                                    child: StreamBuilder<
                                                                        Duration>(
                                                                      stream: player
                                                                          .positionStream,
                                                                      builder:
                                                                          (context,
                                                                              snap) {
                                                                        final pos =
                                                                            snap.data ??
                                                                                Duration.zero;
                                                                        final eff = shiftedLyricPosition(
                                                                            pos,
                                                                            lyric.offsetMs);
                                                                        final i = LrcParser.indexAt(
                                                                            lines,
                                                                            eff);
                                                                        final progress = LrcParser.lineProgress(
                                                                            lines,
                                                                            i,
                                                                            eff);
                                                                        WidgetsBinding
                                                                            .instance
                                                                            .addPostFrameCallback((_) =>
                                                                                _autoScroll(i));
                                                                        return ListView
                                                                            .builder(
                                                                          controller:
                                                                              _lyricScroll,
                                                                          physics:
                                                                              const BouncingScrollPhysics(),
                                                                          padding: const EdgeInsets
                                                                              .symmetric(
                                                                              vertical: 120),
                                                                          itemCount:
                                                                              lines.length,
                                                                          itemExtent:
                                                                              _lyricExtent,
                                                                          itemBuilder:
                                                                              (context, li) {
                                                                            final active =
                                                                                li == i;
                                                                            final line =
                                                                                lines[li];
                                                                            final hasTrans =
                                                                                line.translation.isNotEmpty && context.read<AppSettings>().showTranslation;
                                                                            return GestureDetector(
                                                                              onTap: () => player.seek(line.time),
                                                                              child: AnimatedContainer(
                                                                                duration: const Duration(milliseconds: 320),
                                                                                curve: AppCurve.decelerate,
                                                                                padding: const EdgeInsets.symmetric(horizontal: 56),
                                                                                child: Column(
                                                                                  mainAxisAlignment: MainAxisAlignment.center,
                                                                                  children: [
                                                                                    // 当前行：逐句进度填充（渐变覆盖）
                                                                                    LyricText(
                                                                                      text: line.text,
                                                                                      active: active,
                                                                                      progress: active ? progress : 0,
                                                                                      baseSize: lyricSize,
                                                                                      activeSize: activeLyricFontSize(lyricSize),
                                                                                    ),
                                                                                    if (hasTrans)
                                                                                      AnimatedSize(
                                                                                        duration: const Duration(milliseconds: 260),
                                                                                        curve: AppCurve.decelerate,
                                                                                        child: AnimatedOpacity(
                                                                                          duration: const Duration(milliseconds: 260),
                                                                                          opacity: active ? 1.0 : 0.45,
                                                                                          child: Padding(
                                                                                            padding: const EdgeInsets.only(top: 4),
                                                                                            child: Text(
                                                                                              line.translation,
                                                                                              textAlign: TextAlign.center,
                                                                                              maxLines: 1,
                                                                                              overflow: TextOverflow.ellipsis,
                                                                                              style: TextStyle(
                                                                                                fontSize: lyricTranslationFontSize(lyricSize, active: active),
                                                                                                height: 1.2,
                                                                                                // 与歌词同色系：
                                                                                                // 当前行用 onSurface、其余用
                                                                                                // onSurfaceVariant，仅靠
                                                                                                // AnimatedOpacity 区分层级。
                                                                                                color: active ? scheme.onSurface : scheme.onSurfaceVariant,
                                                                                              ),
                                                                                            ),
                                                                                          ),
                                                                                        ),
                                                                                      ),
                                                                                  ],
                                                                                ),
                                                                              ),
                                                                            );
                                                                          },
                                                                        );
                                                                      },
                                                                    ),
                                                                  ),
                                                          ),
                                                        ],
                                                      );
                                                    }
                                                    // 窄屏：手机竖版 / 手机横屏（多平台互通，PC 缩窄窗口即可预览）。
                                                    // 点击空白处或在封面/歌词区域向上滑：原地把歌词层推上来。
                                                    Widget tapToLyrics(
                                                            Widget child) =>
                                                        GestureDetector(
                                                          behavior:
                                                              HitTestBehavior
                                                                  .translucent,
                                                          onTap: _enterLyrics,
                                                          onVerticalDragEnd:
                                                              (d) {
                                                            if ((d.primaryVelocity ??
                                                                    0) <
                                                                -260) {
                                                              _enterLyrics();
                                                            }
                                                          },
                                                          child: child,
                                                        );
                                                    if (landscapeCompact) {
                                                      return tapToLyrics(
                                                          _mobileLandscapeBody(
                                                              player,
                                                              lyric,
                                                              scheme,
                                                              lines,
                                                              coverRound,
                                                              coverSpin,
                                                              settings,
                                                              playerPos,
                                                              isVip));
                                                    }
                                                    return tapToLyrics(
                                                        _mobileBody(
                                                            player,
                                                            lyric,
                                                            scheme,
                                                            lines,
                                                            coverRound,
                                                            coverSpin,
                                                            settings,
                                                            playerPos,
                                                            isVip));
                                                  },
                                                ),
                                              ),
                                              // 底部：控制区 + 进度条（手机竖屏 / PC 共用；手机横屏把控制放进右栏）。
                                              if (!landscapeCompact) ...[
                                                ValueListenableBuilder<
                                                    Duration>(
                                                  valueListenable: playerPos,
                                                  builder: (context, pos, _) {
                                                    final total = player
                                                            .player.duration ??
                                                        song.duration;
                                                    final bottom =
                                                        compact ? 10.0 : 28.0;
                                                    final side =
                                                        landscapeCompact
                                                            ? 12.0
                                                            : (compact
                                                                ? 22.0
                                                                : 32.0);
                                                    return Center(
                                                      child: ConstrainedBox(
                                                        constraints:
                                                            const BoxConstraints(
                                                                maxWidth: 880),
                                                        child: Padding(
                                                          padding: EdgeInsets
                                                              .fromLTRB(
                                                                  side,
                                                                  compact
                                                                      ? 2
                                                                      : 12,
                                                                  side,
                                                                  bottom),
                                                          child: Column(
                                                            children: [
                                                              if (compact) ...[
                                                                // 参考网易云播放页：细进度条与时间在上，
                                                                // 极简三键播控在下；音质选择移入工具行。
                                                                _progressRow(
                                                                    player,
                                                                    pos,
                                                                    total,
                                                                    scheme,
                                                                    compact:
                                                                        true,
                                                                    stacked:
                                                                        true),
                                                                const SizedBox(
                                                                    height: 6),
                                                                _transportRow(
                                                                    player,
                                                                    scheme,
                                                                    compact:
                                                                        true,
                                                                    showAux:
                                                                        false),
                                                              ] else ...[
                                                                _transportRow(
                                                                    player,
                                                                    scheme,
                                                                    compact:
                                                                        false),
                                                                const SizedBox(
                                                                    height: 6),
                                                                _progressRow(
                                                                    player,
                                                                    pos,
                                                                    total,
                                                                    scheme,
                                                                    compact:
                                                                        false),
                                                              ],
                                                              if (player
                                                                  .abRepeatArmed)
                                                                Padding(
                                                                  padding:
                                                                      const EdgeInsets
                                                                          .only(
                                                                          top:
                                                                              4),
                                                                  child:
                                                                      InkWell(
                                                                    borderRadius:
                                                                        BorderRadius.circular(
                                                                            999),
                                                                    onTap: () =>
                                                                        showAbRepeatSheet(
                                                                            context,
                                                                            player),
                                                                    child:
                                                                        Container(
                                                                      padding: const EdgeInsets
                                                                          .symmetric(
                                                                          horizontal:
                                                                              12,
                                                                          vertical:
                                                                              4),
                                                                      decoration:
                                                                          BoxDecoration(
                                                                        color: player.abRepeatActive
                                                                            ? scheme.primaryContainer
                                                                            : scheme.secondaryContainer,
                                                                        borderRadius:
                                                                            BorderRadius.circular(999),
                                                                      ),
                                                                      child:
                                                                          Text(
                                                                        'A-B · ${abSummary(player.abStartMs, player.abEndMs)}',
                                                                        style:
                                                                            TextStyle(
                                                                          fontSize:
                                                                              11.5,
                                                                          fontWeight:
                                                                              FontWeight.w600,
                                                                          color: player.abRepeatActive
                                                                              ? scheme.onPrimaryContainer
                                                                              : scheme.onSecondaryContainer,
                                                                        ),
                                                                      ),
                                                                    ),
                                                                  ),
                                                                ),
                                                            ],
                                                          ),
                                                        ),
                                                      ),
                                                    );
                                                  },
                                                ),
                                                // 定时提示改为 Stack 顶部悬浮胶囊（见下方 Positioned），
                                                // 不再作为 Column 子项挤压封面/控件导致整体上移。
                                                if (player.error != null)
                                                  Padding(
                                                    padding: const EdgeInsets
                                                        .fromLTRB(16, 6, 16, 6),
                                                    child: Text(player.error!,
                                                        textAlign:
                                                            TextAlign.center,
                                                        style: TextStyle(
                                                            color: scheme.error,
                                                            fontSize: 12)),
                                                  ),
                                              ],
                                            ],
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                  // 定时关闭状态胶囊：顶部悬浮层，不参与 Column 布局，也不压住底部播控。
                                  // 紧贴 AppBar 下方居中显示，激活/取消定时既不抬高控件也不遮挡播放键。
                                  Positioned(
                                    top: MediaQuery.paddingOf(context).top +
                                        (compact ? 44 : kToolbarHeight) +
                                        6,
                                    left: 16,
                                    right: 16,
                                    child: Consumer<SleepTimerController>(
                                      builder: (context, timer, _) {
                                        if (!timer.active)
                                          return const SizedBox.shrink();
                                        return IgnorePointer(
                                          child: Center(
                                            child: Container(
                                              padding:
                                                  const EdgeInsets.symmetric(
                                                      horizontal: 16,
                                                      vertical: 6),
                                              decoration: BoxDecoration(
                                                color: scheme.primaryContainer,
                                                borderRadius:
                                                    BorderRadius.circular(999),
                                                boxShadow: [
                                                  BoxShadow(
                                                    color: Colors.black
                                                        .withValues(
                                                            alpha: 0.18),
                                                    blurRadius: 12,
                                                    offset: const Offset(0, 4),
                                                  ),
                                                ],
                                              ),
                                              child: Text(
                                                timer.mode ==
                                                        SleepMode.countdown
                                                    ? '${formatDuration(timer.remaining)} 后自动暂停'
                                                    : timer.mode ==
                                                            SleepMode
                                                                .afterCurrent
                                                        ? '播完当前歌曲后自动暂停'
                                                        : timer.smartStatusText,
                                                maxLines: 1,
                                                overflow: TextOverflow.ellipsis,
                                                style: TextStyle(
                                                    color: scheme
                                                        .onPrimaryContainer,
                                                    fontSize: 12,
                                                    fontWeight:
                                                        FontWeight.w600),
                                              ),
                                            ),
                                          ),
                                        );
                                      },
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                    if (!wide && (_showLyrics || rawT > 0))
                      Positioned.fill(
                        child: Opacity(
                          opacity: t,
                          child: Transform.translate(
                            offset: Offset(0, (1 - t) * 56),
                            child: IgnorePointer(
                              ignoring: !_showLyrics || rawT < 1,
                              child: TickerMode(
                                enabled: _showLyrics,
                                child: _LyricsPage(
                                  player: player,
                                  lyric: lyric,
                                  onExit: _exitLyrics,
                                  position: _pos,
                                  deepBase: deepBase,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                  ],
                );
              },
            ),
          ],
        ),
      ),
    );
  }

  /// 播放音质选择（底部弹出），切换后写入设置并刷新徽标。
  /// 非会员点「无损 FLAC」时自动降一档到「极高 320K」并给出提示。
  void _showQualitySheet(AppSettings api, {bool? isVip}) {
    final vip =
        isVip ?? (context.read<AuthController>().profile?.vipType ?? 0) != 0;
    final selected = effectiveQualityBr(api.qualityBr, isVip: vip);
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: Theme.of(context).colorScheme.surfaceContainerHigh,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const SizedBox(height: 10),
            const Text('播放音质',
                style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
            const SizedBox(height: 4),
            Text('仅对在线流媒体插件生效；本地播放按歌曲文件本身音质',
                style: TextStyle(
                    fontSize: 11.5,
                    color: Theme.of(ctx).colorScheme.onSurfaceVariant)),
            const SizedBox(height: 4),
            for (final (br, label, desc) in kQualityTiers)
              ListTile(
                title: Text(label),
                subtitle: Text(desc,
                    style: TextStyle(
                        fontSize: 12,
                        color: Theme.of(ctx).colorScheme.onSurfaceVariant)),
                trailing: selected == br
                    ? Icon(Icons.check_rounded,
                        color: Theme.of(context).colorScheme.primary)
                    : null,
                onTap: () async {
                  final effective = effectiveQualityBr(br, isVip: vip);
                  await api.setQualityBr(effective);
                  if (ctx.mounted) Navigator.of(ctx).pop();
                  if (!mounted) return;
                  setState(() {});
                  if (effective != br) {
                    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
                      SnackBar(
                        content:
                            Text('未开通会员，已自动降级为 ${qualityLabel(effective)}'),
                      ),
                    );
                  }
                },
              ),
            const SizedBox(height: 10),
          ],
        ),
      ),
    );
  }

  /// 低干扰的纯图标控制件：无填充底色，只保留图标与足够热区。
  Widget _plainControl({
    required IconData icon,
    required VoidCallback onTap,
    required Color color,
    String? tooltip,
    double size = 22,
    double touch = 44,
  }) {
    return IconButton(
      tooltip: tooltip,
      icon: Icon(icon, size: size),
      color: color,
      padding: EdgeInsets.zero,
      constraints: BoxConstraints.tightFor(width: touch, height: touch),
      visualDensity: VisualDensity.compact,
      onPressed: onTap,
    );
  }

  /// 播放页的「下一首」预告（S1.13）。
  ///
  /// 刻意只用一个 `Text`：这页虽然是图标能画出来的少数页面，但行内「图标 + 文字 +
  /// 按钮」在 release 里有丢图前科（红线 27/32），而这里要的是**一眼看清下一首是谁**，
  /// 不值得拿可见性去赌一个箭头图标。可点的三种语义（确定的一首 / 单曲循环 /
  /// 随机待抽签）后面缀一个字符 `›` 表示可点，其余（队列到头）就是纯说明文字。
  Widget _nextPreviewLine(PlayerController player, ColorScheme scheme) {
    final pv = player.nextPreview();
    if (pv.kind == NextKind.none) return const SizedBox.shrink();
    final up = player.nextUp;
    final name = up?.name ?? '';
    final artist = up?.artistText ?? '';
    final label = switch (pv.kind) {
      NextKind.track => '下一首：$name${artist.isEmpty ? '' : ' — $artist'}',
      NextKind.repeatCurrent => '单曲循环：$name',
      NextKind.endOfQueue => '已是队列最后一首',
      NextKind.unknown => '下一首：随机',
      NextKind.none => '',
    };
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: InkWell(
        borderRadius: BorderRadius.circular(8),
        onTap: pv.tappable ? () => player.next() : null,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
          child: Text(
            pv.tappable ? '$label  ›' : label,
            textAlign: TextAlign.center,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 11, color: scheme.onSurfaceVariant),
          ),
        ),
      ),
    );
  }

  IconData _playModeIcon(PlayMode mode) => switch (mode) {
        PlayMode.sequence => Icons.repeat_rounded,
        PlayMode.loopOne => Icons.repeat_one_rounded,
        PlayMode.shuffle => Icons.shuffle_rounded,
      };

  String _playModeLabel(PlayMode mode) => switch (mode) {
        PlayMode.sequence => '顺序播放',
        PlayMode.loopOne => '单曲循环',
        PlayMode.shuffle => '随机播放',
      };

  /// 工具行统一两字短标签，避免一行里 2 字/4 字混排造成参差。
  String _playModeShortLabel(PlayMode mode) => switch (mode) {
        PlayMode.sequence => '顺序',
        PlayMode.loopOne => '单曲',
        PlayMode.shuffle => '随机',
      };

  /// 小胶囊标签（参考图 NETEASE / Lossless / QRC 那一排）。
  Widget _infoTag(ColorScheme scheme, String label,
          {IconData? trailing, bool highlight = false}) =>
      Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
        decoration: BoxDecoration(
          color: highlight ? scheme.primaryContainer : null,
          border: highlight ? null : Border.all(color: scheme.outlineVariant),
          borderRadius: BorderRadius.circular(6),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(label,
                style: TextStyle(
                    color: highlight
                        ? scheme.onPrimaryContainer
                        : scheme.onSurfaceVariant,
                    fontSize: 11,
                    fontWeight: highlight ? FontWeight.w700 : FontWeight.w400,
                    letterSpacing: 0.4)),
            if (trailing != null) ...[
              const SizedBox(width: 2),
              Icon(trailing,
                  size: 13,
                  color: highlight
                      ? scheme.onPrimaryContainer
                      : scheme.onSurfaceVariant),
            ],
          ],
        ),
      );

  /// 底部主控制区：上一首 / 播放暂停 / 下一首。
  /// 参考网易云官方播放页，主控只保留三枚居中大按钮，左右辅控弱化为无底色小图标；
  /// 手机竖屏把播放模式与定时收进曲目信息下方的工具行（[showAux] = false）。
  Widget _transportRow(
    PlayerController player,
    ColorScheme scheme, {
    bool compact = false,
    bool showAux = true,
  }) {
    final playSize = compact ? 62.0 : 74.0;
    final auxColor = scheme.onSurfaceVariant;
    final play = GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: player.toggle,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 220),
        curve: AppCurve.decelerate,
        width: playSize,
        height: playSize,
        decoration: BoxDecoration(
          color: scheme.onSurface.withValues(alpha: 0.10),
          shape: BoxShape.circle,
          border: Border.all(
            color: scheme.onSurface.withValues(alpha: 0.10),
            width: 1,
          ),
        ),
        child: Icon(
          player.playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
          size: compact ? 34 : 40,
          color: scheme.onSurface,
        ),
      ),
    );
    return Row(
      children: [
        Expanded(
          child: Align(
            alignment: Alignment.centerLeft,
            child: showAux
                ? _plainControl(
                    icon: _playModeIcon(player.playMode),
                    tooltip: _playModeLabel(player.playMode),
                    color: auxColor,
                    size: 21,
                    onTap: player.cyclePlayMode,
                  )
                : const SizedBox.shrink(),
          ),
        ),
        Row(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            _plainControl(
              icon: Icons.skip_previous_rounded,
              tooltip: '上一首',
              color: scheme.onSurface,
              size: compact ? 32 : 36,
              touch: compact ? 46 : 52,
              onTap: player.previous,
            ),
            SizedBox(width: compact ? 26 : 30),
            play,
            SizedBox(width: compact ? 26 : 30),
            _plainControl(
              icon: Icons.skip_next_rounded,
              tooltip: '下一首',
              color: scheme.onSurface,
              size: compact ? 32 : 36,
              touch: compact ? 46 : 52,
              onTap: player.next,
            ),
          ],
        ),
        Expanded(
          child: Align(
            alignment: Alignment.centerRight,
            child: showAux
                ? Consumer<SleepTimerController>(
                    builder: (context, timer, _) => _plainControl(
                      icon: timer.active
                          ? Icons.timer_rounded
                          : Icons.timer_outlined,
                      tooltip: '定时关闭',
                      color: timer.active ? scheme.primary : auxColor,
                      size: 21,
                      onTap: () => SleepTimerSheet.show(context),
                    ),
                  )
                : const SizedBox.shrink(),
          ),
        ),
      ],
    );
  }

  SliderThemeData _sliderStyle(ColorScheme scheme,
      {required bool compact, required bool stacked}) {
    return SliderTheme.of(context).copyWith(
      trackHeight: stacked ? 2.5 : (compact ? 3 : 4),
      activeTrackColor: scheme.onSurface.withValues(alpha: 0.92),
      inactiveTrackColor: scheme.onSurface.withValues(alpha: 0.22),
      thumbColor: scheme.onSurface,
      overlayColor: scheme.onSurface.withValues(alpha: 0.10),
      thumbShape: RoundSliderThumbShape(
          enabledThumbRadius: stacked ? 4.5 : (compact ? 5 : 7)),
      overlayShape: RoundSliderOverlayShape(overlayRadius: stacked ? 12 : 16),
      trackShape: const RoundedRectSliderTrackShape(),
    );
  }

  /// 进度条。手机竖屏用官方同款「细轨道 + 下方左时长 / 右总时长」；
  /// 桌面与横屏保留单行紧凑样式。
  Widget _progressRow(
    PlayerController player,
    Duration pos,
    Duration total,
    ColorScheme scheme, {
    bool compact = false,
    bool stacked = false,
  }) {
    final maxMs = total.inMilliseconds.toDouble();
    final posMs = pos.inMilliseconds.clamp(0, maxMs > 0 ? maxMs : 1);
    final labelStyle = TextStyle(
      fontSize: compact ? 11 : 12,
      color: scheme.onSurface.withValues(alpha: 0.62),
      fontFeatures: [ui.FontFeature.tabularFigures()],
    );
    final sliderTheme = Theme(
      data: Theme.of(context).copyWith(
        materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
      ),
      child: SliderTheme(
        data: _sliderStyle(scheme, compact: compact, stacked: stacked),
        child: Slider(
          value: posMs.toDouble(),
          max: maxMs > 0 ? maxMs : 1,
          onChanged: (v) => player.seek(Duration(milliseconds: v.round())),
        ),
      ),
    );
    if (!stacked) {
      return Row(
        children: [
          SizedBox(
            width: compact ? 38 : 44,
            child: Text(formatDuration(pos), style: labelStyle),
          ),
          Expanded(child: sliderTheme),
          SizedBox(
            width: compact ? 38 : 44,
            child: Text(formatDuration(total),
                textAlign: TextAlign.right, style: labelStyle),
          ),
        ],
      );
    }
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        sliderTheme,
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4),
          child: SizedBox(
            height: 20,
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(formatDuration(pos), style: labelStyle),
                Text(formatDuration(total), style: labelStyle),
              ],
            ),
          ),
        ),
      ],
    );
  }

  /// 圆形封面外的同色系光环舞台（参考网易云官方播放页的环形光晕）。
  Widget _mobileCoverStage(String coverUrl, double side, bool coverRound,
      bool coverSpin, bool playing, ColorScheme scheme) {
    if (!coverRound) {
      return _mobileCover(
          coverUrl, side, coverRound, coverSpin, playing, scheme);
    }
    final halo = side * 1.36;
    return SizedBox(
      width: halo,
      height: halo,
      child: Stack(
        alignment: Alignment.center,
        children: [
          Positioned.fill(
            child: IgnorePointer(
              child: RepaintBoundary(
                child: CustomPaint(
                  painter: _CoverAuraPainter(
                    primary: scheme.primary,
                    secondary: scheme.tertiary,
                  ),
                ),
              ),
            ),
          ),
          _mobileCover(coverUrl, side, coverRound, coverSpin, playing, scheme),
        ],
      ),
    );
  }

  /// 手机端大封面：圆形唱片（可选旋转）带悬浮投影，方形为大圆角卡片。
  Widget _mobileCover(String coverUrl, double cover, bool coverRound,
      bool coverSpin, bool playing, ColorScheme scheme) {
    Widget img = sourceImage(
      coverUrl,
      gaplessPlayback: false,
      width: cover,
      height: cover,
      fit: BoxFit.cover,
      errorBuilder: (_, __, ___) => Container(
        width: cover,
        height: cover,
        color: scheme.surfaceContainerHighest,
        child: const Icon(Icons.album, size: 96),
      ),
    );
    if (coverRound) {
      if (coverSpin) {
        // 旋转动画关在独立重绘层里：每帧只更新 Transform，外层的大模糊投影
        // 与 ClipOval 不跟着重绘，避免播放时 60fps 反复栅格化阴影导致掉帧。
        img = RepaintBoundary(
          child: _SpinningCover(playing: playing, child: img),
        );
      }
      return Container(
        width: cover,
        height: cover,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          // 只保留一层轻投影；彩色光晕由背后独立 RepaintBoundary 的
          // _CoverAuraPainter 提供，不再叠加第二层 blur=46 的大阴影。
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.35),
              blurRadius: 24,
              offset: const Offset(0, 8),
            ),
          ],
        ),
        child: ClipOval(child: img),
      );
    }
    return Container(
      width: cover,
      height: cover,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(24),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.32),
            blurRadius: 24,
            offset: const Offset(0, 10),
          ),
        ],
      ),
      child: ClipRRect(borderRadius: BorderRadius.circular(24), child: img),
    );
  }

  /// 手机竖版播放页主体（参考网易云官方播放页）：居中封面 + 柔和光环、
  /// 左对齐歌名/歌手与右侧收藏/评论/加歌单动作、单行动态歌词、低干扰工具行。
  /// 进度条与主控由外层共用，主控只保留三枚居中按钮。
  Widget _mobileBody(
      PlayerController player,
      LyricController lyric,
      ColorScheme scheme,
      List<LyricLine> lines,
      bool coverRound,
      bool coverSpin,
      AppSettings settings,
      ValueListenable<Duration> position,
      bool isVip) {
    final song = player.current;
    if (song == null) return const SizedBox.shrink();
    final coverUrl = _coverOf(song);
    return LayoutBuilder(
      builder: (context, constraints) {
        final availH =
            constraints.maxHeight.isFinite ? constraints.maxHeight : 800.0;
        final short = availH < 430;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              child: LayoutBuilder(
                builder: (context, box) {
                  final wLimit = box.maxWidth * (coverRound ? 0.70 : 0.72);
                  final hLimit = box.maxHeight * (coverRound ? 1 / 1.36 : 0.92);
                  final side = math
                      .min(math.min(wLimit, hLimit), 310.0)
                      .clamp(72.0, 310.0)
                      .toDouble();
                  return Center(
                    child: _mobileCoverStage(coverUrl, side, coverRound,
                        coverSpin, player.playing, scheme),
                  );
                },
              ),
            ),
            SizedBox(height: short ? 6 : 10),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 22),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  Expanded(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        SongTitle(
                          song: song,
                          textAlign: TextAlign.start,
                          style: TextStyle(
                            color: scheme.onSurface,
                            fontSize: 17,
                            height: 1.25,
                            fontWeight: FontWeight.w600,
                            letterSpacing: -0.1,
                          ),
                        ),
                        const SizedBox(height: 3),
                        Row(
                          children: [
                            Flexible(
                              child: SongArtistsText(
                                song,
                                style: TextStyle(
                                  color:
                                      scheme.onSurface.withValues(alpha: 0.72),
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w400,
                                ),
                              ),
                            ),
                            if (song.album.isNotEmpty)
                              Flexible(
                                child: Text(
                                  ' · ${song.album}',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    color: scheme.onSurface
                                        .withValues(alpha: 0.58),
                                    fontSize: 12.5,
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ],
                    ),
                  ),
                  if (song.filePath == null) ...[
                    LikeButton(songId: song.id, size: 23),
                    _plainControl(
                      icon: Icons.chat_bubble_outline_rounded,
                      tooltip: '评论',
                      color: scheme.onSurfaceVariant,
                      size: 21,
                      touch: 40,
                      onTap: () =>
                          CommentsSheet.show(context, song.id, song.name),
                    ),
                    _plainControl(
                      icon: Icons.playlist_add_rounded,
                      tooltip: '添加到歌单',
                      color: scheme.onSurfaceVariant,
                      size: 23,
                      touch: 40,
                      onTap: () => showAddToPlaylist(context, song),
                    ),
                  ],
                ],
              ),
            ),
            SizedBox(height: short ? 4 : 8),
            GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: _enterLyrics,
              child: Padding(
                padding:
                    const EdgeInsets.symmetric(horizontal: 20, vertical: 4),
                // 固定槽高：歌词行有无译文、是否当前行都不改变高度，
                // 上方歌名/歌手信息不会因为切行或字号变化上下跳。
                // 右侧小上箭头提示可点/上滑展开完整歌词。
                child: SizedBox(
                  height: 38,
                  child: Row(
                    children: [
                      Expanded(
                        child: _mobileLyricStrip(
                            player, lyric, lines, scheme, position),
                      ),
                      Icon(
                        Icons.keyboard_arrow_up_rounded,
                        size: 18,
                        color: scheme.onSurfaceVariant.withValues(alpha: 0.55),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            SizedBox(height: short ? 2 : 4),
            _mobileUtilityRow(player, scheme, song, settings, isVip),
            const SizedBox(height: 4),
          ],
        );
      },
    );
  }

  /// 手机竖屏的低干扰工具行：播放模式 / 倍速 / 定时关闭 / 播放音质。
  /// 完整歌词入口已移除，改为点击播放页空白区域进入。
  Widget _mobileUtilityRow(PlayerController player, ColorScheme scheme,
      Song song, AppSettings settings, bool isVip) {
    Widget item({
      Key? key,
      required IconData icon,
      String? label,
      required String tooltip,
      required VoidCallback onTap,
      bool highlight = false,
      bool trailingChevron = false,
    }) {
      final fg = highlight ? scheme.primary : scheme.onSurfaceVariant;
      return Tooltip(
        key: key,
        message: tooltip,
        child: InkResponse(
          onTap: onTap,
          radius: 22,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 7),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(icon, size: 20, color: fg),
                if (label != null) ...[
                  const SizedBox(width: 5),
                  Text(
                    label,
                    style: TextStyle(
                      color: fg,
                      fontSize: 12,
                      fontWeight: highlight ? FontWeight.w600 : FontWeight.w500,
                    ),
                  ),
                ],
                if (trailingChevron) ...[
                  const SizedBox(width: 3),
                  _TinyChevronDown(color: fg.withValues(alpha: 0.78)),
                ],
              ],
            ),
          ),
        ),
      );
    }

    return Center(
      child: FittedBox(
        fit: BoxFit.scaleDown,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            item(
              icon: _playModeIcon(player.playMode),
              label: _playModeShortLabel(player.playMode),
              tooltip: _playModeLabel(player.playMode),
              onTap: player.cyclePlayMode,
            ),
            const SizedBox(width: 4),
            item(
              icon: Icons.speed_rounded,
              label: '倍速',
              tooltip: '播放倍速 ${playbackSpeedLabel(player.playbackSpeed)}',
              highlight: !isDefaultPlaybackSpeed(player.playbackSpeed),
              onTap: () => showPlaybackSpeedSheet(context, player),
            ),
            const SizedBox(width: 4),
            Consumer<SleepTimerController>(
              builder: (context, timer, _) => item(
                icon: timer.active ? Icons.timer_rounded : Icons.timer_outlined,
                label: '定时',
                tooltip: '定时关闭',
                highlight: timer.active,
                onTap: () => SleepTimerSheet.show(context),
              ),
            ),
            if (song.filePath == null) ...[
              const SizedBox(width: 4),
              item(
                key: const ValueKey('player-quality-utility'),
                icon: Icons.high_quality_rounded,
                label: qualityShortLabel(
                    effectiveQualityBr(settings.qualityBr, isVip: isVip)),
                tooltip:
                    '播放音质 · ${qualityLabel(effectiveQualityBr(settings.qualityBr, isVip: isVip))}',
                trailingChevron: true,
                onTap: () => _showQualitySheet(settings, isVip: isVip),
              ),
            ],
          ],
        ),
      ),
    );
  }

  /// 手机横屏专用布局：左封面 + 右歌名/歌词/进度/紧凑控制，避免竖版控件在矮屏溢出。
  Widget _mobileLandscapeBody(
      PlayerController player,
      LyricController lyric,
      ColorScheme scheme,
      List<LyricLine> lines,
      bool coverRound,
      bool coverSpin,
      AppSettings settings,
      ValueListenable<Duration> position,
      bool isVip) {
    final song = player.current;
    if (song == null) return const SizedBox.shrink();
    final coverUrl = _coverOf(song);
    return LayoutBuilder(
      builder: (context, constraints) {
        final maxH =
            constraints.maxHeight.isFinite ? constraints.maxHeight : 280.0;
        final coverW = (constraints.maxWidth * 0.34).clamp(120.0, 320.0);
        final cover = (maxH - 8).clamp(110.0, coverW).toDouble();
        return Row(
          children: [
            Center(
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: _mobileCover(coverUrl, cover, coverRound, coverSpin,
                    player.playing, scheme),
              ),
            ),
            const SizedBox(width: 20),
            Expanded(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(song.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                          fontSize: 17,
                          fontWeight: FontWeight.w600,
                          color: scheme.onSurface)),
                  const SizedBox(height: 2),
                  SongArtistsText(
                    song,
                    style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w400,
                        color: scheme.onSurface.withValues(alpha: 0.72)),
                  ),
                  const SizedBox(height: 6),
                  _mobileLyricStrip(player, lyric, lines, scheme, position),
                  const SizedBox(height: 6),
                  ValueListenableBuilder<Duration>(
                    valueListenable: position,
                    builder: (context, pos, _) {
                      final total = player.player.duration ?? song.duration;
                      return _progressRow(player, pos, total, scheme,
                          compact: true);
                    },
                  ),
                  const SizedBox(height: 2),
                  _transportRow(player, scheme, compact: true),
                ],
              ),
            ),
          ],
        );
      },
    );
  }

  /// 圆形唱片封面（外圈描边 + 内嵌圆图），供 PC/手机在「旋转/静止」两种模式下复用。
  Widget _discCover(
      String coverUrl, ColorScheme scheme, double outer, double inner) {
    return Container(
      width: outer,
      height: outer,
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: scheme.outlineVariant,
        shape: BoxShape.circle,
      ),
      child: ClipOval(
        child: sourceImage(coverUrl,
            gaplessPlayback: false,
            width: inner,
            height: inner,
            fit: BoxFit.cover,
            errorBuilder: (_, __, ___) => Container(
                  width: inner,
                  height: inner,
                  color: scheme.surfaceContainerHighest,
                  child: const Icon(Icons.album, size: 112),
                )),
      ),
    );
  }

  /// 手机竖版：一行当前歌词（纯展示）。稳定单行 + 译文小字 + 卡拉OK逐句填充；
  /// 完整歌词的入口是歌名行的独立按钮（与收藏并排），不整行可点。
  Widget _mobileLyricStrip(
      PlayerController player,
      LyricController lyric,
      List<LyricLine> lines,
      ColorScheme scheme,
      ValueListenable<Duration> position) {
    return ValueListenableBuilder<Duration>(
      valueListenable: position,
      builder: (context, pos, _) {
        final eff = shiftedLyricPosition(pos, lyric.offsetMs);
        final i = LrcParser.indexAt(lines, eff);
        final progress = LrcParser.lineProgress(lines, i, eff);
        final song = player.current;
        String main;
        var sub = '';
        var p = 0.0;
        var karaoke = false;
        if (lines.isEmpty) {
          main = lyric.loading ? '歌词加载中…' : (lyric.error ?? '暂无歌词，享受旋律吧');
        } else if (i >= 0 && i < lines.length) {
          main = lines[i].text;
          karaoke = true;
          p = progress;
          if (lines[i].translation.isNotEmpty &&
              context.read<AppSettings>().showTranslation) {
            sub = lines[i].translation;
          }
        } else {
          main = song?.name ?? '';
          sub = song?.artistText ?? '';
        }
        return Column(
          mainAxisSize: MainAxisSize.min,
          mainAxisAlignment: MainAxisAlignment.start,
          children: [
            // 主歌词固定 20dp 槽位：15/16 字号切换、有无卡拉 OK 都不改高度。
            SizedBox(
              height: 20,
              child: Center(
                child: LyricText(
                    text: main,
                    active: karaoke,
                    progress: p,
                    baseSize: kMobileLyricStripBaseFontSize,
                    activeSize: kMobileLyricStripActiveFontSize,
                    activeWeight: FontWeight.w500,
                    baseWeight: FontWeight.w400,
                    brightColor: scheme.onSurface,
                    dimColor: scheme.onSurface.withValues(alpha: 0.72)),
              ),
            ),
            const SizedBox(height: 3),
            // 译文槽位常驻：行与行之间有无译文都不会让上方信息块跳位。
            SizedBox(
              height: 14,
              child: sub.isEmpty
                  ? null
                  : Text(sub,
                      textAlign: TextAlign.center,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                          fontSize: kMobileLyricStripTranslationFontSize,
                          height: 1.2,
                          color:
                              scheme.onSurfaceVariant.withValues(alpha: 0.78))),
            ),
          ],
        );
      },
    );
  }
}

/// 预烘焙的封面模糊背景：只在封面或屏幕比例变化时做一次小尺寸高斯模糊，
/// 之后整页（含打开评论区、切歌词页、弹层动画）只贴一张静态纹理。
class _CoverBackdrop extends StatefulWidget {
  const _CoverBackdrop({required this.coverUrl, required this.fallback});

  final String coverUrl;
  final Color fallback;

  @override
  State<_CoverBackdrop> createState() => _CoverBackdropState();
}

class _CoverBackdropState extends State<_CoverBackdrop> {
  static const int _textureWidth = 300;
  ui.Image? _image;
  ImageStream? _stream;
  ImageStreamListener? _listener;
  String? _bakeKey;
  int _generation = 0;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _ensureBaked();
  }

  @override
  void didUpdateWidget(covariant _CoverBackdrop oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.coverUrl != widget.coverUrl) _ensureBaked();
  }

  void _ensureBaked() {
    final media = MediaQuery.maybeOf(context);
    final logicalW = (media?.size.width ?? 393.0).clamp(240.0, 1000.0);
    final logicalH = (media?.size.height ?? 873.0).clamp(240.0, 2000.0);
    final key = '${widget.coverUrl}|${logicalW.round()}x${logicalH.round()}';
    if (key == _bakeKey) return;
    _bakeKey = key;
    _resolve(logicalW, logicalH);
  }

  void _stopStream() {
    final stream = _stream;
    final listener = _listener;
    if (stream != null && listener != null) {
      stream.removeListener(listener);
    }
    _stream = null;
    _listener = null;
  }

  void _resolve(double logicalW, double logicalH) {
    _stopStream();
    final gen = ++_generation;
    final raw = sourceImgUrl(widget.coverUrl);
    if (raw.isEmpty) {
      _replaceImage(null);
      return;
    }
    final remote = raw.startsWith('https://') || raw.startsWith('http://');
    final ImageProvider base;
    if (remote) {
      base = SourceImageProvider(raw);
    } else {
      base = FileImage(io.File(raw));
    }
    final provider = ResizeImage(
      base,
      width: 360,
      allowUpscaling: false,
      policy: ResizeImagePolicy.fit,
    );
    final stream = provider.resolve(const ImageConfiguration());
    late final ImageStreamListener listener;
    listener = ImageStreamListener(
      (info, _) {
        if (!mounted || gen != _generation) return;
        _stopStream();
        _bake(info.image, logicalW, logicalH, gen);
      },
      onError: (Object _, StackTrace? __) {
        if (mounted && gen == _generation) _stopStream();
      },
    );
    _stream = stream;
    _listener = listener;
    stream.addListener(listener);
  }

  Future<void> _bake(
      ui.Image source, double logicalW, double logicalH, int gen) async {
    final targetW = _textureWidth;
    final targetH =
        (targetW * logicalH / logicalW).round().clamp(200, 900).toInt();
    final srcAspect = source.width / source.height;
    final dstAspect = targetW / targetH;
    Rect src;
    if (srcAspect > dstAspect) {
      final w = source.height * dstAspect;
      src =
          Rect.fromLTWH((source.width - w) / 2, 0, w, source.height.toDouble());
    } else {
      final h = source.width / dstAspect;
      src =
          Rect.fromLTWH(0, (source.height - h) / 2, source.width.toDouble(), h);
    }
    // 还原原设计 1.15 倍轻微放大，模糊边缘不会露出透明/灰边。
    const zoom = 1.15;
    final zw = src.width / zoom;
    final zh = src.height / zoom;
    src = Rect.fromLTWH(src.left + (src.width - zw) / 2,
        src.top + (src.height - zh) / 2, zw, zh);
    final sigma = 46.0 * targetW / logicalW;
    final paint = Paint()
      ..filterQuality = FilterQuality.medium
      ..imageFilter = ui.ImageFilter.blur(
          sigmaX: sigma, sigmaY: sigma, tileMode: ui.TileMode.clamp);
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    canvas.drawImageRect(source, src,
        Rect.fromLTWH(0, 0, targetW.toDouble(), targetH.toDouble()), paint);
    final picture = recorder.endRecording();
    ui.Image? baked;
    try {
      baked = await picture.toImage(targetW, targetH);
    } catch (_) {
      baked = null;
    } finally {
      picture.dispose();
    }
    if (!mounted || gen != _generation) {
      baked?.dispose();
      return;
    }
    if (baked != null) _replaceImage(baked);
  }

  void _replaceImage(ui.Image? next) {
    final old = _image;
    if (identical(old, next)) return;
    setState(() => _image = next);
    if (old != null) {
      // RawImage 可能还在画旧帧，等本帧结束再释放旧纹理。
      WidgetsBinding.instance.addPostFrameCallback((_) => old.dispose());
    }
  }

  @override
  void dispose() {
    _stopStream();
    _generation++;
    _image?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final image = _image;
    if (image == null) return ColoredBox(color: widget.fallback);
    return RawImage(
      image: image,
      fit: BoxFit.fill,
      filterQuality: FilterQuality.low,
    );
  }
}

/// 圆形封面外的同色系数字光环（细环由内向外渐淡 + 柔和径向光晕）。
class _CoverAuraPainter extends CustomPainter {
  const _CoverAuraPainter({required this.primary, required this.secondary});

  final Color primary;
  final Color secondary;

  @override
  void paint(Canvas canvas, Size size) {
    final center = size.center(Offset.zero);
    final radius = size.shortestSide / 2;
    final glow = Paint()
      ..shader = RadialGradient(
        colors: [
          primary.withValues(alpha: 0.34),
          primary.withValues(alpha: 0.12),
          Colors.transparent,
        ],
        stops: const [0.42, 0.72, 1.0],
      ).createShader(Rect.fromCircle(center: center, radius: radius));
    canvas.drawCircle(center, radius, glow);

    final ringColor = Color.lerp(primary, secondary, 0.28) ?? primary;
    for (var i = 0; i < 4; i++) {
      final factor = 0.785 + i * 0.048;
      final alpha = 0.32 - i * 0.065;
      final paint = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = i == 0 ? 1.6 : 1.0
        ..color = ringColor.withValues(alpha: alpha);
      canvas.drawCircle(center, radius * factor, paint);
    }
  }

  @override
  bool shouldRepaint(covariant _CoverAuraPainter oldDelegate) =>
      oldDelegate.primary != primary || oldDelegate.secondary != secondary;
}

/// 歌词行：当前行用“逐句进度填充”（左半亮色渐变推进），并带字号/颜色过渡。
/// 圆形唱片旋转：播放时持续旋转、暂停停在当前角度（唱片感）。
class _SpinningCover extends StatefulWidget {
  const _SpinningCover({required this.playing, required this.child});
  final bool playing;
  final Widget child;

  @override
  State<_SpinningCover> createState() => _SpinningCoverState();
}

class _SpinningCoverState extends State<_SpinningCover>
    with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
    vsync: this,
    duration: const Duration(seconds: 24),
  );

  @override
  void initState() {
    super.initState();
    if (widget.playing) _c.repeat();
  }

  @override
  void didUpdateWidget(_SpinningCover old) {
    super.didUpdateWidget(old);
    if (widget.playing && !_c.isAnimating) {
      _c.repeat();
    } else if (!widget.playing && _c.isAnimating) {
      _c.stop(); // 暂停：停在当前角度，不回弹。
    }
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _c,
      child: widget.child,
      builder: (context, child) => Transform.rotate(
        angle: _c.value * 2 * math.pi,
        child: child,
      ),
    );
  }
}

/// 完整歌词视图（手机播放页内原地切换）：多行滚动 + 卡拉OK逐句填充 + 译文 + 点击跳转。
///
/// 性能约定：外层播放页的模糊背景与歌词页共用，不在本页重复做全屏高斯模糊；
/// 位置更新只驱动当前行的 `LyricText`，不再每帧重建整个 ListView。
class _LyricsPage extends StatefulWidget {
  const _LyricsPage({
    required this.player,
    required this.lyric,
    required this.onExit,
    required this.position,
    required this.deepBase,
  });
  final PlayerController player;
  final LyricController lyric;

  /// 与播放页一致的深色基底：歌词页只叠半透明暗纱，不再另铺一块纯黑底，
  /// 切换前后背景保持同一张模糊封面与同色系渐变。
  final Color deepBase;

  /// 点击顶部收起键或歌词页空白处，原地切回播放页，不操作路由栈。
  final VoidCallback onExit;

  /// 与播放页共享的高刷播放位置（约 60Hz 墙钟外推）。
  final ValueListenable<Duration> position;

  @override
  State<_LyricsPage> createState() => _LyricsPageState();
}

class _LyricsPageState extends State<_LyricsPage> {
  double _lyricExtent = lyricsPageLineExtent(kLyricFontSizeDefault);
  final _scroll = ScrollController();
  final ValueNotifier<int> _activeIndex = ValueNotifier<int>(-1);
  final ValueNotifier<double> _progress = ValueNotifier<double>(0);
  int _lastIdx = -1;
  List<LyricLine> _linesRef = const [];

  @override
  void initState() {
    super.initState();
    _linesRef = widget.lyric.lines;
    widget.position.addListener(_syncPosition);
    widget.lyric.addListener(_onLyricChanged);
    _syncPosition();
  }

  @override
  void didUpdateWidget(covariant _LyricsPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.position != widget.position) {
      oldWidget.position.removeListener(_syncPosition);
      widget.position.addListener(_syncPosition);
      _syncPosition();
    }
    if (oldWidget.lyric != widget.lyric) {
      oldWidget.lyric.removeListener(_onLyricChanged);
      widget.lyric.addListener(_onLyricChanged);
      _linesRef = widget.lyric.lines;
    }
  }

  @override
  void dispose() {
    widget.position.removeListener(_syncPosition);
    widget.lyric.removeListener(_onLyricChanged);
    _activeIndex.dispose();
    _progress.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _onLyricChanged() {
    final lines = widget.lyric.lines;
    if (!identical(lines, _linesRef)) {
      _linesRef = lines;
      _lastIdx = -1;
      _activeIndex.value = -1;
    }
    _syncPosition();
  }

  void _syncPosition() {
    if (!mounted) return;
    final lyric = widget.lyric;
    final lines = lyric.lines;
    if (lines.isEmpty) {
      if (_activeIndex.value != -1) _activeIndex.value = -1;
      if (_progress.value != 0) _progress.value = 0;
      return;
    }
    final eff = shiftedLyricPosition(widget.position.value, lyric.offsetMs);
    final i = LrcParser.indexAt(lines, eff);
    final p = LrcParser.lineProgress(lines, i, eff);
    if (i != _activeIndex.value) _activeIndex.value = i;
    if (p != _progress.value) _progress.value = p;
    if (i != _lastIdx) {
      _lastIdx = i;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _autoScroll(i);
      });
    }
  }

  void _autoScroll(int idx) {
    if (!_scroll.hasClients || idx < 0) return;
    final viewport = _scroll.position.viewportDimension;
    final target = (idx * _lyricExtent - viewport / 2 + _lyricExtent / 2)
        .clamp(0.0, _scroll.position.maxScrollExtent);
    _scroll.animateTo(target,
        duration: const Duration(milliseconds: 320),
        curve: AppCurve.decelerate);
  }

  @override
  Widget build(BuildContext context) {
    final player = widget.player;
    final lyric = widget.lyric;
    final scheme = Theme.of(context).colorScheme;
    final settings = context.watch<AppSettings>();
    final auth = context.watch<AuthController>();
    final isVip = (auth.profile?.vipType ?? 0) != 0;
    final lyricSize = settings.lyricFontSize;
    final newExtent = lyricsPageLineExtent(lyricSize);
    if (newExtent != _lyricExtent) {
      _lyricExtent = newExtent;
      _lastIdx = -1;
      WidgetsBinding.instance.addPostFrameCallback((_) => _syncPosition());
    }
    final song = player.current;
    // 共用播放页的模糊封面与渐变压暗；这里只再罩一层 32% 暗纱，
    // 既保住浅色封面上的白字对比度，又保留同一套背景色不跳变。
    final deepBase = widget.deepBase;
    final lyricBright = Colors.white;
    final lyricDim = Colors.white.withValues(alpha: 0.68);
    final lines = lyric.lines;
    final hasTranslation = lines.any((l) => l.translation.isNotEmpty);
    final bottomInset = MediaQuery.paddingOf(context).bottom;
    return Material(
      type: MaterialType.transparency,
      child: Stack(
        fit: StackFit.expand,
        children: [
          // 背景模糊层与渐变压暗由外层播放页统一提供（只栅格化一次），
          // 这里只叠半透明暗纱提高歌词对比度，不再盖成另一块纯色页面。
          const Positioned.fill(
            child: IgnorePointer(
              child: ColoredBox(color: Color(0x52000000)),
            ),
          ),
          SafeArea(
            bottom: false,
            child: Column(
              children: [
                // 顶栏支持向下甩动收起歌词层，和收起箭头/点击空白处同一动作。
                GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onVerticalDragEnd: (d) {
                    if ((d.primaryVelocity ?? 0) > 260) widget.onExit();
                  },
                  child: AppBar(
                    backgroundColor: Colors.transparent,
                    surfaceTintColor: Colors.transparent,
                    scrolledUnderElevation: 0,
                    foregroundColor: lyricBright,
                    automaticallyImplyLeading: false,
                    leading: IconButton(
                      icon: const Icon(Icons.expand_more_rounded),
                      tooltip: '返回播放页',
                      onPressed: widget.onExit,
                    ),
                    title: Text(song?.name ?? '歌词',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w500,
                          color: lyricBright.withValues(alpha: 0.90),
                        )),
                    actions: [
                      ListenableBuilder(
                        listenable: lyric,
                        builder: (context, _) => TextButton(
                          onPressed: () => showLyricOffsetSheet(context, lyric),
                          style: TextButton.styleFrom(
                            foregroundColor:
                                lyricBright.withValues(alpha: 0.88),
                            textStyle: const TextStyle(
                                fontSize: 13, fontWeight: FontWeight.w500),
                          ),
                          child: Text('歌词 ${lyricOffsetLabel(lyric.offsetMs)}'),
                        ),
                      ),
                      IconButton(
                        tooltip: '歌词设置',
                        icon: const Icon(Icons.tune_rounded),
                        onPressed: () => Navigator.of(context).push(
                          MaterialPageRoute<void>(
                            builder: (_) => const LyricsSettingsPage(),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                Expanded(
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      GestureDetector(
                        behavior: HitTestBehavior.translucent,
                        onTap: widget.onExit,
                        child: lines.isEmpty
                            ? Center(
                                child: Text(
                                    lyric.loading
                                        ? '歌词加载中…'
                                        : (lyric.error ?? '暂无歌词，享受旋律吧'),
                                    style: TextStyle(
                                        color: scheme.onSurfaceVariant,
                                        fontSize: 14)),
                              )
                            : ListView.builder(
                                controller: _scroll,
                                physics: const BouncingScrollPhysics(),
                                padding:
                                    const EdgeInsets.fromLTRB(20, 44, 20, 56),
                                itemCount: lines.length,
                                itemExtent: _lyricExtent,
                                itemBuilder: (context, li) {
                                  final line = lines[li];
                                  final hasTrans =
                                      line.translation.isNotEmpty &&
                                          settings.showTranslation;
                                  return ValueListenableBuilder<int>(
                                    valueListenable: _activeIndex,
                                    builder: (context, activeIndex, _) {
                                      final active = activeIndex == li;
                                      final text = active
                                          ? ValueListenableBuilder<double>(
                                              valueListenable: _progress,
                                              builder: (context, p, _) =>
                                                  LyricText(
                                                text: line.text,
                                                active: true,
                                                progress: p,
                                                baseSize:
                                                    lyricsPageBaseFontSize(
                                                        lyricSize),
                                                activeSize:
                                                    lyricsPageActiveFontSize(
                                                        lyricSize),
                                                brightColor: lyricBright,
                                                dimColor: lyricDim,
                                              ),
                                            )
                                          : LyricText(
                                              text: line.text,
                                              active: false,
                                              progress: 0,
                                              baseSize: lyricsPageBaseFontSize(
                                                  lyricSize),
                                              activeSize:
                                                  lyricsPageActiveFontSize(
                                                      lyricSize),
                                              brightColor: lyricBright,
                                              dimColor: lyricDim,
                                            );
                                      return GestureDetector(
                                        onTap: () => player.seek(line.time),
                                        child: Padding(
                                          padding: const EdgeInsets.symmetric(
                                              horizontal: 2),
                                          child: Column(
                                            mainAxisAlignment:
                                                MainAxisAlignment.center,
                                            children: [
                                              text,
                                              if (hasTrans)
                                                Padding(
                                                  padding:
                                                      const EdgeInsets.only(
                                                          top: 3),
                                                  child: Text(line.translation,
                                                      textAlign:
                                                          TextAlign.center,
                                                      maxLines: 1,
                                                      overflow:
                                                          TextOverflow.ellipsis,
                                                      style: TextStyle(
                                                          fontSize:
                                                              lyricsPageTranslationFontSize(
                                                                  lyricSize,
                                                                  active:
                                                                      active),
                                                          height: 1.2,
                                                          color: active
                                                              ? lyricBright
                                                                  .withValues(
                                                                      alpha:
                                                                          0.86)
                                                              : lyricDim)),
                                                ),
                                            ],
                                          ),
                                        ),
                                      );
                                    },
                                  );
                                },
                              ),
                      ),
                      // 歌词滚到底部播控坞上方时渐隐进同色底，避免文字被播控区硬切。
                      if (lines.isNotEmpty)
                        Positioned(
                          left: 0,
                          right: 0,
                          bottom: 0,
                          height: 52,
                          child: IgnorePointer(
                            child: DecoratedBox(
                              decoration: BoxDecoration(
                                gradient: LinearGradient(
                                  begin: Alignment.topCenter,
                                  end: Alignment.bottomCenter,
                                  colors: [
                                    deepBase.withValues(alpha: 0),
                                    deepBase.withValues(alpha: 0.72),
                                    deepBase.withValues(alpha: 0.94),
                                  ],
                                  stops: const [0.0, 0.58, 1.0],
                                ),
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
                _lyricsDock(
                  context,
                  player,
                  settings,
                  isVip: isVip,
                  deepBase: deepBase,
                  lyricBright: lyricBright,
                  lyricDim: lyricDim,
                  showTranslateToggle: hasTranslation,
                  bottomInset: bottomInset,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _dockIcon({
    required IconData icon,
    required String tooltip,
    required VoidCallback onTap,
    double size = 22,
    double touch = 44,
    Color color = Colors.white,
  }) {
    return IconButton(
      tooltip: tooltip,
      icon: Icon(icon, size: size, color: color),
      padding: EdgeInsets.zero,
      constraints: BoxConstraints.tightFor(width: touch, height: touch),
      visualDensity: VisualDensity.compact,
      onPressed: onTap,
    );
  }

  IconData _dockPlayModeIcon(PlayMode mode) => switch (mode) {
        PlayMode.sequence => Icons.repeat_rounded,
        PlayMode.loopOne => Icons.repeat_one_rounded,
        PlayMode.shuffle => Icons.shuffle_rounded,
      };

  String _dockPlayModeLabel(PlayMode mode) => switch (mode) {
        PlayMode.sequence => '顺序播放',
        PlayMode.loopOne => '单曲循环',
        PlayMode.shuffle => '随机播放',
      };

  Widget _lyricsDock(
    BuildContext context,
    PlayerController player,
    AppSettings settings, {
    required bool isVip,
    required Color deepBase,
    required Color lyricBright,
    required Color lyricDim,
    required bool showTranslateToggle,
    required double bottomInset,
  }) {
    final song = player.current;
    final hasOnlineActions = song != null && song.filePath == null;
    final iconColor = lyricBright.withValues(alpha: 0.86);
    final actionRow = SizedBox(
      height: 40,
      child: Row(
        children: [
          if (showTranslateToggle)
            Tooltip(
              message: settings.showTranslation ? '隐藏译文' : '显示译文',
              child: InkWell(
                borderRadius: BorderRadius.circular(999),
                onTap: () =>
                    settings.setShowTranslation(!settings.showTranslation),
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 13, vertical: 5),
                  decoration: BoxDecoration(
                    color: settings.showTranslation
                        ? Colors.white.withValues(alpha: 0.16)
                        : null,
                    border: Border.all(
                      color: Colors.white.withValues(
                          alpha: settings.showTranslation ? 0.42 : 0.22),
                    ),
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Text(
                    '译',
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                      color: settings.showTranslation ? lyricBright : lyricDim,
                    ),
                  ),
                ),
              ),
            ),
          const Spacer(),
          if (hasOnlineActions) ...[
            LikeButton(
              songId: song.id,
              size: 23,
              color: iconColor,
            ),
            _dockIcon(
              icon: Icons.chat_bubble_outline_rounded,
              tooltip: '评论',
              color: iconColor,
              size: 21,
              onTap: () => CommentsSheet.show(context, song.id, song.name),
            ),
          ],
        ],
      ),
    );
    final progressRow = ValueListenableBuilder<Duration>(
      valueListenable: widget.position,
      builder: (context, pos, _) {
        final total = song?.duration ?? Duration.zero;
        final maxMs = total.inMilliseconds.toDouble();
        final posMs = pos.inMilliseconds.clamp(0, maxMs > 0 ? maxMs : 1);
        final timeStyle = TextStyle(
          fontSize: 11,
          color: lyricBright.withValues(alpha: 0.62),
          fontFeatures: [ui.FontFeature.tabularFigures()],
        );
        return Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox(
              height: 30,
              child: SliderTheme(
                data: SliderTheme.of(context).copyWith(
                  trackHeight: 2.5,
                  activeTrackColor: lyricBright.withValues(alpha: 0.92),
                  inactiveTrackColor: lyricBright.withValues(alpha: 0.22),
                  thumbColor: lyricBright,
                  overlayColor: lyricBright.withValues(alpha: 0.10),
                  thumbShape:
                      const RoundSliderThumbShape(enabledThumbRadius: 4.5),
                  overlayShape:
                      const RoundSliderOverlayShape(overlayRadius: 12),
                  trackShape: const RoundedRectSliderTrackShape(),
                ),
                child: Slider(
                  value: posMs.toDouble(),
                  max: maxMs > 0 ? maxMs : 1,
                  onChanged: (v) =>
                      player.seek(Duration(milliseconds: v.round())),
                ),
              ),
            ),
            SizedBox(
              height: 18,
              child: Row(
                children: [
                  SizedBox(
                    width: 42,
                    child: Text(formatDuration(pos), style: timeStyle),
                  ),
                  Expanded(
                    child: Center(
                      child: hasOnlineActions
                          ? Text(
                              qualityShortLabel(effectiveQualityBr(
                                  settings.qualityBr,
                                  isVip: isVip)),
                              style: TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w500,
                                color: lyricBright.withValues(alpha: 0.66),
                              ),
                            )
                          : const SizedBox.shrink(),
                    ),
                  ),
                  SizedBox(
                    width: 42,
                    child: Text(formatDuration(total),
                        textAlign: TextAlign.right, style: timeStyle),
                  ),
                ],
              ),
            ),
          ],
        );
      },
    );
    final transportRow = SizedBox(
      height: 58,
      child: Row(
        children: [
          _dockIcon(
            icon: _dockPlayModeIcon(player.playMode),
            tooltip: _dockPlayModeLabel(player.playMode),
            size: 22,
            color: iconColor,
            onTap: player.cyclePlayMode,
          ),
          const Spacer(),
          _dockIcon(
            icon: Icons.skip_previous_rounded,
            tooltip: '上一首',
            size: 32,
            onTap: player.previous,
          ),
          const SizedBox(width: 10),
          GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: player.toggle,
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 220),
              curve: AppCurve.decelerate,
              width: 52,
              height: 52,
              decoration: BoxDecoration(
                color: Colors.white.withValues(alpha: 0.10),
                shape: BoxShape.circle,
                border: Border.all(
                  color: Colors.white.withValues(alpha: 0.12),
                ),
              ),
              child: Icon(
                player.playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
                size: 34,
                color: lyricBright,
              ),
            ),
          ),
          const SizedBox(width: 10),
          _dockIcon(
            icon: Icons.skip_next_rounded,
            tooltip: '下一首',
            size: 32,
            onTap: player.next,
          ),
          const Spacer(),
          _dockIcon(
            icon: Icons.queue_music_rounded,
            tooltip: '播放列表',
            size: 22,
            color: iconColor,
            onTap: () => showPlayQueue(context),
          ),
        ],
      ),
    );
    return Container(
      decoration: BoxDecoration(
        // 底部播控坞不再是一块纯色底：顶部与共享背景渐隐相接，
        // 和上面的歌词区连成同一张页面。
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            deepBase.withValues(alpha: 0.0),
            deepBase.withValues(alpha: 0.82),
            deepBase.withValues(alpha: 0.94),
          ],
          stops: const [0.0, 0.28, 1.0],
        ),
      ),
      padding: EdgeInsets.fromLTRB(16, 2, 16, 6 + bottomInset),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          actionRow,
          progressRow,
          transportRow,
        ],
      ),
    );
  }
}

/// 音质标签右侧的小下箭头：自定义紧凑画布，笔迹宽度即布局宽度，
/// 不会像字体图标那样带对称空白导致文字+箭头整体光学偏左。
class _TinyChevronDown extends StatelessWidget {
  const _TinyChevronDown({required this.color});
  final Color color;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 9,
      height: 5,
      child: CustomPaint(painter: _TinyChevronPainter(color)),
    );
  }
}

class _TinyChevronPainter extends CustomPainter {
  const _TinyChevronPainter(this.color);
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.5
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    final path = Path()
      ..moveTo(0.75, 1.0)
      ..lineTo(size.width / 2, size.height - 0.75)
      ..lineTo(size.width - 0.75, 1.0);
    canvas.drawPath(path, paint);
  }

  @override
  bool shouldRepaint(covariant _TinyChevronPainter oldDelegate) =>
      oldDelegate.color != color;
}

/// 未同步歌词：没有时间轴就**不做假高亮**，整段静态排下来，只标一个「未同步」。
///
/// 为什么不做「按总时长均摊时间戳」：均摊出来的时间轴与演唱完全对不上，逐句
/// 填充会一直跑偏，比老老实实静态展示更像坏了。
class _UnsyncedLyrics extends StatelessWidget {
  const _UnsyncedLyrics(
      {required this.lines, required this.scheme, this.fontSize = 17});

  final List<String> lines;
  final ColorScheme scheme;
  final double fontSize;

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(Icons.notes_rounded, size: 14, color: scheme.onSurfaceVariant),
            const SizedBox(width: 6),
            Text('未同步歌词',
                style: TextStyle(
                    fontSize: 12,
                    letterSpacing: 0.4,
                    color: scheme.onSurfaceVariant)),
          ],
        ),
        Expanded(
          child: ListView.builder(
            physics: const BouncingScrollPhysics(),
            padding: const EdgeInsets.fromLTRB(56, 24, 56, 48),
            itemCount: lines.length,
            itemBuilder: (context, i) => Padding(
              padding: const EdgeInsets.symmetric(vertical: 6),
              child: Text(
                lines[i],
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: fontSize,
                  height: 1.5,
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}
