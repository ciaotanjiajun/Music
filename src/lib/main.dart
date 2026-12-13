import 'dart:async';
import 'dart:io' as io;
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:just_audio_media_kit/just_audio_media_kit.dart';
import 'package:provider/provider.dart';

import 'src/models/models.dart';
import 'src/netease/ncm_api.dart';
import 'src/services/download_manager.dart';
import 'src/services/idle_detector.dart';
import 'src/services/float_lyric_service.dart';
import 'src/services/profile_store.dart';
import 'src/services/rust_core.dart';
import 'src/state/auth_controller.dart';
import 'src/state/liked_controller.dart';
import 'src/state/lyric_controller.dart';
import 'src/state/monet_controller.dart';
import 'src/state/player_controller.dart';
import 'src/state/sleep_timer_controller.dart';
import 'src/ui/home_page.dart';
import 'src/ui/theme.dart';

Future<void> main(List<String> args) async {
  WidgetsFlutterBinding.ensureInitialized();

  // 单实例：已有「音乐」在跑时，Rust 侧会把旧窗口置前、把本次命令行的音频
  // 文件转发过去，本进程直接退出（避免多开导致多个 SMTC 会话抢媒体卡）。
  if (!RustCore.shellSingleInstance()) {
    io.exit(0);
  }

  // 唯一用户数据仓库：根目录固定 %LOCALAPPDATA%\音乐，与 exe 的公司名/产品名
  // 完全解耦（以前路径随 exe 版本资源变化，改名就丢登录态）。
  // 首次启动会把历史 shared_preferences.json 归并进来并清理旧目录。
  await ProfileStore.instance.init();

  // 文件关联诊断日志：记录启动时收到的命令行参数与解析结果（%TEMP%\音乐_open.log）。
  _openLog('start argc=${args.length} args=${args.join(' | ')}');

  // 尽早吞掉主窗 WM_GETOBJECT，阻止 Flutter 创建 UIA 无障碍提供器——
  // 规避引擎在 UIA 查询（拖动悬浮窗 / 媒体控件等）时的 use-after-free 崩溃。
  // 幂等；窗口尚未就绪则稍后重试几次直到挂钩成功。
  // 同时在窗口就绪后注册 SMTC 媒体会话（构造期窗口尚未创建，注册会失败）。
  Future<void>(() async {
    for (var i = 0; i < 6; i++) {
      RustCore.winQuietA11y();
      // 会话就绪即停：重复启用会刷日志、也会与已上报的播放状态抢写。
      if (RustCore.smtcInit()) break;
      await Future<void>.delayed(const Duration(milliseconds: 300));
    }
  });

  // 主窗口。
  // 注册 just_audio 的 media_kit 后端（Windows/Linux 播放引擎）。
  JustAudioMediaKit.ensureInitialized();
  final api = NcmApi();
  await api.loadSettings(); // 必须等设置加载完，否则悬浮窗等开关读到默认值。
  await DownloadManager.instance.init(); // 下载目录设置。
  // 桌面壳层：托盘图标 + 关闭到托盘（关窗后音乐继续播，媒体会话不消失）。
  RustCore.shellStart(closeToTray: api.closeToTray);
  // 把「系统当前字体」装进引擎字体族（kWinSysFontFamily）：全部文字（含歌词）
  // 跟随系统当前字体，换过系统字体（含一键替换工具）也走对。失败静默走回退链。
  await _loadSystemFont();
  final auth = AuthController(api);
  final player = PlayerController(api);
  final timer = SleepTimerController(player);
  final lyric = LyricController(api, player);
  final monet = MonetController(player, api);
  final liked = LikedController(api);
  // 命令行传入的音频文件（文件关联「打开方式 / 双击」带 %1 进来）→ 启动后直接播放。
  final startupSongs = _songsFromArgs(args);
  // 登录态落盘取证：排查「登录状态丢失」时，这行日志能区分
  // 「cookie 没读到」与「cookie 读到了但账号接口拒绝」。
  _openLog('profile root=${ProfileStore.instance.rootPath} '
      'keys=${ProfileStore.instance.snapshot.keys.join(",")}');
  auth.init().then((_) => _openLog('auth: loggedIn=${auth.isLoggedIn} '
      'uid=${auth.profile?.userId} nick=${auth.profile?.nickname}'));
  // 登录后拉取「我喜欢的音乐」id 集合，供红心按钮显示/切换。
  void loadLiked() {
    final uid = auth.profile?.userId ?? 0;
    if (auth.isLoggedIn && uid > 0 && !liked.loaded) liked.load(uid);
  }

  auth.addListener(loadLiked);
  loadLiked();
  // 桌面悬浮歌词（Rust 原生独立窗，与音频彻底隔离）。
  FloatLyricService.instance.attach(api);
  runApp(
    MultiProvider(
      providers: [
        Provider<NcmApi>.value(value: api),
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
  // 托盘菜单与系统媒体键：Rust 侧把动作写进单槽队列，这里定时取走执行。
  // 用轮询而不是原生回调，避免在 Win32 / COM 回调线程里碰 Dart isolate。
  Timer.periodic(const Duration(milliseconds: 250), (_) {
    final a = RustCore.smtcTakeAction();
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
    }
  });

  // 已有实例运行时，第二个实例会把「双击的音频文件」转发过来，这里接住播放。
  String? lastOpenPath;
  Timer.periodic(const Duration(milliseconds: 400), (_) {
    final p = RustCore.shellTakeOpenPath();
    if (p == null || p == lastOpenPath) return;
    lastOpenPath = p;
    _openLog('open from peer: $p');
    final songs = _songsFromArgs([p]);
    if (songs.isNotEmpty) player.playQueue(songs, 0);
  });

  // 托盘悬浮提示跟随当前歌曲。
  player.addListener(() {
    final s = player.current;
    RustCore.shellSetTip(
        s == null ? '音乐' : '${s.name} - ${s.artists.join('/')}');
  });

  // 命令行传入的音频文件（文件关联「打开方式 / 双击」带 %1 进来）→ 首帧后入队直接播放。
  _openLog('parsed songs=${startupSongs.length}: ${startupSongs.map((s) => s.filePath).join(' | ')}');
  if (startupSongs.isNotEmpty) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      Future<void>.delayed(const Duration(milliseconds: 500), () async {
        _openLog('playQueue begin');
        try {
          await player.playQueue(startupSongs, 0);
          _openLog('playQueue done queue=${player.queue.length} idx=${player.index}');
          await Future<void>.delayed(const Duration(seconds: 4));
          _openLog('state check playing=${player.playing} song=${player.current?.name} err=${player.error}');
        } catch (e) {
          _openLog('playQueue ERROR $e');
        }
      });
    });
  }
}

/// 文件关联诊断日志（%TEMP%\音乐_open.log）：排查「选择应用打开没反应」。
void _openLog(String m) {
  try {
    final f = io.File('${io.Directory.systemTemp.path}${io.Platform.pathSeparator}音乐_open.log');
    f.writeAsStringSync('${DateTime.now()}\t$m\n',
        mode: io.FileMode.append);
  } catch (_) {}
}

/// 解析命令行参数里的音频文件路径（文件关联 / 拖放），过滤不存在与非音频项。
List<Song> _songsFromArgs(List<String> args) {
  const exts = {
    '.mp3', '.flac', '.wav', '.m4a', '.aac', '.ogg', '.opus', '.wma',
  };
  final songs = <Song>[];
  for (var p in args) {
    p = p.trim().replaceAll('"', '');
    if (p.isEmpty) continue;
    final lower = p.toLowerCase();
    if (!exts.any(lower.endsWith)) continue;
    final f = io.File(p);
    if (!f.existsSync()) continue;
    final name = f.uri.pathSegments.isEmpty ? p : f.uri.pathSegments.last;
    final base = name.replaceAll(RegExp(r'\.[^.]+$'), '');
    // “歌手 - 歌名” 命名的文件拆开显示（与本地曲库一致）。
    final parts = base.split(' - ');
    final artist = parts.length > 1 ? parts.first.trim() : '本地音乐';
    final title = parts.length > 1
        ? parts.sublist(1).join(' - ').trim()
        : base.trim();
    songs.add(Song(
      id: p.hashCode & 0x7fffffff,
      name: title,
      artists: [artist],
      album: '本地曲库',
      coverUrl: '',
      durationMs: 0,
      filePath: f.path,
    ));
  }
  return songs;
}

class MusicApp extends StatelessWidget {
  const MusicApp({super.key});

  @override
  Widget build(BuildContext context) {
    // 动态取色：主题强调色随当前歌曲封面动态变化（封面取色 → fromSeed 生成完整调色板）。
    // 不支持动态取色时降级为默认种子色，Light / Dark 均完整支持。
    final accent = context.watch<MonetController>().accent;
    return Listener(
      onPointerDown: (_) => IdleDetector.noteAppActivity(),
      onPointerMove: (_) => IdleDetector.noteAppActivity(),
      child: MaterialApp(
        title: '音乐',
        debugShowCheckedModeBanner: false,
        theme: AppTheme.light(accent: accent),
        darkTheme: AppTheme.dark(accent: accent),
        themeMode: ThemeMode.system,
        builder: (context, child) {
          // 把当前主题歌词配色同步给悬浮歌词，保证两边颜色一致。
          _syncFloatLyricColors(Theme.of(context).colorScheme);
          return child ?? const SizedBox.shrink();
        },
        home: const RootGate(),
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
  if (RustCore.floatLyricSetColors(base: base, hi: hi, sub: sub)) {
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
    final path = RustCore.winSystemFontFile();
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

/// 未初始化 → 启动页；否则直接进主页（游客模式：不登录也能用）。
class RootGate extends StatelessWidget {
  const RootGate({super.key});

  @override
  Widget build(BuildContext context) {
    return Consumer<AuthController>(
      builder: (context, auth, _) {
        if (!auth.initialized) {
          return const Scaffold(
            body: Center(child: CircularProgressIndicator()),
          );
        }
        return const HomePage();
      },
    );
  }
}
