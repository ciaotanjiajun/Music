package com.rinagi.music

import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.MethodChannel

/// MainActivity 与前台媒体服务 / 悬浮歌词之间的回调桥：
/// 系统媒体控制（通知栏、锁屏、耳机键）产生的动作通过这里回传给 Dart。
object PlatformBridge {
    @Volatile
    var channel: MethodChannel? = null

    private val mainHandler = Handler(Looper.getMainLooper())

    fun sendMediaAction(action: Int, positionMs: Long = -1L) {
        val ch = channel ?: return
        val args = HashMap<String, Any>()
        args["action"] = action
        if (positionMs >= 0) args["position"] = positionMs
        mainHandler.post {
            try {
                ch.invokeMethod("mediaAction", args)
            } catch (_: Throwable) {
            }
        }
    }

    /// 把睡眠声音监测的归一化响度（0..1）推给 Dart 侧。
    fun sendSleepLevel(level: Double) {
        val ch = channel ?: return
        val args = HashMap<String, Any>()
        args["level"] = level
        mainHandler.post {
            try {
                ch.invokeMethod("sleepSoundLevel", args)
            } catch (_: Throwable) {
            }
        }
    }

    /// 通知 Dart 侧有新的待打开音频；实际路径由 takeIncomingAudio 原子取走，
    /// 即使这条即时通知早于 Dart 首帧注册 handler 丢失也不影响。
    fun sendIncomingReady() {
        val ch = channel ?: return
        mainHandler.post {
            try {
                ch.invokeMethod("incomingAudioReady", null)
            } catch (_: Throwable) {
            }
        }
    }
}