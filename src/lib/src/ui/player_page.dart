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

class _PlayerPageState extends State<PlayerPage> {
  double _lyricExtent = lyricLineExtent(kLyricFontSizeDefault);

  int _lastLyricIdx = -1;
  final _lyricScroll = ScrollController();
  bool _coverBound = false;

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
    final timer = context.watch<SleepTimerController>();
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
            // 背景：歌曲封面高斯模糊铺满全屏。
            // RepaintBoundary 把这张「大图 + 46px 模糊」单独缓存成一层：
            // 歌词/进度变化触发的重建不必每帧重新栅格化，也就不会闪。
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
            // 渐变压暗，保证歌词与控件可读。
            Positioned.fill(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [
                      scheme.primary.withValues(alpha: 0.30),
                      Colors.black.withValues(alpha: 0.32),
                      Colors.black.withValues(alpha: 0.54),
                    ],
                    stops: const [0.0, 0.5, 1.0],
                  ),
                ),
              ),
            ),
            SafeArea(
              child: Center(
                child: ConstrainedBox(
                  // PC 横版给足宽度（封面+歌词），窄屏限宽保证可读；与 AppBar 红心同一判定基准。
                  constraints: BoxConstraints(maxWidth: wide ? 1200 : 880),
                  child: Padding(
                    padding: EdgeInsets.symmetric(
                        horizontal:
                            landscapeCompact ? 12 : (compact ? 16 : 24)),
                    child: Column(
                      children: [
                        AppBar(
                          backgroundColor: Colors.transparent,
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
                            onPressed: () => Navigator.of(context).maybePop(),
                          ),
                          title: compact
                              ? Text(song.name,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                      fontSize: 15,
                                      fontWeight: FontWeight.w600))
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
                                    visualDensity:
                                        compact ? VisualDensity.compact : null,
                                    icon: Icon(
                                      floating
                                          ? Icons.picture_in_picture_alt_rounded
                                          : Icons
                                              .picture_in_picture_alt_outlined,
                                      color: floating ? scheme.primary : null,
                                    ),
                                    onPressed: () async {
                                      final ok =
                                          await lyricCtl.setFloating(!floating);
                                      if (!ok && context.mounted) {
                                        ScaffoldMessenger.of(context)
                                            .showSnackBar(
                                          SnackBar(
                                              content: Text(FloatLyricService
                                                      .instance.lastError ??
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
                                icon: const Icon(Icons.playlist_add_rounded),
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
                                includeAddToPlaylist: song.filePath != null,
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
                                        padding: const EdgeInsets.symmetric(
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
                                                    alignment: Alignment.center,
                                                    children: [
                                                      if (coverRound &&
                                                          coverSpin)
                                                        // 圆形唱片 + 旋转：播放时持续旋转（唱片感）。
                                                        _SpinningCover(
                                                          playing:
                                                              player.playing,
                                                          child: _discCover(
                                                              coverUrl,
                                                              scheme,
                                                              320,
                                                              300),
                                                        )
                                                      else if (coverRound)
                                                        // 圆形唱片 + 静止：不旋转。
                                                        _discCover(coverUrl,
                                                            scheme, 320, 300)
                                                      else
                                                        // 方形（圆角）：静止不转
                                                        Container(
                                                          padding:
                                                              const EdgeInsets
                                                                  .all(10),
                                                          decoration:
                                                              BoxDecoration(
                                                            color: scheme
                                                                .outlineVariant,
                                                            borderRadius:
                                                                BorderRadius
                                                                    .circular(
                                                                        36),
                                                          ),
                                                          child: ClipRRect(
                                                            borderRadius:
                                                                BorderRadius
                                                                    .circular(
                                                                        28),
                                                            child: sourceImage(
                                                                coverUrl,
                                                                gaplessPlayback:
                                                                    false,
                                                                width: 300,
                                                                height: 300,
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
                                                                      color: scheme
                                                                          .surfaceContainerHighest,
                                                                      child: const Icon(
                                                                          Icons
                                                                              .album,
                                                                          size:
                                                                              112),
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
                                                textAlign: TextAlign.center,
                                                style: Theme.of(context)
                                                    .textTheme
                                                    .titleLarge
                                                    ?.copyWith(
                                                        fontWeight:
                                                            FontWeight.w800),
                                              ),
                                            ),
                                            const SizedBox(height: 12),
                                            // 来源 / 音质 标签（本地文件 / 在线流）。
                                            Wrap(
                                              spacing: 8,
                                              runSpacing: 8,
                                              alignment: WrapAlignment.center,
                                              children: [
                                                _infoTag(
                                                    scheme,
                                                    song.filePath != null
                                                        ? '本地'
                                                        : '在线'),
                                                GestureDetector(
                                                  onTap: song.filePath == null
                                                      ? () => _showQualitySheet(
                                                          settings)
                                                      : null,
                                                  child: ListenableBuilder(
                                                    listenable:
                                                        AppSettings.instance,
                                                    builder: (_, __) =>
                                                        _infoTag(
                                                      scheme,
                                                      song.filePath != null
                                                          ? '本地文件'
                                                          : qualityLabel(
                                                              AppSettings
                                                                  .instance
                                                                  .qualityBr),
                                                      trailing: song.filePath ==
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
                                                          context, player),
                                                  child: _infoTag(
                                                    scheme,
                                                    playbackSpeedLabel(
                                                        player.playbackSpeed),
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
                                              mainAxisSize: MainAxisSize.min,
                                              mainAxisAlignment:
                                                  MainAxisAlignment.center,
                                              children: [
                                                Icon(
                                                    Icons
                                                        .person_outline_rounded,
                                                    size: 15,
                                                    color: scheme
                                                        .onSurfaceVariant),
                                                const SizedBox(width: 5),
                                                Flexible(
                                                  child: Text(song.artistText,
                                                      maxLines: 1,
                                                      overflow:
                                                          TextOverflow.ellipsis,
                                                      style: TextStyle(
                                                          color: scheme
                                                              .onSurfaceVariant)),
                                                ),
                                              ],
                                            ),
                                            if (song.album.isNotEmpty) ...[
                                              const SizedBox(height: 6),
                                              Row(
                                                mainAxisSize: MainAxisSize.min,
                                                mainAxisAlignment:
                                                    MainAxisAlignment.center,
                                                children: [
                                                  Icon(Icons.album_outlined,
                                                      size: 15,
                                                      color: scheme
                                                          .onSurfaceVariant),
                                                  const SizedBox(width: 5),
                                                  Flexible(
                                                    child: Text(song.album,
                                                        maxLines: 1,
                                                        overflow: TextOverflow
                                                            .ellipsis,
                                                        style: TextStyle(
                                                            color: scheme
                                                                .onSurfaceVariant,
                                                            fontSize: 12)),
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
                                                builder: (context) => Text(
                                                  '听过 $myPlays 次 · 最近 ${relativePlayedAt(myLastAt)}'
                                                  '${formatListenSummary(myListened).isEmpty ? '' : ' · ${formatListenSummary(myListened)}'}',
                                                  style: TextStyle(
                                                      fontSize: 11,
                                                      color: scheme
                                                          .onSurfaceVariant),
                                                ),
                                              ),
                                            ],
                                            _nextPreviewLine(player, scheme),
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
                                                              fontSize: 26,
                                                              fontWeight:
                                                                  FontWeight
                                                                      .w800)),
                                                      const SizedBox(height: 8),
                                                      Text(
                                                          lyric.loading
                                                              ? '歌词加载中…'
                                                              : (lyric.error ??
                                                                  '暂无歌词，享受旋律吧'),
                                                          style: TextStyle(
                                                              fontSize: 15,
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
                                                begin: Alignment.topCenter,
                                                end: Alignment.bottomCenter,
                                                colors: [
                                                  Colors.transparent,
                                                  Colors.white,
                                                  Colors.white,
                                                  Colors.transparent,
                                                ],
                                                stops: [0.0, 0.12, 0.88, 1.0],
                                              ).createShader(rect),
                                              blendMode: BlendMode.dstIn,
                                              child: StreamBuilder<Duration>(
                                                stream: player.positionStream,
                                                builder: (context, snap) {
                                                  final pos = snap.data ??
                                                      Duration.zero;
                                                  final eff =
                                                      shiftedLyricPosition(
                                                          pos, lyric.offsetMs);
                                                  final i = LrcParser.indexAt(
                                                      lines, eff);
                                                  final progress =
                                                      LrcParser.lineProgress(
                                                          lines, i, eff);
                                                  WidgetsBinding.instance
                                                      .addPostFrameCallback(
                                                          (_) =>
                                                              _autoScroll(i));
                                                  return ListView.builder(
                                                    controller: _lyricScroll,
                                                    physics:
                                                        const BouncingScrollPhysics(),
                                                    padding: const EdgeInsets
                                                        .symmetric(
                                                        vertical: 120),
                                                    itemCount: lines.length,
                                                    itemExtent: _lyricExtent,
                                                    itemBuilder: (context, li) {
                                                      final active = li == i;
                                                      final line = lines[li];
                                                      final hasTrans = line
                                                              .translation
                                                              .isNotEmpty &&
                                                          context
                                                              .read<
                                                                  AppSettings>()
                                                              .showTranslation;
                                                      return GestureDetector(
                                                        onTap: () => player
                                                            .seek(line.time),
                                                        child:
                                                            AnimatedContainer(
                                                          duration:
                                                              const Duration(
                                                                  milliseconds:
                                                                      320),
                                                          curve: AppCurve
                                                              .decelerate,
                                                          padding:
                                                              const EdgeInsets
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
                                                                text: line.text,
                                                                active: active,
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
                                                                  duration: const Duration(
                                                                      milliseconds:
                                                                          260),
                                                                  curve: AppCurve
                                                                      .decelerate,
                                                                  child:
                                                                      AnimatedOpacity(
                                                                    duration: const Duration(
                                                                        milliseconds:
                                                                            260),
                                                                    opacity: active
                                                                        ? 1.0
                                                                        : 0.45,
                                                                    child:
                                                                        Padding(
                                                                      padding: const EdgeInsets
                                                                          .only(
                                                                          top:
                                                                              4),
                                                                      child:
                                                                          Text(
                                                                        line.translation,
                                                                        textAlign:
                                                                            TextAlign.center,
                                                                        maxLines:
                                                                            1,
                                                                        overflow:
                                                                            TextOverflow.ellipsis,
                                                                        style:
                                                                            TextStyle(
                                                                          fontSize: lyricTranslationFontSize(
                                                                              lyricSize,
                                                                              active: active),
                                                                          height:
                                                                              1.2,
                                                                          // 与歌词同色系：
                                                                          // 当前行用 onSurface、其余用
                                                                          // onSurfaceVariant，仅靠
                                                                          // AnimatedOpacity 区分层级。
                                                                          color: active
                                                                              ? scheme.onSurface
                                                                              : scheme.onSurfaceVariant,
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
                              if (landscapeCompact) {
                                return _mobileLandscapeBody(
                                    player,
                                    lyric,
                                    scheme,
                                    lines,
                                    coverRound,
                                    coverSpin,
                                    lyricSize,
                                    timer,
                                    settings);
                              }
                              return _mobileBody(player, lyric, scheme, lines,
                                  coverRound, coverSpin, lyricSize, settings);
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
                              return Center(
                                child: ConstrainedBox(
                                  constraints:
                                      const BoxConstraints(maxWidth: 880),
                                  child: Padding(
                                    padding: EdgeInsets.fromLTRB(0,
                                        compact ? 4 : 12, 0, compact ? 12 : 32),
                                    child: Column(
                                      children: [
                                        _transportRow(player, timer, scheme,
                                            compact: compact),
                                        SizedBox(height: compact ? 2 : 6),
                                        _progressRow(player, pos, total, scheme,
                                            compact: compact),
                                        if (player.abRepeatArmed)
                                          Padding(
                                            padding:
                                                const EdgeInsets.only(top: 4),
                                            child: InkWell(
                                              borderRadius:
                                                  BorderRadius.circular(999),
                                              onTap: () => showAbRepeatSheet(
                                                  context, player),
                                              child: Container(
                                                padding:
                                                    const EdgeInsets.symmetric(
                                                        horizontal: 12,
                                                        vertical: 4),
                                                decoration: BoxDecoration(
                                                  color: player.abRepeatActive
                                                      ? scheme.primaryContainer
                                                      : scheme
                                                          .secondaryContainer,
                                                  borderRadius:
                                                      BorderRadius.circular(
                                                          999),
                                                ),
                                                child: Text(
                                                  'A-B · ${abSummary(player.abStartMs, player.abEndMs)}',
                                                  style: TextStyle(
                                                    fontSize: 11.5,
                                                    fontWeight: FontWeight.w600,
                                                    color: player.abRepeatActive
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
                          if (timer.active)
                            Container(
                              margin: const EdgeInsets.only(top: 4),
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 16, vertical: 6),
                              decoration: BoxDecoration(
                                color: scheme.primaryContainer,
                                borderRadius: BorderRadius.circular(999),
                              ),
                              child: Text(
                                timer.mode == SleepMode.countdown
                                    ? '${formatDuration(timer.remaining)} 后自动暂停'
                                    : timer.mode == SleepMode.afterCurrent
                                        ? '播完当前歌曲后自动暂停'
                                        : timer.smartStatusText,
                                style: TextStyle(
                                    color: scheme.onPrimaryContainer,
                                    fontSize: 12,
                                    fontWeight: FontWeight.w600),
                              ),
                            ),
                          if (player.error != null)
                            Padding(
                              padding: const EdgeInsets.fromLTRB(16, 6, 16, 6),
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
          ],
        ),
      ),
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

  Widget _roundBtn({
    required IconData icon,
    required VoidCallback onTap,
    bool big = false,
    bool highlight = false,
    String? tooltip,
  }) {
    final scheme = Theme.of(context).colorScheme;
    final size = big ? 50.0 : 42.0;
    final btn = GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 220),
        curve: AppCurve.decelerate,
        width: size,
        height: size,
        decoration: BoxDecoration(
          color: highlight
              ? scheme.primaryContainer
              : scheme.surfaceContainerHighest,
          shape: BoxShape.circle,
        ),
        child: Icon(icon,
            size: big ? 32 : 24,
            color: highlight ? scheme.onPrimaryContainer : scheme.onSurface),
      ),
    );
    return tooltip == null ? btn : Tooltip(message: tooltip, child: btn);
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

  /// 底部主控制区：播放模式 / 上一首 / 播放暂停 / 下一首 / 定时关闭。
  /// 手机竖屏、手机横屏与 PC 共用同一套视觉与语义。
  Widget _transportRow(
    PlayerController player,
    SleepTimerController timer,
    ColorScheme scheme, {
    bool compact = false,
  }) {
    final playSize = compact ? 56.0 : 68.0;
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        _roundBtn(
          icon: _playModeIcon(player.playMode),
          tooltip: _playModeLabel(player.playMode),
          onTap: player.cyclePlayMode,
        ),
        _roundBtn(
          icon: Icons.skip_previous_rounded,
          big: true,
          onTap: player.previous,
        ),
        GestureDetector(
          onTap: player.toggle,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 260),
            curve: AppCurve.decelerate,
            width: playSize,
            height: playSize,
            decoration: BoxDecoration(
              color: scheme.primary,
              shape: BoxShape.circle,
              boxShadow: [
                BoxShadow(
                  color: scheme.primary.withValues(alpha: 0.32),
                  blurRadius: compact ? 12 : 18,
                  offset: Offset(0, compact ? 4 : 6),
                ),
              ],
            ),
            child: Icon(
              player.playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
              size: compact ? 32 : 38,
              color: scheme.onPrimary,
            ),
          ),
        ),
        _roundBtn(
          icon: Icons.skip_next_rounded,
          big: true,
          onTap: player.next,
        ),
        _roundBtn(
          icon: timer.active ? Icons.timer_rounded : Icons.timer_outlined,
          tooltip: '定时关闭',
          highlight: timer.active,
          onTap: () => SleepTimerSheet.show(context),
        ),
      ],
    );
  }

  /// 进度条 + 左右时间。手机端压薄轨道和滑块，桌面端保持大触控区。
  Widget _progressRow(
    PlayerController player,
    Duration pos,
    Duration total,
    ColorScheme scheme, {
    bool compact = false,
  }) {
    final maxMs = total.inMilliseconds.toDouble();
    final posMs = pos.inMilliseconds.clamp(0, maxMs > 0 ? maxMs : 1);
    final labelStyle =
        TextStyle(fontSize: compact ? 11 : 12, color: scheme.onSurfaceVariant);
    return Row(
      children: [
        SizedBox(
          width: compact ? 38 : 44,
          child: Text(formatDuration(pos), style: labelStyle),
        ),
        Expanded(
          child: SliderTheme(
            data: SliderTheme.of(context).copyWith(
              trackHeight: compact ? 3 : 4,
              thumbShape:
                  RoundSliderThumbShape(enabledThumbRadius: compact ? 6 : 8),
            ),
            child: Slider(
              value: posMs.toDouble(),
              max: maxMs > 0 ? maxMs : 1,
              onChanged: (v) => player.seek(Duration(milliseconds: v.round())),
            ),
          ),
        ),
        SizedBox(
          width: compact ? 38 : 44,
          child: Text(formatDuration(total),
              textAlign: TextAlign.right, style: labelStyle),
        ),
      ],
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
        img = _SpinningCover(playing: playing, child: img);
      }
      return Container(
        width: cover,
        height: cover,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.35),
              blurRadius: 28,
              offset: const Offset(0, 10),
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

  /// 手机竖版播放页主体（参考网易云最新播放页）：居中大圆封面 + 歌名/歌手 +
  /// 单行动态歌词 + 歌词/倍速/音质/收藏/评论入口。底部控制区由外层共用。
  Widget _mobileBody(
      PlayerController player,
      LyricController lyric,
      ColorScheme scheme,
      List<LyricLine> lines,
      bool coverRound,
      bool coverSpin,
      double lyricSize,
      AppSettings settings) {
    final song = player.current;
    if (song == null) return const SizedBox.shrink();
    final coverUrl = _coverOf(song);
    return LayoutBuilder(
      builder: (context, constraints) {
        final availH =
            constraints.maxHeight.isFinite ? constraints.maxHeight : 800.0;
        // 封面用「吃掉剩余高度」的方式排：Expanded + 取宽高较小值，
        // 屏高多少封面就长多大（受宽度与 420 上限约束），
        // 剩余空间自然为 0，不会再出现上轻下重或中间一段空档。
        final short = availH < 430;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              child: LayoutBuilder(
                builder: (context, box) {
                  final side = math
                      .min(box.maxWidth, box.maxHeight)
                      .clamp(96.0, 420.0)
                      .toDouble();
                  return Center(
                    child: _mobileCover(coverUrl, side, coverRound, coverSpin,
                        player.playing, scheme),
                  );
                },
              ),
            ),
            SizedBox(height: short ? 10 : 14),
            Center(
              child: SongTitle(
                song: song,
                textAlign: TextAlign.center,
                style: TextStyle(
                    fontSize: 24,
                    fontWeight: FontWeight.w800,
                    color: scheme.onSurface),
              ),
            ),
            const SizedBox(height: 4),
            Text(song.artistText,
                textAlign: TextAlign.center,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style:
                    TextStyle(color: scheme.onSurfaceVariant, fontSize: 13.5)),
            SizedBox(height: short ? 6 : 10),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8),
              child: _mobileLyricStrip(player, lyric, lines, scheme, lyricSize),
            ),
            SizedBox(height: short ? 6 : 8),
            Center(
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    IconButton(
                      tooltip: '完整歌词',
                      visualDensity: VisualDensity.compact,
                      icon: const Icon(Icons.lyrics_outlined, size: 22),
                      onPressed: () =>
                          Navigator.of(context).push(MaterialPageRoute<void>(
                        builder: (_) =>
                            _LyricsPage(player: player, lyric: lyric),
                      )),
                    ),
                    const SizedBox(width: 4),
                    GestureDetector(
                      onTap: () => showPlaybackSpeedSheet(context, player),
                      child: _infoTag(
                        scheme,
                        playbackSpeedLabel(player.playbackSpeed),
                        trailing: Icons.expand_more_rounded,
                        highlight:
                            !isDefaultPlaybackSpeed(player.playbackSpeed),
                      ),
                    ),
                    const SizedBox(width: 8),
                    GestureDetector(
                      onTap: song.filePath == null
                          ? () => _showQualitySheet(settings)
                          : null,
                      child: ListenableBuilder(
                        listenable: AppSettings.instance,
                        builder: (_, __) => _infoTag(
                          scheme,
                          song.filePath != null
                              ? '本地文件'
                              : qualityLabel(AppSettings.instance.qualityBr),
                          trailing: song.filePath == null
                              ? Icons.expand_more_rounded
                              : null,
                        ),
                      ),
                    ),
                    if (song.filePath == null) ...[
                      const SizedBox(width: 6),
                      LikeButton(songId: song.id, size: 22),
                      IconButton(
                        tooltip: '评论',
                        visualDensity: VisualDensity.compact,
                        icon: const Icon(Icons.chat_bubble_outline_rounded,
                            size: 21),
                        onPressed: () =>
                            CommentsSheet.show(context, song.id, song.name),
                      ),
                      IconButton(
                        tooltip: '添加到歌单',
                        visualDensity: VisualDensity.compact,
                        icon: const Icon(Icons.playlist_add_rounded, size: 22),
                        onPressed: () => showAddToPlaylist(context, song),
                      ),
                    ],
                  ],
                ),
              ),
            ),
            // 封面已用 Expanded 吃掉全部剩余高度，这里只留 6dp
            // 把工具行与下方控制区分开，避免贴死。
            const SizedBox(height: 6),
          ],
        );
      },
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
      double lyricSize,
      SleepTimerController timer,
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
        final compactLyric = (lyricSize - 2).clamp(13.0, 22.0).toDouble();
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
                          fontSize: 20,
                          fontWeight: FontWeight.w800,
                          color: scheme.onSurface)),
                  const SizedBox(height: 2),
                  Text(song.artistText,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                          fontSize: 12.5, color: scheme.onSurfaceVariant)),
                  const SizedBox(height: 6),
                  _mobileLyricStrip(player, lyric, lines, scheme, compactLyric),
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
                  _transportRow(player, timer, scheme, compact: true),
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
      List<LyricLine> lines, ColorScheme scheme, double lyricSize) {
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
                baseSize: lyricSize,
                activeSize: mobileActiveLyricFontSize(lyricSize)),
            if (sub.isNotEmpty) ...[
              const SizedBox(height: 4),
              Text(sub,
                  textAlign: TextAlign.center,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                      fontSize: lyricSize * 11.5 / 17, color: scheme.outline)),
            ],
          ],
        );
      },
    );
  }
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

/// 完整歌词页（手机竖版点歌词行进入）：多行滚动 + 卡拉OK逐句填充 + 译文 + 点击跳转。
class _LyricsPage extends StatefulWidget {
  const _LyricsPage({required this.player, required this.lyric});
  final PlayerController player;
  final LyricController lyric;

  @override
  State<_LyricsPage> createState() => _LyricsPageState();
}

class _LyricsPageState extends State<_LyricsPage> {
  double _lyricExtent = lyricLineExtent(kLyricFontSizeDefault);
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
    final newExtent = lyricLineExtent(lyricSize);
    if (newExtent != _lyricExtent) {
      _lyricExtent = newExtent;
      _lastIdx = -1;
    }
    final song = player.current;
    final coverUrl = song == null ? '' : _coverOf(song);
    return Scaffold(
      backgroundColor: Colors.transparent,
      body: Stack(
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
          // 渐变压暗，保证歌词可读（与播放页同一套）。
          Positioned.fill(
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [
                    scheme.primary.withValues(alpha: 0.30),
                    Colors.black.withValues(alpha: 0.32),
                    Colors.black.withValues(alpha: 0.54),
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
                  leading: IconButton(
                    icon: const Icon(Icons.arrow_back_rounded),
                    tooltip: '返回',
                    onPressed: () => Navigator.of(context).maybePop(),
                  ),
                  title: Text(song?.name ?? '歌词',
                      maxLines: 1, overflow: TextOverflow.ellipsis),
                  actions: [
                    ListenableBuilder(
                      listenable: lyric,
                      builder: (context, _) => TextButton(
                        onPressed: () => showLyricOffsetSheet(context, lyric),
                        child: Text('歌词 ${lyricOffsetLabel(lyric.offsetMs)}'),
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
                          final eff = shiftedLyricPosition(pos, lyric.offsetMs);
                          final i = LrcParser.indexAt(lines, eff);
                          final progress =
                              LrcParser.lineProgress(lines, i, eff);
                          WidgetsBinding.instance
                              .addPostFrameCallback((_) => _autoScroll(i));
                          return ListView.builder(
                            controller: _scroll,
                            physics: const BouncingScrollPhysics(),
                            padding: const EdgeInsets.symmetric(
                                vertical: 44, horizontal: 24),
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
                                  padding:
                                      const EdgeInsets.symmetric(horizontal: 2),
                                  child: Column(
                                    mainAxisAlignment: MainAxisAlignment.center,
                                    children: [
                                      LyricText(
                                          text: line.text,
                                          active: active,
                                          progress: active ? progress : 0,
                                          baseSize: lyricSize,
                                          activeSize:
                                              activeLyricFontSize(lyricSize)),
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
                                                      lyricTranslationFontSize(
                                                          lyricSize,
                                                          active: active),
                                                  height: 1.2,
                                                  color: active
                                                      ? scheme.onSurface
                                                      : scheme
                                                          .onSurfaceVariant)),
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
    );
  }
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
