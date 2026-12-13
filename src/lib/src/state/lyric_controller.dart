import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../models/models.dart';
import '../netease/ncm_api.dart';
import '../services/float_lyric_service.dart';
import '../utils/lrc_parser.dart';
import 'player_controller.dart';

/// 歌词状态：按当前歌曲加载歌词（含译文），跟踪当前行，
/// 并驱动桌面悬浮歌词窗（后台也持续更新）。
class LyricController extends ChangeNotifier {
  final NcmApi api;
  final PlayerController player;

  List<LyricLine> lines = [];
  int songId = -1;
  int index = -1;
  bool loading = false;
  String? error;

  StreamSubscription<Duration>? _posSub;

  LyricController(this.api, this.player) {
    player.addListener(_onPlayerChanged);
    _posSub = player.positionStream.listen(_onPosition);
    if (api.floatLyric) {
      // 延迟创建悬浮窗：避开与主窗口/音频引擎启动的竞态，等应用稳定后再开。
      Timer(const Duration(seconds: 2), () {
        if (api.floatLyric) FloatLyricService.instance.open();
      });
    }
    _onPlayerChanged();
  }

  Song? get current => player.current;

  /// 当前行的演唱进度 0~1（逐行进度填充用）。
  double lineProgress(Duration pos) =>
      LrcParser.lineProgress(lines, index, pos);

  void _onPlayerChanged() {
    final song = player.current;
    if (song == null) {
      if (songId != -1) {
        songId = -1;
        lines = [];
        index = -1;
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
    index = -1;
    notifyListeners();

    String lrc = '';
    String tlyric = '';
    try {
      if (song.filePath != null) {
        // 本地歌曲：读取同名 .lrc 文件。
        final lrcPath =
            song.filePath!.replaceAll(RegExp(r'\.[^.]+$'), '.lrc');
        final f = File(lrcPath);
        if (f.existsSync()) lrc = f.readAsStringSync();
      } else {
        final m = await api.lyric(song.id);
        lrc = m['lrc'] ?? '';
        tlyric = m['tlyric'] ?? '';
      }
    } catch (e) {
      error = '歌词加载失败';
    }
    if (songId != song.id) return; // 已经切到别的歌
    lines = LrcParser.parseWithTranslation(lrc, tlyric);
    loading = false;
    notifyListeners();
    _pushFloat();
  }

  DateTime _lastPush = DateTime.fromMillisecondsSinceEpoch(0);

  void _onPosition(Duration pos) {
    final idx = LrcParser.indexAt(lines, pos);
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
    if (!api.floatLyric) return;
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
      if (pos != null) progress = LrcParser.lineProgress(lines, index, pos);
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
      await api.setFloatLyric(ok);
      if (ok) _pushFloat();
      notifyListeners();
      return ok;
    }
    await FloatLyricService.instance.close();
    await api.setFloatLyric(false);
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
