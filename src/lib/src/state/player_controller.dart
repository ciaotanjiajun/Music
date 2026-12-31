import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:just_audio/just_audio.dart';
import 'package:audio_session/audio_session.dart';
import '../services/audio_effects.dart';
import '../services/profile_store.dart';

import '../models/models.dart';
import '../framework/source/music_source.dart';
import '../services/app_settings.dart';
import '../services/cross_source_service.dart';
import '../services/cross_source_sources.dart';
import '../services/network_router.dart';
import '../services/replay_gain.dart';
import '../framework/source/source_exception.dart';
import '../library/ab_repeat.dart';
import '../library/encrypted_audio.dart';
import '../services/audio_cache_service.dart';
import '../library/play_stats.dart';
import '../library/play_stats_service.dart';
import '../library/queue_append.dart';
import '../library/queue_clear.dart';
import '../library/queue_order.dart';
import '../library/queue_trim.dart';
import '../library/shuffle_history.dart';
import '../library/play_mode.dart';
import '../library/playback_speed.dart';
import '../library/playback_volume.dart';
import '../library/next_preview.dart';
import '../library/completed_gate.dart';
import '../library/equalizer.dart';
import '../library/fade_envelope.dart';
import '../library/first_sound.dart';
import '../library/resume_service.dart';
import '../ui/source_image.dart';
import '../utils/quality_labels.dart';
import '../framework/platform/platform_shell.dart';

// 播放模式搬到纯文件里了（S1.13 起自检脚本要 import 它）。这里 re-export，
// 老的 `import '...player_controller.dart'` 调用点不必改。
export '../library/play_mode.dart';

/// release 里 `debugPrint` 无处可看：设了环境变量 `MUSIC_PLAYER_LOG=<文件>`
/// 就把同一行日志追加到文件（诊断用，不设就不碰磁盘）。
final String? _playerLogPath = () {
  try {
    final p = Platform.environment['MUSIC_PLAYER_LOG'];
    final t = p?.trim();
    return (t == null || t.isEmpty) ? null : t;
  } catch (_) {
    return null;
  }
}();

void _log(String m) {
  debugPrint('[player] $m');
  final path = _playerLogPath;
  if (path == null) return;
  try {
    File(path).writeAsStringSync(
      '${DateTime.now().toIso8601String()}  $m\n',
      mode: FileMode.append,
      flush: true,
    );
  } catch (_) {}
}

/// 播放队列与播放控制。
class _ResolvedOnlineStream {
  const _ResolvedOnlineStream(this.br, this.stream);
  final int br;
  final SourceStream stream;
}

/// 跨音源换源播放时保留的原队列与播放位置，用于返回原歌曲。
class CrossSourceReturnInfo {
  const CrossSourceReturnInfo({
    required this.queue,
    required this.index,
    required this.position,
    required this.originalSong,
  });

  final List<Song> queue;
  final int index;
  final Duration position;
  final Song originalSong;
}

/// 播放失败自动换源成功后的一次性用户提示。
class AutoSourceNotice {
  const AutoSourceNotice({
    required this.sourceId,
    required this.sourceName,
    required this.song,
  });

  final String sourceId;
  final String sourceName;
  final Song song;

  String get message => '已自动换到 $sourceName：${song.name} - ${song.artistText}';
}

/// 自动换源尝试的上下文：保存原队列快照、原错误与本次候选列表，
/// 用于候选失败时依次尝试下一个候选，或在全部失败后完整回滚。
class _AutoSourceSession {
  const _AutoSourceSession({
    required this.original,
    required this.reason,
    required this.originalSource,
    required this.sourceError,
    required this.candidates,
  });

  final CrossSourceReturnInfo original;
  final String reason;
  final MusicSource originalSource;
  final Object? sourceError;
  final List<CrossSourceCandidate> candidates;
}

class PlayerController extends ChangeNotifier {
  final MusicSource api;

  /// 多插件并存时按歌曲的 [Song.sourceId] 找到真正产出它的源；缺省一直用
  /// 全局在线源门面（单插件 / 测试场景）。
  final MusicSource Function(String sourceId)? _sourceResolver;

  /// 跨音源候选来源筛选与搜索服务（默认走插件宿主，测试可注入）。
  final List<MusicSource> Function(Song song) _crossSourceSourceProvider;
  final CrossSourceSearchService _crossSourceService;

  /// 淡入淡出计时用的秒表工厂；默认真实时间，测试可注入受控时钟。
  final Stopwatch Function() _stopwatchFactory;

  /// 响度均衡解析（默认 ReplayGainService）；测试可注入确定性增益。
  final Future<double> Function(String path)? _replayGainResolver;

  /// 响度增益平滑过渡时长；测试可设为 Duration.zero。
  final Duration _replayGainApplyDuration;

  AudioPlayer _player = AudioPlayer();
  AudioPlayer _preload = AudioPlayer(); // 预载下一首，供无缝接续（gapless）
  final _rand = Random();

  // 稳定的进度/时长流：跨「无缝换手」不更换订阅对象，歌词与进度条
  // 只订阅一次也能在换手后继续工作。
  final _posCtrl = StreamController<Duration>.broadcast();
  final _durCtrl = StreamController<Duration?>.broadcast();
  final _seekCtrl = StreamController<Duration>.broadcast();
  StreamSubscription<Duration>? _posFwd;
  StreamSubscription<Duration?>? _durFwd;
  StreamSubscription<bool>? _playingSub;
  StreamSubscription<ProcessingState>? _procSub;
  StreamSubscription<Duration>? _fadeSub;
  bool? _debugPlaying;
  ProcessingState? _debugProcessingState;

  PlayerController(
    this.api, {
    MusicSource Function(String sourceId)? sourceFor,
    List<MusicSource> Function(Song song)? crossSourceSources,
    CrossSourceSearchService? crossSourceService,
    Stopwatch Function()? stopwatchFactory,
    Future<double> Function(String path)? replayGainResolver,
    Duration replayGainApplyDuration = const Duration(milliseconds: 240),
  })  : _sourceResolver = sourceFor,
        _crossSourceSourceProvider =
            crossSourceSources ?? crossSourceSourcesForSong,
        _crossSourceService =
            crossSourceService ?? const CrossSourceSearchService(),
        _stopwatchFactory = stopwatchFactory ?? (() => Stopwatch()),
        _replayGainResolver = replayGainResolver,
        _replayGainApplyDuration = replayGainApplyDuration {
    _registerReplayGainSettingListener(this);
    _replayGainSettingSeen = AppSettings.instance.replayGainEnabled;
    PlatformShell.instance.mediaInit(); // 注册 Windows SMTC 媒体会话（识别为媒体软件）
    _wireActive();
    _restorePlayMode();
    _restorePlaybackSpeed();
    _restoreVolume();
    _restoreEqualizer();
  }

  // ------------------------------------------------------------ 响度均衡

  static final List<WeakReference<PlayerController>> _replayGainControllers =
      [];
  static bool _replayGainSettingListenerInstalled = false;

  static void _registerReplayGainSettingListener(PlayerController p) {
    _replayGainControllers.removeWhere((r) => r.target == null);
    _replayGainControllers.add(WeakReference(p));
    if (_replayGainSettingListenerInstalled) return;
    _replayGainSettingListenerInstalled = true;
    AppSettings.instance.addListener(() {
      for (final ref in List<WeakReference<PlayerController>>.of(
          _replayGainControllers)) {
        final c = ref.target;
        if (c == null) {
          _replayGainControllers.remove(ref);
        } else {
          c.onReplayGainSettingChanged();
        }
      }
    });
  }

  bool _replayGainSettingSeen = false;
  double _replayGainLinear = 1.0;
  double _preloadReplayGainLinear = 1.0;
  Timer? _replayGainTimer;
  int _replayGainGen = 0;
  String? _currentReplayGainPath;
  String? _preloadLocalPath;

  /// 当前活动曲目的线性响度增益（1.0 表示原音量）。
  double get replayGainLinear => _replayGainLinear;

  void onReplayGainSettingChanged() {
    final enabled = AppSettings.instance.replayGainEnabled;
    if (enabled == _replayGainSettingSeen) return;
    _replayGainSettingSeen = enabled;
    _replayGainTimer?.cancel();
    _replayGainTimer = null;
    if (!enabled) {
      _replayGainGen++;
      _replayGainLinear = 1.0;
      _preloadReplayGainLinear = 1.0;
      unawaited(_applyVolumeLevels());
      return;
    }
    final path = _currentReplayGainPath;
    if (path != null && path.isNotEmpty) {
      _startReplayGainResolution(path, _playEpoch);
    }
  }

  void _resetReplayGainForNewSong() {
    _replayGainGen++;
    _replayGainTimer?.cancel();
    _replayGainTimer = null;
    _replayGainLinear = 1.0;
    _currentReplayGainPath = null;
  }

  void _prepareReplayGainForLocalPath(String path, int epoch) {
    _currentReplayGainPath = path;
    _startReplayGainResolution(path, epoch);
  }

  void _startReplayGainResolution(String path, int epoch) {
    final gen = ++_replayGainGen;
    _replayGainTimer?.cancel();
    _replayGainTimer = null;
    _replayGainLinear = 1.0;
    if (!AppSettings.instance.replayGainEnabled) {
      _pushActiveLevel();
      return;
    }
    unawaited(() async {
      var linear = 1.0;
      try {
        final resolver =
            _replayGainResolver ?? ReplayGainService.instance.gainLinearForFile;
        final v = await resolver(path);
        if (v.isFinite && v > 0) linear = v;
      } catch (_) {
        linear = 1.0;
      }
      if (gen != _replayGainGen || epoch != _playEpoch) return;
      if (!AppSettings.instance.replayGainEnabled) return;
      await _rampReplayGainTo(linear, gen);
    }());
  }

  Future<void> _rampReplayGainTo(double target, int gen) async {
    final dur = _replayGainApplyDuration;
    if (dur <= Duration.zero) {
      if (gen != _replayGainGen) return;
      _replayGainLinear = target;
      _pushActiveLevel();
      return;
    }
    final from = _replayGainLinear;
    final sw = _stopwatchFactory()..start();
    _replayGainTimer?.cancel();
    _replayGainTimer = Timer.periodic(const Duration(milliseconds: 16), (t) {
      if (gen != _replayGainGen ||
          !identical(t, _replayGainTimer) ||
          !AppSettings.instance.replayGainEnabled) {
        t.cancel();
        return;
      }
      final p = (sw.elapsedMilliseconds / dur.inMilliseconds).clamp(0.0, 1.0);
      _replayGainLinear = from + (target - from) * p;
      _pushActiveLevel();
      if (p >= 1.0) {
        t.cancel();
        _replayGainTimer = null;
        _replayGainLinear = target;
        _pushActiveLevel();
      }
    });
  }

  MusicSource _apiFor(Song song) {
    String idOf(MusicSource source) {
      try {
        return source.id;
      } catch (_) {
        return '';
      }
    }

    final id = song.sourceId.trim();
    if (id.isEmpty) {
      return api;
    }
    final resolved = _sourceResolver?.call(id) ?? api;
    if (idOf(resolved) != id) {
      _log('取流路由未找到来源插件，回退当前音源 songId=${song.id} '
          'sourceId=$id active=${idOf(api)} routed=${idOf(resolved)}');
    }
    return resolved;
  }

  // ------------------------------------------------------------ 均衡器
  static const String _kEqualizer = 'app_equalizer';
  bool _eqEnabled = false;
  List<int> _eqGains = List<int>.filled(kEqBandCount, 0);
  String? _eqError;
  StreamSubscription<int?>? _eqSessionSub;
  int? _eqSessionId;
  int _eqApplyGen = 0;

  /// 均衡器开关。
  bool get eqEnabled => _eqEnabled;

  /// 最近一次原生均衡器失败的简短提示；成功后清空。
  String? get eqError => _eqError;

  /// 10 段增益（-12…+12 dB，只读副本）。
  List<int> get eqGains => List<int>.unmodifiable(_eqGains);

  /// 当前命中的预设 id（未命中为 `custom`）。
  String get eqPresetId => matchEqPresetId(_eqGains);

  /// 设置卡片 / 面板用摘要文案。
  String get eqSummaryText => eqSummary(_eqEnabled, _eqGains);

  void _restoreEqualizer() {
    try {
      final st = decodeEqState(ProfileStore.instance.getString(_kEqualizer));
      _eqEnabled = st.enabled;
      _eqGains = normalizeEqGains(st.gains);
    } catch (_) {
      _eqEnabled = false;
      _eqGains = List<int>.filled(kEqBandCount, 0);
    }
    unawaited(_applyEqualizer());
  }

  Future<void> setEqEnabled(bool enabled) async {
    if (_eqEnabled == enabled) return;
    _eqEnabled = enabled;
    if (enabled) _eqError = null;
    notifyListeners();
    await _applyEqualizer();
    await _persistEqualizer();
  }

  /// 修改单段增益（0–9 下标，越界忽略）。
  Future<void> setEqGain(int index, int gain) async {
    if (index < 0 || index >= kEqBandCount) return;
    final next = clampEqGain(gain);
    if (_eqGains[index] == next) return;
    final updated = List<int>.from(_eqGains);
    updated[index] = next;
    _eqGains = updated;
    notifyListeners();
    await _applyEqualizer();
    await _persistEqualizer();
  }

  /// 套用预设（未知 id 回落「默认」）。
  Future<void> setEqPreset(String id) async {
    final p = eqPresetById(id);
    final next = normalizeEqGains(p.gains);
    var changed = false;
    for (var i = 0; i < kEqBandCount; i++) {
      if (_eqGains[i] != next[i]) {
        changed = true;
        break;
      }
    }
    if (!changed) return;
    _eqGains = next;
    notifyListeners();
    await _applyEqualizer();
    await _persistEqualizer();
  }

  /// 恢复默认：关闭均衡器并把 10 段清零。
  Future<void> resetEqualizer() async {
    final wasDefault = !_eqEnabled && isFlatEq(_eqGains) && _eqError == null;
    if (wasDefault) return;
    _eqEnabled = false;
    _eqError = null;
    _eqGains = List<int>.filled(kEqBandCount, 0);
    notifyListeners();
    await _applyEqualizer();
    await _persistEqualizer();
  }

  Future<void> _persistEqualizer() async {
    try {
      await ProfileStore.instance
          .setString(_kEqualizer, encodeEqState(_eqEnabled, _eqGains));
    } catch (_) {}
  }

  int? _validEqSession(int? id) => id != null && id > 0 ? id : null;

  /// 当前活动播放器的音频 session；拿不到就返回 null，调用方挂起等待。
  int? _resolveEqSession() {
    final live = _validEqSession(_player.androidAudioSessionId);
    if (live != null) {
      if (_eqSessionId != live) {
        _eqSessionId = live;
        _log('eq(android): active sessionId=$live');
      }
      return live;
    }
    return _validEqSession(_eqSessionId);
  }

  /// 把均衡器绑定到当前活动播放器的 androidAudioSessionId。
  ///
  /// 构造初期 ExoPlayer 尚未创建时 sessionId 为 null，`_applyEqualizer` 挂起；
  /// 一旦播放器装载音频发出真实 sessionId，这里自动用当前保存的开关与增益
  /// 重新应用。无缝接续/交叠换手后 `_wireActive` 会重绑到新的活动播放器。
  void _bindEqualizerSession() {
    if (!AudioEffects.usesSystemEqualizer) return;
    _eqSessionSub?.cancel();
    _eqSessionSub = null;
    final p = _player;
    final live = _validEqSession(p.androidAudioSessionId);
    if (live == null) {
      _eqSessionId = null;
    } else if (live != _eqSessionId) {
      _eqSessionId = live;
      _log('eq(android): active sessionId=$live');
      unawaited(_applyEqualizer());
    }
    _eqSessionSub = p.androidAudioSessionIdStream.listen(
      (id) {
        if (!identical(_player, p)) return;
        final valid = _validEqSession(id);
        if (valid == null) {
          if (_eqSessionId != null) {
            _eqSessionId = null;
            _log('eq(android): sessionId cleared, pending next playback');
          }
          return;
        }
        if (valid == _eqSessionId) return;
        _eqSessionId = valid;
        _log('eq(android): sessionId changed -> $valid');
        unawaited(_applyEqualizer());
      },
      onError: (Object e) {
        _log('eq(android): session stream error $e');
      },
    );
  }

  /// 单一应用入口：桌面换算成 mpv `af` 滤镜串并回读确认；Android 按当前
  /// 活动播放器的音频 session 调原生 Equalizer。
  Future<void> _applyEqualizer() async {
    final gen = ++_eqApplyGen;
    final enabled = _eqEnabled;
    final gains = List<int>.from(_eqGains);
    final preset = matchEqPresetId(gains);
    if (AudioEffects.usesSystemEqualizer) {
      final sid = _resolveEqSession();
      if (sid == null) {
        _log(
            'eq(android): pending enabled=$enabled preset=$preset sessionId=(none)');
        return;
      }
      final res = await AudioEffects.applyAndroidEqualizer(
        sessionId: sid,
        enabled: enabled,
        gains: gains,
      );
      if (gen != _eqApplyGen) return;
      if (res.ok) {
        final hadError = _eqError != null;
        _eqError = null;
        _log(
          'eq(android): enabled=$enabled preset=$preset sessionId=${res.sessionId ?? sid} '
          'nativeBands=${res.nativeBandCount ?? 0} '
          'rangeMb=${res.minMb ?? 0}..${res.maxMb ?? 0} '
          'levelsMb=${res.bandLevels.join(",")} ok=true',
        );
        if (hadError) notifyListeners();
        return;
      }
      final msg = (res.error?.trim().isNotEmpty ?? false)
          ? res.error!.trim()
          : '当前设备不支持系统均衡器';
      _log(
        'eq(android): sessionId=$sid nativeBands=${res.nativeBandCount ?? 0} '
        'ok=false error=$msg detail=${res.detail ?? ""}',
      );
      if (enabled) {
        // 原生失败不能假装成功：开关回落关闭，保留增益并给界面简短提示。
        _eqEnabled = false;
        _eqError = msg;
        notifyListeners();
        unawaited(_persistEqualizer());
      }
      return;
    }
    final filter = mpvEqualizerFilter(enabled, gains);
    final back = await AudioEffects.applyEqFilter(filter);
    if (gen != _eqApplyGen) return;
    _log(
      'eq: enabled=$enabled preset=$preset filter='
      '${filter.isEmpty ? '(empty)' : filter} back=${back ?? '(null)'}',
    );
  }

  // ------------------------------------------------------------ 音量与静音
  static const String _kVolume = 'app_volume';
  static const String _kMuted = 'app_muted';
  double _volume = kVolumeDefault;
  bool _muted = false;
  // 逻辑淡入淡出电平（0..1）：真正写给播放器的音量 = 逻辑电平 × 用户主音量。
  // 预载器平时恒为 0，只有交叠期渐入时才非 0。
  double _activeLevel = 1.0;
  double _preloadLevel = 0.0;

  /// 用户主音量（0.0–1.0，按 5% 步进；不含静音态）。
  double get volume => _volume;

  /// 是否静音。
  bool get muted => _muted;

  /// 实际写给播放器的输出比例（静音时为 0）。
  double get effectiveVolume => _muted ? 0.0 : _volume;

  double _scaled(double level, {double? gain}) {
    final rg = gain ??
        (AppSettings.instance.replayGainEnabled ? _replayGainLinear : 1.0);
    final safeGain = rg.isFinite && rg > 0 ? rg : 1.0;
    return (level.clamp(0.0, 1.0) * effectiveVolume * safeGain)
        .clamp(0.0, 1.0)
        .toDouble();
  }

  double _scaledPreload(double level) => _scaled(
        level,
        gain: AppSettings.instance.replayGainEnabled
            ? _preloadReplayGainLinear
            : 1.0,
      );

  void _restoreVolume() {
    try {
      _volume = normalizeVolume(ProfileStore.instance.getDouble(_kVolume));
    } catch (_) {
      _volume = kVolumeDefault;
    }
    try {
      _muted = ProfileStore.instance.getBool(_kMuted) ?? false;
    } catch (_) {
      _muted = false;
    }
    unawaited(_applyVolumeLevels());
  }

  /// 修改主音量：按 5% 归一化，并自动取消静音；立即作用于活动/预载播放器并持久化。
  Future<void> setVolume(double v) async {
    // 用户调整音量：立即取消睡眠淡出并恢复正常逻辑电平，再按新音量应用。
    cancelSleepFade();
    final next = normalizeVolume(v);
    if (next == _volume && !_muted) return;
    _volume = next;
    _muted = false;
    notifyListeners();
    await _applyVolumeLevels();
    await _persistVolume();
  }

  /// 设置/取消静音；不改主音量数值。
  Future<void> setMuted(bool muted) async {
    cancelSleepFade();
    if (_muted == muted) return;
    _muted = muted;
    notifyListeners();
    await _applyVolumeLevels();
    await _persistVolume();
  }

  /// 切换静音。
  Future<void> toggleMuted() => setMuted(!_muted);

  Future<void> _persistVolume() async {
    try {
      final prefs = ProfileStore.instance;
      await prefs.setDouble(_kVolume, _volume);
      await prefs.setBool(_kMuted, _muted);
    } catch (_) {}
  }

  /// 把当前逻辑电平 × 主音量同步到活动与预载播放器（调音量/静音时调用）。
  Future<void> _applyVolumeLevels() async {
    try {
      await _player.setVolume(_scaled(_activeLevel));
    } catch (e) {
      _log('volume: apply active failed $e');
    }
    try {
      await _preload.setVolume(_scaledPreload(_preloadLevel));
    } catch (e) {
      _log('volume: apply preload failed $e');
    }
  }

  /// 写入活动播放器的逻辑电平（记录电平并按主音量缩放）。
  Future<void> _writeActiveLevel(double level) async {
    _activeLevel = level.clamp(0.0, 1.0);
    try {
      await _player.setVolume(_scaled(_activeLevel));
    } catch (e) {
      _log('volume: active failed $e');
    }
  }

  /// 淡入淡出定时器里的轻量写入（不 await）。
  void _pushActiveLevel() {
    final vol = _scaled(_activeLevel);
    unawaited(_player.setVolume(vol).catchError((Object e) {
      _log('volume: ramp failed $e');
    }));
  }

  /// 预载器音量写操作串行链：16ms 心跳会不断排入 setVolume，
  /// 停播换载前必须等这些写入落完，否则会在 just_audio 释放平台后撞上 disposed。
  Future<void> _preloadVolChain = Future<void>.value();

  /// 写入预载播放器的逻辑电平（预载静音 0.0 / 交叠渐入 newVol）。
  void _pushPreloadLevel([AudioPlayer? target]) {
    final player = target ?? _preload;
    final vol = _scaledPreload(_preloadLevel);
    _preloadVolChain = _preloadVolChain.then((_) async {
      try {
        await player.setVolume(vol);
      } catch (e) {
        _log('volume: preload failed $e');
      }
    });
  }

  // ------------------------------------------------------------ 播放倍速
  static const String _kPlaybackSpeed = 'app_playback_speed';
  double _playbackSpeed = kPlaybackSpeedDefault;

  /// 当前播放倍速（0.5x～2.0x，默认 1.0x）。
  double get playbackSpeed => _playbackSpeed;

  /// 启动时恢复上次播放倍速，并同步给活动播放器与预载播放器。
  void _restorePlaybackSpeed() {
    try {
      final raw = ProfileStore.instance.getDouble(_kPlaybackSpeed);
      _playbackSpeed = normalizePlaybackSpeed(raw);
    } catch (_) {
      _playbackSpeed = kPlaybackSpeedDefault;
    }
    unawaited(_applyPlaybackSpeed());
  }

  /// 修改播放倍速：先落内存与界面，再同步到活动 / 预载两个播放器，最后持久化。
  Future<void> setPlaybackSpeed(double speed) async {
    final next = normalizePlaybackSpeed(speed);
    if (next == _playbackSpeed) return;
    _playbackSpeed = next;
    notifyListeners();
    await _applyPlaybackSpeed();
    try {
      await ProfileStore.instance.setDouble(_kPlaybackSpeed, _playbackSpeed);
    } catch (_) {}
  }

  /// 把当前倍速套到活动播放器与预载播放器上（setUrl / 无缝接续后会再补一次，
  /// 避免后端重新装载媒体时把倍速重置回 1.0）。
  Future<void> _applyPlaybackSpeed() async {
    try {
      await _player.setSpeed(_playbackSpeed);
    } catch (e) {
      _log('speed: apply active failed $e');
    }
    try {
      await _preload.setSpeed(_playbackSpeed);
    } catch (e) {
      _log('speed: apply preload failed $e');
    }
  }

  // ------------------------------------------------------------ A-B 循环
  Duration _lastPosition = Duration.zero;
  int? _abA;
  int? _abB;
  int _lastAbLoopTick = -1000000;
  final Stopwatch _abClock = Stopwatch()..start();

  /// 最近一次播放位置（约 16ms 更新一次，供 A/B 设点使用）。
  Duration get position => _lastPosition;

  /// 测试专用：模拟底层播放器上报一个位置，驱动播放页与歌词页更新。
  @visibleForTesting
  void debugEmitPosition(Duration position) {
    _lastPosition = position;
    _posCtrl.add(position);
  }

  /// 测试专用：模拟播放/缓冲状态变化并通知监听者。
  @visibleForTesting
  void debugSetPlaybackState({
    bool? playing,
    ProcessingState? processingState,
    bool notify = true,
  }) {
    if (playing != null) _debugPlaying = playing;
    if (processingState != null) _debugProcessingState = processingState;
    if (notify) notifyListeners();
  }

  /// 测试专用：模拟一次 seek 发出的事件（与真实 seek 共用同一条信号流）。
  @visibleForTesting
  void debugEmitSeek(Duration position) {
    _seekCtrl.add(position);
  }

  /// A 点毫秒（未设置返回 null）。
  int? get abStartMs => _abA;

  /// B 点毫秒（未设置返回 null）。
  int? get abEndMs => _abB;

  /// 只设了 A 点、还没成环。
  bool get abRepeatArmed => _abA != null;

  /// A、B 都设好，正在循环。
  bool get abRepeatActive => _abA != null && _abB != null;

  int _trackDurationMs() {
    final d = _player.duration ?? current?.duration ?? Duration.zero;
    return d.inMilliseconds;
  }

  void _resetAbRepeat() {
    _abA = null;
    _abB = null;
    _lastAbLoopTick = -1000000;
    _lastPosition = Duration.zero;
  }

  /// 在当前播放位置设 A 点（会清掉旧 B 点并取消进行中的交叠过渡）。
  bool setAbStart([Duration? at]) {
    final durMs = _trackDurationMs();
    final a = abStartAt((at ?? _lastPosition).inMilliseconds, durMs);
    if (a == null) return false;
    // 进入片段循环前取消交叠淡入淡出，避免曲末换到下一首打乱循环。
    _crossfadeTimer?.cancel();
    _crossfadeTimer = null;
    _crossfading = false;
    _fadeTimer?.cancel();
    _activeLevel = 1.0;
    _pushActiveLevel();
    _preloadLevel = 0.0;
    unawaited(_killOrphanPreload());
    _abA = a;
    _abB = null;
    _lastAbLoopTick = -1000000;
    _log('ab: set A ${a}ms dur=${durMs}ms');
    notifyListeners();
    return true;
  }

  /// 在当前播放位置设 B 点；与 A 点至少间隔 1 秒。
  bool setAbEnd([Duration? at]) {
    final a = _abA;
    if (a == null) return false;
    final b =
        abEndAt(a, (at ?? _lastPosition).inMilliseconds, _trackDurationMs());
    if (b == null) return false;
    _abB = b;
    _lastAbLoopTick = -1000000;
    _log('ab: set B ${b}ms a=${a}ms');
    notifyListeners();
    return true;
  }

  /// 清除 A/B 点并解除循环。
  void clearAbRepeat() {
    if (_abA == null && _abB == null) return;
    _abA = null;
    _abB = null;
    _lastAbLoopTick = -1000000;
    _log('ab: cleared');
    notifyListeners();
  }

  void _seekAbLoopStart() {
    final a = _abA;
    if (a == null) return;
    _log('ab: loop back to ${a}ms');
    unawaited(_player.seek(Duration(milliseconds: a)).catchError((Object e) {
      _log('ab: seek failed $e');
    }));
  }

  /// 启动时恢复上次的播放顺序（顺序/单曲循环/随机），免得每次打开都重调。
  Future<void> _restorePlayMode() async {
    try {
      final prefs = ProfileStore.instance;
      final i = prefs.getInt('app_play_mode');
      if (i != null && i >= 0 && i < PlayMode.values.length) {
        playMode = PlayMode.values[i];
        notifyListeners();
      }
    } catch (_) {}
  }

  /// 切换播放顺序时立即持久化。
  Future<void> _persistPlayMode() async {
    try {
      final prefs = ProfileStore.instance;
      await prefs.setInt('app_play_mode', playMode.index);
    } catch (_) {}
  }

  /// 把内部监听与稳定流转发绑定到当前「活动」播放器（无缝换手后需重绑）。
  void _wireActive() {
    _posFwd?.cancel();
    _durFwd?.cancel();
    _playingSub?.cancel();
    _procSub?.cancel();
    _fadeSub?.cancel();
    _posFwd = _player.positionStream.listen((p) => _posCtrl.add(p));
    _durFwd = _player.durationStream.listen((d) => _durCtrl.add(d));
    _playingSub = _player.playingStream.listen((playing) {
      PlatformShell.instance.mediaStatus(playing); // 上报播放/暂停给媒体会话
      // 「命令发出」到「真的出声」的偏差：只兑现一次，日志里能看到数字。
      final latency = _firstSound.onPlaying(playing, DateTime.now());
      if (latency != null) {
        _log('first-sound in ${latency.inMilliseconds}ms id=${current?.id}');
      }
      // 「允许与其他应用同时播放」：播放器起播时已经按系统默认抢了焦点，
      // 这里立刻交还，别的 App 收到 AUDIOFOCUS_GAIN 会自动恢复出声。
      if (playing) unawaited(_releaseAudioFocusWhenMixing());
      notifyListeners();
    });
    _procSub = _player.processingStateStream.listen((state) {
      if (state == ProcessingState.completed) _onCompleted();
    });
    _fadeSub = _player.positionStream.listen(_handleFade);
    _bindEqualizerSession();
  }

  // ------------------------------------------------------------ 音频焦点（同时播放）

  /// 系统是否允许「与其他应用同时播放」：只在 Android 上有意义
  /// （Windows / macOS 走共享混音，本来就是混播）。
  static bool get _canMixAudio => !kIsWeb && Platform.isAndroid;

  /// 起播后把音频焦点交还系统。
  ///
  /// just_audio 起播时会按 `audio_session` 的默认策略申请 AUDIOFOCUS_GAIN，
  /// 别的 App 收到焦点丢失就暂停了。这里在「真的出声」之后主动
  /// `setActive(false)`：放弃焦点只是解除协调关系，**不会停掉本机音频**，
  /// 对方收到 AUDIOFOCUS_GAIN 后自行恢复，两边就同时出声了。
  Future<void> _releaseAudioFocusWhenMixing() async {
    if (!_canMixAudio) return;
    if (!AppSettings.instance.simultaneousPlayback) return;
    try {
      final session = await AudioSession.instance;
      await session.setActive(false);
    } catch (e) {
      _log('mix audio: release focus failed: $e');
    }
  }

  /// 设置页切换「允许与其他应用同时播放」后立即生效。
  ///
  /// 开启：马上交还已占用的焦点，正在播的别的 App 立刻恢复；
  /// 关闭：正在出声时重新抢占焦点，回到系统默认的互斥行为。
  Future<void> applySimultaneousPlayback() async {
    if (!_canMixAudio) return;
    try {
      final session = await AudioSession.instance;
      if (AppSettings.instance.simultaneousPlayback) {
        await session.setActive(false);
      } else if (_player.playing || _crossfading) {
        await session.setActive(true);
      }
    } catch (e) {
      _log('mix audio: apply failed: $e');
    }
  }

  // 智能过渡（曲末交叠）与淡入淡出（新歌淡入 / 曲末渐弱）
  Timer? _fadeTimer;
  int _fadeInSongId = -1;
  int _fadeOutSongId = -1;
  int _lastSmtcPosMs = -999999;
  // 「听了多久」记账的锚点（S1.7 第三批）：上一次 fade 回调的曲目与位置。
  // 位置自然前进才累加；切歌/拖进度条/暂停恢复都靠「路径变了」或
  // 「delta 超守卫」自动作废，不需要额外的播放状态判断。
  String? _listenPath;
  int _listenAnchorMs = 0;
  // 交叠淡入淡出（crossfade）：旧曲末段渐弱 + 新曲渐入，二者短暂重叠衔接。
  bool _crossfading = false;
  Timer? _crossfadeTimer;

  // 睡眠定时 / 智能关闭 / 空闲关闭的统一淡出暂停状态。
  Timer? _sleepFadeTimer;
  Timer? _sleepFadeEndTimer;
  bool _sleepFading = false;
  bool _sleepPauseInProgress = false;
  int _sleepFadeGen = 0;
  Completer<bool>? _sleepFadeDone;

  /// 是否正处于睡眠淡出（UI / 外部可查询，状态文案不新增设置）。
  bool get sleepFadeActive => _sleepFading;

  /// 把当前曲目元数据上报给 SMTC 媒体会话。
  void _smtcAnnounce(Song song) {
    final cover = _normalizeCover(song.coverUrl);
    PlatformShell.instance.mediaUpdate(
      song.name,
      song.artists.join(' / '),
      song.album,
      song.durationMs,
      cover,
    );
    _pushCoverThumb(cover); // 异步取封面字节→缩略图（绕防盗链）
  }

  /// 取封面字节喂给 SMTC 缩略图。
  ///
  /// 两条来源：网络封面（在线源可能要求自定义请求头，`CreateFromUri` 直连会被拒）
  /// 与**本地文件**（曲库落地在 `library\covers\` 的内嵌封面，直接读盘）。
  Future<void> _pushCoverThumb(String cover) async {
    if (cover.isEmpty) return;
    try {
      Uint8List bytes;
      if (isLocalImagePath(cover)) {
        bytes = await File(cover).readAsBytes();
      } else {
        final resp = await NetworkRouter.instance.get(
          Uri.parse(cover),
          purpose: NetworkRouter.instance.purposeForUrl(cover),
          headers: sourceImgHeaders,
          timeout: const Duration(seconds: 8),
        );
        if (resp.statusCode != 200 || resp.bodyBytes.isEmpty) return;
        bytes = resp.bodyBytes;
      }
      // 切歌后旧封面的异步抓取可能才返回：只上报当前曲目对应的封面，避免
      // 桌面媒体卡的缩略图被上一首覆盖。
      final currentCover = _normalizeCover(current?.coverUrl ?? '');
      if (bytes.isNotEmpty &&
          currentCover == cover &&
          _normalizeCover(cover) == cover) {
        PlatformShell.instance.mediaThumb(bytes);
      }
    } catch (_) {}
  }

  /// 归一化封面 URL 为绝对 https 地址（在线源常返回 `//host/path` 协议相对地址）。
  String _normalizeCover(String url) {
    var u = url.trim();
    if (u.isEmpty) return '';
    if (u.startsWith('//')) return 'https:$u';
    if (u.startsWith('http://')) return 'https://${u.substring(7)}';
    return u;
  }

  void _handleFade(Duration pos) {
    final song = current;
    if (song == null) return;
    _lastPosition = pos;
    // 睡眠淡出 / 完成停声期间：只记录进度，禁止 A-B 回跳、曲末交叠、
    // 预载接棒、自动切歌与任何淡入淡出改写电平。
    if (_sleepFading || _sleepPauseInProgress) return;
    // A-B 循环：播到 B 点回跳 A 点（带防抖，避免 seek 生效前重复触发）。
    if (abLoopDue(
      aMs: _abA,
      bMs: _abB,
      posMs: pos.inMilliseconds,
      nowMs: _abClock.elapsedMilliseconds,
      lastLoopMs: _lastAbLoopTick,
    )) {
      _lastAbLoopTick = _abClock.elapsedMilliseconds;
      _seekAbLoopStart();
    }
    final total = _player.duration ?? song.duration;
    // 上报进度给媒体会话（约 1 秒一次）。
    if ((pos.inMilliseconds - _lastSmtcPosMs).abs() >= 1000) {
      _lastSmtcPosMs = pos.inMilliseconds;
      PlatformShell.instance
          .mediaPosition(pos.inMilliseconds, total.inMilliseconds);
    }
    // 断点续播（S1.10）：本地曲目记住听到哪儿。服务内部节流，
    // 这里每秒调一次是安全的；在线曲目 filePath 为空，不记。
    //
    // 队列（续23）：只有**整个队列都是本地文件**时才存——混着在线曲目的队列
    // 下次启动没法原样还原（要靠插件和登录态），存了只会错位。
    final localPath = song.filePath;
    if (localPath != null && localPath.isNotEmpty) {
      var allLocal = queue.isNotEmpty;
      final paths = <String>[];
      if (allLocal) {
        for (final s in queue) {
          final f = s.filePath;
          if (f == null || f.isEmpty) {
            allLocal = false;
            break;
          }
          paths.add(f);
        }
      }
      ResumeService.instance.noteLocal(
        path: localPath,
        posMs: pos.inMilliseconds,
        durMs: total.inMilliseconds,
        title: song.name,
        artist: song.artistText,
        queuePaths: allLocal ? paths : const <String>[],
        queueIndex: allLocal ? index : 0,
      );
      // 听了多久（S1.7 第三批）：只累加「同一首、位置自然前进 ≤2.5 秒」的差值。
      // 首次进歌、切歌、拖进度条、从暂停恢复跳了位置，都会落在这条判据之外。
      final anchor = _listenAnchorMs;
      final sameSong = _listenPath == localPath;
      if (sameSong) {
        final delta = pos.inMilliseconds - anchor;
        if (delta > 0 && delta <= kListenDeltaGuardMs * _playbackSpeed) {
          // 倍速播放时曲目时间轴走得快，换算成真实听歌时长再记账。
          final realDelta = (delta / _playbackSpeed).round();
          if (realDelta > 0) {
            PlayStatsService.instance.noteListened(localPath, realDelta);
          }
        }
      }
      _listenPath = localPath;
      _listenAnchorMs = pos.inMilliseconds;
    }
    // 临近结尾预载下一首，供无缝接续（与是否开启智能过渡无关）。
    // A-B 会话期间（已设 A，哪怕 B 还没设）不预载也不交叠，避免提前换歌。
    if (total > Duration.zero && _abA == null) {
      final remainMs = total.inMilliseconds - pos.inMilliseconds;
      if (remainMs > 0 && remainMs <= 7500) _ensurePreloaded();
      // 智能过渡：末段开启交叠淡入淡出（旧曲渐弱 + 新曲渐入）。
      if (AppSettings.instance.smartFade &&
          !_crossfading &&
          remainMs > 0 &&
          remainMs <= 5500) {
        _beginCrossfade(remainMs);
      }
      // 淡入淡出（与智能过渡互斥）：按设置的 1–12 秒时长曲末渐弱，下一首起播再渐强。
      final fadeSec = AppSettings.instance.fadeDurationSeconds.clamp(1, 12);
      final fadeWindowMs = fadeSec * 1000;
      if (!AppSettings.instance.smartFade &&
          AppSettings.instance.fadeInOut &&
          !_crossfading &&
          remainMs > 0) {
        if (remainMs > fadeWindowMs + 300) {
          _fadeOutSongId = -1;
        } else if (_fadeOutSongId != song.id) {
          _fadeOutSongId = song.id;
          _ramp(_activeLevel, 0.0, remainMs.clamp(400, fadeWindowMs));
        }
      }
    }
    final fadeOn = AppSettings.instance.fadeInOut;
    if (!AppSettings.instance.smartFade && !fadeOn) {
      if (_activeLevel != 1.0) _writeActiveLevel(1.0);
      return;
    }
    // 新歌淡入：非交叠期才做，交叠期由 _beginCrossfade 同步渐入新曲。
    if (!_crossfading && _fadeInSongId != song.id) {
      _fadeInSongId = song.id;
      if (fadeOn) {
        final fadeMs =
            AppSettings.instance.fadeDurationSeconds.clamp(1, 12) * 1000;
        _ramp(_activeLevel, 1.0, fadeMs);
      } else if (_activeLevel != 1.0) {
        _writeActiveLevel(1.0);
      }
    }
  }

  /// 交叠淡入淡出：旧曲末段渐弱，同时下一首渐入，二者短暂重叠衔接。
  ///
  /// 关键时序：**在交叠开始的这一刻就完成换手**（界面/歌词/媒体会话立即指向
  /// 下一首，新曲从 0 起播），旧曲只作为渐弱尾音留在 `_preload` 上。以前是
  /// 旧曲继续当「当前曲」直到交叠结束才换手，还会把已经渐入 5 秒的新曲
  /// `seek(0)` 重播一遍——听感上就是「临近尾声切一次、进度条没了又切一次」。
  void _beginCrossfade(int remainMs) {
    if (_sleepFading || _sleepPauseInProgress) return;
    if (_crossfading || _handoffBusy) return;
    // 曲末会被「播完这首停」拦截：不交叠，否则交叠提前换手会绕过拦截、
    // 变成“说好听完这首停，却又开始放下一首”。
    if (willInterceptTrackEnd?.call() == true) return;
    if (!_preloadReady || _preloadBusy) return;
    final target = _preloadForIndex;
    if (target < 0 || target == index || target >= queue.length) return;
    if (_preloadForId != queue[target].id) return; // 队列已变：作废本次交叠
    final outgoing = _player;
    final incoming = _preload;
    // 交叠覆盖整段尾部（越长越接近 DJ 无缝接歌），上限 8s。
    final fadeMs = remainMs.clamp(800, 8000).toDouble();
    final epoch = ++_playEpoch; // 作废在飞的 _playCurrent
    _loadingMedia = false;
    _fadeTimer?.cancel();
    _fadeTimer = null;
    _crossfadeTimer?.cancel();
    _crossfadeTimer = null;
    _fadeOutSongId = -1;
    _loadGen++; // 作废任何在途预载装载
    _preloadReady = false;
    _preloadForIndex = -2;
    _preloadForId = -2;
    _preloadBusy = false;
    // 立即换手：incoming = 新活动播放器；outgoing = 尾音（暂放 _preload 槽）。
    final oldActiveGain = _replayGainLinear;
    _player = incoming;
    _preload = outgoing;
    _preloadReplayGainLinear = oldActiveGain;
    _replayGainLinear = 1.0;
    _replayGainTimer?.cancel();
    _replayGainTimer = null;
    _replayGainGen++;
    final nextLocalPath = _preloadLocalPath;
    _preloadLocalPath = null;
    _crossfading = true;
    _activeLevel = 0.0; // 新曲从 0 音量起播
    _preloadLevel = 1.0; // 旧曲保持满音量开始渐弱
    index = target;
    _resetAbRepeat(); // 交叠换到下一首：上一首的 A-B 片段作废
    error = null;
    _forcedNextKey = null;
    _history.record(target); // 交叠开始即真的换了一首，历史要记
    final song = current;
    if (song != null) {
      _fadeInSongId = song.id;
      // 接棒也是「真的出声了一次」：交叠自动切歌也要计入播放统计。
      final path = song.filePath;
      if (path != null) PlayStatsService.instance.markPlayed(path);
    }
    _currentReplayGainPath = nextLocalPath;
    if (nextLocalPath != null && nextLocalPath.isNotEmpty) {
      _startReplayGainResolution(nextLocalPath, epoch);
    }
    _skipCount = 0;
    _retriedOnce = false;
    // 先把监听切到新活动播放器，UI/歌词/媒体状态从交叠起点就与新曲一致。
    _wireActive();
    _posCtrl.add(Duration.zero);
    _durCtrl.add(incoming.duration ?? song?.duration);
    // 旧曲保持当前音量，新曲先静音；随后 _runCrossfade 归零漂移并起播。
    _pushPreloadLevel(outgoing);
    _pushActiveLevel();
    if (song != null) _smtcAnnounce(song);
    _log('crossfade: begin id=${song?.id} name=${song?.name} '
        'fade=${fadeMs.round()}ms');
    notifyListeners();
    unawaited(_runCrossfade(song, epoch, fadeMs, outgoing, incoming));
  }

  /// 起播交叠的新曲并驱动等功率淡入淡出；结束后停掉并释放旧曲播放器。
  Future<void> _runCrossfade(Song? song, int epoch, double fadeMs,
      AudioPlayer outgoing, AudioPlayer incoming) async {
    try {
      // 预载器在 pause() 后可能仍自己往前走，起播前必须先归零。
      final prePos = incoming.position;
      if (prePos > const Duration(milliseconds: 300)) {
        _log('crossfade: preroll drift=${prePos.inMilliseconds}ms -> seek(0)');
        await incoming.seek(Duration.zero);
        if (epoch != _playEpoch || !_crossfading) return;
      }
      await incoming.setVolume(_scaled(0.0));
      if (epoch != _playEpoch || !_crossfading) return;
      if (song == null) return;
      _beginPlayback(song: song, epoch: epoch);
      // 续90：按真实经过时间驱动（16ms 心跳 + Stopwatch），不再按固定 64 步
      // 累加——定时器抖动或卡顿后会直接追到正确进度，交叠不会拖长/跑偏。
      final sw = _stopwatchFactory()..start();
      _crossfadeTimer = Timer.periodic(
        const Duration(milliseconds: 16),
        (t) {
          if (!_crossfading || !identical(t, _crossfadeTimer)) {
            t.cancel();
            return;
          }
          final elapsed = sw.elapsedMilliseconds;
          final p = fadeProgress(elapsed, fadeMs.round());
          if (elapsed >= fadeMs) {
            t.cancel();
            _crossfadeTimer = null;
            sw.stop();
            _activeLevel = 1.0;
            _pushActiveLevel();
            // 不在停播前异步写旧曲音量：just_audio 的 stop() 会释放底层平台，
            // 在途 setVolume 会撞上已释放的 Player。静音与停播在 _finishCrossfade 里串行做。
            unawaited(_finishCrossfade(epoch, outgoing));
            return;
          }
          // 等功率交叉：旧 cos、新 sin，瞬时功率之和恒为 1。
          final gains = crossfadeGains(p);
          _activeLevel = gains.incoming; // 活动播放器 = 新曲
          _preloadLevel = gains.outgoing; // 预载槽 = 旧曲尾音
          _pushActiveLevel();
          _pushPreloadLevel(outgoing);
        },
      );
    } catch (e) {
      _log('crossfade: start failed $e');
      if (epoch == _playEpoch && _crossfading) {
        _crossfading = false;
        _activeLevel = 1.0;
        _pushActiveLevel();
        _preloadLevel = 0.0;
        _pushPreloadLevel(outgoing);
        try {
          await _preloadVolChain;
          await outgoing.stop();
        } catch (_) {}
        unawaited(_ensurePreloaded());
      }
    }
  }

  /// 交叠淡出结束：停掉旧曲并释放预载槽，为再下一首预载做准备。
  Future<void> _finishCrossfade(int epoch, AudioPlayer outgoing) async {
    try {
      // 先等此前排队的音量写入落完，再收 0 并停播（stop 会释放底层播放器）。
      final zero = _preloadVolChain
          .then((_) => outgoing.setVolume(0.0))
          .catchError((Object e) {
        _log('volume: preload failed $e');
      });
      _preloadVolChain = zero;
      await zero;
      await outgoing.stop();
    } catch (_) {}
    if (epoch != _playEpoch || !_crossfading) return;
    if (!identical(_preload, outgoing)) return;
    _crossfading = false;
    _preloadLevel = 0.0;
    _preloadReplayGainLinear = 1.0;
    _preloadReady = false;
    _preloadForIndex = -2;
    _preloadForId = -2;
    _preloadBusy = false;
    _log('crossfade: end id=${current?.id}');
    unawaited(_ensurePreloaded());
  }

  /// 单轨淡入淡出（如新歌 0→1 淡入）：同样按真实经过时间驱动，
  /// 走等功率曲线；再次调用会立刻从当前实际电平续接新目标（可打断不跳变）。
  void _ramp(double from, double to, int ms) {
    _fadeTimer?.cancel();
    _fadeTimer = null;
    final f = from.clamp(0.0, 1.0).toDouble();
    final target = to.clamp(0.0, 1.0).toDouble();
    if (ms <= 0) {
      _activeLevel = target;
      _pushActiveLevel();
      return;
    }
    final sw = _stopwatchFactory()..start();
    _fadeTimer = Timer.periodic(
      const Duration(milliseconds: 16),
      (t) {
        if (!identical(t, _fadeTimer)) {
          t.cancel();
          return;
        }
        final elapsed = sw.elapsedMilliseconds;
        final p = fadeProgress(elapsed, ms);
        _activeLevel = fadeGain(
          from: f,
          to: target,
          progress: p,
          curve: FadeCurve.equalPower,
        );
        _pushActiveLevel();
        if (elapsed >= ms) {
          t.cancel();
          _fadeTimer = null;
          sw.stop();
          _activeLevel = target;
          _pushActiveLevel();
        }
      },
    );
  }

  /// 最近一次「发出 play」的时刻：`completed` 判定「是不是旧事件」要用它
  /// （本机后端 eof 时 position 归 0，位置不能当唯一证据，见 `completed_gate.dart`）。
  DateTime? _playStartedAt;

  /// 量「命令→出声」的偏差（诊断；规则在 `library\first_sound.dart`）。
  final _firstSound = FirstSoundProbe();

  /// 起播：**不 await**。
  ///
  /// `just_audio` 的 `play()` Future 在原生实现里要等「播放结束」才 resolve
  /// （`_sendPlayRequest` 里 `platform.play()` 返回才 complete），而 Windows 这套
  /// media_kit 后端是立即返回。同一份代码要在两种后端上都成立，就不能把「开播后
  /// 要干的事」挂在它后面——否则 Android/iOS 上淡入、SMTC 元数据、notify 全都会
  /// 拖到曲末才发生（红线 58）。
  ///
  /// 错误不再冒泡给 `_playCurrentInner` 的 try：这里自己收，记录并（若仍是当前
  /// 代际）把错误摆到界面上。
  void _beginPlayback({required Song song, required int epoch}) {
    _playStartedAt = DateTime.now();
    _firstSound.markIssued(_playStartedAt!);
    final sw = Stopwatch()..start();
    final future = _player.play();
    future.then((_) {
      _log(
          'play: play() future resolved in ${sw.elapsedMilliseconds}ms id=${song.id}');
    });
    unawaited(future.catchError((Object e) {
      _log('play: play() failed $e id=${song.id}');
      if (epoch == _playEpoch) {
        error = '播放失败：$e';
        notifyListeners();
      }
    }));
  }

  /// 新歌开始后确保音量恢复（防止上一首淡出把音量停在 0 → 切歌没声）。
  void _startFadeIn() {
    if (_sleepFading || _sleepPauseInProgress) return;
    final song = current;
    if (song == null) return;
    _fadeInSongId = song.id;
    _fadeOutSongId = -1;
    if (AppSettings.instance.fadeInOut) {
      final fadeMs =
          AppSettings.instance.fadeDurationSeconds.clamp(1, 12) * 1000;
      _ramp(_activeLevel, 1.0, fadeMs);
    } else if (_activeLevel != 1.0) {
      // 即便关闭淡入淡出，也绝不能把上一首的残留在 0 电平带进新歌。
      _writeActiveLevel(1.0);
    }
  }

  List<Song> queue = [];
  int index = -1;
  PlayMode playMode = PlayMode.sequence;
  String? error;

  CrossSourceReturnInfo? _crossSourceReturn;
  bool _crossSourceTransition = false;

  static const int _autoSourceMaxCandidates = 2;
  String? _autoSourceAttemptedKey;
  _AutoSourceSession? _autoSourceSession;
  AutoSourceNotice? _pendingAutoSourceNotice;
  bool _suppressAutoSkip = false;

  /// 当前是否处于跨音源候选播放中；非空时界面提供「返回原歌曲」入口。
  CrossSourceReturnInfo? get crossSourceReturn => _crossSourceReturn;
  Song? get crossSourceOriginalSong => _crossSourceReturn?.originalSong;
  bool get canReturnToOriginalSong => _crossSourceReturn != null;

  /// 取走一次性的自动换源成功提示（展示一次后清空）。
  AutoSourceNotice? takeAutoSourceNotice() {
    final notice = _pendingAutoSourceNotice;
    _pendingAutoSourceNotice = null;
    return notice;
  }

  String _autoSourceKey(Song song) =>
      '${song.sourceId.trim()}|${song.id}|${song.filePath ?? ''}';

  void _autoSourceLog(String message) => _log('[auto-source] $message');

  void _resetAutoSourceCycle() {
    _autoSourceAttemptedKey = null;
    _autoSourceSession = null;
  }

  AudioPlayer get player => _player;
  Song? get current => (queue.isEmpty || index < 0 || index >= queue.length)
      ? null
      : queue[index];
  bool get playing => _debugPlaying ?? (_player.playing || _crossfading);
  ProcessingState get processingState =>
      _debugProcessingState ?? _player.processingState;

  /// 曲目自然播完时拦截（供睡眠定时「播完整首歌后暂停」的待暂停状态使用）。
  /// 返回 true 表示已处理，不再自动切下一首。
  bool Function()? interceptTrackEnd;

  /// 曲末拦截是否将生效（只探测、不执行副作用）。
  /// 交叠淡入淡出会在曲末提前换手、绕过 _onCompleted 的拦截时机，
  /// 所以要交叠前先确认：会被拦截就不交叠，让拦截器说了算。
  bool Function()? willInterceptTrackEnd;

  /// 用户主动播放控制（播放/暂停、手动切歌、拖动进度）前触发；
  /// 睡眠定时用它清除待暂停状态，恢复正常切歌与交叠。
  void Function()? onUserTransportAction;

  void _notifyUserTransportAction() => onUserTransportAction?.call();

  Stream<Duration> get positionStream => _posCtrl.stream;
  Stream<Duration?> get durationStream => _durCtrl.stream;

  /// 每次手动 seek 前发出目标位置：播放页用它立即清掉旧外推锚点，等真实位置回调重新锚定。
  Stream<Duration> get seekStream => _seekCtrl.stream;

  // ---------------------------------------------------------------- 播放

  /// 随机模式的历史（S1.12）：让「上一首」真的是上一首，而不是再抽一次。
  final PlayHistory _history = PlayHistory();

  /// 只读快照，自检/调试用。
  int get shuffleDepth => _history.depth;

  Future<void> playQueue(List<Song> songs, int start) async {
    _notifyUserTransportAction();
    cancelSleepFade();
    _resetAutoSourceCycle();
    _pendingAutoSourceNotice = null;
    await _playQueueCore(songs, start);
  }

  Future<void> _playQueueCore(List<Song> songs, int start) async {
    if (songs.isEmpty) return;
    if (!_crossSourceTransition) _crossSourceReturn = null;
    queue = List.of(songs);
    index = start.clamp(0, songs.length - 1);
    error = null;
    _skipCount = 0;
    _forcedNextKey = null;
    _history.reset(index);
    notifyListeners();
    await _playCurrent();
  }

  /// 跨音源候选播放：用候选自己的 sourceId 走正常取流流程，同时把原队列
  /// 完整快照保留下来（不改写原队列顺序、歌单、喜欢与下载记录）。
  /// 调用前必须由用户明确选择候选，本方法不会在搜索后自动触发。
  Future<void> playCrossSourceCandidate(Song candidate) async {
    if (candidate.sourceId.trim().isEmpty) return;
    _notifyUserTransportAction();
    cancelSleepFade();
    _resetAutoSourceCycle();
    _pendingAutoSourceNotice = null;
    if (_crossSourceReturn == null && queue.isNotEmpty && current != null) {
      var pos = Duration.zero;
      try {
        pos = _player.position;
      } catch (_) {}
      _crossSourceReturn = CrossSourceReturnInfo(
        queue: List<Song>.of(queue),
        index: index,
        position: pos,
        originalSong: current!,
      );
    }
    _crossSourceTransition = true;
    try {
      await _playQueueCore([candidate], 0);
    } finally {
      _crossSourceTransition = false;
    }
  }

  /// 返回跨音源换源前的原歌曲与原队列顺序。
  Future<void> returnFromCrossSource() async {
    final ret = _crossSourceReturn;
    if (ret == null || ret.queue.isEmpty) return;
    _resetAutoSourceCycle();
    _pendingAutoSourceNotice = null;
    _crossSourceReturn = null;
    queue = List<Song>.of(ret.queue);
    index = ret.index.clamp(0, queue.length - 1);
    error = null;
    _skipCount = 0;
    _forcedNextKey = null;
    _history.reset(index);
    // 返回原歌曲只恢复原队列与原位置，不在这里立刻再触发一轮自动换源，
    // 否则原本仍无地址的歌会被马上换走，退回操作看起来无效。
    _autoSourceAttemptedKey = _autoSourceKey(ret.originalSong);
    _suppressAutoSkip = true;
    notifyListeners();
    await playAt(index, resetAutoSource: false);
    if (ret.position > Duration.zero && !ret.position.isNegative) {
      try {
        await _player.seek(ret.position);
      } catch (_) {}
    }
  }

  /// 切到第 [i] 首。[record] = false 用于「历史前进/后退」：
  /// 那一步已经由 `_history` 自己移动游标，再记一次会把 redo 分支截断。
  Future<void> playAt(int i,
      {bool record = true, bool resetAutoSource = true}) async {
    if (i < 0 || i >= queue.length) return;
    // 用户手动切歌：清除睡眠定时待暂停状态、取消睡眠淡出并恢复电平，按新歌正常起播。
    _notifyUserTransportAction();
    cancelSleepFade();
    if (resetAutoSource) {
      _resetAutoSourceCycle();
    } else {
      _autoSourceSession = null;
    }
    // 目标正是已经预载就绪的下一首：直接换播放器接棒，不再重新取流 + setUrl。
    if (!_handoffBusy && _preloadReady && !_preloadBusy && _preloadMatches(i)) {
      error = null;
      _skipCount = 0;
      _forcedNextKey = null;
      await _seamlessHandoff(i, recordHistory: record);
      return;
    }
    // 目标正在预载：界面立即切过去、旧音频先停，等这次预载完成再接棒；
    // 不在中途杀掉重新向插件取地址，避免白等一轮网络往返。
    final inFlight = _preloadBusy && _preloadMatches(i) ? _preloadFuture : null;
    index = i;
    error = null;
    _skipCount = 0;
    _forcedNextKey = null;
    if (record) _history.record(i);
    notifyListeners();
    if (inFlight != null) {
      final epoch = _playEpoch;
      try {
        if (_player.playing) await _player.pause();
      } catch (_) {}
      await inFlight;
      // 等待期间又被新的切歌/播放命令顶掉：让后发的那次赢。
      if (index != i || epoch != _playEpoch) return;
      if (!_handoffBusy &&
          _preloadReady &&
          !_preloadBusy &&
          _preloadMatches(i)) {
        await _seamlessHandoff(i, recordHistory: false);
        return;
      }
    }
    await _playCurrent();
  }

  bool _preloadMatches(int i) =>
      i >= 0 &&
      i < queue.length &&
      _preloadForIndex == i &&
      _preloadForId == queue[i].id;

  /// 从播放队列移除一首（index 自动校正；移除的是当前曲则自动切到下一首）。
  Future<void> removeFromQueue(int i) async {
    if (i < 0 || i >= queue.length) return;
    final removingCurrent = i == index;
    final nextIndex = indexAfterRemove(index, i, queue.length);
    queue.removeAt(i);
    // 队列变了：预载目标是按下标记的，必须作废，
    // 否则稍后无缝接续会把「已删除/已移位」的歌当下一首接棒（歌画面对不上）。
    await _killOrphanPreload();
    if (queue.isEmpty) {
      index = -1;
      _history.clear();
      _resetAbRepeat();
      _crossfadeTimer?.cancel();
      _crossfading = false;
      await _killOrphanPreload();
      await _player.stop();
      notifyListeners();
      return;
    }
    index = nextIndex.clamp(0, queue.length - 1);
    _history.reset(index); // 删歌会让历史里的下标全部错位：只保留当前
    if (removingCurrent) {
      notifyListeners();
      await _playCurrent();
      return;
    }
    notifyListeners();
  }

  /// 队列内重排（`to` 是**已移除后**的插入位）。
  ///
  /// 当前曲目跟着自己的歌走：只改下标、不重新起播——用户拖的是列表，
  /// 不该听到声音断一下。预载必须作废，因为「下一首」换了。
  Future<void> moveInQueue(int from, int to) async {
    if (from == to) return;
    final view = moveQueueView<Song>(queue, index, from, to);
    if (identical(view.items, queue)) return;
    queue
      ..clear()
      ..addAll(view.items);
    index = view.index;
    _history.reset(index); // 重排后历史下标失效：只保留当前
    await _killOrphanPreload();
    notifyListeners();
  }

  /// 「清除已播」（续89）：剪掉当前曲之前的已播曲目，保留当前曲及后续。
  ///
  /// 只改队列与下标，不重新起播、不打断正在播的当前曲；返回被清除的曲目数
  /// （0 表示当前曲已在队首 / 队列为空 / 没有有效当前曲）。
  Future<int> clearPlayedQueue() async {
    final view = trimPlayedQueueView<Song>(queue, index);
    if (!view.changed) return 0;
    queue
      ..clear()
      ..addAll(view.items);
    index = view.index;
    _history.reset(index); // 前缀被剪掉，历史下标全部失效：只保留当前（新 0）
    await _killOrphanPreload();
    notifyListeners();
    unawaited(_ensurePreloaded());
    return view.removed;
  }

  /// 清空播放队列并停止播放；返回清空前的快照供「撤销」使用（续88）。
  ///
  /// 队列为空时不拍快照返回 null。调用方拿到快照后弹可撤销提示，
  /// 用户点「撤销」时交给 [undoClearQueue]。
  Future<QueueClearSnapshot<Song>?> clearQueue() async {
    final snapshot = captureQueueClear<Song>(queue, index);
    _playEpoch++; // 作废在飞的 _playCurrent，别让它在清空后又把歌放出来
    queue.clear();
    index = -1;
    _history.clear();
    _forcedNextKey = null;
    _firstSound.reset();
    _resetAbRepeat();
    _crossfadeTimer?.cancel();
    _crossfading = false;
    await _killOrphanPreload();
    await _player.stop();
    notifyListeners();
    return snapshot;
  }

  /// 撤销清空（续88）：只认「当前队列仍为空」——若清空后用户已经加了新歌，
  /// 绝不拿旧快照覆盖新队列，直接返回未恢复结果供界面提示。
  ///
  /// 恢复成功时按快照原顺序与下标还原队列，并从当时正在播的那首重新起播；
  /// 不恢复播放进度（快照只存队列顺序与当前下标）。
  Future<QueueRestoreView<Song>> undoClearQueue(
      QueueClearSnapshot<Song>? snapshot) async {
    final view = restoreClearedQueueView<Song>(snapshot, queue, index);
    if (!view.restored) return view;
    queue
      ..clear()
      ..addAll(view.items);
    index = view.index;
    error = null;
    _forcedNextKey = null;
    _history.reset(index);
    _firstSound.reset();
    await _killOrphanPreload();
    notifyListeners();
    await _playCurrent();
    return view;
  }

  // ---------------------------------------------------------------- 下一首播放

  /// 被「下一首播放」钉住的曲目（`id|filePath` 键）。
  ///
  /// 为什么按歌而不是按下标：队列随时会被拖动/删除，「第 3 位」明天就指到别的歌；
  /// 按歌找位置，重排、删歌之后仍然指向同一首。真正切过去时清掉。
  String? _forcedNextKey;

  String _songKey(Song s) => '${s.id}|${s.filePath ?? ''}';

  /// 钉住的那首当前在第几位；歌没了、或者它就是正在播的那首，返回 null。
  int? _forcedNextIndex() {
    final key = _forcedNextKey;
    if (key == null || queue.isEmpty) return null;
    final j = queue.indexWhere((s) => _songKey(s) == key);
    if (j < 0 || j == index) return null;
    return j;
  }

  /// 把 [songs] 追加到播放队列末尾，不打断正在播的（续87）。
  ///
  /// - 已在队列里的曲目跳过，队列里不会出现两份；顺序按 [songs] 给定顺序；
  /// - 队列为空时，追加后从第一首开始播放（与「下一首播放」空队列口径一致）；
  /// - 返回实际新增的曲目数；0 表示全都在队列里（或输入为空）。
  Future<int> addToQueue(List<Song> songs) async {
    if (songs.isEmpty) return 0;
    bool same(Song a, Song b) => _songKey(a) == _songKey(b);
    final wasEmpty = queue.isEmpty;
    final view = appendQueueView<Song>(queue, index, songs, same);
    if (!view.changed) return 0;
    queue
      ..clear()
      ..addAll(view.items);
    if (wasEmpty) {
      index = 0;
      error = null;
      _forcedNextKey = null;
      _history.reset(0);
      await _killOrphanPreload();
      notifyListeners();
      await _playCurrent();
      return view.added;
    }
    index = view.index;
    notifyListeners();
    // 队列原来只有 1 首时，新加的这首刚好成了新的「下一首」，顺手预载。
    unawaited(_ensurePreloaded());
    return view.added;
  }

  /// 把 [songs] 设成「下一首播放」。
  ///
  /// - 已在队列里：移动，不复制（多选按给定顺序排在当前曲之后）；
  /// - 队列为空：直接开播第一首（主流播放器的口径，避免「点了没反应」）；
  /// - 只有当前曲被选中：返回 false，界面据此提示「就是当前这首」。
  ///
  /// 随机模式下也保证真的下一首就是它：`_nextIndex` 会先认这个钉子。
  Future<bool> playNext(List<Song> songs) async {
    if (songs.isEmpty) return false;
    final currentSong = current;
    final pickedOnlyCurrent = currentSong != null &&
        songs.every((s) => _songKey(s) == _songKey(currentSong));
    if (pickedOnlyCurrent) return false;

    final wasEmpty = queue.isEmpty;
    final same = (Song a, Song b) => _songKey(a) == _songKey(b);
    final view = movePicksNextView<Song>(queue, index, songs, same);
    if (view.items.isEmpty) return false;

    if (wasEmpty) {
      queue
        ..clear()
        ..addAll(view.items);
      index = 0;
      _history.reset(0);
      _forcedNextKey = null;
      await _killOrphanPreload();
      notifyListeners();
      await _playCurrent();
      return true;
    }

    queue
      ..clear()
      ..addAll(view.items);
    index = view.index;
    _history.reset(index);
    final nextIdx = index + 1;
    _forcedNextKey = nextIdx < queue.length ? _songKey(queue[nextIdx]) : null;
    // 「下一首」换了：预载必须作废，否则接棒还会接旧目标。
    await _killOrphanPreload();
    notifyListeners();
    // 立刻按新目标重新预载：这样曲末仍能无缝接棒，而不是退化成常规切歌。
    unawaited(_ensurePreloaded());
    return true;
  }

  int _skipCount = 0;

  /// 按「用户选定档位 → 下一档 → … → 标准」逐个解析在线播放流。
  ///
  /// 某一档被插件拒绝（例如需要会员）、没有返回地址或地址无法装载时，
  /// 都静默尝试下一档，直到拿到能播放的流；全部失败才返回 null。
  Future<
      ({
        _ResolvedOnlineStream? resolved,
        Object? loadError,
        Object? sourceError,
        Object? businessError,
      })> _loadOnlineStream(
    AudioPlayer player,
    Song song,
    MusicSource source,
    bool Function() isCurrent,
  ) async {
    Object? loadError;
    Object? sourceError;
    Object? businessError;
    final resolved = await firstPlayableQuality<_ResolvedOnlineStream>(
      preferredBr: AppSettings.instance.qualityBr,
      isCancelled: () => !isCurrent(),
      onError: (br, e) => _log('play: quality $br unavailable -> $e'),
      attempt: (br) async {
        Map<int, SourceStream> urls;
        try {
          urls = await source.songUrls([song.id], br: br);
        } catch (e) {
          sourceError = e;
          if (_isAutoSourceBusinessRejection(e)) businessError = e;
          rethrow;
        }
        if (!isCurrent()) return null;
        final s = urls[song.id];
        if (s == null || s.url.isEmpty) {
          _log('play: quality $br no stream');
          return null;
        }
        final preview = s.url.length > 60 ? s.url.substring(0, 60) : s.url;
        _log('play: setUrl(net) br=$br url=$preview');
        try {
          await player.setUrl(s.url, headers: s.headers);
        } catch (e) {
          loadError = e;
          rethrow;
        }
        if (!isCurrent()) return null;
        return _ResolvedOnlineStream(br, s);
      },
    );
    return (
      resolved: resolved,
      loadError: loadError,
      sourceError: sourceError,
      businessError: businessError,
    );
  }

  AudioCacheHit? _lookupAudioCache(Song song) {
    if (!AppSettings.instance.audioCacheEnabled) return null;
    final qualities = qualityFallbackOrder(AppSettings.instance.qualityBr);
    for (final br in qualities) {
      final hit = AudioCacheService.instance.lookup(song, br);
      if (hit != null) return hit;
    }
    return null;
  }

  static const List<String> _autoSourceNetworkHints = [
    'timeout',
    'timed out',
    '超时',
    '网络',
    '断网',
    '离线',
    'offline',
    'network',
    'socket',
    'dns',
    'handshake',
    '连接',
    '过期',
    'expired',
    'rate limit',
    '限流',
  ];

  static const List<String> _autoSourceBusinessHints = [
    '无版权',
    '版权',
    '需要会员',
    '会员',
    'vip',
    '付费',
    '购买',
    '独家',
    '下架',
    '不可播放',
    '无法播放',
    '暂不可播',
    '暂无播放',
    '无播放地址',
    '没有播放地址',
    '无可用',
    '没有可用',
    '未登录',
    '地区限制',
    'not available',
    'unavailable',
    'copyright',
    'premium',
    'paid',
    'region',
  ];

  /// 插件返回无版权、需要会员等业务拒绝时才能触发自动换源；
  /// 网络超时/断网/地址过期等一律按普通播放失败处理。
  bool _isAutoSourceBusinessRejection(Object? error) {
    if (error == null) return false;
    if (error is TimeoutException ||
        error is SocketException ||
        error is HttpException) {
      return false;
    }
    final raw = error is SourceException ? error.message : error.toString();
    final msg = raw.trim().toLowerCase();
    if (msg.isEmpty) return false;
    for (final hint in _autoSourceNetworkHints) {
      if (msg.contains(hint)) return false;
    }
    for (final hint in _autoSourceBusinessHints) {
      if (msg.contains(hint)) return true;
    }
    return false;
  }

  String _sourceFailureText(Object? error) =>
      error is SourceException ? error.message : '播放失败：$error';

  Future<String> _noPlayableError(Song song, MusicSource source) async {
    var loggedIn = false;
    try {
      loggedIn = (await source.account()).loggedIn;
    } catch (_) {}
    final hasSession = source.hasSession;
    return loggedIn
        ? '「${song.name}」暂时无法播放 | 无版权或需要会员'
        : hasSession
            ? '「${song.name}」需要联网确认账号后才能播放；本地曲库不受影响'
            : '未登录只能播放少部分歌曲，登录后可正常播放';
  }

  /// 尝试自动换源。返回 true 表示已接管本次失败（换源成功，或候选全部失败后
  /// 已回滚并恢复原错误）；返回 false 表示未尝试/无候选/搜索失败，调用方继续
  /// 原有同源重试、跳过或错误提示流程。
  Future<bool> _tryAutoSource(
    Song song,
    MusicSource source,
    int epoch, {
    required String reason,
    Object? sourceError,
  }) async {
    if (!AppSettings.instance.autoSourceEnabled) {
      _autoSourceLog('skip sourceId=${song.sourceId} reason=disabled');
      return false;
    }
    if (song.filePath != null) return false;
    if (_crossSourceReturn != null) {
      _autoSourceLog(
          'skip sourceId=${song.sourceId} reason=already-cross-source title=${song.name}');
      return false;
    }
    if (_autoSourceSession != null) return false;
    final key = _autoSourceKey(song);
    if (_autoSourceAttemptedKey == key) {
      _autoSourceLog(
          'skip sourceId=${song.sourceId} reason=already-attempted title=${song.name}');
      return false;
    }
    _autoSourceAttemptedKey = key;

    final excluded = song.sourceId.trim();
    final sources = _crossSourceSourceProvider(song)
        .where((s) => s.id != excluded && s.supports('search.tracks'))
        .toList(growable: false);
    _autoSourceLog(
        'trigger sourceId=$excluded reason=$reason title=${song.name} sources=${sources.length}');
    CrossSourceSearchResult result;
    try {
      result =
          await _crossSourceService.search(original: song, sources: sources);
    } catch (e) {
      _autoSourceLog(
          'search failed sourceId=$excluded reason=$reason error=${e.runtimeType}');
      return false;
    }
    if (epoch != _playEpoch) {
      _autoSourceLog('search discarded sourceId=$excluded reason=stale');
      return false;
    }
    final candidates = result.candidates
        .take(_autoSourceMaxCandidates)
        .toList(growable: false);
    if (candidates.isEmpty) {
      _autoSourceLog(
          'no candidates sourceId=$excluded reason=$reason queried=${result.queriedSources} failed=${result.failedSources}');
      return false;
    }
    for (final candidate in candidates) {
      _autoSourceLog(
          'candidate sourceId=${candidate.sourceId} title=${candidate.song.name} '
          'score=${candidate.titleScore.toStringAsFixed(3)} '
          'artistScore=${candidate.artistScore.toStringAsFixed(3)}');
    }

    var pos = Duration.zero;
    try {
      pos = _player.position;
    } catch (_) {}
    final snapshot = CrossSourceReturnInfo(
      queue: List<Song>.of(queue),
      index: index,
      position: pos,
      originalSong: song,
    );
    _autoSourceSession = _AutoSourceSession(
      original: snapshot,
      reason: reason,
      originalSource: source,
      sourceError: sourceError,
      candidates: candidates,
    );
    _crossSourceReturn = snapshot;
    _crossSourceTransition = true;
    try {
      await _playQueueCore(
        candidates.map((c) => c.song).toList(growable: false),
        0,
      );
    } finally {
      _crossSourceTransition = false;
    }
    return true;
  }

  /// 自动换源候选播放失败：先尝试候选列表里的下一首；全部失败则回滚原队列、
  /// 原索引与原错误提示。候选自身失败绝不再次搜索换源。
  Future<void> _handleAutoSourceCandidateFailure(
    Song failedSong,
    int epoch,
    String failureKind,
  ) async {
    final session = _autoSourceSession;
    if (session == null || epoch != _playEpoch) return;
    _autoSourceLog(
        'candidate failed sourceId=${failedSong.sourceId} title=${failedSong.name} '
        'kind=$failureKind index=$index');
    final nextIndex = index + 1;
    if (nextIndex < session.candidates.length && nextIndex < queue.length) {
      final next = session.candidates[nextIndex];
      _autoSourceLog(
          'try next sourceId=${next.sourceId} title=${next.song.name} '
          'score=${next.titleScore.toStringAsFixed(3)}');
      index = nextIndex;
      error = null;
      _skipCount = 0;
      _retriedOnce = false;
      notifyListeners();
      await _playCurrent();
      return;
    }

    final String message;
    if (session.sourceError != null) {
      message = _sourceFailureText(session.sourceError);
    } else {
      message = await _noPlayableError(
          session.original.originalSong, session.originalSource);
    }
    if (epoch != _playEpoch) return;
    _autoSourceSession = null;
    final orig = session.original;
    _crossSourceReturn = null;
    queue = List<Song>.of(orig.queue);
    index = orig.index.clamp(0, queue.length - 1);
    _history.reset(index);
    _skipCount = 0;
    _retriedOnce = false;
    error = message;
    unawaited(_player.stop().catchError((Object _) {}));
    _autoSourceLog(
        'all candidates failed rollback sourceId=${orig.originalSong.sourceId} '
        'title=${orig.originalSong.name}');
    notifyListeners();
  }

  /// 自动换源候选成功开始播放：只保留当前成功候选为跨音源播放队列，
  /// 原队列仍在 `_crossSourceReturn` 快照中，供返回原歌曲使用。
  void _completeAutoSourceSuccess(Song song) {
    final session = _autoSourceSession;
    if (session == null) return;
    _autoSourceSession = null;
    final candidateIndex = index;
    if (candidateIndex < 0 || candidateIndex >= session.candidates.length) {
      return;
    }
    final candidate = session.candidates[candidateIndex];
    if (queue.length != 1 ||
        index != 0 ||
        queue.first.id != song.id ||
        queue.first.sourceId != song.sourceId) {
      queue = [song];
      index = 0;
      _history.reset(0);
    }
    _pendingAutoSourceNotice = AutoSourceNotice(
      sourceId: candidate.sourceId,
      sourceName: candidate.sourceName,
      song: song,
    );
    _autoSourceLog(
        'switched sourceId=${session.original.originalSong.sourceId} '
        'reason=${session.reason} candidateSourceId=${candidate.sourceId} '
        'title=${candidate.song.name} '
        'score=${candidate.titleScore.toStringAsFixed(3)}');
  }

  Future<void> _playCurrent() async {
    final song = current;
    if (song == null) return;
    // 提前缓存后面两首的封面字节，切歌时封面立即跟上。
    for (var i = 1; i <= 2 && index + i < queue.length; i++) {
      SourceImageProvider.prefetch(queue[index + i].coverUrl);
    }
    final epoch = ++_playEpoch;
    _loadingMedia = true;
    try {
      await _playCurrentInner(song, epoch);
    } finally {
      // 只有「还是最新那次调用」才允许关掉装载标记：被后发调用顶掉的旧任务
      // 一旦把标记清掉，新媒体装载期间的完成事件就会被误当成真的播完。
      if (epoch == _playEpoch) _loadingMedia = false;
    }
  }

  Future<void> _playCurrentInner(Song song, int epoch) async {
    _resetAbRepeat(); // 切歌即解除 A-B 循环
    // 换歌先恢复响度系数为 1.0；拿到标签/缓存/分析结果后再平滑应用。
    _resetReplayGainForNewSong();
    // 切歌指令一到就先停下旧音频：后面的取地址 / setUrl 可能要等几百毫秒，
    // 不能界面已经切到新歌、耳朵里还在放旧歌。
    try {
      if (_player.playing) await _player.pause();
    } catch (_) {}
    if (epoch != _playEpoch) return;
    // 手动切歌：取消可能残留的交叠淡入淡出状态，并停掉「正在出声」的预载播放器
    // （交叠被打断时它会变成孤儿音频 → 两首歌同时播放）。详见 _killOrphanPreload。
    _crossfadeTimer?.cancel();
    _crossfading = false;
    await _killOrphanPreload();
    if (epoch != _playEpoch) return;
    _log(
        'play: start id=${song.id} name=${song.name} quality=${AppSettings.instance.qualityBr}');
    final suppressAutoSkip = _suppressAutoSkip;
    _suppressAutoSkip = false;
    MusicSource? source;
    try {
      // 本地文件：直接播，不走取地址/探测流程。
      if (song.filePath != null) {
        _skipCount = 0;
        _retriedOnce = false;
        var playPath = song.filePath!;
        if (EncryptedAudio.isEncryptedExtension(playPath)) {
          try {
            playPath = await EncryptedAudio.resolveForPlayback(playPath);
          } catch (e) {
            _log('play: decrypt failed $playPath -> $e');
            if (epoch != _playEpoch) return;
            error = '「${song.name}」无法解密播放：$e';
            notifyListeners();
            return;
          }
          if (epoch != _playEpoch) return;
          _log('play: decrypted to $playPath');
        }
        _prepareReplayGainForLocalPath(playPath, epoch);
        await _player.setUrl(Uri.file(playPath).toString(), headers: {});
        if (epoch != _playEpoch) return;
        await _player.setSpeed(_playbackSpeed); // 新装载媒体后重申倍速
        // 媒体已装好，再把均衡器滤镜重申一遍：启动时恢复的滤镜发生在播放器创建前，
        // 这里保证新播放器确实挂上 `af`，并把 mpv 回读值写进日志供验收。
        if (_eqEnabled && !isFlatEq(_eqGains)) await _applyEqualizer();
        // 媒体已装好，位置判据从这一刻起可信（`play()` 的 Future 要等播完才
        // 返回，不能拿它当「开始播」的信号）。
        _loadingMedia = false;
        _log('play: setUrl(local) done');
        _beginPlayback(song: song, epoch: epoch);
        // 真的出声了才算一次播放（取地址失败、无版权跳过的都不计）。
        PlayStatsService.instance.markPlayed(song.filePath!);
        _startFadeIn();
        _smtcAnnounce(song);
        _log('play: started (local)');
        _completeAutoSourceSuccess(song);
        notifyListeners();
        unawaited(_ensurePreloaded()); // 立刻预载下一首，手动切歌也能秒切
        return;
      }
      final src = _apiFor(song);
      source = src;
      // 自动缓存命中：直接本地秒开，不请求在线地址。
      final cacheHit = _lookupAudioCache(song);
      if (cacheHit != null) {
        try {
          _skipCount = 0;
          _retriedOnce = false;
          _log('play: cache hit -> ${cacheHit.path}');
          _prepareReplayGainForLocalPath(cacheHit.path, epoch);
          await _player.setUrl(Uri.file(cacheHit.path).toString(), headers: {});
          if (epoch != _playEpoch) return;
          await _player.setSpeed(_playbackSpeed);
          if (_eqEnabled && !isFlatEq(_eqGains)) await _applyEqualizer();
          _loadingMedia = false;
          _beginPlayback(song: song, epoch: epoch);
          _startFadeIn();
          _smtcAnnounce(song);
          _log('play: started (cache)');
          _completeAutoSourceSuccess(song);
          notifyListeners();
          unawaited(_ensurePreloaded());
          return;
        } catch (e) {
          _log('play: cache file unplayable -> $e');
          AudioCacheService.instance.removeByKey(cacheHit.key);
          if (epoch != _playEpoch) return;
        }
      }
      // 有地址就直接交给播放器装载：不再先用 Dart HTTP 预探测。
      // 预探测既多一轮网络往返，1500ms 超时在移动网络下还会把完全可播的歌误判成坏链。
      // 按用户选定档位开始逐档尝试：插件拒绝、无地址或 setUrl 失败都静默降下一档。
      final load = await _loadOnlineStream(
          _player, song, src, () => epoch == _playEpoch);
      if (epoch != _playEpoch) return;
      final resolved = load.resolved;
      if (resolved == null) {
        if (_autoSourceSession != null) {
          await _handleAutoSourceCandidateFailure(
            song,
            epoch,
            load.loadError != null ? 'load' : 'source',
          );
          return;
        }
        if (load.loadError != null && !_retriedOnce) {
          // 所有档位都因网络抖动/地址过期装载失败时，整条链路重试一次。
          _retriedOnce = true;
          _log('play: all qualities failed (${load.loadError}), retry once');
          await Future<void>.delayed(const Duration(milliseconds: 500));
          if (epoch != _playEpoch) return;
          await _playCurrent();
          return;
        }
        _retriedOnce = false;
        if (load.loadError != null) {
          _log('play: all qualities failed (${load.loadError})');
          error = '播放失败：${load.loadError}';
          notifyListeners();
          return;
        }
        if (load.sourceError != null) {
          _log('play: source error ${load.sourceError}');
          if (load.businessError != null) {
            final handled = await _tryAutoSource(
              song,
              src,
              epoch,
              reason: 'business_rejected',
              sourceError: load.businessError,
            );
            if (epoch != _playEpoch) return;
            if (handled) return;
          }
          error = _sourceFailureText(load.sourceError);
          notifyListeners();
          return;
        }
        _log('play: no playable url, skip/error');
        final handled = await _tryAutoSource(
          song,
          src,
          epoch,
          reason: 'no_playable_url',
        );
        if (epoch != _playEpoch) return;
        if (handled) return;
        if (!suppressAutoSkip) {
          _skipCount++;
          if (_skipCount < queue.length) {
            // 自动跳过无法播放的歌（无版权/需要会员）。
            final i = _nextIndex(auto: true);
            if (i != index) {
              index = i;
              notifyListeners();
              await _playCurrent();
              return;
            }
          }
        }
        error = await _noPlayableError(song, src);
        if (epoch != _playEpoch) return;
        notifyListeners();
        return;
      }
      _skipCount = 0;
      _retriedOnce = false;
      final stream = resolved.stream;
      _log('play: loaded quality=${resolved.br}');
      await _player.setSpeed(_playbackSpeed); // 新装载媒体后重申倍速
      if (_eqEnabled && !isFlatEq(_eqGains)) await _applyEqualizer();
      _loadingMedia = false; // 同上：装载完成即解除「事件不可信」窗口
      _log('play: setUrl(net) done');
      _beginPlayback(song: song, epoch: epoch);
      _startFadeIn();
      _smtcAnnounce(song);
      _log('play: started (net)');
      _completeAutoSourceSuccess(song);
      // 边播边缓存：不阻塞首播，后台写好 .part 再原子改名。
      AudioCacheService.instance.cacheSong(
        song: song,
        br: resolved.br,
        url: stream.url,
        headers: stream.headers,
      );
      unawaited(_ensurePreloaded()); // 后台预载下一首（取流 + 装载），切歌更快
    } on SourceException catch (e) {
      _log('play: SourceException $e');
      if (epoch != _playEpoch) return;
      if (_autoSourceSession != null) {
        await _handleAutoSourceCandidateFailure(song, epoch, 'source');
        return;
      }
      final src = source ?? _apiFor(song);
      if (song.filePath == null && _isAutoSourceBusinessRejection(e)) {
        final handled = await _tryAutoSource(
          song,
          src,
          epoch,
          reason: 'business_rejected',
          sourceError: e,
        );
        if (epoch != _playEpoch) return;
        if (handled) return;
      }
      error = e.message;
      notifyListeners();
    } catch (e) {
      _log('play: EXCEPTION $e');
      if (epoch != _playEpoch) return;
      if (_autoSourceSession != null) {
        await _handleAutoSourceCandidateFailure(song, epoch, 'load');
        return;
      }
      if (!_retriedOnce) {
        // 播放失败自动重试一次（网络抖动 / 地址过期）。
        _retriedOnce = true;
        await Future<void>.delayed(const Duration(milliseconds: 500));
        await _playCurrent();
        return;
      }
      _retriedOnce = false;
      error = '播放失败：$e';
      notifyListeners();
    }
  }

  bool _retriedOnce = false;

  Future<void> toggle() async {
    if (current == null) return;
    // 用户手动播放 / 暂停：清除睡眠定时待暂停状态并取消睡眠淡出；暂停路径在
    // pause 之后再恢复逻辑电平，避免淡出中途瞬间拉满音量造成爆音，又保证下次
    // 播放音量正常。
    _notifyUserTransportAction();
    final wasSleepFading = _sleepFading;
    if (wasSleepFading) cancelSleepFade(restore: false);
    if (_crossfading || _player.playing) {
      // 暂停也要停掉交叠残留（预载器可能正在渐入出声），否则暂停后另一首仍在放。
      // 没有交叠时保留已经就绪的下一首预载：暂停中手动切歌仍能直接接棒。
      if (_crossfading || _preload.playing) {
        _crossfadeTimer?.cancel();
        _crossfadeTimer = null;
        _crossfading = false;
        await _killOrphanPreload();
      }
      if (wasSleepFading) {
        await _player.pause();
        _activeLevel = 1.0;
        await _writeActiveLevel(1.0);
      } else {
        if (_activeLevel != 1.0) await _writeActiveLevel(1.0);
        await _player.pause();
      }
    } else {
      if (wasSleepFading) {
        _activeLevel = 1.0;
        await _writeActiveLevel(1.0);
      }
      // 刚暂停后恢复；从未加载过则重新取播放地址。
      if (_player.processingState == ProcessingState.idle) {
        // 用户手动播放后重置自动换源限制（同一首歌可再尝试一次）。
        _resetAutoSourceCycle();
        await _playCurrent();
      } else {
        // 恢复播放也不 await：原生后端要等播完才 resolve（红线 58），挂在这后面
        // 会让媒体卡与界面状态都晚一整首。
        _playStartedAt = DateTime.now();
        _firstSound.markIssued(_playStartedAt!);
        unawaited(_player.play().catchError((Object e) {
          _log('play: resume failed $e');
        }));
        // 恢复播放：幂等重推元数据 + 状态，防止暂停期间媒体卡丢曲目信息。
        final s = current;
        if (s != null) _smtcAnnounce(s);
        PlatformShell.instance.mediaStatus(true);
        // 暂停期间如果预载被清掉了（交叠中断/队列变化），恢复播放后补一次。
        unawaited(_ensurePreloaded());
      }
    }
    notifyListeners();
  }

  /// 播放页「下一首」预告（S1.13）。纯规则在 `library\next_preview.dart`，
  /// 这里只负责把控制器现状（模式 / 下标 / 随机历史）喂进去。
  /// [auto] = true 表示「这首放完会自动去哪」，false 表示「按一下下一首去哪」。
  NextPreview nextPreview({bool auto = false}) => previewNext(
        index: index,
        queueLength: queue.length,
        mode: playMode,
        redoIndex: playMode == PlayMode.shuffle ? _history.forwardEntry : null,
        auto: auto,
      );

  /// 预告里那首歌；没有确定目标（none / unknown / endOfQueue）返回 null。
  Song? get nextUp {
    final p = nextPreview();
    if (p.index < 0 || p.index >= queue.length) return null;
    return queue[p.index];
  }

  Future<void> next() async {
    _notifyUserTransportAction();
    // 随机模式：先走「刚才退回去的那首」（redo 分支），没有再抽新的。
    if (playMode == PlayMode.shuffle) {
      final fwd = _history.forward();
      if (fwd != null) {
        await playAt(fwd, record: false);
        return;
      }
    }
    final i = _nextIndex();
    if (i == index && playMode != PlayMode.loopOne) return;
    await playAt(i);
  }

  Future<void> previous() async {
    _notifyUserTransportAction();
    if (queue.isEmpty) return;
    // 随机模式：回到历史里的上一首。没有历史才退化为「下标 -1」——
    // 退化成「再随机抽一首」是以前的行为，等于把「上一首」变成「下一首」。
    if (playMode == PlayMode.shuffle) {
      final backTo = _history.back();
      if (backTo != null) {
        await playAt(backTo, record: false);
        return;
      }
    }
    final i = (index - 1 + queue.length) % queue.length;
    await playAt(i);
  }

  Future<void> seek(Duration position) {
    // 用户拖动进度属于手动干扰：清除待暂停状态、取消睡眠淡出并恢复电平。
    _notifyUserTransportAction();
    cancelSleepFade();
    // 用户拖拽进度后重置「同一首歌仅自动换源一次」的限制，供下一次实际播放失败再尝试。
    _autoSourceAttemptedKey = null;
    // 手动拖出 [A, B) 片段范围：自动解除 A-B 循环，避免拖完又被弹回去。
    if (abShouldClearOnSeek(_abA, _abB, position.inMilliseconds)) {
      _abA = null;
      _abB = null;
      _lastAbLoopTick = -1000000;
      _log('ab: cleared by seek');
      notifyListeners();
    }
    _seekCtrl.add(position);
    return _player.seek(position);
  }

  /// 算「下一首」的下标。
  ///
  /// [consumeHistory]：只有**真的要播**时才允许把随机历史的 redo 分支消费掉。
  /// 预载/取地址这类「只是先看一眼下一首是谁」的调用必须传 false——
  /// 否则预载一次就把历史游标偷偷往前挪一格，用户再按「下一首」会跳过一首。
  int _nextIndex({bool auto = false, bool consumeHistory = false}) {
    if (queue.isEmpty) return index;
    // 「下一首播放」的钉子优先于顺序/随机：用户明确指定了下一首，就放它。
    // loopOne 例外——单曲循环的语义就是反复放当前这首。
    final forced = _forcedNextIndex();
    if (forced != null && playMode != PlayMode.loopOne) return forced;
    switch (playMode) {
      case PlayMode.loopOne:
        return index;
      case PlayMode.shuffle:
        // 用户按过「上一首」的话，redo 分支先走完，再接新的随机。
        if (consumeHistory) {
          final fwd = _history.forward();
          if (fwd != null) return fwd;
        } else {
          // 只是「看一眼下一首是谁」（预载）：不许动游标，否则历史会被吃掉。
          final peek = _history.forwardEntry;
          if (peek != null) return peek;
        }
        return _shuffleOther();
      case PlayMode.sequence:
        final next = index + 1;
        if (next >= queue.length) {
          return auto ? index : 0; // 列表播完停在末尾（自动模式）
        }
        return next;
    }
  }

  /// 随机模式的「换一首」：保证抽到的不是当前这首。
  /// 纯随机可以连抽同首——小队列里会表现成「一直重复放同一首歌」。
  int _shuffleOther() {
    if (queue.length <= 1) return index;
    var r = _rand.nextInt(queue.length - 1);
    if (r >= index) r++;
    return r;
  }

  // 「换歌代际」：每次真正要播一首新歌就 +1。
  //
  // 为什么需要：`_playCurrent` 里有多处 await（取地址、探测、setUrl、play），
  // 快速连点切歌会让多份 `_playCurrent` 同时在飞。旧的那份如果不作废，会在新的
  // 那份之后接着 `play()`，把界面/出声搞成两首不同的歌（2026-12-14 的取证）。
  // 每个 await 之后比对一次代际，过期就直接放弃，后发的调用永远赢。
  int _playEpoch = 0;

  /// 新媒体装载中（`setUrl` ~ `play`）：这期间到达的 `completed` 一律不可信。
  bool _loadingMedia = false;

  void _onCompleted() {
    // 流回调里抛异常会被静默吞掉（release 里连控制台都没有），因此整段包一层。
    try {
      _handleCompleted();
    } catch (e) {
      _log('completed: EXCEPTION $e');
    }
  }

  void _handleCompleted() {
    // 睡眠淡出期间当前曲即使自然播完也不能切歌 / 交叠 / 预载接棒。
    if (_sleepFading || _sleepPauseInProgress) {
      _log('completed: ignored(sleep-fade) index=$index');
      return;
    }
    // 事件到达时播放器自报的位置/时长只是**辅助**证据：本机 media_kit 后端在 eof
    // 会把 position 归 0，光看位置会把真播完判成旧事件（2026-12-15 实测）。
    final pos = _player.position;
    final dur = _player.duration ?? Duration.zero;
    final started = _playStartedAt;
    final elapsed =
        started == null ? Duration.zero : DateTime.now().difference(started);
    final verdict = gateCompleted(
      loading: _loadingMedia,
      handoffBusy: _handoffBusy,
      elapsed: elapsed,
      position: pos,
      duration: dur,
    );
    if (!verdict.accepts) {
      // 旧媒体的完成事件会在这里被拦掉。留一行日志，方便用户报「跳歌」时定位。
      _log('completed: ignored(${verdict.name}) '
          'pos=${pos.inMilliseconds} dur=${dur.inMilliseconds} '
          'elapsed=${elapsed.inMilliseconds}');
      return;
    }
    _log('completed: accepted pos=${pos.inMilliseconds} '
        'dur=${dur.inMilliseconds} elapsed=${elapsed.inMilliseconds}');
    final intercept = willInterceptTrackEnd?.call() == true;
    _log('completed: mode=${playMode.name} index=$index '
        'queue=${queue.length} intercept=$intercept');
    if (intercept && interceptTrackEnd?.call() == true) return;
    if (abRepeatActive) {
      // B 点正好在曲尾时 completed 可能先到：同样从 A 点重新开始。
      _lastAbLoopTick = _abClock.elapsedMilliseconds;
      _playStartedAt = DateTime.now();
      _firstSound.markIssued(_playStartedAt!);
      _player.seek(Duration(milliseconds: _abA!));
      _player.play();
      return;
    }
    if (playMode == PlayMode.loopOne) {
      _playStartedAt = DateTime.now();
      _firstSound.markIssued(_playStartedAt!);
      _player.seek(Duration.zero);
      _player.play();
      return;
    }
    final i = _nextIndex(auto: true, consumeHistory: true);
    _log('completed: next=$i preloadReady=$_preloadReady '
        'preloadFor=$_preloadForIndex busy=$_preloadBusy');
    if (i != index) {
      // 下一首已预载且确为目标歌 → 无缝接续（无空挡）；否则回退为常规切歌。
      final preloaded = _preloadReady &&
          !_preloadBusy &&
          _preloadForIndex == i &&
          i >= 0 &&
          i < queue.length &&
          _preloadForId == queue[i].id;
      if (preloaded) {
        _seamlessHandoff(i);
      } else {
        playAt(i);
      }
    } else {
      notifyListeners();
    }
  }

  bool _preloadReady = false;
  int _preloadForIndex = -2;
  bool _preloadBusy = false;
  int _preloadForId = -2; // 预载目标歌曲 id：队列变动后校验，防错歌接棒
  int _loadGen = 0; // 预载装载代际：换手/杀预载后，在途装载必须中止
  bool _handoffBusy = false; // 无缝接续进行中：防重复换手、防与完成事件打架
  Future<void>? _preloadFuture; // 在途预载 Future：切歌可复用它等这次装载完成

  /// 停掉「正在出声」的预载播放器，杜绝交叠被打断后残留的孤儿音频（两首同播）。
  ///
  /// 关键：只在 `_preload.playing`（=上一次交叠已 play() 出声、且被打断）时才
  /// 调 stop()+静音。绝不对「空 / 仅装入未播放」的预载器调 stop()，否则会与
  /// `_ensurePreloaded` 的 setUrl 并发 / 对空播放器停播，存在崩溃风险。
  /// 无论如何都作废预载标记，让下一次 _ensurePreloaded 重新装入。
  Future<void> _killOrphanPreload() async {
    _loadGen++; // 作废在途预载装载
    _preloadLevel = 0.0;
    _preloadLocalPath = null;
    _preloadReplayGainLinear = 1.0;
    if (_preload.playing) {
      try {
        await _preloadVolChain;
        await _preload.setVolume(0.0);
        await _preload.stop();
      } catch (_) {}
    }
    _preloadReady = false;
    _preloadForIndex = -2;
    _preloadForId = -2;
  }

  /// 预载下一首到 _preload（缓冲好、待接棒），供无缝接续。
  ///
  /// 同一时刻只有一次预载：已有装载在途时返回同一个 Future，切歌流程可以等它
  /// 完成而不是杀掉重来。
  Future<void> _ensurePreloaded() {
    // 睡眠淡出期间禁止预载接棒与背景预载出声。
    if (_sleepFading || _sleepPauseInProgress) return Future<void>.value();
    // 交叠期间预载槽还住着正在渐弱的旧曲，等 _finishCrossfade 释放后再预载。
    if (_crossfading) return Future<void>.value();
    if (_preloadBusy) return _preloadFuture ?? Future<void>.value();
    final task = _runPreload();
    _preloadFuture = task;
    return task;
  }

  Future<void> _runPreload() async {
    if (queue.isEmpty) return;
    // 预载目标一旦钉住就不再重摇（shuffle 每次重随机会反复重载、甚至
    // 在交叠中途把正在渐入的歌 stop 掉重装，导致出声的歌和界面不一致）。
    final pinned = _preloadForIndex >= 0 &&
        _preloadForIndex != index &&
        _preloadForIndex < queue.length &&
        (_preloadReady || _preloadBusy);
    final i = pinned ? _preloadForIndex : _nextIndex(auto: true);
    if (i == index || i < 0 || i >= queue.length) return;
    if (_preloadReady && _preloadForIndex == i) return;
    // 开始装载前先作废旧的就绪标记：装载期间绝不能被无缝换手当作
    // 「已就绪」去换手，否则换手后 in-flight 的 setUrl 会落到接棒的
    // 活动播放器上——界面是 A、出声却是另一首歌。
    _preloadReady = false;
    _preloadForIndex = i;
    _preloadForId = queue[i].id;
    _preloadLocalPath = null;
    _preloadReplayGainLinear = 1.0;
    _preloadBusy = true;
    final target = _preload; // 绑定对象：中途换手换掉 this._preload 也不影响本次
    final gen = _loadGen;
    final song = queue[i];
    try {
      // 关键：先把预载播放器「彻底停下 + 静音」，再装入下一首。
      // 这样预载阶段绝不会把下一首也放出来、与当前曲同时发声（两首歌叠音）；
      // 只有接棒那一刻才由 _seamlessHandoff 拉满音量播放。
      await target.stop();
      await target.setVolume(0.0);
      _preloadLevel = 0.0;
      if (gen != _loadGen) return;
      if (song.filePath != null) {
        var playPath = song.filePath!;
        if (EncryptedAudio.isEncryptedExtension(playPath)) {
          playPath = await EncryptedAudio.resolveForPlayback(playPath);
          if (gen != _loadGen) return;
        }
        _preloadLocalPath = playPath;
        await target.setUrl(Uri.file(playPath).toString(), headers: {});
      } else {
        final hit = _lookupAudioCache(song);
        if (hit != null) {
          _preloadLocalPath = hit.path;
          await target.setUrl(Uri.file(hit.path).toString(), headers: {});
        } else {
          final source = _apiFor(song);
          final load = await _loadOnlineStream(
              target, song, source, () => gen == _loadGen);
          if (gen != _loadGen) return;
          final resolved = load.resolved;
          if (resolved == null) {
            _preloadReady = false;
            _preloadForIndex = -2;
            _preloadForId = -2;
            return; // 全部档位都不可播：不预载，交回常规切歌处理
          }
          // 预载装载时也顺手缓存，无缝接棒后不漏掉自动缓存。
          AudioCacheService.instance.cacheSong(
            song: song,
            br: resolved.br,
            url: resolved.stream.url,
            headers: resolved.stream.headers,
          );
        }
      }
      if (gen != _loadGen) return;
      await target.setVolume(0.0); // 装入后再静音一次（setUrl 可能重置音量）
      await target.pause(); // 确保预载曲处于暂停、绝不提前出声
      await target.setSpeed(_playbackSpeed); // 预载器也带上当前倍速
      _preloadReady = true;
    } catch (_) {
      _preloadReady = false;
      _preloadForIndex = -2;
      _preloadForId = -2;
    } finally {
      _preloadBusy = false;
    }
  }

  /// 无缝接续：预载好的 _preload 立即接棒，旧播放器转为下一次的预载器。
  Future<void> _seamlessHandoff(int i, {bool recordHistory = true}) async {
    if (_sleepFading || _sleepPauseInProgress) return;
    if (_handoffBusy) return; // 防重复换手（完成事件与交叠结束同时触发）
    if (i < 0 || i >= queue.length) return;
    if (_preloadForId != queue[i].id) {
      // 预载的歌与目标对不上（队列中途变过）：放弃无缝，走常规切歌兜底。
      await playAt(i, record: recordHistory);
      return;
    }
    _handoffBusy = true;
    _playEpoch++; // 作废在飞的 _playCurrent：它要播的那首已经不是「当前的」了
    _loadingMedia = false; // 接棒即新媒体已就绪，别让旧 _playCurrent 留下装载锁
    _crossfadeTimer?.cancel();
    _crossfadeTimer = null;
    _crossfading = false;
    _fadeTimer?.cancel();
    _loadGen++; // 作废任何在途预载装载
    try {
      final old = _player;
      final oldActiveGain = _replayGainLinear;
      final handoffLocalPath = _preloadLocalPath;
      _player = _preload;
      _preload = old;
      _preloadReplayGainLinear = oldActiveGain;
      _replayGainTimer?.cancel();
      _replayGainTimer = null;
      _replayGainGen++;
      _replayGainLinear = 1.0;
      _currentReplayGainPath = handoffLocalPath;
      _preloadLocalPath = null;
      // 换手时逻辑电平跟着播放器走：新活动 = 原预载电平（交叠结束为 1.0），
      // 旧活动转为预载后归零。
      _activeLevel = _preloadLevel;
      _preloadLevel = 0.0;
      _preloadReady = false;
      _preloadForIndex = -2;
      _preloadForId = -2;
      _preloadBusy = false;
      index = i;
      _resetAutoSourceCycle();
      _resetAbRepeat(); // 无缝换到下一首：上一首的 A-B 片段作废
      error = null;
      _forcedNextKey = null; // 钉子已经兑现（这一首就是它），别留给下一轮
      if (recordHistory) _history.record(i); // 无缝接续也是「真的换了一首」，历史要记
      final song = current;
      if (song != null) {
        _fadeInSongId = song.id;
        // 接棒也是「真的出声了一次」：以前只有 _playCurrent 记账，
        // 走交叠/预载接棒自动切过去的歌在「听过次数」和「听了多久」里会整段漏掉
        // （时长记账的锚点靠路径变化重置，但前提是这份统计表里有这首歌）。
        final path = song.filePath;
        if (path != null) PlayStatsService.instance.markPlayed(path);
      }
      _skipCount = 0;
      _retriedOnce = false;
      // 旧播放器立即停播并静音，杜绝与接棒的新歌同时出声（串音）。
      try {
        await old.stop();
        await old.setVolume(0.0);
      } catch (_) {}
      // 交叠淡入淡出结束时新曲已在满音量；硬接（未交叠）则直接拉满接棒。
      _activeLevel = 1.0;
      await _player.setVolume(_scaled(1.0));
      await _player.setSpeed(_playbackSpeed); // 接棒后保持当前倍速
      // 接棒是「新的一首」的开始：无论后端此刻自报 playing 与否都要重新打点。
      // 曾经只在 `!_player.playing` 时才打点 —— media_kit 后端在 pause() 后仍可能
      // 自报 playing=true，于是接棒这一首既没有首声日志、`_playStartedAt` 还是
      // 上一首的，completed 的 elapsed 直接算成跨曲累计（2026-12-15 实测 54 s）。
      // 预载器还有一个更隐蔽的问题：`setUrl` + `pause()` 之后它仍会自己往前走
      // （实测接棒时已吞掉 5.5 s，第二首从第 5.5 秒开始放）。接棒前必须归零。
      final prePos = _player.position;
      if (prePos > const Duration(milliseconds: 300)) {
        _log('handoff: preroll drift=${prePos.inMilliseconds}ms -> seek(0)');
        await _player.seek(Duration.zero);
      }
      _playStartedAt = DateTime.now();
      _firstSound.markIssued(_playStartedAt!);
      _log('play: handoff id=${song?.id} name=${song?.name} '
          'playing=${_player.playing}');
      // 先把监听绑到新活动播放器，再发 play()：顺序反了会漏掉 false→true 的跳变。
      _wireActive();
      // 同上：不 await，接棒后的监听/元数据/界面立刻生效（红线 58）。
      unawaited(_player.play().catchError((Object e) {
        _log('play: handoff failed $e');
      }));
      if (_player.playing) {
        // 后端在 play() 之前就已自报 true：不会再有跳变事件，首声这一刻不可测，
        // 明确记成 skipped，别伪造一个 0 ms 的假数字。
        _firstSound.reset();
        _log('first-sound: skipped(alreadyPlaying) id=${song?.id}');
      }
      if (song != null) _smtcAnnounce(song); // 无缝接续：更新媒体会话曲目
      if (handoffLocalPath != null && handoffLocalPath.isNotEmpty) {
        _startReplayGainResolution(handoffLocalPath, _playEpoch);
      }
      notifyListeners();
      unawaited(_ensurePreloaded()); // 预载再下一首
    } finally {
      _handoffBusy = false;
    }
  }

  /// 外部触发的「立刻停声」：暂停当前曲的同时，停掉交叠淡入淡出、
  /// 睡眠淡出与预载残留，保证没有下一首歌在背后继续出声、
  /// 造成「界面显示 A 已暂停、实际却在放 B」。
  Future<void> hardPause() async {
    _sleepFadeGen++;
    _sleepFadeTimer?.cancel();
    _sleepFadeTimer = null;
    _sleepFadeEndTimer?.cancel();
    _sleepFadeEndTimer = null;
    _sleepFading = false;
    _sleepPauseInProgress = false;
    final done = _sleepFadeDone;
    _sleepFadeDone = null;
    if (done != null && !done.isCompleted) done.complete(false);
    await _hardPauseCore();
  }

  /// 硬停声清理核心：暂停后把逻辑电平恢复到 1.0，保证下次手动播放音量正常。
  Future<void> _hardPauseCore() async {
    _crossfadeTimer?.cancel();
    _crossfadeTimer = null;
    _crossfading = false;
    _fadeTimer?.cancel();
    _fadeTimer = null;
    _fadeInSongId = -1;
    _fadeOutSongId = -1;
    _preloadLevel = 0;
    await _killOrphanPreload();
    await _player.pause();
    _activeLevel = 1.0;
    await _writeActiveLevel(1.0);
    notifyListeners();
  }

  /// 从当前实际播放电平平滑淡出到 0 后暂停。
  ///
  /// 使用现有淡入淡出包络与 `_activeLevel` 逻辑电平，仍经 `_scaled` 乘以用户
  /// 主音量并遵守静音状态。淡出期间阻止自动切歌、曲末交叠、预载接棒与背景
  /// 预载出声；结束后调用 `_hardPauseCore` 停声清理并恢复逻辑电平为 1.0。
  /// 返回 true 表示完成淡出并暂停，false 表示被用户操作或新的定时取消。
  Future<bool> fadeOutAndPause({
    Duration duration = const Duration(seconds: 5),
  }) {
    _sleepFadeGen++;
    _sleepFadeTimer?.cancel();
    _sleepFadeTimer = null;
    _sleepFadeEndTimer?.cancel();
    _sleepFadeEndTimer = null;
    final previous = _sleepFadeDone;
    _sleepFadeDone = null;
    if (previous != null && !previous.isCompleted) previous.complete(false);

    final gen = _sleepFadeGen;
    final done = Completer<bool>();
    _sleepFadeDone = done;
    _sleepFading = true;
    _sleepPauseInProgress = false;

    // 先停掉歌曲渐变 / 交叠和预载残留，确保淡出期间只有当前曲在出声。
    _fadeTimer?.cancel();
    _fadeTimer = null;
    _fadeInSongId = -1;
    _fadeOutSongId = -1;
    final wasCrossfading = _crossfading;
    _crossfadeTimer?.cancel();
    _crossfadeTimer = null;
    _crossfading = false;
    _preloadLevel = 0;
    if (wasCrossfading || _preload.playing) {
      unawaited(_killOrphanPreload());
    }

    final from = _activeLevel.clamp(0.0, 1.0).toDouble();
    final totalMs = duration.inMilliseconds;
    _log('sleep-fade: start from=${from.toStringAsFixed(3)} '
        'duration=${totalMs}ms playing=${_player.playing}');
    if (totalMs <= 0) {
      _activeLevel = 0;
      _pushActiveLevel();
      unawaited(_completeSleepFade(gen));
      return done.future;
    }
    final sw = _stopwatchFactory()..start();
    _sleepFadeEndTimer = Timer(duration, () {
      if (gen != _sleepFadeGen || !_sleepFading) return;
      _sleepFadeEndTimer = null;
      _sleepFadeTimer?.cancel();
      _sleepFadeTimer = null;
      sw.stop();
      _activeLevel = 0;
      _pushActiveLevel();
      unawaited(_completeSleepFade(gen));
    });
    _sleepFadeTimer = Timer.periodic(
      const Duration(milliseconds: 16),
      (t) {
        if (!identical(t, _sleepFadeTimer) ||
            !_sleepFading ||
            gen != _sleepFadeGen) {
          t.cancel();
          return;
        }
        final elapsed = sw.elapsedMilliseconds;
        final p = fadeProgress(elapsed, totalMs);
        _activeLevel = fadeGain(
          from: from,
          to: 0.0,
          progress: p,
          curve: FadeCurve.equalPower,
        );
        _pushActiveLevel();
      },
    );
    return done.future;
  }

  Future<void> _completeSleepFade(int gen) async {
    if (gen != _sleepFadeGen || !_sleepFading) return;
    _sleepFadeTimer?.cancel();
    _sleepFadeTimer = null;
    _sleepFadeEndTimer?.cancel();
    _sleepFadeEndTimer = null;
    _sleepFading = false;
    _sleepPauseInProgress = true;
    final done = _sleepFadeDone;
    _sleepFadeDone = null;
    try {
      await _hardPauseCore();
    } finally {
      _sleepPauseInProgress = false;
    }
    _log('sleep-fade: paused level=$_activeLevel');
    if (done != null && !done.isCompleted) done.complete(true);
  }

  /// 取消正在进行的睡眠淡出并立即恢复逻辑电平到正常值。
  ///
  /// 用户手动播放、切歌、暂停、拖动进度或调整音量/静音，以及定时取消、
  /// 重新设置倒计时时调用。
  void cancelSleepFade({bool restore = true}) {
    if (!_sleepFading && _sleepFadeTimer == null && _sleepFadeDone == null) {
      return;
    }
    _sleepFadeGen++;
    _sleepFadeTimer?.cancel();
    _sleepFadeTimer = null;
    _sleepFadeEndTimer?.cancel();
    _sleepFadeEndTimer = null;
    final wasFading = _sleepFading;
    _sleepFading = false;
    final done = _sleepFadeDone;
    _sleepFadeDone = null;
    if (done != null && !done.isCompleted) done.complete(false);
    _preloadLevel = 0;
    if (restore) {
      _activeLevel = 1.0;
      _pushActiveLevel();
    }
    if (wasFading) {
      _log('sleep-fade: canceled restore=$restore level=$_activeLevel');
      if (restore) unawaited(_ensurePreloaded());
    }
  }

  void cyclePlayMode() {
    playMode = PlayMode.values[(playMode.index + 1) % PlayMode.values.length];
    notifyListeners();
    _persistPlayMode();
  }

  Future<void> shutdown() async {
    PlatformShell.instance.mediaShutdown();
    _posFwd?.cancel();
    _durFwd?.cancel();
    _playingSub?.cancel();
    _procSub?.cancel();
    _fadeSub?.cancel();
    _eqSessionSub?.cancel();
    _eqSessionSub = null;
    _fadeTimer?.cancel();
    _crossfadeTimer?.cancel();
    if (AudioEffects.usesSystemEqualizer) {
      try {
        await AudioEffects.releaseAndroidEqualizer();
      } catch (_) {}
    }
    await _player.dispose();
    await _preload.dispose();
    await _posCtrl.close();
    await _durCtrl.close();
    await _seekCtrl.close();
  }
}
