import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../models/models.dart';
import '../framework/source/music_source.dart';
import '../library/local_lyrics.dart';
import '../library/lyric_file.dart';
import '../library/lyric_offset.dart';
import '../services/app_settings.dart';
import '../services/business_core.dart';
import '../services/float_lyric_service.dart';
import '../services/profile_store.dart';
import '../services/saved_cookie_store.dart';
import '../utils/lrc_parser.dart';
import 'player_controller.dart';

/// release 里 `debugPrint` 无处可看：设了 `MUSIC_LYRIC_LOG`（或复用
/// `MUSIC_PLAYER_LOG`）就把同一行日志追加到文件（诊断用，不设就不碰磁盘）。
final String? _lyricLogPath = () {
  try {
    for (final key in const ['MUSIC_LYRIC_LOG', 'MUSIC_PLAYER_LOG']) {
      final t = Platform.environment[key]?.trim();
      if (t != null && t.isNotEmpty) return t;
    }
  } catch (_) {}
  return null;
}();

void _log(String message) {
  debugPrint('[lyric] $message');
  final path = _lyricLogPath;
  if (path == null) return;
  try {
    File(path).writeAsStringSync(
      '${DateTime.now().toIso8601String()}  $message\n',
      mode: FileMode.append,
      flush: true,
    );
  } catch (_) {}
}

/// 歌词状态：按当前歌曲加载歌词（含译文），跟踪当前行，
/// 并驱动桌面悬浮歌词窗（后台也持续更新）。
class LyricController extends ChangeNotifier {
  final MusicSource api;
  final PlayerController player;

  /// 多插件并存时按歌曲的 [Song.sourceId] 找到真正产出它的源；缺省回退 [api]。
  final MusicSource Function(String sourceId)? _sourceResolver;

  List<LyricLine> lines = [];
  int songId = -1;

  /// 当前加载的歌曲来源；与 [songId] 共同组成歌曲身份，避免跨音源同 ID 串歌词。
  String songSourceId = '';
  int index = -1;
  bool loading = false;

  /// 当前是否处于用户点击「重试歌词」触发的加载中；界面据此禁用按钮防重复请求。
  bool retrying = false;
  String? error;

  /// 插件在歌词为空时给出的原因（`lyric.get` 的 `message`，如「字幕需要登录后查看」
  /// 「该视频没有字幕」）；没有或已有歌词时为空串。
  String message = '';

  /// 歌词区空态文案：加载失败 → 失败原因；插件给了空歌词原因（如「字幕需要
  /// 登录后查看」「该视频没有字幕」）→ 该原因；否则回退通用文案。
  /// 播放页的几处空态统一走这里，不各自拼字符串。
  static String emptyHintFor({String? error, String message = ''}) {
    final err = error?.trim() ?? '';
    if (err.isNotEmpty) return err;
    final msg = message.trim();
    if (msg.isNotEmpty) return msg;
    return '暂无歌词，享受旋律吧';
  }

  String get emptyHint => emptyHintFor(error: error, message: message);

  /// 未同步歌词：没有时间轴，滚不了、也不能逐句高亮，只能整段静态展示。
  String plain = '';

  List<String> get plainLines => plain.isEmpty
      ? const []
      : plain
          .split('\n')
          .map((e) => e.trim())
          // LRC 里的 [ar:] [ti:] [by:] 之类元信息行，纯文本展示时没有意义。
          .where((e) => e.isNotEmpty && !_metaLine.hasMatch(e))
          .toList(growable: false);

  static final _metaLine = RegExp(r'^\[[a-zA-Z]+:.*\]$');

  StreamSubscription<Duration>? _posSub;
  Duration _lastPos = Duration.zero;

  // 读音歌词按需加载：首屏先不带 rv 快速拿原文+译文；用户开启读音开关时
  // 后台补拉，或在设置关闭时进入完整歌词页触发一次探测。是否显示只由插件
  // 返回的 romaji 是否非空决定，不限制歌词语种。命中缓存后同一首歌不再重复请求。
  // 记录 (sourceId, songId) 身份，切换 sourceId 时旧探测状态失效。
  String? _romajiLoadedFor;
  String? _romajiLoadingFor;
  bool _readingProbeRequested = false;

  // 悬浮歌词高刷外推：just_audio 的 positionStream 在普通歌曲上约 5Hz
  // 才 emit 一次，只靠它驱动悬浮窗会一顿一顿。播放中用 16ms 墙钟定时器
  // 在最近一次真实进度上外推，把进度以 ~30Hz 推给悬浮窗，由 Android 侧
  // Choreographer 在相邻两次推送之间继续插值。
  Timer? _floatTick;
  DateTime _tickAnchorWall = DateTime.now();
  Duration _tickAnchorPos = Duration.zero;

  // ------------------------------------------------------------ 歌词偏移
  static const String _kOffsetsKey = 'app_lyric_offsets';
  final Map<String, int> _offsetBySong = <String, int>{};

  /// 当前歌曲的歌词偏移（毫秒）：正值 = 歌词延后出现，负值 = 提前。
  int offsetMs = 0;

  String _keyFor(Song song) {
    final env = BusinessCore.instance.command('lyrics', 'lyricOffsetKey', {
      'filePath': song.filePath ?? '',
      'id': song.id,
    });
    final result = env['result'];
    if (env['ok'] == true && result is Map) {
      return result['key'].toString();
    }
    throw StateError('lyrics.lyricOffsetKey 失败：${env['error']}');
  }

  void _loadOffsets() {
    try {
      final raw = ProfileStore.instance.getString(_kOffsetsKey);
      if (raw == null || raw.isEmpty) return;
      final env = BusinessCore.instance
          .command('lyrics', 'lyricOffsetsDecode', {'raw': raw});
      final result = env['result'];
      if (env['ok'] != true || result is! Map) return;
      final offsets = result['offsets'];
      if (offsets is! Map) return;
      offsets.forEach((k, v) {
        if (k is String && v is num) {
          _offsetBySong[k] = v.round();
        }
      });
    } catch (_) {}
  }

  /// 调整当前歌曲的歌词偏移：立即重算当前行、刷新悬浮歌词并持久化。
  Future<void> setLyricOffsetMs(int ms) async {
    final next = normalizeLyricOffsetMs(ms);
    if (next == offsetMs) return;
    offsetMs = next;
    final song = current;
    if (song != null) {
      final key = _keyFor(song);
      if (next == 0) {
        _offsetBySong.remove(key);
      } else {
        _offsetBySong[key] = next;
      }
      try {
        final env = BusinessCore.instance
            .command('lyrics', 'lyricOffsetsEncode', {'offsets': _offsetBySong});
        final result = env['result'];
        if (env['ok'] == true && result is Map) {
          await ProfileStore.instance
              .setString(_kOffsetsKey, result['raw'].toString());
        }
      } catch (_) {}
    }
    index = LrcParser.indexAt(lines, shiftedLyricPosition(_lastPos, offsetMs));
    notifyListeners();
    _pushFloat(_lastPos);
  }

  // ------------------------------------------------------------ 自定义歌词文件
  static const String _kFilesKey = 'app_lyric_files';
  final Map<String, String> _lyricFileByPath = <String, String>{};

  String _audioPathOf(Song song) {
    final path = song.filePath;
    if (path == null || path.trim().isEmpty) return '';
    return path.trim();
  }

  /// 这首歌当前关联的外部歌词路径；没有返回空串。
  String lyricFileFor(Song song) {
    final audio = _audioPathOf(song);
    if (audio.isEmpty) return '';
    return lyricPathForBinding(_lyricFileByPath, audio);
  }

  void _loadLyricFiles() {
    try {
      final raw = ProfileStore.instance.getString(_kFilesKey);
      final parsed = decodeLyricBindings(raw);
      _lyricFileByPath
        ..clear()
        ..addAll(parsed);
    } catch (_) {}
  }

  /// 歌词歌曲身份：`(sourceId, songId)`，跨音源同 ID 不会互相复用歌词。
  String _songIdentityOf(Song song) =>
      '${song.sourceId.trim()}\u0000${song.id}';

  bool _isCurrentIdentity(Song song) =>
      songId == song.id && songSourceId == song.sourceId.trim();

  bool _isCurrentSong(Song song) {
    final cur = current;
    return cur != null &&
        cur.id == song.id &&
        cur.sourceId.trim() == song.sourceId.trim() &&
        cur.filePath == song.filePath;
  }

  Future<void> _saveLyricFiles() async {
    try {
      await ProfileStore.instance
          .setString(_kFilesKey, encodeLyricBindings(_lyricFileByPath));
    } catch (_) {}
  }

  /// 给一首本地歌曲关联外部歌词文件（`.lrc` / `.txt`）。
  ///
  /// 先完整校验文件（存在、类型、体积、非空、可解码），失败时不改任何绑定并
  /// 返回具体问题；成功后立刻落盘，若正是当前歌曲则马上重新加载歌词。
  Future<LyricFileIssue> setLyricFileFor(Song song, String lyricPath) async {
    final audio = _audioPathOf(song);
    if (audio.isEmpty) return LyricFileIssue.emptyAudio;
    final check = await readLyricFile(lyricPath);
    if (check.issue != LyricFileIssue.none) return check.issue;
    final path = lyricPath.trim();
    final next = withLyricBinding(_lyricFileByPath, audio, path);
    _lyricFileByPath
      ..clear()
      ..addAll(next);
    await _saveLyricFiles();
    LocalLyrics.clear();
    if (_isCurrentSong(song)) await _load(song);
    notifyListeners();
    return LyricFileIssue.none;
  }

  /// 清除关联并恢复默认歌词来源；本来没有关联返回 false。
  Future<bool> clearLyricFileFor(Song song) async {
    final audio = _audioPathOf(song);
    if (audio.isEmpty) return false;
    if (lyricPathForBinding(_lyricFileByPath, audio).isEmpty) return false;
    final next = withoutLyricBinding(_lyricFileByPath, audio);
    _lyricFileByPath
      ..clear()
      ..addAll(next);
    await _saveLyricFiles();
    LocalLyrics.clear();
    if (_isCurrentSong(song)) await _load(song);
    notifyListeners();
    return true;
  }

  LyricController(this.api, this.player,
      {MusicSource Function(String sourceId)? sourceFor})
      : _sourceResolver = sourceFor {
    _loadOffsets();
    _loadLyricFiles();
    AppSettings.instance.addListener(_onSettingsChanged);
    player.addListener(_onPlayerChanged);
    _posSub = player.positionStream.listen(_onPosition);
    if (AppSettings.instance.floatLyric) {
      // 延迟创建悬浮窗：避开与主窗口/音频引擎启动的竞态，等应用稳定后再开。
      Timer(const Duration(seconds: 2), () {
        if (AppSettings.instance.floatLyric) FloatLyricService.instance.open();
      });
    }
    _onPlayerChanged();
  }

  Song? get current => player.current;

  /// 歌词请求按歌曲来源路由：sourceId 为空回退当前音源；解析不到也回退 [api]。
  String _sourceIdOf(MusicSource source) {
    try {
      return source.id;
    } catch (_) {
      return '';
    }
  }

  MusicSource _sourceFor(Song song) {
    final sourceId = song.sourceId.trim();
    if (sourceId.isEmpty) {
      _log('歌词路由 sourceId 为空，回退当前音源 songId=${song.id} '
          'sourceId=${song.sourceId} routed=${_sourceIdOf(api)}');
      return api;
    }
    final resolved = _sourceResolver?.call(sourceId) ?? api;
    if (_sourceIdOf(resolved) != sourceId) {
      _log('歌词路由未找到来源插件，回退当前音源 songId=${song.id} '
          'sourceId=$sourceId active=${_sourceIdOf(api)} '
          'routed=${_sourceIdOf(resolved)}');
    }
    return resolved;
  }

  /// 当前行的演唱进度 0~1（有逐词时间时按词推进；无逐词时间返回 1 整句高亮）。
  double lineProgress(Duration pos) =>
      LrcParser.lineProgress(lines, index, shiftedLyricPosition(pos, offsetMs));

  bool get _currentLineHasWordTiming =>
      index >= 0 && index < lines.length && lines[index].hasWordTiming;

  void _onSettingsChanged() {
    // 译文/读音互斥开关在设置页或歌词页胶囊触发；开启读音时立即补拉当前在线歌曲。
    if (AppSettings.instance.showRomaji) {
      unawaited(_loadRomajiForCurrent());
    }
  }

  /// 读音请求只按 [Song.sourceId] 路由到歌曲所属插件，未找到时直接跳过，
  /// 不回退当前 active 音源，避免把歌曲 ID 发给不相关插件。
  MusicSource? _sourceForReading(Song song) {
    final sourceId = song.sourceId.trim();
    if (sourceId.isEmpty) {
      _log('读音歌词路由缺少 sourceId，跳过请求 songId=${song.id} '
          'sourceId=${song.sourceId}');
      return null;
    }
    final resolved = _sourceResolver?.call(sourceId) ??
        (_sourceIdOf(api) == sourceId ? api : null);
    if (resolved == null || _sourceIdOf(resolved) != sourceId) {
      _log('读音歌词路由未找到来源插件，跳过请求 songId=${song.id} '
          'sourceId=$sourceId resolved=${resolved == null ? '-' : _sourceIdOf(resolved)}');
      return null;
    }
    return resolved;
  }

  /// 打开完整歌词页时调用：在线歌曲后台探测一次读音歌词，不阻塞首屏原文展示。
  /// 是否显示「音」只由探测返回并解析出的非空读音行决定，与歌词语种无关。
  void prefetchRomaji() {
    final song = current;
    if (song == null || song.filePath != null) return;
    if (loading) {
      _readingProbeRequested = true;
      return;
    }
    unawaited(_loadRomajiForCurrent());
  }

  Future<void> _loadRomajiForCurrent() async {
    final song = current;
    if (song == null || song.filePath != null) return;
    final key = _songIdentityOf(song);
    if (!_isCurrentIdentity(song) || loading) return;
    if (_romajiLoadedFor == key || _romajiLoadingFor == key) return;
    final routed = _sourceForReading(song);
    if (routed == null) return;
    _romajiLoadingFor = key;
    try {
      final m = await routed.lyric(song.id, withRomaji: true);
      if (!_isCurrentIdentity(song)) {
        _log('丢弃过期读音歌词响应 songId=${song.id} '
            'sourceId=${song.sourceId} routed=${_sourceIdOf(routed)}');
        return;
      }
      final romajiSource = m.romaji.trim().isNotEmpty ? m.romaji : m.yromalrc;
      final parsed = LrcParser.parseLyrics(
        lrc: m.lrc,
        translated: m.translated,
        romaji: romajiSource,
        yrc: m.yrc,
        ytlrc: m.ytlrc,
        yromalrc: m.yromalrc,
      );
      final hasRomaji = parsed.any((l) => l.romaji.trim().isNotEmpty);
      _log('读音歌词请求 songId=${song.id} sourceId=${song.sourceId} '
          'routed=${_sourceIdOf(routed)} hasRomaji=$hasRomaji');
      _romajiLoadedFor = key;
      if (!hasRomaji || parsed.isEmpty) return;
      lines = parsed;
      index =
          LrcParser.indexAt(lines, shiftedLyricPosition(_lastPos, offsetMs));
      notifyListeners();
      _pushFloat(_lastPos);
    } catch (e) {
      _log('读音歌词请求失败 songId=${song.id} sourceId=${song.sourceId} '
          'routed=${_sourceIdOf(routed)} error=${redactCookieText('$e')}');
      // 读音行是副行增强，失败不报错、不打断主歌词展示。
    } finally {
      if (_romajiLoadingFor == key) _romajiLoadingFor = null;
    }
  }

  void _onPlayerChanged() {
    _syncFloatTicker();
    final song = player.current;
    if (song == null) {
      if (songId != -1 || songSourceId.isNotEmpty) {
        songId = -1;
        songSourceId = '';
        lines = [];
        plain = '';
        index = -1;
        offsetMs = 0;
        error = null;
        message = '';
        loading = false;
        retrying = false;
        _readingProbeRequested = false;
        _romajiLoadedFor = null;
        _romajiLoadingFor = null;
        notifyListeners();
        _pushFloat();
      }
      return;
    }
    if (!_isCurrentIdentity(song)) {
      _load(song);
    } else {
      _pushFloat();
    }
  }

  /// 重新加载当前歌曲歌词，供空态/失败态的「重试歌词」按钮调用。
  /// 已有加载请求进行中时直接忽略，避免重复请求。
  Future<void> retryLyric() async {
    if (loading || retrying) return;
    final song = current;
    if (song == null) return;
    await _load(song, isRetry: true);
  }

  Future<void> _load(Song song, {bool isRetry = false}) async {
    songSourceId = song.sourceId.trim();
    songId = song.id;
    loading = true;
    retrying = isRetry;
    error = null;
    message = '';
    lines = [];
    plain = '';
    index = -1;
    _romajiLoadedFor = null;
    _romajiLoadingFor = null;
    _readingProbeRequested = false;
    _lastPos = Duration.zero;
    _tickAnchorPos = Duration.zero;
    _tickAnchorWall = DateTime.now();
    offsetMs = normalizeLyricOffsetMs(_offsetBySong[_keyFor(song)]);
    notifyListeners();

    String lrc = '';
    String tlyric = '';
    String romaji = '';
    String yrc = '';
    String ytlrc = '';
    String yromalrc = '';
    String lyricMessage = '';
    MusicSource? routedSource;
    Object? requestError;
    try {
      if (song.filePath != null) {
        // 本地歌曲：外部指定歌词优先，其次同名 .lrc，最后内嵌歌词。
        lrc = await LocalLyrics.load(
          song.filePath!,
          customPath: lyricFileFor(song),
        );
        tlyric = await LocalLyrics.loadTranslation(song.filePath!);
        romaji = await LocalLyrics.loadRomaji(song.filePath!);
      } else {
        // 首屏不带 rv：网易云带 rv=-1 会额外生成 romalrc，接口明显变慢。
        routedSource = _sourceFor(song);
        final m = await routedSource.lyric(song.id, withRomaji: false);
        lrc = m.lrc;
        tlyric = m.translated;
        romaji = '';
        yrc = m.yrc;
        ytlrc = m.ytlrc;
        yromalrc = m.yromalrc;
        lyricMessage = m.message.trim();
      }
    } catch (e) {
      error = '歌词加载失败';
      requestError = e;
    }
    if (!_isCurrentIdentity(song)) {
      if (song.filePath == null) {
        _log('丢弃过期歌词响应 songId=${song.id} sourceId=${song.sourceId} '
            'currentSongId=$songId currentSourceId=$songSourceId '
            'routed=${routedSource == null ? _sourceIdOf(api) : _sourceIdOf(routedSource)}');
      }
      return; // 已经切到别的歌或别的音源同 ID 歌曲
    }
    message = lyricMessage;
    lines = LrcParser.parseLyrics(
      lrc: lrc,
      translated: tlyric,
      romaji: romaji,
      yrc: yrc,
      ytlrc: ytlrc,
      yromalrc: yromalrc,
    );
    if (song.filePath == null) {
      final routedId =
          routedSource == null ? _sourceIdOf(api) : _sourceIdOf(routedSource);
      if (requestError != null) {
        _log('歌词请求失败 songId=${song.id} sourceId=${song.sourceId} '
            'routed=$routedId error=${redactCookieText('$requestError')}');
      } else {
        final hasLyric =
            lines.isNotEmpty || lrc.trim().isNotEmpty || yrc.trim().isNotEmpty;
        _log('歌词请求 songId=${song.id} sourceId=${song.sourceId} '
            'routed=$routedId hasLyric=$hasLyric '
            'message=${redactCookieText(lyricMessage)}');
      }
    }
    // 有时间轴就逐行滚；没有时间轴（纯文本内嵌歌词）就整段静态展示，
    // 不编造时间戳——假时间轴会让逐句高亮乱跳，比不显示更糟。
    if (lines.isEmpty) plain = lrc.trim();
    loading = false;
    retrying = false;
    notifyListeners();
    _pushFloat();
    if (song.filePath == null) {
      final probeRequested = _readingProbeRequested;
      _readingProbeRequested = false;
      if (lines.isNotEmpty &&
          (AppSettings.instance.showRomaji || probeRequested)) {
        unawaited(_loadRomajiForCurrent());
      }
    }
  }

  DateTime _lastPush = DateTime.fromMillisecondsSinceEpoch(0);

  void _onPosition(Duration pos) {
    _lastPos = pos;
    _tickAnchorPos = pos;
    _tickAnchorWall = DateTime.now();
    _syncFloatTicker();
    final idx = LrcParser.indexAt(lines, shiftedLyricPosition(pos, offsetMs));
    if (idx != index) {
      index = idx;
      // 当前行变化只供内部悬浮歌词推送使用；播放页/歌词页的高亮与进度
      // 已由 positionStream 自己计算，这里不再 notify，避免每换一句歌词
      // 就整页重建（包括全屏模糊背景）造成播放页周期性掉帧。
      _pushFloat(pos);
      _lastPush = DateTime.now();
      return;
    }
    // 逐字/逐词进度：仅当前行有逐词时间时高频推送（约每 16ms，对齐播放页）
    // 驱动悬浮窗卡拉OK填充；无逐词时间的行只需在切行时推送一次整句高亮。
    final now = DateTime.now();
    if (_currentLineHasWordTiming &&
        now.difference(_lastPush).inMilliseconds >= 16) {
      _lastPush = now;
      _pushFloat(pos);
    }
  }

  /// 是否应该运行墙钟外推定时器。只在「正在播放 + 悬浮歌词开启」时需要。
  void _syncFloatTicker() {
    final want = player.playing && AppSettings.instance.floatLyric;
    if (want) {
      _floatTick ??= Timer.periodic(
          const Duration(milliseconds: 16), (_) => _onFloatTick());
    } else {
      _floatTick?.cancel();
      _floatTick = null;
    }
  }

  void _onFloatTick() {
    if (!player.playing || !AppSettings.instance.floatLyric) {
      _floatTick?.cancel();
      _floatTick = null;
      return;
    }
    var elapsed = DateTime.now().difference(_tickAnchorWall);
    // 极端情况下真实进度回调长时间没来（缓冲/卡顿）：外推封顶 450ms，
    // 避免进度条越跑越远；真实回调一恢复就会重新锚定。
    if (elapsed > const Duration(milliseconds: 450)) {
      elapsed = const Duration(milliseconds: 450);
    }
    final est = _tickAnchorPos + elapsed;
    final idx = LrcParser.indexAt(lines, shiftedLyricPosition(est, offsetMs));
    var lineChanged = false;
    if (idx != index && idx >= 0 && idx < lines.length) {
      index = idx;
      lineChanged = true;
      // 同上：UI 自行按播放位置计算当前行，不必为换行通知整页重建。
    }
    // 无逐词时间的行整句高亮不随时间变化，只在新行切换时推送一次，
    // 不再按 60Hz 推送假的逐字进度。
    if (lineChanged || _currentLineHasWordTiming) _pushFloat(est);
  }

  /// 把当前歌词行推送到悬浮窗：有逐词时间时带逐字进度，无逐词时间时整句高亮。
  void _pushFloat([Duration? pos]) {
    if (!AppSettings.instance.floatLyric) return;
    final song = current;
    String main;
    String sub;
    double progress = 0;
    var wordTiming = true;
    if (song == null) {
      main = '音乐';
      sub = '未在播放';
    } else if (index >= 0 && index < lines.length) {
      final line = lines[index];
      main = line.text;
      sub = line.translation.isNotEmpty
          ? line.translation
          : (line.romaji.isNotEmpty ? line.romaji : song.artistText);
      wordTiming = line.hasWordTiming;
      if (!wordTiming) {
        // 无逐词时间：整句亮色，不进入局部渐变；progress=1 同时兼容只认
        // 0..1 进度的旧原生实现。
        progress = 1;
      } else if (pos != null) {
        progress = LrcParser.lineProgress(
            lines, index, shiftedLyricPosition(pos, offsetMs));
      }
    } else {
      main = song.name;
      sub = song.artistText;
    }
    FloatLyricService.instance.updateLyric(
      main,
      sub,
      progress: progress,
      wordTiming: wordTiming,
    );
  }

  /// 开关桌面悬浮歌词。
  Future<bool> setFloating(bool v) async {
    if (v) {
      final ok = await FloatLyricService.instance.open();
      await AppSettings.instance.setFloatLyric(ok);
      if (ok) _pushFloat();
      _syncFloatTicker();
      notifyListeners();
      return ok;
    }
    await FloatLyricService.instance.close();
    await AppSettings.instance.setFloatLyric(false);
    _syncFloatTicker();
    notifyListeners();
    return true;
  }

  @override
  void dispose() {
    _floatTick?.cancel();
    _floatTick = null;
    _posSub?.cancel();
    AppSettings.instance.removeListener(_onSettingsChanged);
    player.removeListener(_onPlayerChanged);
    super.dispose();
  }
}
