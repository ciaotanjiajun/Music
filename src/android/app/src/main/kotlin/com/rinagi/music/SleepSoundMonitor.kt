package com.rinagi.music

import android.content.Context
import android.media.AudioFormat
import android.media.AudioRecord
import android.media.MediaRecorder
import android.os.PowerManager
import java.lang.Thread.sleep
import kotlin.math.max
import kotlin.math.sqrt

/**
 * 智能关闭的睡眠声音采集：用麦克风读 16kHz 单声道 PCM，
 * 每 ~200ms 把归一化 RMS 响度推回 Dart（music/platform -> sleepSoundLevel）。
 *
 * 原生侧只负责「听」和报响度，是否入睡、如何调整定时由 Dart 的
 * SleepTimerController 统一判定，测试与桌面降级都不依赖 Android。
 */
object SleepSoundMonitor {
    private const val SAMPLE_RATE = 16000
    private const val EMIT_INTERVAL_MS = 180L

    @Volatile private var running = false
    private var record: AudioRecord? = null
    private var thread: Thread? = null
    private var wakeLock: PowerManager.WakeLock? = null

    @Synchronized
    fun start(ctx: Context): Boolean {
        stopLocked()
        return try {
            val minBuf = AudioRecord.getMinBufferSize(
                SAMPLE_RATE,
                AudioFormat.CHANNEL_IN_MONO,
                AudioFormat.ENCODING_PCM_16BIT
            )
            if (minBuf <= 0) return false
            val bufBytes = max(minBuf, 2048)
            val rec = AudioRecord(
                MediaRecorder.AudioSource.MIC,
                SAMPLE_RATE,
                AudioFormat.CHANNEL_IN_MONO,
                AudioFormat.ENCODING_PCM_16BIT,
                bufBytes * 2
            )
            if (rec.state != AudioRecord.STATE_INITIALIZED) {
                rec.release()
                return false
            }
            try {
                rec.startRecording()
            } catch (_: Throwable) {
                rec.release()
                return false
            }
            if (rec.recordingState != AudioRecord.RECORDSTATE_RECORDING) {
                rec.release()
                return false
            }
            record = rec
            running = true
            try {
                val pm = ctx.getSystemService(Context.POWER_SERVICE) as PowerManager
                val lock = pm.newWakeLock(
                    PowerManager.PARTIAL_WAKE_LOCK,
                    "music:sleep-sound"
                )
                lock.setReferenceCounted(false)
                lock.acquire(2 * 60 * 60 * 1000L)
                wakeLock = lock
            } catch (_: Throwable) {
            }
            val t = Thread({ loop(rec) }, "sleep-sound")
            t.isDaemon = true
            thread = t
            t.start()
            true
        } catch (_: Throwable) {
            stopLocked()
            false
        }
    }

    @Synchronized
    fun stop() {
        stopLocked()
    }

    private fun stopLocked() {
        running = false
        val t = thread
        thread = null
        val rec = record
        record = null
        if (rec != null) {
            try {
                rec.stop()
            } catch (_: Throwable) {
            }
            try {
                rec.release()
            } catch (_: Throwable) {
            }
        }
        val lock = wakeLock
        wakeLock = null
        if (lock != null) {
            try {
                if (lock.isHeld) lock.release()
            } catch (_: Throwable) {
            }
        }
        if (t != null && t !== Thread.currentThread()) {
            try {
                t.join(400)
            } catch (_: Throwable) {
            }
        }
    }

    private fun loop(rec: AudioRecord) {
        val samples = ShortArray(2048)
        var lastEmit = 0L
        var lastLevel = 0.0
        try {
            while (running) {
                val n = rec.read(samples, 0, samples.size)
                if (n <= 0) {
                    if (n < 0 && !running) break
                    sleep(40)
                    continue
                }
                var sum = 0.0
                for (i in 0 until n) {
                    val s = samples[i].toDouble() / 32768.0
                    sum += s * s
                }
                val rms = sqrt(sum / n)
                // 麦克风 RMS 的听觉区间大致在 0.0005..0.4，做一次软归一化。
                val level = (rms / 0.32).coerceIn(0.0, 1.0).toFloat()
                lastLevel = if (lastLevel <= 0.0) {
                    level.toDouble()
                } else {
                    lastLevel * 0.65 + level * 0.35
                }
                val now = System.currentTimeMillis()
                if (now - lastEmit >= EMIT_INTERVAL_MS) {
                    lastEmit = now
                    PlatformBridge.sendSleepLevel(lastLevel)
                }
            }
        } catch (_: Throwable) {
        } finally {
            if (running) {
                running = false
            }
        }
    }
}