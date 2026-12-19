import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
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
import '../state/lyric_controller.dart';
import '../state/player_controller.dart';
import '../state/sleep_timer_controller.dart';
import '../utils/lrc_parser.dart';
import '../utils/quality_labels.dart';
import 'comments_sheet.dart';
import 'artist_page.dart';
import 'ab_repeat_sheet.dart';
import 'lyric_text.dart';
import 'like_button.dart';
import 'lyric_offset_sheet.dart';
import 'playback_speed_sheet.dart';
import 'volume_sheet.dart';
import 'queue_sheet.dart';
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

/// 打开当前歌曲的首位歌手页；本地曲目或未返回歌手 id 时什么也不做。
void _openArtistFor(BuildContext context, Song song) {
  final id = song.artistIds.isNotEmpty ? song.artistIds.first : 0;
  if (id == 0) return;
  Navigator.of(context).push(MaterialPageRoute<void>(
    builder: (_) => ArtistPage(
      artistId: id,
      artistName: song.artists.isNotEmpty ? song.artists.first : '',
    ),
  ));
}

/// 全屏播放页：横屏布局（左封面右歌词），Material 3 Expressive 风格。
class PlayerPage extends StatefulWidget {
  const PlayerPage({super.key});

  @override
  State<PlayerPage> createState() => _PlayerPageState();
}

class _PlayerPageState extends State<PlayerPage> {
  double _lyricExtent = lyricLineExtent(kLyricFontSizeDefault);

  int _lastLyricIdx = -1;
  final _lyricScroll = ScrollController();
  bool _coverBound = false;

  /// 手机端是否正处于沉浸歌词视图。直接在同一页面内切换 body，
  /// 不 push 新路由，避免页面切换动画和返回栈。
  bool _showLyrics = false;

  void _enterLyrics() {
    if (_showLyrics) return;
    setState(() => _showLyrics = true);
  }

  void _exitLyrics() {
    if (!_showLyrics) return;
    setState(() => _showLyrics = false);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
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
        body: (_showLyrics && !wide)
            ? _LyricsPage(player: player, lyric: lyric, onExit: _exitLyrics)
            : Stack(
                fit: StackFit.expand,
                children: [
                  // 背景：歌曲封面高斯模糊铺满全屏。
                  // RepaintBoundary 把这张「大图 + 46px 模糊」单独缓存成一层：
                  // 歌词/进度变化触发的重建不必每帧重新栅格化，也就不会闪。
                  Positioned.fill(
                    child: RepaintBoundary(
                      child: ImageFiltered(
                        imageFilter:
                            ui.ImageFilter.blur(sigmaX: 46, sigmaY: 46),
                        child: Transform.scale(
                          scale: 1.15,
                          child: sourceImage(coverUrl,
                              gaplessPlayback: false,
                              fit: BoxFit.cover,
                              maxDecodeWidth: 1080,
                              errorBuilder: (_, __, ___) =>
                                  Container(color: scheme.surfaceContainerLow)),
                        ),
                      ),
                    ),
                  ),
                  // 渐变压暗，保证歌词与控件可读。
                  Positioned.fill(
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
                  SafeArea(
                    child: Center(
                      child: ConstrainedBox(
                        // PC 横版给足宽度（封面+歌词），窄屏限宽保证可读；与 AppBar 红心同一判定基准。
                        constraints:
                            BoxConstraints(maxWidth: wide ? 1200 : 880),
                        child: Padding(
                          padding: EdgeInsets.symmetric(
                              horizontal:
                                  landscapeCompact ? 12 : (compact ? 16 : 24)),
                          child: Column(
                            children: [
                              AppBar(
                                backgroundColor: Colors.transparent,
                                surfaceTintColor: Colors.transparent,
                                scrolledUnderElevation: 0,
                                foregroundColor: scheme.onSurface,
                                toolbarHeight: compact ? 44 : kToolbarHeight,
                                centerTitle: false,
                                automaticallyImplyLeading: false,
                                leadingWidth: 44,
                                titleSpacing: compact ? 4 : 8,
                                leading: IconButton(
                                  icon: Icon(compact
                                      ? Icons.expand_more_rounded
                                      : Icons.arrow_back_rounded),
                                  tooltip: '返回',
                                  padding: EdgeInsets.zero,
                                  constraints: const BoxConstraints.tightFor(
                                      width: 44, height: 44),
                                  onPressed: () =>
                                      Navigator.of(context).maybePop(),
                                ),
                                title: compact
                                    ? Text(song.name,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                            color: scheme.onSurface,
                                            fontSize: 15,
                                            fontWeight: FontWeight.w500))
                                    : const Text('正在播放'),
                                actions: [
                                  Consumer<LyricController>(
                                    builder: (context, lyricCtl, _) =>
                                        ListenableBuilder(
                                      listenable: FloatLyricService.instance,
                                      builder: (context, _) {
                                        final floating =
                                            FloatLyricService.instance.isOpen;
                                        return IconButton(
                                          tooltip: '悬浮歌词',
                                          visualDensity: compact
                                              ? VisualDensity.compact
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
                                            final ok = await lyricCtl
                                                .setFloating(!floating);
                                            if (!ok && context.mounted) {
                                              ScaffoldMessenger.of(context)
                                                  .showSnackBar(
                                                SnackBar(
                                                    content: Text(
                                                        FloatLyricService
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
                                  if (song.filePath == null && wide) ...[
                                    LikeButton(songId: song.id, size: 26),
                                    IconButton(
                                      tooltip: '添加到歌单',
                                      icon: const Icon(
                                          Icons.playlist_add_rounded),
                                      onPressed: () =>
                                          showAddToPlaylist(context, song),
                                    ),
                                  ],
                                  if (wide) ...[
                                    IconButton(
                                      tooltip: '音量',
                                      icon: Icon(volumeIconFor(player.volume,
                                          muted: player.muted)),
                                      onPressed: () =>
                                          showVolumeSheet(context, player),
                                    ),
                                    IconButton(
                                      tooltip: '评论',
                                      icon: const Icon(
                                          Icons.chat_bubble_outline_rounded),
                                      onPressed: () => CommentsSheet.show(
                                          context, song.id, song.name),
                                    ),
                                  ],
                                  IconButton(
                                    tooltip: '播放列表',
                                    visualDensity:
                                        compact ? VisualDensity.compact : null,
                                    icon: const Icon(Icons.queue_music_rounded),
                                    onPressed: () => showPlayQueue(context),
                                  ),
                                  IconButton(
                                    tooltip: '更多操作',
                                    visualDensity:
                                        compact ? VisualDensity.compact : null,
                                    icon: const Icon(Icons.more_vert_rounded),
                                    onPressed: () => showSongActions(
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
                                  builder: (context, constraints) {
                                    // 判定基准与 AppBar 红心一致（窗口宽度），避免“PC 却套移动版”。
                                    if (wide) {
                                      return Row(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.stretch,
                                        children: [
                                          // 左：封面与歌曲信息
                                          Expanded(
                                            flex: 2,
                                            child: Padding(
                                              padding:
                                                  const EdgeInsets.symmetric(
                                                      horizontal: 24),
                                              child: Column(
                                                mainAxisAlignment:
                                                    MainAxisAlignment.center,
                                                children: [
                                                  // 封面：可在「方形静止 / 圆形唱片旋转」间切换（点封面或右上角按钮）。
                                                  // FittedBox 等比缩放：容器变窄/变矮时封面整体缩小，绝不拉变形。
                                                  // Flexible + FittedBox：信息区多出「下一首」一行后，
                                                  // 竖向空间不足时让封面整体缩小，而不是把新文字挤到进度条上。
                                                  // FittedBox 本来就写着「容器变矮时封面等比缩小」，只是缺这层
                                                  // Flexible —— Column 给非 flex 子项的高度上限是无限的，它永远不缩。
                                                  Flexible(
                                                    child: FittedBox(
                                                      fit: BoxFit.scaleDown,
                                                      child: GestureDetector(
                                                        child: Stack(
                                                          alignment:
                                                              Alignment.center,
                                                          children: [
                                                            if (coverRound &&
                                                                coverSpin)
                                                              // 圆形唱片 + 旋转：播放时持续旋转（唱片感）。
                                                              _SpinningCover(
                                                                playing: player
                                                                    .playing,
                                                                child:
                                                                    _discCover(
                                                                        coverUrl,
                                                                        scheme,
                                                                        320,
                                                                        300),
                                                              )
                                                            else if (coverRound)
                                                              // 圆形唱片 + 静止：不旋转。
                                                              _discCover(
                                                                  coverUrl,
                                                                  scheme,
                                                                  320,
                                                                  300)
                                                            else
                                                              // 方形（圆角）：静止不转
                                                              Container(
                                                                padding:
                                                                    const EdgeInsets
                                                                        .all(
                                                                        10),
                                                                decoration:
                                                                    BoxDecoration(
                                                                  color: scheme
                                                                      .outlineVariant,
                                                                  borderRadius:
                                                                      BorderRadius
                                                                          .circular(
                                                                              36),
                                                                ),
                                                                child:
                                                                    ClipRRect(
                                                                  borderRadius:
                                                                      BorderRadius
                                                                          .circular(
                                                                              28),
                                                                  child: sourceImage(
                                                                      coverUrl,
                                                                      gaplessPlayback:
                                                                          false,
                                                                      width:
                                                                          300,
                                                                      height:
                                                                          300,
                                                                      fit: BoxFit
                                                                          .cover,
                                                                      errorBuilder: (_,
                                                                              __,
                                                                              ___) =>
                                                                          Container(
                                                                            width:
                                                                                300,
                                                                            height:
                                                                                300,
                                                                            color:
                                                                                scheme.surfaceContainerHighest,
                                                                            child:
                                                                                const Icon(Icons.album, size: 112),
                                                                          )),
                                                                ),
                                                              ),
                                                          ],
                                                        ),
                                                      ),
                                                    ),
                                                  ),
                                                  const SizedBox(height: 24),
                                                  Center(
                                                    child: SongTitle(
                                                      song: song,
                                                      textAlign:
                                                          TextAlign.center,
                                                      style: Theme.of(context)
                                                          .textTheme
                                                          .titleLarge
                                                          ?.copyWith(
                                                              fontSize: 19,
                                                              fontWeight:
                                                                  FontWeight
                                                                      .w600),
                                                    ),
                                                  ),
                                                  const SizedBox(height: 12),
                                                  // 来源 / 音质 标签（本地文件 / 在线流）。
                                                  Wrap(
                                                    spacing: 8,
                                                    runSpacing: 8,
                                                    alignment:
                                                        WrapAlignment.center,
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
                                                                _showQualitySheet(
                                                                    settings)
                                                            : null,
                                                        child:
                                                            ListenableBuilder(
                                                          listenable:
                                                              AppSettings
                                                                  .instance,
                                                          builder: (_, __) =>
                                                              _infoTag(
                                                            scheme,
                                                            song.filePath !=
                                                                    null
                                                                ? '本地文件'
                                                                : qualityLabel(
                                                                    AppSettings
                                                                        .instance
                                                                        .qualityBr),
                                                            trailing:
                                                                song.filePath ==
                                                                        null
                                                                    ? Icons
                                                                        .expand_more_rounded
                                                                    : null,
                                                          ),
                                                        ),
                                                      ),
                                                      GestureDetector(
                                                        onTap: () =>
                                                            showPlaybackSpeedSheet(
                                                                context,
                                                                player),
                                                        child: _infoTag(
                                                          scheme,
                                                          playbackSpeedLabel(
                                                              player
                                                                  .playbackSpeed),
                                                          trailing: Icons
                                                              .expand_more_rounded,
                                                          highlight:
                                                              !isDefaultPlaybackSpeed(
                                                                  player
                                                                      .playbackSpeed),
                                                        ),
                                                      ),
                                                    ],
                                                  ),
                                                  const SizedBox(height: 16),
                                                  // 歌手 / 专辑：带图标（参考图小人 + 唱片图标）。
                                                  Row(
                                                    mainAxisSize:
                                                        MainAxisSize.min,
                                                    mainAxisAlignment:
                                                        MainAxisAlignment
                                                            .center,
                                                    children: [
                                                      Icon(
                                                          Icons
                                                              .person_outline_rounded,
                                                          size: 15,
                                                          color: scheme
                                                              .onSurfaceVariant),
                                                      const SizedBox(width: 5),
                                                      Flexible(
                                                        child: GestureDetector(
                                                          behavior:
                                                              HitTestBehavior
                                                                  .opaque,
                                                          onTap: () =>
                                                              _openArtistFor(
                                                                  context,
                                                                  song),
                                                          child: Text(
                                                              song.artistText,
                                                              maxLines: 1,
                                                              overflow:
                                                                  TextOverflow
                                                                      .ellipsis,
                                                              style: TextStyle(
                                                                  color: scheme
                                                                      .onSurfaceVariant)),
                                                        ),
                                                      ),
                                                    ],
                                                  ),
                                                  if (song
                                                      .album.isNotEmpty) ...[
                                                    const SizedBox(height: 6),
                                                    Row(
                                                      mainAxisSize:
                                                          MainAxisSize.min,
                                                      mainAxisAlignment:
                                                          MainAxisAlignment
                                                              .center,
                                                      children: [
                                                        Icon(
                                                            Icons
                                                                .album_outlined,
                                                            size: 15,
                                                            color: scheme
                                                                .onSurfaceVariant),
                                                        const SizedBox(
                                                            width: 5),
                                                        Flexible(
                                                          child: Text(
                                                              song.album,
                                                              maxLines: 1,
                                                              overflow:
                                                                  TextOverflow
                                                                      .ellipsis,
                                                              style: TextStyle(
                                                                  color: scheme
                                                                      .onSurfaceVariant,
                                                                  fontSize:
                                                                      12)),
                                                        ),
                                                      ],
                                                    ),
                                                  ],
                                                  if (myPlays > 0) ...[
                                                    const SizedBox(height: 6),
                                                    // 单行 Text，不拼 Row + Icon：这页的图标虽然能画，
                                                    // 但行内组合控件在 release 里有丢图前科（红线 27/32）。
                                                    // 外面套 PeriodicRebuild：暂停久了「刚刚」也得往下走。
                                                    PeriodicRebuild(
                                                      builder: (context) =>
                                                          Text(
                                                        '听过 $myPlays 次 · 最近 ${relativePlayedAt(myLastAt)}'
                                                        '${formatListenSummary(myListened).isEmpty ? '' : ' · ${formatListenSummary(myListened)}'}',
                                                        style: TextStyle(
                                                            fontSize: 11,
                                                            color: scheme
                                                                .onSurfaceVariant),
                                                      ),
                                                    ),
                                                  ],
                                                  _nextPreviewLine(
                                                      player, scheme),
                                                ],
                                              ),
                                            ),
                                          ),
                                          // 右：滚动歌词
                                          Expanded(
                                            flex: 3,
                                            child: lines.isEmpty
                                                ? (lyric.plainLines.isEmpty
                                                    ? Center(
                                                        child: Column(
                                                          mainAxisAlignment:
                                                              MainAxisAlignment
                                                                  .center,
                                                          children: [
                                                            Icon(
                                                                Icons
                                                                    .music_note_rounded,
                                                                size: 72,
                                                                color: scheme
                                                                    .onSurfaceVariant),
                                                            const SizedBox(
                                                                height: 16),
                                                            Text(song.name,
                                                                style: const TextStyle(
                                                                    fontSize:
                                                                        26,
                                                                    fontWeight:
                                                                        FontWeight
                                                                            .w800)),
                                                            const SizedBox(
                                                                height: 8),
                                                            Text(
                                                                lyric.loading
                                                                    ? '歌词加载中…'
                                                                    : (lyric.error ??
                                                                        '暂无歌词，享受旋律吧'),
                                                                style: TextStyle(
                                                                    fontSize:
                                                                        15,
                                                                    color: scheme
                                                                        .onSurfaceVariant)),
                                                          ],
                                                        ),
                                                      )
                                                    : _UnsyncedLyrics(
                                                        lines: lyric.plainLines,
                                                        scheme: scheme,
                                                        fontSize: lyricSize))
                                                : ShaderMask(
                                                    shaderCallback: (rect) =>
                                                        const LinearGradient(
                                                      begin:
                                                          Alignment.topCenter,
                                                      end: Alignment
                                                          .bottomCenter,
                                                      colors: [
                                                        Colors.transparent,
                                                        Colors.white,
                                                        Colors.white,
                                                        Colors.transparent,
                                                      ],
                                                      stops: [
                                                        0.0,
                                                        0.12,
                                                        0.88,
                                                        1.0
                                                      ],
                                                    ).createShader(rect),
                                                    blendMode: BlendMode.dstIn,
                                                    child:
                                                        StreamBuilder<Duration>(
                                                      stream:
                                                          player.positionStream,
                                                      builder: (context, snap) {
                                                        final pos = snap.data ??
                                                            Duration.zero;
                                                        final eff =
                                                            shiftedLyricPosition(
                                                                pos,
                                                                lyric.offsetMs);
                                                        final i =
                                                            LrcParser.indexAt(
                                                                lines, eff);
                                                        final progress =
                                                            LrcParser
                                                                .lineProgress(
                                                                    lines,
                                                                    i,
                                                                    eff);
                                                        WidgetsBinding.instance
                                                            .addPostFrameCallback(
                                                                (_) =>
                                                                    _autoScroll(
                                                                        i));
                                                        return ListView.builder(
                                                          controller:
                                                              _lyricScroll,
                                                          physics:
                                                              const BouncingScrollPhysics(),
                                                          padding:
                                                              const EdgeInsets
                                                                  .symmetric(
                                                                  vertical:
                                                                      120),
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
                                                            final hasTrans = line
                                                                    .translation
                                                                    .isNotEmpty &&
                                                                context
                                                                    .read<
                                                                        AppSettings>()
                                                                    .showTranslation;
                                                            return GestureDetector(
                                                              onTap: () =>
                                                                  player.seek(
                                                                      line.time),
                                                              child:
                                                                  AnimatedContainer(
                                                                duration:
                                                                    const Duration(
                                                                        milliseconds:
                                                                            320),
                                                                curve: AppCurve
                                                                    .decelerate,
                                                                padding: const EdgeInsets
                                                                    .symmetric(
                                                                    horizontal:
                                                                        56),
                                                                child: Column(
                                                                  mainAxisAlignment:
                                                                      MainAxisAlignment
                                                                          .center,
                                                                  children: [
                                                                    // 当前行：逐句进度填充（渐变覆盖）
                                                                    LyricText(
                                                                      text: line
                                                                          .text,
                                                                      active:
                                                                          active,
                                                                      progress: active
                                                                          ? progress
                                                                          : 0,
                                                                      baseSize:
                                                                          lyricSize,
                                                                      activeSize:
                                                                          activeLyricFontSize(
                                                                              lyricSize),
                                                                    ),
                                                                    if (hasTrans)
                                                                      AnimatedSize(
                                                                        duration:
                                                                            const Duration(milliseconds: 260),
                                                                        curve: AppCurve
                                                                            .decelerate,
                                                                        child:
                                                                            AnimatedOpacity(
                                                                          duration:
                                                                              const Duration(milliseconds: 260),
                                                                          opacity: active
                                                                              ? 1.0
                                                                              : 0.45,
                                                                          child:
                                                                              Padding(
                                                                            padding:
                                                                                const EdgeInsets.only(top: 4),
                                                                            child:
                                                                                Text(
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
                                    // 点击空白处（封面周围、信息区空白等非交互区域）原地切到完整歌词视图。
                                    Widget tapToLyrics(Widget child) =>
                                        GestureDetector(
                                          behavior: HitTestBehavior.translucent,
                                          onTap: _enterLyrics,
                                          child: child,
                                        );
                                    if (landscapeCompact) {
                                      return tapToLyrics(_mobileLandscapeBody(
                                          player,
                                          lyric,
                                          scheme,
                                          lines,
                                          coverRound,
                                          coverSpin,
                                          settings));
                                    }
                                    return tapToLyrics(_mobileBody(
                                        player,
                                        lyric,
                                        scheme,
                                        lines,
                                        coverRound,
                                        coverSpin,
                                        settings));
                                  },
                                ),
                              ),
                              // 底部：控制区 + 进度条（手机竖屏 / PC 共用；手机横屏把控制放进右栏）。
                              if (!landscapeCompact) ...[
                                StreamBuilder<Duration>(
                                  stream: player.positionStream,
                                  builder: (context, snap) {
                                    final pos = snap.data ?? Duration.zero;
                                    final total =
                                        player.player.duration ?? song.duration;
                                    final bottom = compact ? 10.0 : 28.0;
                                    final side = landscapeCompact
                                        ? 12.0
                                        : (compact ? 22.0 : 32.0);
                                    return Center(
                                      child: ConstrainedBox(
                                        constraints:
                                            const BoxConstraints(maxWidth: 880),
                                        child: Padding(
                                          padding: EdgeInsets.fromLTRB(side,
                                              compact ? 2 : 12, side, bottom),
                                          child: Column(
                                            children: [
                                              if (compact) ...[
                                                // 参考网易云播放页：细进度条与时间/音质在上，
                                                // 极简三键播控在下，整页重心更稳。
                                                _progressRow(
                                                    player, pos, total, scheme,
                                                    compact: true,
                                                    stacked: true,
                                                    center: _qualityCenter(song,
                                                        settings, scheme)),
                                                const SizedBox(height: 6),
                                                _transportRow(player, scheme,
                                                    compact: true,
                                                    showAux: false),
                                              ] else ...[
                                                _transportRow(player, scheme,
                                                    compact: false),
                                                const SizedBox(height: 6),
                                                _progressRow(
                                                    player, pos, total, scheme,
                                                    compact: false),
                                              ],
                                              if (player.abRepeatArmed)
                                                Padding(
                                                  padding:
                                                      const EdgeInsets.only(
                                                          top: 4),
                                                  child: InkWell(
                                                    borderRadius:
                                                        BorderRadius.circular(
                                                            999),
                                                    onTap: () =>
                                                        showAbRepeatSheet(
                                                            context, player),
                                                    child: Container(
                                                      padding: const EdgeInsets
                                                          .symmetric(
                                                          horizontal: 12,
                                                          vertical: 4),
                                                      decoration: BoxDecoration(
                                                        color: player.abRepeatActive
                                                            ? scheme
                                                                .primaryContainer
                                                            : scheme
                                                                .secondaryContainer,
                                                        borderRadius:
                                                            BorderRadius
                                                                .circular(999),
                                                      ),
                                                      child: Text(
                                                        'A-B · ${abSummary(player.abStartMs, player.abEndMs)}',
                                                        style: TextStyle(
                                                          fontSize: 11.5,
                                                          fontWeight:
                                                              FontWeight.w600,
                                                          color: player
                                                                  .abRepeatActive
                                                              ? scheme
                                                                  .onPrimaryContainer
                                                              : scheme
                                                                  .onSecondaryContainer,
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
                                    padding:
                                        const EdgeInsets.fromLTRB(16, 6, 16, 6),
                                    child: Text(player.error!,
                                        textAlign: TextAlign.center,
                                        style: TextStyle(
                                            color: scheme.error, fontSize: 12)),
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
                        if (!timer.active) return const SizedBox.shrink();
                        return IgnorePointer(
                          child: Center(
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 16, vertical: 6),
                              decoration: BoxDecoration(
                                color: scheme.primaryContainer,
                                borderRadius: BorderRadius.circular(999),
                                boxShadow: [
                                  BoxShadow(
                                    color: Colors.black.withValues(alpha: 0.18),
                                    blurRadius: 12,
                                    offset: const Offset(0, 4),
                                  ),
                                ],
                              ),
                              child: Text(
                                timer.mode == SleepMode.countdown
                                    ? '${formatDuration(timer.remaining)} 后自动暂停'
                                    : timer.mode == SleepMode.afterCurrent
                                        ? '播完当前歌曲后自动暂停'
                                        : timer.smartStatusText,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                    color: scheme.onPrimaryContainer,
                                    fontSize: 12,
                                    fontWeight: FontWeight.w600),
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
    );
  }

  /// 进度条下方居中的音质/本地标识（参考网易云官方：进度条下中间挂「无损」）。
  Widget _qualityCenter(Song song, AppSettings settings, ColorScheme scheme) {
    final local = song.filePath != null;
    final label = local ? '本地' : qualityLabel(settings.qualityBr);
    final color = scheme.onSurface.withValues(alpha: 0.58);
    return KeyedSubtree(
      key: const ValueKey('player-quality-center'),
      child: Builder(builder: (_) {
        final content = Row(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            Text(
              label,
              style: TextStyle(
                color: color,
                fontSize: 11,
                fontWeight: FontWeight.w600,
                letterSpacing: 0.2,
                height: 1.0,
              ),
            ),
            if (!local) ...[
              const SizedBox(width: 4),
              // 不用 Material Icon：24 网格的不可见留白会让整体光学偏左，
              // 用与可见笔画等宽的小箭头保证三栏真正居中。
              _TinyChevronDown(color: color),
            ],
          ],
        );
        return local
            ? content
            : InkResponse(
                onTap: () => _showQualitySheet(settings),
                radius: 18,
                child: Padding(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                  child: content,
                ),
              );
      }),
    );
  }

  /// 播放音质选择（底部弹出），切换后写入设置并刷新徽标。
  void _showQualitySheet(AppSettings api) {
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
                trailing: api.qualityBr == br
                    ? Icon(Icons.check_rounded,
                        color: Theme.of(context).colorScheme.primary)
                    : null,
                onTap: () async {
                  await api.setQualityBr(br);
                  if (ctx.mounted) Navigator.of(ctx).pop();
                  setState(() {});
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
            SizedBox(width: compact ? 8 : 12),
            play,
            SizedBox(width: compact ? 8 : 12),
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

  /// 进度条。手机竖屏用官方同款「细轨道 + 下方左时长 / 中间音质 / 右总时长」；
  /// 桌面与横屏保留单行紧凑样式。
  Widget _progressRow(
    PlayerController player,
    Duration pos,
    Duration total,
    ColorScheme scheme, {
    bool compact = false,
    bool stacked = false,
    Widget? center,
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
          // 用三栏 Stack 钉住左/中/右：音质居中项不被两侧时长文本宽度带偏，
          // 竖向与时长同字号、同垂直中心。
          child: SizedBox(
            height: 20,
            child: Stack(
              alignment: Alignment.center,
              children: [
                Align(
                  alignment: Alignment.centerLeft,
                  child: Text(formatDuration(pos), style: labelStyle),
                ),
                if (center != null) Center(child: center),
                Align(
                  alignment: Alignment.centerRight,
                  child: Text(formatDuration(total), style: labelStyle),
                ),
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
      AppSettings settings) {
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
                              child: GestureDetector(
                                behavior: HitTestBehavior.opaque,
                                onTap: () => _openArtistFor(context, song),
                                child: Text(
                                  song.artistText,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    color: scheme.onSurface
                                        .withValues(alpha: 0.72),
                                    fontSize: 12.5,
                                    fontWeight: FontWeight.w400,
                                  ),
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
                child: _mobileLyricStrip(player, lyric, lines, scheme),
              ),
            ),
            SizedBox(height: short ? 2 : 4),
            _mobileUtilityRow(player, scheme),
            const SizedBox(height: 4),
          ],
        );
      },
    );
  }

  /// 手机竖屏的低干扰工具行：播放模式 / 倍速 / 定时关闭。
  /// 完整歌词入口已移除，改为点击播放页空白区域进入。
  Widget _mobileUtilityRow(PlayerController player, ColorScheme scheme) {
    Widget item({
      required IconData icon,
      String? label,
      required String tooltip,
      required VoidCallback onTap,
      bool highlight = false,
    }) {
      final fg = highlight ? scheme.primary : scheme.onSurfaceVariant;
      return Tooltip(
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
      AppSettings settings) {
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
                  GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () => _openArtistFor(context, song),
                    child: Text(song.artistText,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w400,
                            color: scheme.onSurface.withValues(alpha: 0.72))),
                  ),
                  const SizedBox(height: 6),
                  _mobileLyricStrip(player, lyric, lines, scheme),
                  const SizedBox(height: 6),
                  StreamBuilder<Duration>(
                    stream: player.positionStream,
                    builder: (context, snap) {
                      final pos = snap.data ?? Duration.zero;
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
  Widget _mobileLyricStrip(PlayerController player, LyricController lyric,
      List<LyricLine> lines, ColorScheme scheme) {
    return StreamBuilder<Duration>(
      stream: player.positionStream,
      builder: (context, snap) {
        final pos = snap.data ?? Duration.zero;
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
          children: [
            LyricText(
                text: main,
                active: karaoke,
                progress: p,
                baseSize: kMobileLyricStripBaseFontSize,
                activeSize: kMobileLyricStripActiveFontSize,
                activeWeight: FontWeight.w500,
                baseWeight: FontWeight.w400,
                brightColor: scheme.onSurface,
                dimColor: scheme.onSurface.withValues(alpha: 0.72)),
            if (sub.isNotEmpty) ...[
              const SizedBox(height: 3),
              Text(sub,
                  textAlign: TextAlign.center,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                      fontSize: kMobileLyricStripTranslationFontSize,
                      height: 1.2,
                      color: scheme.onSurfaceVariant.withValues(alpha: 0.78))),
            ],
          ],
        );
      },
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
class _LyricsPage extends StatefulWidget {
  const _LyricsPage(
      {required this.player, required this.lyric, required this.onExit});
  final PlayerController player;
  final LyricController lyric;

  /// 点击顶部收起键或歌词页空白处，原地切回播放页，不操作路由栈。
  final VoidCallback onExit;

  @override
  State<_LyricsPage> createState() => _LyricsPageState();
}

class _LyricsPageState extends State<_LyricsPage> {
  double _lyricExtent = lyricsPageLineExtent(kLyricFontSizeDefault);
  final _scroll = ScrollController();
  int _lastIdx = -1;
  bool _coverBound = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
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
    _scroll.dispose();
    super.dispose();
  }

  void _autoScroll(int idx) {
    if (!_scroll.hasClients || idx < 0 || idx == _lastIdx) return;
    _lastIdx = idx;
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
    final lyricSize = settings.lyricFontSize;
    final newExtent = lyricsPageLineExtent(lyricSize);
    if (newExtent != _lyricExtent) {
      _lyricExtent = newExtent;
      _lastIdx = -1;
    }
    final song = player.current;
    final coverUrl = song == null ? '' : _coverOf(song);
    // 完整歌词页始终压成深色底：固定深色基底 + 莫奈色微染，
    // 即使封面是大面积白/浅粉也不会把歌词冲得看不清。
    final deepBase = const Color(0xFF0C0A12);
    final washTop = Color.lerp(deepBase, scheme.primary, 0.22)!;
    final washMid = Color.lerp(deepBase, scheme.primary, 0.10)!;
    final lyricBright = Colors.white;
    final lyricDim = Colors.white.withValues(alpha: 0.68);
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: widget.onExit,
      child: Material(
        type: MaterialType.transparency,
        child: Stack(
          fit: StackFit.expand,
          children: [
            // 背景与播放页一致：封面高斯模糊铺满全屏（同一套解码上限与单独重绘层）。
            Positioned.fill(
              child: RepaintBoundary(
                child: ImageFiltered(
                  imageFilter: ui.ImageFilter.blur(sigmaX: 46, sigmaY: 46),
                  child: Transform.scale(
                    scale: 1.15,
                    child: sourceImage(coverUrl,
                        gaplessPlayback: false,
                        fit: BoxFit.cover,
                        maxDecodeWidth: 1080,
                        errorBuilder: (_, __, ___) =>
                            Container(color: scheme.surfaceContainerLow)),
                  ),
                ),
              ),
            ),
            // 与播放页同源的深色氛围遮罩，保证浅色封面上的歌词与顶栏始终有足够对比度。
            Positioned.fill(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [
                      washTop.withValues(alpha: 0.86),
                      washMid.withValues(alpha: 0.82),
                      deepBase.withValues(alpha: 0.94),
                    ],
                    stops: const [0.0, 0.5, 1.0],
                  ),
                ),
              ),
            ),
            SafeArea(
              child: Column(
                children: [
                  AppBar(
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
                  Expanded(
                    child: ListenableBuilder(
                      listenable: lyric,
                      builder: (context, _) {
                        final lines = lyric.lines;
                        if (lines.isEmpty) {
                          return Center(
                            child: Text(
                                lyric.loading
                                    ? '歌词加载中…'
                                    : (lyric.error ?? '暂无歌词，享受旋律吧'),
                                style: TextStyle(
                                    color: scheme.onSurfaceVariant,
                                    fontSize: 14)),
                          );
                        }
                        return StreamBuilder<Duration>(
                          stream: player.positionStream,
                          builder: (context, snap) {
                            final pos = snap.data ?? Duration.zero;
                            final eff =
                                shiftedLyricPosition(pos, lyric.offsetMs);
                            final i = LrcParser.indexAt(lines, eff);
                            final progress =
                                LrcParser.lineProgress(lines, i, eff);
                            WidgetsBinding.instance
                                .addPostFrameCallback((_) => _autoScroll(i));
                            return ListView.builder(
                              controller: _scroll,
                              physics: const BouncingScrollPhysics(),
                              padding: const EdgeInsets.symmetric(
                                  vertical: 44, horizontal: 20),
                              itemCount: lines.length,
                              itemExtent: _lyricExtent,
                              itemBuilder: (context, li) {
                                final active = li == i;
                                final line = lines[li];
                                final hasTrans = line.translation.isNotEmpty &&
                                    context.read<AppSettings>().showTranslation;
                                return GestureDetector(
                                  onTap: () => player.seek(line.time),
                                  child: Padding(
                                    padding: const EdgeInsets.symmetric(
                                        horizontal: 2),
                                    child: Column(
                                      mainAxisAlignment:
                                          MainAxisAlignment.center,
                                      children: [
                                        LyricText(
                                            text: line.text,
                                            active: active,
                                            progress: active ? progress : 0,
                                            baseSize: lyricsPageBaseFontSize(
                                                lyricSize),
                                            activeSize:
                                                lyricsPageActiveFontSize(
                                                    lyricSize),
                                            brightColor: lyricBright,
                                            dimColor: lyricDim),
                                        if (hasTrans)
                                          Padding(
                                            padding:
                                                const EdgeInsets.only(top: 3),
                                            child: Text(line.translation,
                                                textAlign: TextAlign.center,
                                                maxLines: 1,
                                                overflow: TextOverflow.ellipsis,
                                                style: TextStyle(
                                                    fontSize:
                                                        lyricsPageTranslationFontSize(
                                                            lyricSize,
                                                            active: active),
                                                    height: 1.2,
                                                    color: active
                                                        ? lyricBright
                                                            .withValues(
                                                                alpha: 0.86)
                                                        : lyricDim)),
                                          ),
                                      ],
                                    ),
                                  ),
                                );
                              },
                            );
                          },
                        );
                      },
                    ),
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
          child: ShaderMask(
            shaderCallback: (rect) => const LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [Colors.transparent, Colors.white, Colors.white],
              stops: [0.0, 0.06, 1.0],
            ).createShader(rect),
            blendMode: BlendMode.dstIn,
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
        ),
      ],
    );
  }
}
