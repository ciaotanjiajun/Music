/// 音频效果桥（续79）：把纯规则生成的 mpv `af` 滤镜串写入底层播放器。
///
/// `just_audio` 不暴露底层 media_kit `Player`，所以工程在
/// `third_party\just_audio_media_kit` 维护了一个最小本地补丁版，新增
/// `JustAudioMediaKit.setMpvPropertyForAll` / `readMpvPropertyFromFirst`。
library;

import 'package:just_audio_media_kit/just_audio_media_kit.dart';

class AudioEffects {
  AudioEffects._();

  /// 应用均衡器滤镜串（空串=清空滤镜）；返回 mpv 回读到的 `af` 值，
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
}