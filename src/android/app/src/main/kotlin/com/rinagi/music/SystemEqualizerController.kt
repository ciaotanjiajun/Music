package com.rinagi.music

import android.media.audiofx.Equalizer
import android.util.Log
import kotlin.math.log10

/**
 * Android 系统均衡器控制：把界面的 10 段增益映射到当前活动播放器真实音频
 * session 的 [Equalizer]。
 *
 * 约束：
 * - 只绑定 just_audio 活动 ExoPlayer 的 audioSessionId，绝不用 session 0 去
 *   影响其它应用的全局音频；
 * - 不同设备频段数不同（常见 5 段），按对数频率把 10 段增益插值到设备实际
 *   频段中心频率，不能丢弃低音或高音；
 * - dB 转原生毫贝（×100），并按 getBandLevelRange() 夹紧；
 * - 切 session / 关闭 / Activity 销毁时及时释放旧实例，避免泄漏与残留音效。
 */
class SystemEqualizerController {
    private var equalizer: Equalizer? = null
    private var boundSessionId: Int = 0

    @Synchronized
    fun apply(
        sessionId: Int,
        enabled: Boolean,
        gains: List<Int>,
        frequencies: List<Int>
    ): Map<String, Any?> {
        if (sessionId <= 0) {
            return failure(sessionId, "invalid sessionId=$sessionId")
        }
        try {
            // 会话变化：先关掉并释放旧 session 上的 Equalizer。
            if (boundSessionId != sessionId) {
                releaseLocked()
            }

            if (!enabled) {
                val eq = equalizer
                if (eq != null && boundSessionId == sessionId) {
                    eq.enabled = false
                    val bands = safeBandCount(eq)
                    val range = safeBandRange(eq)
                    val levels = readBandLevels(eq, bands)
                    Log.i(
                        TAG,
                        "eq disabled sessionId=$sessionId nativeBands=$bands " +
                            "levelsMb=$levels"
                    )
                    return successMap(
                        sessionId = sessionId,
                        nativeBandCount = bands,
                        minMb = range?.getOrNull(0)?.toInt() ?: 0,
                        maxMb = range?.getOrNull(1)?.toInt() ?: 0,
                        levels = levels,
                        detail = "disabled"
                    )
                }
                // 新 session 且当前关闭：不创建 Equalizer，旧实例已在上面释放。
                Log.i(TAG, "eq disabled (no active equalizer) sessionId=$sessionId")
                return successMap(
                    sessionId = sessionId,
                    nativeBandCount = 0,
                    minMb = 0,
                    maxMb = 0,
                    levels = emptyList(),
                    detail = "disabled"
                )
            }

            if (gains.isEmpty() || gains.size != frequencies.size) {
                throw IllegalArgumentException(
                    "gains/frequencies mismatch: ${gains.size}/${frequencies.size}"
                )
            }

            var eq = equalizer
            if (eq == null || boundSessionId != sessionId) {
                releaseLocked()
                eq = Equalizer(0, sessionId)
                equalizer = eq
                boundSessionId = sessionId
            }
            val activeEq = eq
                ?: throw UnsupportedOperationException("equalizer init failed")

            val bands = activeEq.numberOfBands.toInt()
            if (bands <= 0) {
                throw UnsupportedOperationException("device reports $bands equalizer bands")
            }
            val range = activeEq.bandLevelRange
            if (range == null || range.size < 2) {
                throw UnsupportedOperationException("device reports no band level range")
            }
            val minMb = range[0].toInt()
            val maxMb = range[1].toInt()
            val centersHz = ArrayList<Double>(bands)
            val appliedLevels = ArrayList<Int>(bands)
            for (b in 0 until bands) {
                val centerHz = activeEq.getCenterFreq(b.toShort()) / 1000.0
                centersHz.add(centerHz)
                val gainDb = interpolateLogFrequency(centerHz, frequencies, gains)
                val rawMb = Math.round(gainDb * 100.0).toInt()
                val levelMb = rawMb.coerceIn(minMb, maxMb)
                activeEq.setBandLevel(
                    b.toShort(),
                    levelMb.coerceIn(
                        Short.MIN_VALUE.toInt(),
                        Short.MAX_VALUE.toInt()
                    ).toShort()
                )
                appliedLevels.add(levelMb)
            }
            activeEq.enabled = true
            Log.i(
                TAG,
                "eq applied sessionId=$sessionId enabled=true nativeBands=$bands " +
                    "rangeMb=$minMb..$maxMb centersHz=$centersHz " +
                    "uiGainsDb=$gains levelsMb=$appliedLevels"
            )
            return successMap(
                sessionId = sessionId,
                nativeBandCount = bands,
                minMb = minMb,
                maxMb = maxMb,
                levels = appliedLevels,
                detail = "applied"
            )
        } catch (e: UnsupportedOperationException) {
            Log.w(TAG, "eq unsupported sessionId=$sessionId", e)
            safeReleaseAfterFailure()
            return failure(sessionId, e.message ?: e.javaClass.simpleName)
        } catch (e: RuntimeException) {
            Log.w(TAG, "eq failed sessionId=$sessionId", e)
            safeReleaseAfterFailure()
            return failure(sessionId, e.message ?: e.javaClass.simpleName)
        } catch (e: Throwable) {
            Log.w(TAG, "eq failed sessionId=$sessionId", e)
            safeReleaseAfterFailure()
            return failure(sessionId, e.message ?: e.javaClass.simpleName)
        }
    }

    /** 释放 Equalizer 并确保关闭效果，恢复原声。 */
    @Synchronized
    fun release() {
        releaseLocked()
    }

    private fun safeReleaseAfterFailure() {
        try {
            releaseLocked()
        } catch (_: Throwable) {
        }
    }

    private fun releaseLocked() {
        val eq = equalizer
        equalizer = null
        boundSessionId = 0
        if (eq != null) {
            try {
                eq.enabled = false
            } catch (_: Throwable) {
            }
            try {
                eq.release()
            } catch (_: Throwable) {
            }
            Log.i(TAG, "eq released")
        }
    }

    private fun safeBandCount(eq: Equalizer): Int =
        try {
            eq.numberOfBands.toInt().coerceAtLeast(0)
        } catch (_: Throwable) {
            0
        }

    private fun safeBandRange(eq: Equalizer): ShortArray? =
        try {
            eq.bandLevelRange
        } catch (_: Throwable) {
            null
        }

    private fun readBandLevels(eq: Equalizer, bands: Int): List<Int> {
        val out = ArrayList<Int>(bands)
        for (b in 0 until bands) {
            try {
                out.add(eq.getBandLevel(b.toShort()).toInt())
            } catch (_: Throwable) {
            }
        }
        return out
    }

    private fun successMap(
        sessionId: Int,
        nativeBandCount: Int,
        minMb: Int,
        maxMb: Int,
        levels: List<Int>,
        detail: String
    ): Map<String, Any?> {
        val out = HashMap<String, Any?>()
        out["ok"] = true
        out["sessionId"] = sessionId
        out["nativeBandCount"] = nativeBandCount
        out["minMb"] = minMb
        out["maxMb"] = maxMb
        out["bandLevels"] = levels
        out["detail"] = detail
        return out
    }

    private fun failure(sessionId: Int, detail: String): Map<String, Any?> {
        val out = HashMap<String, Any?>()
        out["ok"] = false
        out["error"] = "当前设备不支持系统均衡器"
        out["sessionId"] = sessionId
        out["nativeBandCount"] = 0
        out["minMb"] = 0
        out["maxMb"] = 0
        out["bandLevels"] = emptyList<Int>()
        out["detail"] = detail
        return out
    }

    companion object {
        private const val TAG = "MusicEqualizer"

        /**
         * 按对数频率把界面 10 段增益曲线插值到设备实际频段中心频率。
         * 低于最低界面频段沿用首段，高于最高界面频段沿用末段；中间在相邻
         * 两个界面频段之间按 log10(f) 线性插值。
         */
        internal fun interpolateLogFrequency(
            freqHz: Double,
            uiFreqs: List<Int>,
            gains: List<Int>
        ): Double {
            require(uiFreqs.isNotEmpty() && uiFreqs.size == gains.size)
            if (freqHz <= 0.0) return gains.first().toDouble()
            if (freqHz <= uiFreqs.first().toDouble()) return gains.first().toDouble()
            if (freqHz >= uiFreqs.last().toDouble()) return gains.last().toDouble()
            val lf = log10(freqHz)
            for (i in 0 until uiFreqs.size - 1) {
                val f0 = uiFreqs[i].toDouble()
                val f1 = uiFreqs[i + 1].toDouble()
                if (freqHz >= f0 && freqHz <= f1) {
                    val l0 = log10(f0)
                    val l1 = log10(f1)
                    val t = if (l1 == l0) 0.0 else (lf - l0) / (l1 - l0)
                    return gains[i] + (gains[i + 1] - gains[i]) * t
                }
            }
            return gains.last().toDouble()
        }
    }
}
