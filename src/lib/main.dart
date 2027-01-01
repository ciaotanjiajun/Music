import 'dart:async';
import 'dart:io' as io;
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:just_audio_media_kit/just_audio_media_kit.dart';
import 'package:provider/provider.dart';

import 'src/framework/plugin/plugin_host.dart';
import 'src/framework/platform/android_permissions.dart';
import 'src/framework/source/music_source.dart';
import 'src/framework/source/host_music_source.dart';
import 'src/framework/source/song_source_router.dart';
import 'src/library/encrypted_audio.dart';
import 'src/library/keyboard_shortcuts.dart';
import 'src/library/library_service.dart';
import 'src/library/open_paths.dart';
import 'src/library/play_mode.dart';
import 'src/services/app_settings.dart';
import 'src/services/audio_cache_service.dart';
import 'src/services/cover_resolver.dart';
import 'src/services/download_manager.dart';
import 'src/services/float_lyric_service.dart';
import 'src/services/profile_store.dart';
import 'src/services/rust_core.dart';
import 'src/services/source_hub.dart';
import 'src/state/auth_controller.dart';
import 'src/state/liked_controller.dart';
import 'src/state/lyric_controller.dart';
import 'src/state/monet_controller.dart';
import 'src/state/player_controller.dart';
import 'src/state/sleep_timer_controller.dart';
import 'src/ui/adaptive.dart';
import 'src/ui/app_shortcuts.dart';
import 'src/ui/home_page.dart';
import 'src/ui/icon_font_keep.dart';
import 'src/ui/theme.dart';
import 'src/framework/platform/platform_shell.dart';

Future<void> _initEncryptedAudio() async {
  try {
    final cacheRoot =
        '${ProfileStore.instance.rootPath}${io.Platform.pathSeparator}cache';
    final dir = io.Directory(cacheRoot);
    if (!dir.existsSync()) dir.createSync(recursive: true);
    final decodedDir =
        io.Directory('$cacheRoot${io.Platform.pathSeparator}decoded');
    if (!decodedDir.existsSync()) decodedDir.createSync(recursive: true);
    final maskFile = io.File('$cacheRoot${io.Platform.pathSeparator}kgm.mask');
    var needExtract = true;
    try {
      if (maskFile.existsSync() && maskFile.lengthSync() == 4194304) {
        needExtract = false;
      }
    } catch (_) {}
    if (needExtract) {
      final data = await rootBundle.load('assets/kgm.mask');
      final bytes =
          data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
      final tmp = io.File('${maskFile.path}.part');
      await tmp.writeAsBytes(bytes, flush: true);
      try {
        await tmp.rename(maskFile.path);
      } catch (_) {
        await maskFile.writeAsBytes(bytes, flush: true);
        try {
          await tmp.delete();
        } catch (_) {}
      }
    }
    EncryptedAudio.playbackCacheDir = decodedDir.path;
    EncryptedAudio.playbackKgmMaskPath = maskFile.path;
  } catch (e) {
    _openLog('encrypted audio init failed: $e');
  }
}

Future<void> main(List<String> args) async {
  WidgetsFlutterBinding.ensureInitialized();
  // 触发常量图标列表的编译期引用，让发布包图标子集保留 Material 隐式码位。
  if (kMaterialImplicitIconData.isEmpty) {
    _openLog('icon keep list unexpectedly empty');
  }

  // Android 15（targetSdk 36）默认强制 edge-to-edge；显式开启让旧系统同样
  // 画到系统栏下方，由 SafeArea + 页面 surface 色承担系统栏 scrim。
  if (io.Platform.isAndroid) {
    await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    SystemChrome.setSystemUIOverlayStyle(const SystemUiOverlayStyle(
      statusBarColor: Colors.transparent,
      systemNavigationBarColor: Colors.transparent,
      systemNavigationBarDividerColor: Colors.transparent,
    ));
  }

  // Android 13+ 读公共音乐目录需要 READ_MEDIA_AUDIO（旧系统为
  // READ_EXTERNAL_STORAGE）。放在曲库扫描之前等用户选择；拒绝也不阻塞启动。
  await requestAndroidAudioPermission();

  // 单实例：已有「音乐」在跑时，Rust 侧会把旧窗口置前、把本次命令行的音频
  // 文件转发过去，本进程直接退出（避免多开导致多个 SMTC 会话抢媒体卡）。
  if (!PlatformShell.instance.singleInstance()) {
    io.exit(0);
  }

  // Rust 业务核心自检必须在读取任何持久化配置前完成，缺失时直接失败。
  try {
    RustCore.ensureCoreAvailable();
    _openLog('music_core: unified rust core ffi ready');
  } catch (e) {
    _openLog('music_core: FATAL $e');
    rethrow;
  }

  // 唯一用户数据仓库：根目录固定 %LOCALAPPDATA%\音乐，与 exe 的公司名/产品名
  // 完全解耦；目录定位后交由 Rust storage 模块兼容读取并迁移旧 music.json。
  await ProfileStore.instance.init();
  await _initEncryptedAudio();

  // 文件关联诊断日志：记录启动时收到的命令行参数与解析结果（%TEMP%\音乐_open.log）。
  _openLog('start argc=${args.length} args=${args.join(' | ')}');

  // 在线源插件：扫描 %LOCALAPPDATA%\音乐\plugins 并拉起已启用的插件进程。
  // 主程序不内置任何在线实现;没有插件就只有本地播放器。
  // 进程拉起（尤其 Android JS 引擎冷启动）可能耗时几百毫秒到数秒，放到
  // 首帧之后后台执行：本地曲库与播放功能不依赖插件，先让主界面秒开。
  final host = PluginHost.instance;

  // 尽早吞掉主窗 WM_GETOBJECT，阻止 Flutter 创建 UIA 无障碍提供器——
  // 规避引擎在 UIA 查询（拖动悬浮窗 / 媒体控件等）时的 use-after-free 崩溃。
  // 幂等；窗口尚未就绪则稍后重试几次直到挂钩成功。
  // 同时在窗口就绪后注册 SMTC 媒体会话（构造期窗口尚未创建，注册会失败）。
  Future<void>(() async {
    for (var i = 0; i < 6; i++) {
      PlatformShell.instance.quietA11y();
      // 会话就绪即停：重复启用会刷日志、也会与已上报的播放状态抢写。
      if (PlatformShell.instance.mediaInit()) break;
      await Future<void>.delayed(const Duration(milliseconds: 300));
    }
  });

  // 主窗口。
  // 注册 just_audio 的 media_kit 后端（Windows/Linux 播放引擎）。
  JustAudioMediaKit.ensureInitialized();
  await AppSettings.instance.load(); // 必须等设置加载完，否则悬浮窗等开关读到默认值。
  // 统一在线源门面：始终转发给当前就绪的插件；没有插件时仅隐藏在线入口，
  // 本地播放器完全不受影响。插件在运行期安装/启用/卸载无需重启主程序。
  final MusicSource source = HostMusicSource(() => host.active);
  SourceHub.instance.install(source);
  SourceHub.instance.setOnline(host.active != null);
  CoverResolver.instance.attach(source);
  void songRouteLog(String m) {
    debugPrint('[song-route] $m');
    _openLog('song-route: $m');
  }

  final songRouter = SongSourceRouter(
    active: source,
    lookup: host.sourceById,
    logger: songRouteLog,
  );
  CoverResolver.instance.attachRouter(songRouter);
  DownloadManager.instance.attachSourceRouter(songRouter);
  MusicSource resolveSourceId(String id) => host.sourceById(id) ?? source;
  _openLog('plugins: pending boot');
  late final AuthController auth;
  var retriedAuthAfterPlugin = false;
  host.changes.listen((_) {
    final online = host.active != null;
    SourceHub.instance.setOnline(online);
    _openLog('plugins: active=${host.active?.id ?? '-'} online=$online');
    // 下载恢复任务按 sourceId 找插件；插件就绪后重新拉起等待中的任务。
    DownloadManager.instance.resumePending();
    // 首屏先起、插件后到：插件就绪后补一次账号确认（启动瞬间的 account
    // 请求因无可用源会失败，不能一直停在未登录态）。
    if (online && !retriedAuthAfterPlugin && auth.profile == null) {
      retriedAuthAfterPlugin = true;
      unawaited(auth.init());
    }
  });
  await DownloadManager.instance.init(); // 下载目录设置。
  // 下载保存目录在所有平台都登记为平台内部扫描根：Android 默认在应用专属
  // 外部目录，桌面/自定义目录可能在默认 Music 根之外，登记后下载完成的歌
  // 才能自动出现在本地曲库。
  LibraryService.instance.addPlatformRoot(DownloadManager.instance.dir);
  // 在线歌曲自动缓存索引改到首帧后后台加载（见 runApp 之后），不阻塞进入首页。
  // 桌面壳层：托盘图标 + 关闭到托盘（关窗后音乐继续播，媒体会话不消失）。
  PlatformShell.instance.start(closeToTray: AppSettings.instance.closeToTray);
  // 把「系统当前字体」装进引擎字体族（kWinSysFontFamily）：全部文字（含歌词）
  // 跟随系统当前字体，换过系统字体（含一键替换工具）也走对。失败静默走回退链。
  await _loadSystemFont();
  // 界面与状态层只依赖 MusicSource 接口。
  auth = AuthController(source);
  final player = PlayerController(
    source,
    sourceFor: resolveSourceId,
  );
  final timer = SleepTimerController(player);
  final lyric = LyricController(
    source,
    player,
    sourceFor: resolveSourceId,
  );
  final monet = MonetController(player);
  final liked = LikedController(source, sourceFor: resolveSourceId);
  // 命令行传入的音频文件（文件关联「打开方式 / 双击」带 %1 进来）→ 启动后直接播放。
  // **读标签再入队**：与曲库同一套解析，双击打开的歌显示的是标签里的歌名/歌手/专辑，
  // 不是「文件名拆出来的本地音乐」。解析失败会自动退回按文件名拆，不会打不开。
  final startupSongs = await songsFromOpenPaths(args);
  // 登录态落盘取证：排查「登录状态丢失」时，这行日志能区分
  // 「cookie 没读到」与「cookie 读到了但账号接口拒绝」。
  _openLog('profile root=${ProfileStore.instance.rootPath} '
      'keys=${ProfileStore.instance.snapshot.keys.join(",")}');
  // `init()` 现在立即返回并放行首屏，账号资料在后台补齐，不阻塞本地播放。
  var initDone = false;
  var loggedLate = false;
  auth.init().then((_) {
    initDone = true;
    _openLog('auth: init done loggedIn=${auth.isLoggedIn} '
        'uid=${auth.profile?.userId} nick=${auth.profile?.nickname}');
  });
  void logLateAuth() {
    if (!initDone || loggedLate || !auth.isLoggedIn) return;
    loggedLate = true;
    _openLog('auth: late loggedIn=true uid=${auth.profile?.userId} '
        'nick=${auth.profile?.nickname}');
  }

  auth.addListener(logLateAuth);
  // 登录、退出或切换账号时按「来源 + 账号」同步「我喜欢的音乐」id 集合。
  // 来源隔离由 LikedController 维护；这里只负责把当前全局账号状态同步给它。
  void syncLiked() {
    final sid = auth.api.id;
    final uid = auth.profile?.userId ?? 0;
    if (auth.isLoggedIn && uid > 0) {
      unawaited(liked.syncAccount(sid, uid));
    } else if (auth.initialized) {
      liked.clearSource(sid);
    }
  }

  auth.addListener(syncLiked);
  syncLiked();
  // 桌面悬浮歌词（Rust 原生独立窗，与音频彻底隔离）。
  FloatLyricService.instance.attach();
  runApp(
    MultiProvider(
      providers: [
        Provider<MusicSource>.value(value: source),
        Provider<SongSourceRouter>.value(value: songRouter),
        // AppSettings 继承 ChangeNotifier：必须用 ChangeNotifierProvider 才会在
        // notifyListeners() 时刷新依赖方（否则设置页切换要等其它重建才生效）。
        ChangeNotifierProvider<AppSettings>.value(value: AppSettings.instance),
        ChangeNotifierProvider.value(value: auth),
        ChangeNotifierProvider.value(value: player),
        ChangeNotifierProvider.value(value: timer),
        ChangeNotifierProvider.value(value: lyric),
        ChangeNotifierProvider.value(value: monet),
        ChangeNotifierProvider.value(value: liked),
      ],
      child: const MusicApp(),
    ),
  );
  // 首帧已提交后再加载在线歌曲缓存索引，避免缓存条目多时把进首页拖慢。
  unawaited(AudioCacheService.instance.init());
  // 插件在首帧之后陆续扫描并启动；在线入口随 host.changes 自动出现。
  unawaited(_bootPlugins());
  void handleMediaAction(int a) {
    if (a == 0) return;
    switch (a) {
      case 1:
        player.toggle();
        break;
      case 2:
        if (!player.playing) player.toggle();
        break;
      case 3:
        if (player.playing) player.toggle();
        break;
      case 4:
        player.next();
        break;
      case 5:
        player.previous();
        break;
      case 6:
        player.hardPause();
        break;
      case 9:
        final ms = PlatformShell.instance.takeMediaSeekMs();
        if (ms > 0) player.seek(Duration(milliseconds: ms));
        break;
    }
  }

  // 已有实例运行时，第二个实例会把「双击的音频文件」转发过来；Android 则把
  // 系统「用音乐打开」/分享的音频复制到缓存后送进待打开队列，这里按原顺序
  // 一次入队并从第一首开始播。空队列/全部失败时不动当前播放队列。
  String? lastOpenKey;
  var opening = false;
  Future<void> processPendingOpenPaths() async {
    if (opening) return;
    opening = true;
    try {
      final paths = await PlatformShell.instance.takeOpenPaths();
      final errors = PlatformShell.instance.takeOpenErrors();
      if (errors.isNotEmpty) {
        _openLog('open errors: ${errors.join(" | ")}');
        _showOpenToast(errors.first);
      }
      if (paths.isEmpty) return;
      final key = paths.join('\u0000');
      if (key == lastOpenKey) {
        _openLog('open duplicate ignored: ${paths.join(" | ")}');
        return;
      }
      lastOpenKey = key;
      _openLog('open from peer: ${paths.join(" | ")}');
      final songs = await songsFromOpenPaths(paths);
      _openLog('open from peer parsed=${songs.length} '
          '${songs.map((s) => '${s.name}/${s.artists.join("/")}/${s.album}').join(" | ")}');
      if (songs.isNotEmpty) {
        await player.playQueue(songs, 0);
      } else {
        _openLog('open from peer: no playable audio');
        _showOpenToast(errors.isEmpty ? '无法打开所选音频' : errors.first);
      }
    } catch (e) {
      _openLog('open from peer ERROR $e');
      _showOpenToast('无法打开所选音频');
    } finally {
      opening = false;
    }
  }

  final platformShell = PlatformShell.instance;
  if (io.Platform.isAndroid) {
    // Android：媒体键与外部音频都由 Kotlin 原生事件即时通知；没有事件时休眠，
    // 不做 250ms / 400ms 的常驻 MethodChannel 轮询。
    platformShell.mediaActions.listen(handleMediaAction);
    platformShell.openPathsReady
        .listen((_) => unawaited(processPendingOpenPaths()));
    WidgetsBinding.instance.addPostFrameCallback((_) {
      unawaited(processPendingOpenPaths());
    });
  } else {
    // Windows / Linux：Rust 侧把动作写进单槽队列，桌面端低频取走执行。
    // 用轮询而不是原生回调，避免在 Win32 / COM 回调线程里碰 Dart isolate。
    Timer.periodic(const Duration(milliseconds: 250), (_) {
      handleMediaAction(platformShell.takeMediaAction());
    });
    Timer.periodic(const Duration(milliseconds: 400), (_) {
      unawaited(processPendingOpenPaths());
    });
  }

  // 托盘悬浮提示跟随当前歌曲；自动换源成功时弹一次性提示并提供返回原歌曲。
  player.addListener(() {
    final s = player.current;
    PlatformShell.instance
        .setTip(s == null ? '音乐' : '${s.name} - ${s.artists.join('/')}');
    if (_appMessengerKey.currentState != null) {
      final notice = player.takeAutoSourceNotice();
      if (notice != null) _showAutoSourceNotice(player, notice);
    }
  });

  // 命令行传入的音频文件（文件关联「打开方式 / 双击」带 %1 进来）→ 首帧后入队直接播放。
  _openLog(
      'parsed songs=${startupSongs.length}: ${startupSongs.map((s) => s.filePath).join(' | ')}');
  if (startupSongs.isNotEmpty) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      Future<void>.delayed(const Duration(milliseconds: 500), () async {
        _openLog('playQueue begin');
        try {
          await player.playQueue(startupSongs, 0);
          _openLog(
              'playQueue done queue=${player.queue.length} idx=${player.index}');
          await Future<void>.delayed(const Duration(seconds: 4));
          _openLog(
              'state check playing=${player.playing} song=${player.current?.name} err=${player.error}');
        } catch (e) {
          _openLog('playQueue ERROR $e');
        }
      });
    });
  }
}

/// 启动已启用的在线源插件，并把结果写进启动日志。
///
/// 插件是独立可执行文件（见 docs/PLUGIN_PROTOCOL.md），升级插件不需要重装主程序。
/// 任何单个插件失败都不能影响播放器本身，所以整段包在 try/catch 里。
Future<PluginHost> _bootPlugins() async {
  final host = PluginHost.instance;
  try {
    await host.scan();
    await host.startEnabled();
    final ready = host.ready;
    _openLog('plugins: total=${host.entries.length} ready=${ready.length} '
        '${ready.map((e) => '${e.id}@${e.manifest.version}').join(',')}');
    // 插件宿主 ready 后立即静默同步一次（不阻塞启动，不再固定等 10 秒）；
    // 同步内部先按节流刷新官方插件目录，失败只记录最近失败原因。
    unawaited(host.onPluginsReady());
  } catch (e) {
    _openLog('plugins: boot failed $e');
  }
  return host;
}

/// 文件关联诊断日志（%TEMP%\音乐_open.log）：排查「选择应用打开没反应」。
void _openLog(String m) {
  try {
    final f = io.File(
        '${io.Directory.systemTemp.path}${io.Platform.pathSeparator}音乐_open.log');
    f.writeAsStringSync('${DateTime.now()}\t$m\n', mode: io.FileMode.append);
  } catch (_) {}
}

/// 应用级 SnackBar 入口：快捷键瞬时反馈在 MaterialApp 之外触发，靠这个 key 找 Messenger。
final GlobalKey<ScaffoldMessengerState> _appMessengerKey =
    GlobalKey<ScaffoldMessengerState>();

String _playModeLabel(PlayMode mode) {
  switch (mode) {
    case PlayMode.sequence:
      return '顺序播放';
    case PlayMode.loopOne:
      return '单曲循环';
    case PlayMode.shuffle:
      return '随机播放';
  }
}

void _showShortcutToast(String text) {
  if (text.isEmpty) return;
  final m = _appMessengerKey.currentState;
  if (m == null) return;
  m.hideCurrentSnackBar();
  m.showSnackBar(SnackBar(
    content: Text(text, textAlign: TextAlign.center),
    behavior: SnackBarBehavior.floating,
    duration: const Duration(milliseconds: 1100),
  ));
}

/// 自动换源成功提示：展示一次，附带「返回原歌曲」操作。
void _showAutoSourceNotice(PlayerController player, AutoSourceNotice notice) {
  final m = _appMessengerKey.currentState;
  if (m == null) return;
  m.hideCurrentSnackBar();
  m.showSnackBar(SnackBar(
    content: Text(notice.message),
    behavior: SnackBarBehavior.floating,
    duration: const Duration(seconds: 5),
    action: SnackBarAction(
      label: '返回原歌曲',
      onPressed: () => player.returnFromCrossSource(),
    ),
  ));
}

/// 外部打开/分享音频失败的轻量提示（Android 原生错误或解析失败时用）。
void _showOpenToast(String text) {
  final msg = text.trim();
  if (msg.isEmpty) return;
  void show() {
    final m = _appMessengerKey.currentState;
    if (m == null) return;
    m.hideCurrentSnackBar();
    m.showSnackBar(SnackBar(
      content: Text(msg, textAlign: TextAlign.center),
      behavior: SnackBarBehavior.floating,
      duration: const Duration(milliseconds: 2200),
    ));
  }

  if (_appMessengerKey.currentState != null) {
    show();
  } else {
    WidgetsBinding.instance.addPostFrameCallback((_) => show());
  }
}

/// 键盘快捷键 → PlayerController（续80）。反馈只针对没有页面自身 UI 回显的动作：
/// 进度跳转、音量、静音、播放模式；上一首 / 下一首由播放页与迷你条回显。
void _handleShortcutAction(PlayerController player, ShortcutAction action) {
  _openLog('shortcut: ${action.name}');
  final posMs = player.position.inMilliseconds;
  final durMs = player.current?.durationMs ?? 0;
  switch (action) {
    case ShortcutAction.playPause:
      unawaited(player.toggle());
      return;
    case ShortcutAction.nextTrack:
      if (player.queue.isNotEmpty) unawaited(player.next());
      return;
    case ShortcutAction.previousTrack:
      if (player.queue.isNotEmpty) unawaited(player.previous());
      return;
    case ShortcutAction.seekBackward:
    case ShortcutAction.seekForward:
    case ShortcutAction.seekBackwardLong:
    case ShortcutAction.seekForwardLong:
      if (player.current == null) return;
      final target = seekTargetMs(posMs, durMs, seekDeltaMsFor(action));
      unawaited(player.seek(Duration(milliseconds: target)));
      _showShortcutToast(shortcutFeedbackText(action,
          volume: player.volume,
          mutedAfter: player.muted,
          positionMs: posMs,
          durationMs: durMs));
      return;
    case ShortcutAction.volumeDown:
    case ShortcutAction.volumeUp:
      final target = volumeTargetFor(action, player.volume);
      unawaited(player.setVolume(target));
      _showShortcutToast(shortcutFeedbackText(action,
          volume: target,
          mutedAfter: false,
          positionMs: posMs,
          durationMs: durMs));
      return;
    case ShortcutAction.toggleMute:
      final mutedAfter = !player.muted;
      unawaited(player.toggleMuted());
      _showShortcutToast(shortcutFeedbackText(action,
          volume: player.volume,
          mutedAfter: mutedAfter,
          positionMs: posMs,
          durationMs: durMs));
      return;
    case ShortcutAction.cyclePlayMode:
      player.cyclePlayMode();
      _showShortcutToast(shortcutFeedbackText(action,
          volume: player.volume,
          mutedAfter: player.muted,
          positionMs: posMs,
          durationMs: durMs,
          playModeLabel: _playModeLabel(player.playMode)));
      return;
  }
}

class MusicApp extends StatelessWidget {
  const MusicApp({super.key});

  @override
  Widget build(BuildContext context) {
    // 动态取色：主题强调色随当前歌曲封面动态变化（封面取色 → fromSeed 生成完整调色板）。
    // 不支持动态取色时降级为默认种子色，Light / Dark 均完整支持。
    final accent = context.watch<MonetController>().accent;
    final player = context.read<PlayerController>();
    final sleepTimer = context.read<SleepTimerController>();
    // Windows 的系统空闲时长由 Rust 直接读取 user32；Android / Linux 仅由
    // Flutter 把应用内输入事件上报给 Rust 判定无操作空闲。
    final reportsInputActivity =
        io.Platform.isAndroid || io.Platform.isLinux;
    return Listener(
      onPointerDown:
          reportsInputActivity ? (_) => sleepTimer.noteUserActivity() : null,
      onPointerSignal:
          reportsInputActivity ? (_) => sleepTimer.noteUserActivity() : null,
      child: AppShortcuts(
        onAction: (action) => _handleShortcutAction(player, action),
        child: MaterialApp(
          title: '音乐',
          debugShowCheckedModeBanner: false,
          scaffoldMessengerKey: _appMessengerKey,
          theme: AppTheme.light(accent: accent),
          darkTheme: AppTheme.dark(accent: accent),
          themeMode: ThemeMode.system,
          builder: (context, child) {
            // 把当前主题歌词配色同步给悬浮歌词，保证两边颜色一致。
            _syncFloatLyricColors(Theme.of(context).colorScheme);
            // Edge-to-edge：状态栏 / 导航栏保持透明，底色由页面 surface 承担；
            // 图标明暗随主题亮度切换（Android 使用同一套 token 语义）。
            final isDark = Theme.of(context).brightness == Brightness.dark;
            return Theme(
              data: adaptiveThemeData(context, Theme.of(context)),
              child: AnnotatedRegion<SystemUiOverlayStyle>(
                value: SystemUiOverlayStyle(
                  statusBarColor: Colors.transparent,
                  statusBarIconBrightness:
                      isDark ? Brightness.light : Brightness.dark,
                  statusBarBrightness:
                      isDark ? Brightness.dark : Brightness.light,
                  systemNavigationBarColor: Colors.transparent,
                  systemNavigationBarIconBrightness:
                      isDark ? Brightness.light : Brightness.dark,
                  systemNavigationBarDividerColor: Colors.transparent,
                  systemStatusBarContrastEnforced: false,
                  systemNavigationBarContrastEnforced: false,
                ),
                child: child ?? const SizedBox.shrink(),
              ),
            );
          },
          home: const RootGate(),
        ),
      ),
    );
  }
}

int _lyricBase = -1, _lyricHi = -1, _lyricSub = -1;

/// 莫奈取色在封面本身很浅时会偏淡，这里把强调色拉鲜艳些（提饱和、收亮度），避免“太淡”。
Color _vividAccent(Color c) {
  final hsl = HSLColor.fromColor(c);
  final s = (hsl.saturation * 1.5).clamp(0.0, 1.0);
  final l = hsl.lightness.clamp(0.46, 0.60);
  return hsl.withSaturation(s).withLightness(l).toColor();
}

/// 同步悬浮歌词配色（未唱/已唱/译文），仅在变化时推送。
/// SPlayer 式简洁：**唱到的部分用「莫奈取色」主题强调色**填充，
/// 未唱用干净纯色（浅色主题深灰 / 深色主题白），纯色填充、无描边、无投影。
void _syncFloatLyricColors(ColorScheme cs) {
  int ref(Color c) => (c.blue << 16) | (c.green << 8) | c.red;
  final isLight = cs.brightness == Brightness.light;
  final int base, hi, sub;
  hi = ref(_vividAccent(cs.primary)); // 唱到的：莫奈取色（拉鲜艳）
  if (isLight) {
    base = ref(const Color(0xFF55555F)); // 未唱：深灰（浅底可读）
    sub = ref(const Color(0xFF8E8E98)); // 译文：中灰
  } else {
    base = ref(const Color(0xFFF0F0F5)); // 未唱：白（白色歌词）
    sub = ref(const Color(0xFF9A9AA4)); // 译文：浅灰
  }
  if (base == _lyricBase && hi == _lyricHi && sub == _lyricSub) return;
  // 仅在真正写入成功后才缓存；失败（库未就绪）则下次重试，避免“改了没生效”。
  if (PlatformShell.instance.floatSetColors(base: base, hi: hi, sub: sub)) {
    _lyricBase = base;
    _lyricHi = hi;
    _lyricSub = sub;
  }
}

/// Windows 自带的标准字体文件：按族名直接解析即可（还避免 .ttc 装载取错 face），
/// 不需要装进引擎字体族。只有「换过系统字体」的机器才走文件装载。
const _kStockFontFiles = {
  'msyh.ttc', 'msyhbd.ttc', 'msyhl.ttc', // 微软雅黑 / 雅黑 UI
  'simhei.ttf', 'simsun.ttc', 'simkai.ttf', 'simfang.ttf', 'simyou.ttf',
  'segoeui.ttf', 'seguisb.ttf', 'segoeuib.ttf', 'segoeuisl.ttf', 'segoeuiz.ttf',
  'deng.ttf', 'dengb.ttf', 'dengl.ttf', // 等线
};

/// 把 Windows 系统当前字体文件装进引擎字体族 [kWinSysFontFamily]。
/// 核心库解析出「系统当前字体」对应的字体文件；标准系统字体跳过（走族名回退链），
/// 任何失败都静默跳过，主题的字体回退链兜底。
Future<void> _loadSystemFont() async {
  try {
    final path = PlatformShell.instance.systemFontFile();
    if (path == null) return;
    final name = path.split(RegExp(r'[\\/]')).last.toLowerCase();
    if (_kStockFontFiles.contains(name)) return;
    final f = io.File(path);
    if (!f.existsSync()) return;
    final bytes = await f.readAsBytes();
    final loader = FontLoader(kWinSysFontFamily);
    loader.addFont(Future.value(
        ByteData.view(bytes.buffer, bytes.offsetInBytes, bytes.lengthInBytes)));
    await loader.load();
  } catch (_) {}
}

/// 首屏直接进主页（游客模式：不登录也能用）。
///
/// 不再等账号网络确认才放行——`api.account()` 挂起时以前会转 5 秒圈；
/// 现在本地播放、本地曲库与页面骨架立即出现，账号资料在后台补齐后通过
/// [AuthController] 通知顶部头像刷新。
class RootGate extends StatelessWidget {
  const RootGate({super.key});

  @override
  Widget build(BuildContext context) => const HomePage();
}
