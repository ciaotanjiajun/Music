import 'package:just_audio/just_audio.dart' show ProcessingState;

/// 播放页歌词/进度高刷外推的纯状态机。
///
/// 规则：
/// - 只有 `playing && processingState == ready` 时才允许按墙钟外推；
/// - 暂停/缓冲/loading/seeking/completed 时冻结在最近一次真实 position；
/// - 起播、暂停恢复、缓冲恢复或 seek 后先作废旧锚点，必须等新的真实 position
///   回调重新锚定，避免恢复瞬间歌词领先人声；
/// - 真实 position 长时间未回调时，单次最多外推 400ms。
class LyricPlaybackPosition {
  static const Duration maxExtrapolation = Duration(milliseconds: 400);

  Duration _anchor = Duration.zero;
  Duration _lastRaw = Duration.zero;
  bool _hasFreshAnchor = false;

  Duration get lastRaw => _lastRaw;
  Duration get anchor => _anchor;
  bool get hasFreshAnchor => _hasFreshAnchor;

  static Duration _nonNegative(Duration value) =>
      value.isNegative ? Duration.zero : value;

  static bool canExtrapolate(bool playing, ProcessingState state) =>
      playing && state == ProcessingState.ready;

  void reset() {
    _anchor = Duration.zero;
    _lastRaw = Duration.zero;
    _hasFreshAnchor = false;
  }

  /// 真实 position 回调：重新锚定，并在允许外推的状态下由调用方启动时钟。
  void onRaw(Duration position) {
    _lastRaw = _nonNegative(position);
    _anchor = _lastRaw;
    _hasFreshAnchor = true;
  }

  /// seek 后立即清掉旧锚点，目标位置先显示但不外推，等真实回调重新锚定。
  void onSeek(Duration target) {
    _lastRaw = _nonNegative(target);
    _anchor = _lastRaw;
    _hasFreshAnchor = false;
  }

  /// 播放/缓冲状态变化。返回当前是否仍可沿用有效锚点继续外推。
  bool onPlaybackStateChanged({
    required bool wasPlaying,
    required ProcessingState? previousState,
    required bool playing,
    required ProcessingState state,
  }) {
    final nowCan = canExtrapolate(playing, state);
    final wasCan = wasPlaying && previousState == ProcessingState.ready;
    if (!nowCan) {
      // 冻结在最近一次真实位置，不保留旧锚点。
      _hasFreshAnchor = false;
      _anchor = _lastRaw;
      return false;
    }
    if (!wasCan) {
      // 起播 / 暂停恢复 / 缓冲恢复：旧位置不能充当新锚点，等真实回调。
      _hasFreshAnchor = false;
      _anchor = _lastRaw;
      return false;
    }
    return _hasFreshAnchor;
  }

  /// 在允许外推且已有真实锚点时估算当前显示位置；否则返回最近一次真实位置。
  Duration estimate({
    required Duration elapsed,
    required double rate,
    Duration? duration,
  }) {
    if (!_hasFreshAnchor) return _lastRaw;
    var e = elapsed.isNegative ? Duration.zero : elapsed;
    if (e > maxExtrapolation) e = maxExtrapolation;
    final r = rate <= 0 ? 1.0 : rate;
    var estimate = _anchor + e * r;
    if (estimate.isNegative) estimate = Duration.zero;
    if (duration != null && duration > Duration.zero && estimate > duration) {
      estimate = duration;
    }
    return estimate;
  }
}