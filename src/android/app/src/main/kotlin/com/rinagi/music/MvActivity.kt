package com.rinagi.music

import android.app.Activity
import android.content.Context
import android.content.pm.ActivityInfo
import android.graphics.Color
import android.media.AudioManager
import android.media.MediaPlayer
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.view.Gravity
import android.view.SurfaceHolder
import android.view.SurfaceView
import android.view.View
import android.view.WindowManager
import android.widget.FrameLayout
import android.widget.LinearLayout
import android.widget.MediaController
import android.widget.ProgressBar
import android.widget.TextView
import android.widget.Toast

/**
 * 原生全屏 MV 播放页：横屏 SurfaceView + MediaPlayer + 媒体控制条 + 顶部返回/标题。
 *
 * 不用 VideoView 是因为它只接受裸 URI，没法给 HTTP 请求附加 Referer / User-Agent
 * 等请求头（B 站 CDN 必须带）；MediaPlayer.setDataSource(Context, Uri, headers)
 * 可以原样带上插件 mv.detail 返回的 headers。
 * 不引入额外 Flutter 视频依赖；播放结束或关闭即返回播放页。
 */
class MvActivity : Activity(), MediaController.MediaPlayerControl {
    private var mediaPlayer: MediaPlayer? = null
    private var surfaceView: SurfaceView? = null
    private var controller: MediaController? = null
    private var progress: ProgressBar? = null
    private var errorView: TextView? = null
    private var prepared = false
    private var surfaceReady = false
    private var resumePosition = 0
    private var pendingSeekOnce = false
    private var bufferedPercent = 0
    private var audioManager: AudioManager? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        requestedOrientation = ActivityInfo.SCREEN_ORIENTATION_SENSOR_LANDSCAPE
        window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        enterImmersive()
        val url = intent.getStringExtra(EXTRA_URL).orEmpty()
        val title = intent.getStringExtra(EXTRA_TITLE).orEmpty()
        val headers = readHeaders()
        if (url.isBlank()) {
            finish()
            return
        }
        val root = FrameLayout(this).apply { setBackgroundColor(Color.BLACK) }
        val sv = SurfaceView(this)
        root.addView(sv, FrameLayout.LayoutParams(
            FrameLayout.LayoutParams.MATCH_PARENT,
            FrameLayout.LayoutParams.MATCH_PARENT,
            Gravity.CENTER
        ))
        surfaceView = sv

        val loading = ProgressBar(this).apply {
            isIndeterminate = true
        }
        root.addView(loading, FrameLayout.LayoutParams(48.dp(), 48.dp(), Gravity.CENTER))
        progress = loading

        val error = TextView(this).apply {
            setTextColor(Color.WHITE)
            textSize = 14f
            gravity = Gravity.CENTER
            visibility = View.GONE
            setPadding(24.dp(), 0, 24.dp(), 0)
        }
        root.addView(error, FrameLayout.LayoutParams(
            FrameLayout.LayoutParams.MATCH_PARENT,
            FrameLayout.LayoutParams.WRAP_CONTENT,
            Gravity.CENTER
        ))
        errorView = error

        // 顶部浮层：关闭按钮 + MV 标题。
        val bar = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setBackgroundColor(Color.argb(96, 0, 0, 0))
            setPadding(8.dp(), 0, 12.dp(), 0)
        }
        val close = TextView(this).apply {
            text = "✕"
            setTextColor(Color.WHITE)
            textSize = 20f
            gravity = Gravity.CENTER
            setOnClickListener { finish() }
        }
        bar.addView(close, LinearLayout.LayoutParams(44.dp(), 44.dp()))
        val titleView = TextView(this).apply {
            text = title
            setTextColor(Color.WHITE)
            textSize = 15f
            maxLines = 1
            ellipsize = android.text.TextUtils.TruncateAt.END
        }
        bar.addView(titleView, LinearLayout.LayoutParams(0, 44.dp(), 1f))
        root.addView(bar, FrameLayout.LayoutParams(
            FrameLayout.LayoutParams.MATCH_PARENT,
            44.dp(),
            Gravity.TOP or Gravity.START
        ))

        setContentView(root)

        val mc = MediaController(this)
        mc.setMediaPlayer(this)
        mc.setAnchorView(sv)
        controller = mc

        audioManager = getSystemService(Context.AUDIO_SERVICE) as? AudioManager
        @Suppress("DEPRECATION")
        audioManager?.requestAudioFocus(
            null,
            AudioManager.STREAM_MUSIC,
            AudioManager.AUDIOFOCUS_GAIN
        )

        val mp = MediaPlayer()
        mediaPlayer = mp
        try {
            if (headers.isEmpty()) {
                mp.setDataSource(url)
            } else {
                mp.setDataSource(applicationContext, Uri.parse(url), headers)
            }
        } catch (e: Throwable) {
            showError("MV 加载失败，请检查网络后重试\n(${e.javaClass.simpleName})")
            return
        }
        @Suppress("DEPRECATION")
        mp.setAudioStreamType(AudioManager.STREAM_MUSIC)
        mp.setOnPreparedListener { player ->
            if (isFinishing || isDestroyed) return@setOnPreparedListener
            prepared = true
            loading.visibility = View.GONE
            player.isLooping = false
            attachSurfaceAndStart()
            if (mc.isShowing) mc.hide() else mc.show()
        }
        mp.setOnBufferingUpdateListener { _, percent ->
            bufferedPercent = percent
        }
        mp.setOnInfoListener { _, what, _ ->
            if (!prepared) return@setOnInfoListener false
            when (what) {
                MediaPlayer.MEDIA_INFO_BUFFERING_START -> loading.visibility = View.VISIBLE
                MediaPlayer.MEDIA_INFO_BUFFERING_END,
                MediaPlayer.MEDIA_INFO_VIDEO_RENDERING_START -> loading.visibility = View.GONE
            }
            false
        }
        mp.setOnErrorListener { _, what, extra ->
            prepared = false
            loading.visibility = View.GONE
            error.text = "MV 加载失败，请检查网络后重试\n($what / $extra)"
            error.visibility = View.VISIBLE
            Toast.makeText(this, "MV 播放失败", Toast.LENGTH_SHORT).show()
            true
        }
        mp.setOnCompletionListener { finish() }

        sv.holder.addCallback(object : SurfaceHolder.Callback {
            override fun surfaceCreated(holder: SurfaceHolder) {
                surfaceReady = true
                if (prepared) attachSurfaceAndStart()
            }

            override fun surfaceChanged(holder: SurfaceHolder, format: Int, width: Int, height: Int) {}

            override fun surfaceDestroyed(holder: SurfaceHolder) {
                surfaceReady = false
                val player = mediaPlayer ?: return
                if (prepared) {
                    resumePosition = try {
                        player.currentPosition
                    } catch (_: Throwable) {
                        resumePosition
                    }
                    pendingSeekOnce = true
                    try {
                        if (player.isPlaying) player.pause()
                    } catch (_: Throwable) {
                    }
                }
            }
        })
        sv.setOnClickListener {
            if (controller?.isShowing == true) controller?.hide() else controller?.show()
        }
        mp.prepareAsync()
    }

    /** 把 Surface 接到 MediaPlayer 并从断点继续；Surface 未就绪或尚未 prepared 时什么都不做。 */
    private fun attachSurfaceAndStart() {
        val mp = mediaPlayer ?: return
        val sv = surfaceView ?: return
        if (!prepared || !surfaceReady) return
        try {
            mp.setDisplay(sv.holder)
            if (pendingSeekOnce && resumePosition > 0) {
                mp.seekTo(resumePosition)
            }
            pendingSeekOnce = false
            if (!mp.isPlaying) mp.start()
        } catch (_: Throwable) {
        }
    }

    private fun showError(message: String) {
        progress?.visibility = View.GONE
        errorView?.text = message
        errorView?.visibility = View.VISIBLE
        Toast.makeText(this, "MV 播放失败", Toast.LENGTH_SHORT).show()
    }

    private fun readHeaders(): HashMap<String, String> {
        val out = HashMap<String, String>()
        val keys = intent.getStringArrayListExtra(EXTRA_HEADER_KEYS) ?: return out
        val values = intent.getStringArrayListExtra(EXTRA_HEADER_VALUES) ?: return out
        val n = minOf(keys.size, values.size)
        for (i in 0 until n) {
            val k = keys[i]?.trim().orEmpty()
            val v = values[i].orEmpty()
            if (k.isNotEmpty() && v.isNotEmpty()) out[k] = v
        }
        return out
    }

    override fun onResume() {
        super.onResume()
        enterImmersive()
        if (prepared && surfaceReady) attachSurfaceAndStart()
    }

    override fun onPause() {
        val mp = mediaPlayer
        if (mp != null && prepared) {
            resumePosition = try {
                mp.currentPosition
            } catch (_: Throwable) {
                resumePosition
            }
            pendingSeekOnce = true
            try {
                if (mp.isPlaying) mp.pause()
            } catch (_: Throwable) {
            }
        }
        super.onPause()
    }

    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        if (hasFocus) enterImmersive()
    }

    override fun onDestroy() {
        @Suppress("DEPRECATION")
        audioManager?.abandonAudioFocus(null)
        val mp = mediaPlayer
        mediaPlayer = null
        if (mp != null) {
            try {
                mp.stop()
            } catch (_: Throwable) {
            }
            try {
                mp.release()
            } catch (_: Throwable) {
            }
        }
        super.onDestroy()
    }

    // ---------------------------------------------------------------- MediaController.MediaPlayerControl

    override fun start() {
        try {
            if (prepared) mediaPlayer?.start()
        } catch (_: Throwable) {
        }
    }

    override fun pause() {
        try {
            if (prepared && mediaPlayer?.isPlaying == true) mediaPlayer?.pause()
        } catch (_: Throwable) {
        }
    }

    override fun getDuration(): Int = try {
        if (prepared) mediaPlayer?.duration ?: 0 else 0
    } catch (_: Throwable) {
        0
    }

    override fun getCurrentPosition(): Int = try {
        if (prepared) mediaPlayer?.currentPosition ?: 0 else 0
    } catch (_: Throwable) {
        0
    }

    override fun seekTo(pos: Int) {
        try {
            if (prepared) {
                mediaPlayer?.seekTo(pos)
                resumePosition = pos
            }
        } catch (_: Throwable) {
        }
    }

    override fun isPlaying(): Boolean = try {
        mediaPlayer?.isPlaying == true
    } catch (_: Throwable) {
        false
    }

    override fun getBufferPercentage(): Int = bufferedPercent

    override fun canPause(): Boolean = prepared

    override fun canSeekBackward(): Boolean = prepared

    override fun canSeekForward(): Boolean = prepared

    override fun getAudioSessionId(): Int = try {
        mediaPlayer?.audioSessionId ?: 0
    } catch (_: Throwable) {
        0
    }

    private fun enterImmersive() {
        @Suppress("DEPRECATION")
        window.decorView.systemUiVisibility =
            View.SYSTEM_UI_FLAG_IMMERSIVE_STICKY or
                View.SYSTEM_UI_FLAG_FULLSCREEN or
                View.SYSTEM_UI_FLAG_HIDE_NAVIGATION or
                View.SYSTEM_UI_FLAG_LAYOUT_STABLE or
                View.SYSTEM_UI_FLAG_LAYOUT_FULLSCREEN or
                View.SYSTEM_UI_FLAG_LAYOUT_HIDE_NAVIGATION
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            window.attributes = window.attributes.also {
                it.layoutInDisplayCutoutMode =
                    WindowManager.LayoutParams.LAYOUT_IN_DISPLAY_CUTOUT_MODE_SHORT_EDGES
            }
        }
    }

    private fun Int.dp(): Int =
        (this * resources.displayMetrics.density + 0.5f).toInt()

    companion object {
        const val EXTRA_URL = "url"
        const val EXTRA_TITLE = "title"
        const val EXTRA_HEADER_KEYS = "header_keys"
        const val EXTRA_HEADER_VALUES = "header_values"
    }
}