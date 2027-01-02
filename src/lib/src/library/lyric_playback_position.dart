import 'package:just_audio/just_audio.dart' show ProcessingState;

import '../services/rust_scalar.dart';

/// 播放页歌词/进度高刷外推：规则与状态转换由 Rust 高频标量 C ABI 唯一实现。
/// 每帧最多一次轻量原生调用，不再经过 JSON 命令或全局核心锁。
class LyricPlaybackPosition {
  static const Duration maxExtrapolation = Duration(milliseconds: 400);

  int _anchorMs = 0;
  int _lastRawMs = 0;
  bool _hasFreshAnchor = false;

  Duration get lastRaw => Duration(milliseconds: _lastRawMs);
  Duration get anchor => Duration(milliseconds: _anchorMs);
  bool get hasFreshAnchor => _hasFreshAnchor;

  static bool canExtrapolate(bool playing, ProcessingState state) =>
      RustScalar.lyricCanExtrapolate(playing, state == ProcessingState.ready);

  void reset() {
    _anchorMs = 0;
    _lastRawMs = 0;
    _hasFreshAnchor = false;
  }

  void onRaw(Duration position) {
    final pos = RustScalar.lyricAnchor(position.inMilliseconds);
    _anchorMs = pos;
    _lastRawMs = pos;
    _hasFreshAnchor = true;
  }

  void onSeek(Duration target) {
    final pos = RustScalar.lyricAnchor(target.inMilliseconds);
    _anchorMs = pos;
    _lastRawMs = pos;
    _hasFreshAnchor = false;
  }

  bool onPlaybackStateChanged({
    required bool wasPlaying,
    required ProcessingState? previousState,
    required bool playing,
    required ProcessingState state,
  }) {
    final r = RustScalar.lyricOnState(
      wasPlaying: wasPlaying,
      prevReady: previousState == ProcessingState.ready,
      playing: playing,
      ready: state == ProcessingState.ready,
      anchorMs: _anchorMs,
      lastRawMs: _lastRawMs,
      hasFresh: _hasFreshAnchor,
    );
    _anchorMs = r[0];
    _hasFreshAnchor = r[1] != 0;
    return r[2] != 0;
  }

  Duration estimate({
    required Duration elapsed,
    required double rate,
    Duration? duration,
  }) {
    final ms = RustScalar.lyricEstimate(
      anchorMs: _anchorMs,
      lastRawMs: _lastRawMs,
      hasFresh: _hasFreshAnchor,
      elapsedMs: elapsed.inMilliseconds,
      rate: rate,
      durationMs: duration?.inMilliseconds ?? 0,
      hasDuration: duration != null,
    );
    return Duration(milliseconds: ms < 0 ? 0 : ms);
  }
}
