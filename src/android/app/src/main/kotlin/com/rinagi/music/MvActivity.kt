package com.rinagi.music

import android.app.Activity
import android.content.Context
import android.content.pm.ActivityInfo
import android.graphics.Color
import android.media.AudioManager
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.view.Gravity
import android.view.View
import android.view.WindowManager
import android.widget.FrameLayout
import android.widget.LinearLayout
import android.widget.MediaController
import android.widget.ProgressBar
import android.widget.TextView
import android.widget.Toast
import android.widget.VideoView

/**
 * 原生全屏 MV 播放页：横屏 VideoView + 媒体控制条 + 顶部返回/标题。
 * 不引入额外 Flutter 视频依赖；播放结束或关闭即返回播放页。
 */
class MvActivity : Activity() {
    private var videoView: VideoView? = null
    private var progress: ProgressBar? = null
    private var errorView: TextView? = null
    private var prepared = false
    private var resumePosition = 0
    private var audioManager: AudioManager? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        requestedOrientation = ActivityInfo.SCREEN_ORIENTATION_SENSOR_LANDSCAPE
        window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        enterImmersive()
        val url = intent.getStringExtra(EXTRA_URL).orEmpty()
        val title = intent.getStringExtra(EXTRA_TITLE).orEmpty()
        if (url.isBlank()) {
            finish()
            return
        }
        val root = FrameLayout(this).apply { setBackgroundColor(Color.BLACK) }
        val vv = VideoView(this)
        root.addView(vv, FrameLayout.LayoutParams(
            FrameLayout.LayoutParams.MATCH_PARENT,
            FrameLayout.LayoutParams.MATCH_PARENT,
            Gravity.CENTER
        ))
        videoView = vv

        val loading = ProgressBar(this).apply {
            isIndeterminate = true
        }
        val lp = FrameLayout.LayoutParams(48.dp(), 48.dp(), Gravity.CENTER)
        root.addView(loading, lp)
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

        // 顶部浮层：关闭按钮 + MV 标题；点击标题栏空白不拦截视频点击。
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
        vv.setOnPreparedListener { mp ->
            if (isFinishing || isDestroyed) return@setOnPreparedListener
            prepared = true
            loading.visibility = View.GONE
            mp.isLooping = false
            if (resumePosition > 0) {
                vv.seekTo(resumePosition)
            }
            vv.start()
        }
        vv.setOnErrorListener { _, what, extra ->
            prepared = false
            loading.visibility = View.GONE
            error.text = "MV 加载失败，请检查网络后重试\n($what / $extra)"
            error.visibility = View.VISIBLE
            Toast.makeText(this, "MV 播放失败", Toast.LENGTH_SHORT).show()
            true
        }
        vv.setOnCompletionListener { finish() }
        val controller = MediaController(this)
        controller.setAnchorView(vv)
        vv.setMediaController(controller)
        audioManager = getSystemService(Context.AUDIO_SERVICE) as? AudioManager
        @Suppress("DEPRECATION")
        audioManager?.requestAudioFocus(
            null,
            AudioManager.STREAM_MUSIC,
            AudioManager.AUDIOFOCUS_GAIN
        )
        vv.setVideoURI(Uri.parse(url))
        vv.requestFocus()
    }

    override fun onResume() {
        super.onResume()
        enterImmersive()
        if (prepared) {
            videoView?.seekTo(resumePosition)
            videoView?.start()
        }
    }

    override fun onPause() {
        if (prepared) {
            resumePosition = videoView?.currentPosition ?: 0
            videoView?.pause()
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
        videoView?.stopPlayback()
        videoView = null
        super.onDestroy()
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
    }
}