/// Rust 高频标量规则与续播/统计内存态的轻量 C ABI 封装。
///
/// 所有调用只传标量或短字符串，不经过 JSON 编解码、不获取全局 MusicCore 锁。
library;

import 'dart:ffi';

import 'package:ffi/ffi.dart';

import 'rust_core.dart';

typedef _I32I32Native = Int32 Function(Int32);
typedef _I32I32Dart = int Function(int);
typedef _PtrI32Native = Int32 Function(Pointer<Utf8>);
typedef _PtrI32Dart = int Function(Pointer<Utf8>);
typedef _Ptr2I32Native = Int32 Function(Pointer<Utf8>, Pointer<Utf8>);
typedef _Ptr2I32Dart = int Function(Pointer<Utf8>, Pointer<Utf8>);
typedef _VoidI32Native = Int32 Function();
typedef _VoidI32Dart = int Function();
typedef _I32I32I32Native = Int32 Function(Int32, Int32);
typedef _I32I32I32Dart = int Function(int, int);
typedef _I32x4Native = Int32 Function(Int32, Int32, Int32, Int32);
typedef _I32x4Dart = int Function(int, int, int, int);
typedef _I64I64Native = Int64 Function(Int64);
typedef _I64I64Dart = int Function(int);
typedef _I64x2Native = Int64 Function(Int64, Int64);
typedef _I64x2Dart = int Function(int, int);
typedef _I64x3Native = Int64 Function(Int64, Int64, Int64);
typedef _I64x3Dart = int Function(int, int, int);
typedef _F64F64Native = Double Function(Double);
typedef _F64F64Dart = double Function(double);
typedef _F64x2Native = Double Function(Double, Double);
typedef _F64x2Dart = double Function(double, double);
typedef _F64x4Native = Double Function(Double, Double, Double, Int32);
typedef _F64x4Dart = double Function(double, double, double, int);
typedef _F64I32Native = Double Function(Double, Int32);
typedef _F64I32Dart = double Function(double, int);
typedef _I32F64I32Native = Int32 Function(Double, Int32);
typedef _I32F64I32Dart = int Function(double, int);
typedef _IF64I32Native = Int32 Function(Double);
typedef _IF64I32Dart = int Function(double);
typedef _I64I64I64I64Native = Int64 Function(Int64, Int64, Int64, Int64);
typedef _I64I64I64I64Dart = int Function(int, int, int, int);
typedef _I64I64I64I64I64Native = Int64 Function(Int64, Int64, Int64, Int64, Int64);
typedef _I64I64I64I64I64Dart = int Function(int, int, int, int, int);
typedef _I32I32I32I64I32Native = Int32 Function(Int32, Int32, Int32, Int64, Int32);
typedef _I32I32I32I64I32Dart = int Function(int, int, int, int, int);

typedef _LyricStateNative = Int32 Function(
    Int32, Int32, Int32, Int32, Int64, Int64, Int32, Pointer<Int64>);
typedef _LyricStateDart = int Function(
    int, int, int, int, int, int, int, Pointer<Int64>);

typedef _LyricEstimateNative = Int64 Function(
    Int64, Int64, Int32, Int64, Double, Int32, Int64);
typedef _LyricEstimateDart = int Function(
    int, int, int, int, double, int, int);

typedef _GateNative = Int32 Function(
    Int32, Int32, Int64, Int64, Int64, Int64, Int64);
typedef _GateDart = int Function(int, int, int, int, int, int, int);
typedef _FirstSoundOnPlayingNative = Int64 Function(Int32, Int64);
typedef _FirstSoundOnPlayingDart = int Function(int, int);
typedef _AbLoopDueNative = Int32 Function(
    Int32, Int32, Int64, Int64, Int64, Int64, Int64);
typedef _AbLoopDueDart = int Function(int, int, int, int, int, int, int);
typedef _AbClearNative = Int32 Function(Int32, Int64, Int32, Int64, Int64);
typedef _AbClearDart = int Function(int, int, int, int, int);

typedef _I32StrBufNative = Int32 Function(Pointer<Utf8>, Pointer<Uint8>, IntPtr);
typedef _I32StrBufDart = int Function(Pointer<Utf8>, Pointer<Uint8>, int);
typedef _I32F64I32BufNative = Int32 Function(Double, Int32, Pointer<Uint8>, IntPtr);
typedef _I32F64I32BufDart = int Function(double, int, Pointer<Uint8>, int);
typedef _I32F64BufNative = Int32 Function(Double, Pointer<Uint8>, IntPtr);
typedef _I32F64BufDart = int Function(double, Pointer<Uint8>, int);
typedef _I32I64I64BufNative = Int32 Function(Int64, Int64, Pointer<Uint8>, IntPtr);
typedef _I32I64I64BufDart = int Function(int, int, Pointer<Uint8>, int);
typedef _ResumeLabelNative = Int32 Function(
    Pointer<Utf8>, Pointer<Utf8>, Pointer<Utf8>, Pointer<Uint8>, IntPtr);
typedef _ResumeLabelDart = int Function(
    Pointer<Utf8>, Pointer<Utf8>, Pointer<Utf8>, Pointer<Uint8>, int);

typedef _StrJsonNative = Pointer<Utf8> Function(Pointer<Utf8>);
typedef _StrJsonDart = Pointer<Utf8> Function(Pointer<Utf8>);
typedef _NoArgJsonNative = Pointer<Utf8> Function();
typedef _NoArgJsonDart = Pointer<Utf8> Function();

typedef _ResumeNoteNative = Int64 Function(
    Pointer<Utf8>, Int64, Int64, Pointer<Utf8>, Pointer<Utf8>, Int64,
    Pointer<Utf8>, Int64, Pointer<Int64>);
typedef _ResumeNoteDart = int Function(
    Pointer<Utf8>, int, int, Pointer<Utf8>, Pointer<Utf8>, int,
    Pointer<Utf8>, int, Pointer<Int64>);
typedef _TwoStrNative = Int32 Function(Pointer<Utf8>, Pointer<Utf8>);
typedef _TwoStrDart = int Function(Pointer<Utf8>, Pointer<Utf8>);

typedef _MarkPlayedNative = Int32 Function(
    Pointer<Utf8>, Int64, Int64, Pointer<Int64>, Pointer<Uint8>, IntPtr);
typedef _MarkPlayedDart = int Function(
    Pointer<Utf8>, int, int, Pointer<Int64>, Pointer<Uint8>, int);
typedef _NoteListenedNative = Int64 Function(
    Pointer<Utf8>, Int64, Int64, Int64, Pointer<Int64>, Pointer<Uint8>, IntPtr);
typedef _NoteListenedDart = int Function(
    Pointer<Utf8>, int, int, int, Pointer<Int64>, Pointer<Uint8>, int);
typedef _PositionNative = Int64 Function(
    Pointer<Utf8>, Int64, Int64, Pointer<Utf8>, Pointer<Utf8>, Int64,
    Pointer<Utf8>, Int64, Int64, Int64, Pointer<Int64>, Pointer<Uint8>, IntPtr);
typedef _PositionDart = int Function(
    Pointer<Utf8>, int, int, Pointer<Utf8>, Pointer<Utf8>, int,
    Pointer<Utf8>, int, int, int, Pointer<Int64>, Pointer<Uint8>, int);

T? _lookTyped<T extends Function>(
    String name, T Function(DynamicLibrary lib, String symbol) lookup) {
  final lib = RustCore.nativeLibrary;
  if (lib == null) return null;
  try {
    return lookup(lib, name);
  } catch (_) {
    return null;
  }
}

class RustScalar {
  RustScalar._();

  static final _lyricCan = _lookTyped('music_scalar_lyric_can_extrapolate', (lib, n) => lib.lookupFunction<_I32I32I32Native, _I32I32I32Dart>(n));
  static final _lyricKeep =
      _lookTyped('music_scalar_lyric_keep_anchor', (lib, n) => lib.lookupFunction<_I32x4Native, _I32x4Dart>(n));
  static final _lyricAnchor =
      _lookTyped('music_scalar_lyric_anchor', (lib, n) => lib.lookupFunction<_I64I64Native, _I64I64Dart>(n));
  static final _lyricOnState =
      _lookTyped('music_scalar_lyric_on_state', (lib, n) => lib.lookupFunction<_LyricStateNative, _LyricStateDart>(n));
  static final _lyricEstimate =
      _lookTyped('music_scalar_lyric_estimate', (lib, n) => lib.lookupFunction<_LyricEstimateNative, _LyricEstimateDart>(n));
  static final _fadeProgress =
      _lookTyped('music_scalar_fade_progress', (lib, n) => lib.lookupFunction<_I64x2Native, _I64x2Dart>(n));
  static final _fadeTick =
      _lookTyped('music_scalar_fade_tick_ms', (lib, n) => lib.lookupFunction<_I64x3Native, _I64x3Dart>(n));
  static final _fadeGain =
      _lookTyped('music_scalar_fade_gain', (lib, n) => lib.lookupFunction<_F64x4Native, _F64x4Dart>(n));
  static final _xfadeOut =
      _lookTyped('music_scalar_crossfade_outgoing', (lib, n) => lib.lookupFunction<_F64F64Native, _F64F64Dart>(n));
  static final _xfadeIn =
      _lookTyped('music_scalar_crossfade_incoming', (lib, n) => lib.lookupFunction<_F64F64Native, _F64F64Dart>(n));
  static final _normVolume =
      _lookTyped('music_scalar_normalize_volume', (lib, n) => lib.lookupFunction<_F64F64Native, _F64F64Dart>(n));
  static final _volumeLevel =
      _lookTyped('music_scalar_volume_level', (lib, n) => lib.lookupFunction<_I32F64I32Native, _I32F64I32Dart>(n));
  static final _isDefaultVolume =
      _lookTyped('music_scalar_is_default_volume', (lib, n) => lib.lookupFunction<_I32F64I32Native, _I32F64I32Dart>(n));
  static final _normSpeed =
      _lookTyped('music_scalar_normalize_speed', (lib, n) => lib.lookupFunction<_F64F64Native, _F64F64Dart>(n));
  static final _isDefaultSpeed =
      _lookTyped('music_scalar_is_default_speed', (lib, n) => lib.lookupFunction<_IF64I32Native, _IF64I32Dart>(n));
  static final _volumeLabel =
      _lookTyped('music_scalar_volume_label', (lib, n) => lib.lookupFunction<_I32F64I32BufNative, _I32F64I32BufDart>(n));
  static final _speedLabel =
      _lookTyped('music_scalar_speed_label', (lib, n) => lib.lookupFunction<_I32F64BufNative, _I32F64BufDart>(n));
  static final _gate =
      _lookTyped('music_scalar_gate_completed', (lib, n) => lib.lookupFunction<_GateNative, _GateDart>(n));
  static final _firstReset =
      _lookTyped('music_scalar_first_sound_reset', (lib, n) => lib.lookupFunction<_VoidI32Native, _VoidI32Dart>(n));
  static final _firstIssued =
      _lookTyped('music_scalar_first_sound_mark_issued', (lib, n) => lib.lookupFunction<_I64I64Native, _I64I64Dart>(n));
  static final _firstAwaiting =
      _lookTyped('music_scalar_first_sound_awaiting', (lib, n) => lib.lookupFunction<_VoidI32Native, _VoidI32Dart>(n));
  static final _firstOnPlaying =
      _lookTyped('music_scalar_first_sound_on_playing', (lib, n) => lib.lookupFunction<_FirstSoundOnPlayingNative, _FirstSoundOnPlayingDart>(n));
  static final _abStart =
      _lookTyped('music_scalar_ab_start_at', (lib, n) => lib.lookupFunction<_I64x2Native, _I64x2Dart>(n));
  static final _abEnd =
      _lookTyped('music_scalar_ab_end_at', (lib, n) => lib.lookupFunction<_I64x3Native, _I64x3Dart>(n));
  static final _abLoop =
      _lookTyped('music_scalar_ab_loop_due', (lib, n) => lib.lookupFunction<_AbLoopDueNative, _AbLoopDueDart>(n));
  static final _abClear =
      _lookTyped('music_scalar_ab_should_clear', (lib, n) => lib.lookupFunction<_AbClearNative, _AbClearDart>(n));
  static final _resumeClock =
      _lookTyped('music_scalar_resume_clock', (lib, n) => lib.lookupFunction<_I32I64I64BufNative, _I32I64I64BufDart>(n));
  static final _resumeQueue =
      _lookTyped('music_scalar_resume_queue_text', (lib, n) => lib.lookupFunction<_I32I64I64BufNative, _I32I64I64BufDart>(n));
  static final _resumeLabel =
      _lookTyped('music_scalar_resume_label', (lib, n) => lib.lookupFunction<_ResumeLabelNative, _ResumeLabelDart>(n));

  static bool get available => _lyricCan != null && _normVolume != null;

  /// 冷路径兜底：符号缺失时回退到 JSON 通用规则。
  static bool lyricCanExtrapolate(bool playing, bool ready) {
    final fn = _lyricCan;
    if (fn != null) return fn(playing ? 1 : 0, ready ? 1 : 0) != 0;
    return playing && ready;
  }

  static bool lyricKeepAnchor(bool wasPlaying, bool prevReady, bool playing, bool ready) {
    final fn = _lyricKeep;
    if (fn != null) {
      return fn(wasPlaying ? 1 : 0, prevReady ? 1 : 0, playing ? 1 : 0, ready ? 1 : 0) != 0;
    }
    return wasPlaying && prevReady && playing && ready;
  }

  static int lyricAnchor(int posMs) {
    final fn = _lyricAnchor;
    return fn != null ? fn(posMs) : (posMs < 0 ? 0 : posMs);
  }

  static List<int> lyricOnState({
    required bool wasPlaying,
    required bool prevReady,
    required bool playing,
    required bool ready,
    required int anchorMs,
    required int lastRawMs,
    required bool hasFresh,
  }) {
    final fn = _lyricOnState;
    if (fn == null) {
      final keep = wasPlaying && prevReady && playing && ready;
      final anchor = keep ? anchorMs : (lastRawMs < 0 ? 0 : lastRawMs);
      return [anchor, (keep && hasFresh) ? 1 : 0, (keep && hasFresh) ? 1 : 0];
    }
    final out = calloc<Int64>(3);
    try {
      final cont = fn(wasPlaying ? 1 : 0, prevReady ? 1 : 0, playing ? 1 : 0,
          ready ? 1 : 0, anchorMs, lastRawMs, hasFresh ? 1 : 0, out);
      return [out[0], out[1], cont];
    } finally {
      calloc.free(out);
    }
  }

  static int lyricEstimate({
    required int anchorMs,
    required int lastRawMs,
    required bool hasFresh,
    required int elapsedMs,
    required double rate,
    required int durationMs,
    required bool hasDuration,
  }) {
    final fn = _lyricEstimate;
    if (fn != null) {
      return fn(anchorMs, lastRawMs, hasFresh ? 1 : 0, elapsedMs, rate,
          hasDuration ? 1 : 0, durationMs);
    }
    return lastRawMs < 0 ? 0 : lastRawMs;
  }

  static double fadeProgress(int elapsedMs, int durationMs) {
    final fn = _fadeProgress;
    if (fn != null) return fn(elapsedMs, durationMs).toDouble();
    if (durationMs <= 0) return 1.0;
    if (elapsedMs <= 0) return 0.0;
    if (elapsedMs >= durationMs) return 1.0;
    return elapsedMs / durationMs;
  }

  static int fadeTickMs(int elapsedMs, int durationMs, {int frameMs = 16}) {
    final fn = _fadeTick;
    if (fn != null) return fn(elapsedMs, durationMs, frameMs);
    return frameMs < 1 ? 1 : frameMs;
  }

  static double fadeGain(double from, double to, double progress, int curve) {
    final fn = _fadeGain;
    if (fn != null) return fn(from, to, progress, curve).toDouble();
    return to;
  }

  static double crossfadeOutgoing(double progress) {
    final fn = _xfadeOut;
    if (fn != null) return fn(progress).toDouble();
    return 1.0;
  }

  static double crossfadeIncoming(double progress) {
    final fn = _xfadeIn;
    if (fn != null) return fn(progress).toDouble();
    return 0.0;
  }

  static double normalizeVolume(double raw) {
    final fn = _normVolume;
    if (fn != null) return fn(raw).toDouble();
    if (!raw.isFinite) return 1.0;
    return ((raw.clamp(0.0, 1.0) * 20).round()) / 20;
  }

  static int volumeLevelIndex(double raw, bool muted) {
    final fn = _volumeLevel;
    if (fn != null) return fn(raw, muted ? 1 : 0);
    return (muted || raw <= 0) ? 0 : (raw <= 0.33 ? 1 : (raw <= 0.66 ? 2 : 3));
  }

  static bool isDefaultVolume(double raw, bool muted) {
    final fn = _isDefaultVolume;
    if (fn != null) return fn(raw, muted ? 1 : 0) != 0;
    return !muted && normalizeVolume(raw) == 1.0;
  }

  static double normalizeSpeed(double raw) {
    final fn = _normSpeed;
    if (fn != null) return fn(raw).toDouble();
    if (!raw.isFinite || raw <= 0) return 1.0;
    return ((raw.clamp(0.5, 2.0) * 100).round()) / 100;
  }

  static bool isDefaultSpeed(double raw) {
    final fn = _isDefaultSpeed;
    if (fn != null) return fn(raw) != 0;
    return normalizeSpeed(raw) == 1.0;
  }

  static String _bufString(Pointer<Uint8> buf) => buf.cast<Utf8>().toDartString();

  static String volumeLabel(double raw, bool muted) {
    final fn = _volumeLabel;
    if (fn == null) return muted ? '已静音' : '${(normalizeVolume(raw) * 100).round()}%';
    final buf = calloc<Uint8>(64);
    try {
      fn(raw, muted ? 1 : 0, buf, 64);
      return _bufString(buf);
    } finally {
      calloc.free(buf);
    }
  }

  static String speedLabel(double raw) {
    final fn = _speedLabel;
    if (fn != null) {
      final buf = calloc<Uint8>(64);
      try {
        fn(raw, buf, 64);
        return _bufString(buf);
      } finally {
        calloc.free(buf);
      }
    }
    final s = normalizeSpeed(raw);
    return '${s.toStringAsFixed(s == s.roundToDouble() ? 0 : 2)}x';
  }

  /// 0 accept / 1 loading / 2 handoffBusy / 3 tooEarly / 4 notAtEnd
  static int gateCompleted({
    required bool loading,
    required bool handoffBusy,
    required int elapsedMs,
    required int positionMs,
    required int durationMs,
    required int slackMs,
    required int minElapsedMs,
  }) {
    final fn = _gate;
    if (fn != null) {
      return fn(loading ? 1 : 0, handoffBusy ? 1 : 0, elapsedMs, positionMs,
          durationMs, slackMs, minElapsedMs);
    }
    if (loading) return 1;
    if (handoffBusy) return 2;
    if (elapsedMs < minElapsedMs) return 3;
    if (durationMs > 0 && positionMs > 0 && positionMs < durationMs - slackMs) {
      return 4;
    }
    return 0;
  }

  static void firstSoundReset() => _firstReset?.call();
  static void firstSoundMarkIssued(int atMs) => _firstIssued?.call(atMs);
  static bool firstSoundAwaiting() => (_firstAwaiting?.call() ?? 0) != 0;
  static int firstSoundOnPlaying(bool playing, int nowMs) {
    final fn = _firstOnPlaying;
    if (fn != null) return fn(playing ? 1 : 0, nowMs);
    return -1;
  }

  static int abStartAt(int posMs, int durationMs) {
    final fn = _abStart;
    if (fn != null) return fn(posMs, durationMs);
    if (durationMs < 1000) return -1;
    final p = posMs.clamp(0, durationMs);
    return p > durationMs - 1000 ? durationMs - 1000 : p;
  }

  static int abEndAt(int aMs, int posMs, int durationMs) {
    final fn = _abEnd;
    if (fn != null) return fn(aMs, posMs, durationMs);
    if (aMs < 0 || durationMs <= 0) return -1;
    final p = posMs.clamp(0, durationMs);
    return p - aMs < 1000 ? -1 : p;
  }

  static bool abLoopDue({
    required bool hasA,
    required bool hasB,
    required int bMs,
    required int posMs,
    required int nowMs,
    required int lastLoopMs,
    required int guardMs,
  }) {
    final fn = _abLoop;
    if (fn != null) {
      return fn(hasA ? 1 : 0, hasB ? 1 : 0, bMs, posMs, nowMs, lastLoopMs, guardMs) != 0;
    }
    return hasA && hasB && posMs >= bMs && nowMs - lastLoopMs >= guardMs;
  }

  static bool abShouldClear({
    required bool hasA,
    required int aMs,
    required bool hasB,
    required int bMs,
    required int posMs,
  }) {
    final fn = _abClear;
    if (fn != null) {
      return fn(hasA ? 1 : 0, aMs, hasB ? 1 : 0, bMs, posMs) != 0;
    }
    return hasA && hasB && (posMs < aMs || posMs >= bMs);
  }

  static String resumeClock(int posMs, int durMs) {
    final fn = _resumeClock;
    if (fn == null) {
      String mmss(int ms) {
        final t = ms < 0 ? 0 : ms ~/ 1000;
        return '${(t ~/ 60).toString().padLeft(2, '0')}:${(t % 60).toString().padLeft(2, '0')}';
      }
      return durMs > 0 ? '${mmss(posMs)} / ${mmss(durMs)}' : mmss(posMs);
    }
    final buf = calloc<Uint8>(128);
    try {
      fn(posMs, durMs, buf, 128);
      return _bufString(buf);
    } finally {
      calloc.free(buf);
    }
  }

  static String resumeQueueText(int queueLen, int queueIndex) {
    final fn = _resumeQueue;
    if (fn == null || queueLen <= 1) return queueLen <= 1 ? '' : ' | 第 ${queueIndex + 1}/$queueLen 首';
    if (queueLen <= 1) return '';
    final buf = calloc<Uint8>(128);
    try {
      fn(queueLen, queueIndex, buf, 128);
      return _bufString(buf);
    } finally {
      calloc.free(buf);
    }
  }

  static String resumeLabel(String path, String title, String artist) {
    final fn = _resumeLabel;
    if (fn == null) {
      if (title.trim().isEmpty) return path.split(RegExp(r'[\\/]')).last;
      return artist.trim().isEmpty ? title.trim() : '${title.trim()} | ${artist.trim()}';
    }
    final p = path.toNativeUtf8();
    final t = title.toNativeUtf8();
    final a = artist.toNativeUtf8();
    final buf = calloc<Uint8>(2048);
    try {
      fn(p, t, a, buf, 2048);
      return _bufString(buf);
    } finally {
      malloc.free(p);
      malloc.free(t);
      malloc.free(a);
      calloc.free(buf);
    }
  }
}

/// 续播点与播放统计的 Rust 内存态（无整表 JSON 进出）。
class RustTracking {
  RustTracking._();

  static final _resumeReset = _lookTyped('music_tracking_resume_reset', (lib, n) => lib.lookupFunction<_VoidI32Native, _VoidI32Dart>(n));
  static final _resumeLoad = _lookTyped('music_tracking_resume_load', (lib, n) => lib.lookupFunction<_PtrI32Native, _PtrI32Dart>(n));
  static final _resumeNote = _lookTyped('music_tracking_resume_note', (lib, n) => lib.lookupFunction<_ResumeNoteNative, _ResumeNoteDart>(n));
  static final _resumePoints = _lookTyped('music_tracking_resume_points_json', (lib, n) => lib.lookupFunction<_NoArgJsonNative, _NoArgJsonDart>(n));
  static final _resumeConsume = _lookTyped('music_tracking_resume_consume', (lib, n) => lib.lookupFunction<_TwoStrNative, _TwoStrDart>(n));
  static final _resumeForget = _lookTyped('music_tracking_resume_forget', (lib, n) => lib.lookupFunction<_PtrI32Native, _PtrI32Dart>(n));
  static final _resumeClear = _lookTyped('music_tracking_resume_clear', (lib, n) => lib.lookupFunction<_VoidI32Native, _VoidI32Dart>(n));
  static final _resumeFlush = _lookTyped('music_tracking_resume_flush', (lib, n) => lib.lookupFunction<_PtrI32Native, _PtrI32Dart>(n));

  static final _statsReset = _lookTyped('music_tracking_stats_reset', (lib, n) => lib.lookupFunction<_VoidI32Native, _VoidI32Dart>(n));
  static final _statsLoad = _lookTyped('music_tracking_stats_load', (lib, n) => lib.lookupFunction<_PtrI32Native, _PtrI32Dart>(n));
  static final _statsSnapshot = _lookTyped('music_tracking_stats_snapshot_json', (lib, n) => lib.lookupFunction<_NoArgJsonNative, _NoArgJsonDart>(n));
  static final _statsMark = _lookTyped('music_tracking_stats_mark_played', (lib, n) => lib.lookupFunction<_MarkPlayedNative, _MarkPlayedDart>(n));
  static final _statsListened = _lookTyped('music_tracking_stats_note_listened', (lib, n) => lib.lookupFunction<_NoteListenedNative, _NoteListenedDart>(n));
  static final _statsClear = _lookTyped('music_tracking_stats_clear', (lib, n) => lib.lookupFunction<_VoidI32Native, _VoidI32Dart>(n));
  static final _statsForget = _lookTyped('music_tracking_stats_forget', (lib, n) => lib.lookupFunction<_PtrI32Native, _PtrI32Dart>(n));
  static final _statsPrune = _lookTyped('music_tracking_stats_prune_scanned', (lib, n) => lib.lookupFunction<_Ptr2I32Native, _Ptr2I32Dart>(n));
  static final _statsFlush = _lookTyped('music_tracking_stats_flush', (lib, n) => lib.lookupFunction<_PtrI32Native, _PtrI32Dart>(n));
  static final _position = _lookTyped('music_tracking_position', (lib, n) => lib.lookupFunction<_PositionNative, _PositionDart>(n));

  static bool get available => _resumeNote != null && _statsMark != null && _position != null;

  static void _require() {
    if (!available) {
      throw StateError('[music_tracking] 缺少续播/统计原生符号');
    }
  }

  static void resumeReset() {
    _require();
    _resumeReset?.call();
  }
  static int resumeLoad(String dir) {
    _require();
    final p = dir.toNativeUtf8();
    try {
      return _resumeLoad?.call(p.cast()) ?? 0;
    } finally {
      malloc.free(p);
    }
  }

  /// 返回 [clampedPosMs, switched(0/1), valid(0/1)]。
  static List<int> resumeNote({
    required String path,
    required int posMs,
    required int durMs,
    required String title,
    required String artist,
    required int savedAtMs,
    required List<String> queuePaths,
    required int queueIndex,
  }) {
    _require();
    final p = path.toNativeUtf8();
    final t = title.toNativeUtf8();
    final a = artist.toNativeUtf8();
    final q = queuePaths.join('\n').toNativeUtf8();
    final flags = calloc<Int64>(2);
    try {
      final pos = _resumeNote!(p.cast(), posMs, durMs, t.cast(), a.cast(), savedAtMs, q.cast(), queueIndex, flags);
      return [pos, flags[0], flags[1]];
    } finally {
      malloc.free(p);
      malloc.free(t);
      malloc.free(a);
      malloc.free(q);
      calloc.free(flags);
    }
  }

  static String resumePointsJson() {
    _require();
    final ptr = _resumePoints!.call();
    if (ptr == nullptr) return '{"points":[]}';
    try {
      return ptr.toDartString();
    } finally {
      RustCore.freeNativeString(ptr);
    }
  }

  static int resumeConsume(String path, List<String> queuePaths) {
    _require();
    final p = path.toNativeUtf8();
    final q = queuePaths.join('\n').toNativeUtf8();
    try {
      return _resumeConsume!.call(p.cast(), q.cast());
    } finally {
      malloc.free(p);
      malloc.free(q);
    }
  }

  static int resumeForget(Iterable<String> paths) {
    _require();
    final text = paths.join('\n');
    if (text.isEmpty) return 0;
    final p = text.toNativeUtf8();
    try {
      return _resumeForget!.call(p.cast());
    } finally {
      malloc.free(p);
    }
  }

  static int resumeClear() => _resumeClear?.call() ?? 0;
  static bool resumeFlush(String dir) {
    _require();
    final p = dir.toNativeUtf8();
    try {
      return (_resumeFlush?.call(p.cast()) ?? 0) != 0;
    } finally {
      malloc.free(p);
    }
  }

  static void statsReset() {
    _require();
    _statsReset?.call();
  }
  static int statsLoad(String dir) {
    _require();
    final p = dir.toNativeUtf8();
    try {
      return _statsLoad?.call(p.cast()) ?? 0;
    } finally {
      malloc.free(p);
    }
  }

  static String statsSnapshotJson() {
    _require();
    final ptr = _statsSnapshot!.call();
    if (ptr == nullptr) return '{"stats":{},"days":{}}';
    try {
      return ptr.toDartString();
    } finally {
      RustCore.freeNativeString(ptr);
    }
  }

  /// 返回 [plays, lastMs, dayPlays, dayListened, pruned, dayKey]。
  static List<Object> markPlayed(String path, int nowMs, int offsetMinutes) {
    _require();
    final p = path.toNativeUtf8();
    final nums = calloc<Int64>(8);
    final key = calloc<Uint8>(32);
    try {
      final ok = _statsMark!.call(p.cast(), nowMs, offsetMinutes, nums, key, 32);
      if (ok == 0) return const <Object>[0, 0, 0, 0, 0, ''];
      return [nums[0], nums[1], nums[2], nums[3], nums[4], key.cast<Utf8>().toDartString()];
    } finally {
      malloc.free(p);
      calloc.free(nums);
      calloc.free(key);
    }
  }

  /// 返回 [newTrackMs(-1 ignored), dayListenedMs, dayKey]。
  static List<Object> noteListened(String path, int deltaMs, int nowMs, int offsetMinutes) {
    _require();
    final p = path.toNativeUtf8();
    final nums = calloc<Int64>(4);
    final key = calloc<Uint8>(32);
    try {
      final ret = _statsListened!.call(p.cast(), deltaMs, nowMs, offsetMinutes, nums, key, 32);
      return [ret, nums[0], key.cast<Utf8>().toDartString()];
    } finally {
      malloc.free(p);
      calloc.free(nums);
      calloc.free(key);
    }
  }

  static int statsClear() => _statsClear?.call() ?? 0;
  static int statsForget(Iterable<String> paths) {
    _require();
    final text = paths.join('\n');
    if (text.isEmpty) return 0;
    final p = text.toNativeUtf8();
    try {
      return _statsForget!.call(p.cast());
    } finally {
      malloc.free(p);
    }
  }

  static int statsPruneScanned(Iterable<String> knownKeys, List<String> roots) {
    _require();
    final k = knownKeys.join('\n').toNativeUtf8();
    final r = roots.join('\n').toNativeUtf8();
    try {
      return _statsPrune!.call(k.cast(), r.cast());
    } finally {
      malloc.free(k);
      malloc.free(r);
    }
  }

  static bool statsFlush(String dir) {
    _require();
    final p = dir.toNativeUtf8();
    try {
      return (_statsFlush?.call(p.cast()) ?? 0) != 0;
    } finally {
      malloc.free(p);
    }
  }

  /// 单次跨 FFI 调用同时更新续播点与听歌时长。
  /// 返回 [posMs, resumeSwitched, resumeValid, statsAccepted, trackMs, dayMs, dayKey]。
  static List<Object> position({
    required String path,
    required int posMs,
    required int durMs,
    required String title,
    required String artist,
    required int nowMs,
    required List<String> queuePaths,
    required int queueIndex,
    required int listenDeltaMs,
    required int offsetMinutes,
  }) {
    _require();
    final p = path.toNativeUtf8();
    final t = title.toNativeUtf8();
    final a = artist.toNativeUtf8();
    final q = queuePaths.join('\n').toNativeUtf8();
    final nums = calloc<Int64>(8);
    final key = calloc<Uint8>(32);
    try {
      final ret = _position!.call(p.cast(), posMs, durMs, t.cast(), a.cast(), nowMs,
          q.cast(), queueIndex, listenDeltaMs, offsetMinutes, nums, key, 32);
      return [
        ret, nums[0], nums[1], nums[2], nums[3], nums[4], key.cast<Utf8>().toDartString(),
      ];
    } finally {
      malloc.free(p);
      malloc.free(t);
      malloc.free(a);
      malloc.free(q);
      calloc.free(nums);
      calloc.free(key);
    }
  }
}
