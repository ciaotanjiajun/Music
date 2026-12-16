import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../models/models.dart';
import '../framework/source/music_source.dart';
import '../library/local_lyrics.dart';
import '../library/lyric_offset.dart';
import '../services/app_settings.dart';
import '../services/float_lyric_service.dart';
import '../services/profile_store.dart';
import '../utils/lrc_parser.dart';
import 'player_controller.dart';

/// 歌词状态：按当前歌曲加载歌词（含译文），跟踪当前行，
/// 并驱动桌面悬浮歌词窗（后台也持续更新）。
class LyricController extends ChangeNotifier {
  final MusicSource api;
  final PlayerController player;

  List<LyricLine> lines = [];
  int songId = -1;
  int index = -1;
  bool loading = false;
  String? error;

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

  // ------------------------------------------------------------ 歌词偏移
  static const String _kOffsetsKey = 'ncm_lyric_offsets';
  final Map<String, int> _offsetBySong = <String, int>{};

  /// 当前歌曲的歌词偏移（毫秒）：正值 = 歌词延后出现，负值 = 提前。
  int offsetMs = 0;

  String _keyFor(Song song) {
    final path = song.filePath;
    if (path != null && path.isNotEmpty) return 'file:$path';
    return 'id:${song.id}';
  }

  void _loadOffsets() {
    try {
      final raw = ProfileStore.instance.getString(_kOffsetsKey);
      if (raw == null || raw.isEmpty) return;
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return;
      decoded.forEach((k, v) {
        if (k is String && v is num) {
          _offsetBySong[k] = normalizeLyricOffsetMs(v.round());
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
        await ProfileStore.instance
            .setString(_kOffsetsKey, jsonEncode(_offsetBySong));
      } catch (_) {}
    }
    index = LrcParser.indexAt(lines, shiftedLyricPosition(_lastPos, offsetMs));
    notifyListeners();
    _pushFloat(_lastPos);
  }

  LyricController(this.api, this.player) {
    _loadOffsets();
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

  /// 当前行的演唱进度 0~1（逐行进度填充用，已叠加当前歌曲的歌词偏移）。
  double lineProgress(Duration pos) => LrcParser.lineProgress(
      lines, index, shiftedLyricPosition(pos, offsetMs));

  void _onPlayerChanged() {
    final song = player.current;
    if (song == null) {
      if (songId != -1) {
        songId = -1;
        lines = [];
        plain = '';
        index = -1;
        offsetMs = 0;
        notifyListeners();
        _pushFloat();
      }
      return;
    }
    if (song.id != songId) {
      _load(song);
    } else {
      _pushFloat();
    }
  }

  Future<void> _load(Song song) async {
    songId = song.id;
    loading = true;
    error = null;
    lines = [];
    plain = '';
    index = -1;
    _lastPos = Duration.zero;
    offsetMs = normalizeLyricOffsetMs(_offsetBySong[_keyFor(song)]);
    notifyListeners();

    String lrc = '';
    String tlyric = '';
    try {
      if (song.filePath != null) {
        // 本地歌曲：同名 .lrc 优先，其次内嵌歌词（ID3 USLT / Vorbis LYRICS / ©lyr）。
        lrc = await LocalLyrics.load(song.filePath!);
      } else {
        final m = await api.lyric(song.id);
        lrc = m.lrc;
        tlyric = m.translated;
      }
    } catch (e) {
      error = '歌词加载失败';
    }
    if (songId != song.id) return; // 已经切到别的歌
    lines = LrcParser.parseWithTranslation(lrc, tlyric);
    // 有时间轴就逐行滚；没有时间轴（纯文本内嵌歌词）就整段静态展示，
    // 不编造时间戳——假时间轴会让逐句高亮乱跳，比不显示更糟。
    if (lines.isEmpty) plain = lrc.trim();
    loading = false;
    notifyListeners();
    _pushFloat();
  }

  DateTime _lastPush = DateTime.fromMillisecondsSinceEpoch(0);

  void _onPosition(Duration pos) {
    _lastPos = pos;
    final idx =
        LrcParser.indexAt(lines, shiftedLyricPosition(pos, offsetMs));
    if (idx != index) {
      index = idx;
      notifyListeners();
      _pushFloat(pos);
      _lastPush = DateTime.now();
      return;
    }
    // 逐字进度：高频推送（约每 16ms，对齐播放页）驱动悬浮窗卡拉OK平滑填充。
    final now = DateTime.now();
    if (now.difference(_lastPush).inMilliseconds >= 16) {
      _lastPush = now;
      _pushFloat(pos);
    }
  }

  /// 把当前歌词行推送到悬浮窗（含逐字进度）。
  void _pushFloat([Duration? pos]) {
    if (!AppSettings.instance.floatLyric) return;
    final song = current;
    String main;
    String sub;
    double progress = 0;
    if (song == null) {
      main = '音乐';
      sub = '未在播放';
    } else if (index >= 0 && index < lines.length) {
      main = lines[index].text;
      sub = lines[index].translation.isNotEmpty
          ? lines[index].translation
          : song.artistText;
      if (pos != null) {
        progress = LrcParser.lineProgress(
            lines, index, shiftedLyricPosition(pos, offsetMs));
      }
    } else {
      main = song.name;
      sub = song.artistText;
    }
    FloatLyricService.instance.updateLyric(main, sub, progress);
  }

  /// 开关桌面悬浮歌词。
  Future<bool> setFloating(bool v) async {
    if (v) {
      final ok = await FloatLyricService.instance.open();
      await AppSettings.instance.setFloatLyric(ok);
      if (ok) _pushFloat();
      notifyListeners();
      return ok;
    }
    await FloatLyricService.instance.close();
    await AppSettings.instance.setFloatLyric(false);
    notifyListeners();
    return true;
  }

  @override
  void dispose() {
    _posSub?.cancel();
    player.removeListener(_onPlayerChanged);
    super.dispose();
  }
}
