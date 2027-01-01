import 'package:just_audio/just_audio.dart' show ProcessingState;

import '../services/business_core.dart';

/// 播放页歌词/进度高刷外推：规则与状态转换由 Rust `playback.lyricPos*` 唯一实现。
class LyricPlaybackPosition {
  static const Duration maxExtrapolation = Duration(milliseconds: 400);

  int _anchorMs = 0;
  int _lastRawMs = 0;
  bool _hasFreshAnchor = false;

  static Map<String, dynamic> _call(
      String action, Map<String, dynamic> payload) {
    final env = BusinessCore.instance.command('playback', action, payload);
    if (env['ok'] != true) {
      throw StateError('playback.$action 失败：${env['error']}');
    }
    return Map<String, dynamic>.from(env['result'] as Map);
  }

  Duration get lastRaw => Duration(milliseconds: _lastRawMs);
  Duration get anchor => Duration(milliseconds: _anchorMs);
  bool get hasFreshAnchor => _hasFreshAnchor;

  static bool canExtrapolate(bool playing, ProcessingState state) =>
      _call('lyricPosCanExtrapolate', {
        'playing': playing,
        'state': state.name,
      })['canExtrapolate'] ==
      true;

  void reset() {
    _anchorMs = 0;
    _lastRawMs = 0;
    _hasFreshAnchor = false;
  }

  void onRaw(Duration position) {
    final r = _call('lyricPosRaw', {'positionMs': position.inMilliseconds});
    _anchorMs = r['anchorMs'] as int;
    _lastRawMs = r['lastRawMs'] as int;
    _hasFreshAnchor = r['hasFreshAnchor'] as bool;
  }

  void onSeek(Duration target) {
    final r = _call('lyricPosSeek', {'positionMs': target.inMilliseconds});
    _anchorMs = r['anchorMs'] as int;
    _lastRawMs = r['lastRawMs'] as int;
    _hasFreshAnchor = r['hasFreshAnchor'] as bool;
  }

  bool onPlaybackStateChanged({
    required bool wasPlaying,
    required ProcessingState? previousState,
    required bool playing,
    required ProcessingState state,
  }) {
    final r = _call('lyricPosOnState', {
      'wasPlaying': wasPlaying,
      'previousState': previousState?.name,
      'playing': playing,
      'state': state.name,
      'anchorMs': _anchorMs,
      'lastRawMs': _lastRawMs,
      'hasFreshAnchor': _hasFreshAnchor,
    });
    _anchorMs = r['anchorMs'] as int;
    _hasFreshAnchor = r['hasFreshAnchor'] as bool;
    return r['canContinue'] as bool;
  }

  Duration estimate({
    required Duration elapsed,
    required double rate,
    Duration? duration,
  }) {
    final r = _call('lyricPosEstimate', {
      'anchorMs': _anchorMs,
      'lastRawMs': _lastRawMs,
      'hasFreshAnchor': _hasFreshAnchor,
      'elapsedMs': elapsed.inMilliseconds,
      'rate': rate,
      'durationMs': duration?.inMilliseconds,
    });
    return Duration(milliseconds: r['positionMs'] as int);
  }
}
