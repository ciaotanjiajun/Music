/// 音频效果桥：均衡器按平台分流。
///
/// - Windows / Linux：把纯规则生成的 mpv `af` 滤镜串写入底层播放器。
///   `just_audio` 不暴露底层 media_kit `Player`，所以工程在
///   `third_party\just_audio_media_kit` 维护了一个最小本地补丁版，新增
///   `JustAudioMediaKit.setMpvPropertyForAll` / `readMpvPropertyFromFirst`。
/// - Android：实际播放走 `just_audio` 的 ExoPlayer，不再调用 mpv 接口，
///   改走 `PlatformShell.applySystemEqualizer` → Kotlin `Equalizer`。
library;

import 'dart:io' show Platform;

import 'package:just_audio_media_kit/just_audio_media_kit.dart';

import '../framework/platform/platform_shell.dart';
import '../library/equalizer.dart';

class AudioEffects {
  AudioEffects._();

  /// Android 走系统 `android.media.audiofx.Equalizer`；桌面继续走 mpv。
  static bool get usesSystemEqualizer => Platform.isAndroid;

  /// 应用 mpv 均衡器滤镜串（空串=清空滤镜）；返回 mpv 回读到的 `af` 值，
  /// 失败返回 null。回读用于日志确认滤镜真的被 mpv 接受。
  static Future<String?> applyEqFilter(String filter) async {
    try {
      await JustAudioMediaKit.setMpvPropertyForAll('af', filter);
      final back = await JustAudioMediaKit.readMpvPropertyFromFirst('af');
      return back;
    } catch (_) {
      return null;
    }
  }

  /// 把当前开关与 10 段增益应用到 Android 活动播放器的音频 session。
  static Future<SystemEqualizerResult> applyAndroidEqualizer({
    required int sessionId,
    required bool enabled,
    required List<int> gains,
  }) {
    return PlatformShell.instance.applySystemEqualizer(
      sessionId: sessionId,
      enabled: enabled,
      gains: normalizeEqGains(gains),
      frequencies: kEqFrequencies,
    );
  }

  /// 退出时释放原生 Equalizer；失败不影响退出流程。
  static Future<void> releaseAndroidEqualizer() =>
      PlatformShell.instance.releaseSystemEqualizer();
}
