package com.example.cloud_player

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.ServiceInfo
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.media.AudioAttributes
import android.media.AudioFocusRequest
import android.media.AudioManager
import android.media.MediaMetadata
import android.media.session.MediaSession
import android.media.session.PlaybackState
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import kotlin.math.max
import kotlin.math.min

/**
 * Android 系统媒体会话（MediaSession + MediaStyle 通知 + 前台服务 + 音频焦点）。
 *
 * 所有状态由 Flutter 侧通过 MainActivity 的 MethodChannel 推过来；系统通知栏、
 * 锁屏、耳机线控、蓝牙按键以及 Android 13+ 的媒体输出切换都走标准 MediaSession，
 * 控制动作再通过 MediaChannel 回传给 Dart 的 PlayerController 执行。
 */
class PlaybackMediaService : Service() {
    companion object {
        const val ACTION_UPDATE = "com.example.cloud_player.action.MEDIA_UPDATE"
        const val ACTION_POSITION = "com.example.cloud_player.action.MEDIA_POSITION"
        const val ACTION_TOGGLE = "com.example.cloud_player.action.MEDIA_TOGGLE"
        const val ACTION_PLAY = "com.example.cloud_player.action.MEDIA_PLAY"
        const val ACTION_PAUSE = "com.example.cloud_player.action.MEDIA_PAUSE"
        const val ACTION_NEXT = "com.example.cloud_player.action.MEDIA_NEXT"
        const val ACTION_PREV = "com.example.cloud_player.action.MEDIA_PREV"
        const val ACTION_STOP = "com.example.cloud_player.action.MEDIA_STOP"
        const val ACTION_DISMISS = "com.example.cloud_player.action.MEDIA_DISMISS"

        private const val CHANNEL_ID = "music_playback"
        private const val NOTIFICATION_ID = 4201

        @Volatile var initialized = false
        @Volatile var title = ""
        @Volatile var artist = ""
        @Volatile var album = ""
        @Volatile var durationMs = 0L
        @Volatile var coverUrl = ""
        @Volatile var artwork: Bitmap? = null
        @Volatile var playing = false
        @Volatile var positionMs = 0L
        @Volatile var active = false

        @Volatile private var service: PlaybackMediaService? = null
        private val mainHandler = Handler(Looper.getMainLooper())

        fun init() {
            initialized = true
        }

        fun updateMeta(ctx: Context, t: String, a: String, al: String, dur: Long, cover: String) {
            if (!initialized) initialized = true
            title = t
            artist = a
            album = al
            durationMs = max(0L, dur)
            coverUrl = cover
            active = true
            startAction(ctx, ACTION_UPDATE)
        }

        fun updateStatus(ctx: Context, isPlaying: Boolean) {
            if (!initialized) initialized = true
            playing = isPlaying
            active = true
            startAction(ctx, ACTION_UPDATE)
        }

        fun updatePosition(ctx: Context, pos: Long, dur: Long) {
            positionMs = max(0L, pos)
            if (dur > 0) durationMs = dur
            val s = service ?: return
            if (!active) return
            // Service 已在运行：走后台 startService 更新 MediaSession 的进度状态即可，
            // 不必每秒重建通知。用 startService 而不是 startForegroundService 避免
            // 每秒触发一次前台服务启动限制。
            try {
                val i = Intent(ctx, PlaybackMediaService::class.java).setAction(ACTION_POSITION)
                ctx.startService(i)
            } catch (_: Throwable) {
                mainHandler.post { s.updatePlaybackStateOnly() }
            }
        }

        fun updateThumb(ctx: Context, bytes: ByteArray) {
            Thread {
                val bmp = decodeArtwork(bytes)
                if (bmp == null) return@Thread
                artwork = bmp
                if (initialized && active) startAction(ctx, ACTION_UPDATE)
            }.start()
        }

        fun refresh(ctx: Context) {
            if (!initialized) return
            active = true
            startAction(ctx, ACTION_UPDATE)
        }

        fun shutdown(ctx: Context) {
            initialized = false
            active = false
            playing = false
            artwork = null
            title = ""
            artist = ""
            album = ""
            durationMs = 0L
            positionMs = 0L
            val s = service
            service = null
            if (s != null) {
                mainHandler.post { s.shutdownNow() }
            }
            try {
                ctx.stopService(Intent(ctx, PlaybackMediaService::class.java))
            } catch (_: Throwable) {
            }
        }

        private fun startAction(ctx: Context, action: String) {
            val i = Intent(ctx, PlaybackMediaService::class.java).setAction(action)
            try {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                    ctx.startForegroundService(i)
                } else {
                    ctx.startService(i)
                }
            } catch (_: Throwable) {
                try {
                    ctx.startService(i)
                } catch (_: Throwable) {
                }
            }
        }

        private fun decodeArtwork(bytes: ByteArray): Bitmap? {
            if (bytes.isEmpty()) return null
            return try {
                val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
                BitmapFactory.decodeByteArray(bytes, 0, bytes.size, bounds)
                var sample = 1
                val maxSide = max(bounds.outWidth, bounds.outHeight)
                while (maxSide / sample > 640) sample *= 2
                val opts = BitmapFactory.Options().apply { inSampleSize = sample }
                BitmapFactory.decodeByteArray(bytes, 0, bytes.size, opts)
            } catch (_: Throwable) {
                null
            }
        }
    }

    private lateinit var session: MediaSession
    private lateinit var audioManager: AudioManager
    private var audioFocusRequest: AudioFocusRequest? = null
    private var hasAudioFocus = false
    private var focusTransient = false
    private var resumeAfterFocusGain = false
    private var foregroundStarted = false

    private val focusListener = AudioManager.OnAudioFocusChangeListener { change ->
        when (change) {
            AudioManager.AUDIOFOCUS_GAIN -> {
                focusTransient = false
                if (resumeAfterFocusGain) {
                    resumeAfterFocusGain = false
                    PlatformBridge.sendMediaAction(2)
                }
            }
            AudioManager.AUDIOFOCUS_LOSS_TRANSIENT,
            AudioManager.AUDIOFOCUS_LOSS_TRANSIENT_CAN_DUCK -> {
                if (playing) {
                    focusTransient = true
                    resumeAfterFocusGain = true
                    PlatformBridge.sendMediaAction(3)
                }
            }
            AudioManager.AUDIOFOCUS_LOSS -> {
                focusTransient = false
                resumeAfterFocusGain = false
                if (playing) PlatformBridge.sendMediaAction(3)
                abandonFocus()
            }
        }
    }

    private val noisyReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context?, intent: Intent?) {
            if (intent?.action == AudioManager.ACTION_AUDIO_BECOMING_NOISY && playing) {
                PlatformBridge.sendMediaAction(3)
            }
        }
    }

    override fun onCreate() {
        super.onCreate()
        service = this
        audioManager = getSystemService(Context.AUDIO_SERVICE) as AudioManager
        createNotificationChannel()
        session = MediaSession(this, "MusicSession").apply {
            setFlags(
                MediaSession.FLAG_HANDLES_MEDIA_BUTTONS or
                    MediaSession.FLAG_HANDLES_TRANSPORT_CONTROLS
            )
            setCallback(object : MediaSession.Callback() {
                override fun onPlay() {
                    PlatformBridge.sendMediaAction(2)
                }

                override fun onPause() {
                    PlatformBridge.sendMediaAction(3)
                }

                override fun onSkipToNext() {
                    PlatformBridge.sendMediaAction(4)
                }

                override fun onSkipToPrevious() {
                    PlatformBridge.sendMediaAction(5)
                }

                override fun onStop() {
                    PlatformBridge.sendMediaAction(6)
                }

                override fun onSeekTo(pos: Long) {
                    PlatformBridge.sendMediaAction(9, max(0L, pos))
                }
            })
            isActive = true
        }
        val filter = IntentFilter(AudioManager.ACTION_AUDIO_BECOMING_NOISY)
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                registerReceiver(noisyReceiver, filter, Context.RECEIVER_NOT_EXPORTED)
            } else {
                registerReceiver(noisyReceiver, filter)
            }
        } catch (_: Throwable) {
        }
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        when (intent?.action) {
            ACTION_UPDATE -> {
                if (!initialized) {
                    stopSelf()
                    return START_NOT_STICKY
                }
                active = true
                ensureForeground()
                updateSession(updateNotification = true)
                if (playing) {
                    requestFocusIfNeeded()
                } else if (!focusTransient && !resumeAfterFocusGain) {
                    abandonFocus()
                }
                return START_STICKY
            }
            ACTION_POSITION -> {
                updatePlaybackStateOnly()
                return START_STICKY
            }
            ACTION_TOGGLE -> PlatformBridge.sendMediaAction(1)
            ACTION_PLAY -> PlatformBridge.sendMediaAction(2)
            ACTION_PAUSE -> PlatformBridge.sendMediaAction(3)
            ACTION_PREV -> PlatformBridge.sendMediaAction(5)
            ACTION_NEXT -> PlatformBridge.sendMediaAction(4)
            ACTION_STOP -> PlatformBridge.sendMediaAction(6)
            ACTION_DISMISS -> {
                dismissNotification()
                return START_NOT_STICKY
            }
            else -> {
                if (!initialized) {
                    stopSelf()
                    return START_NOT_STICKY
                }
                ensureForeground()
                updateSession(updateNotification = true)
            }
        }
        return START_STICKY
    }

    override fun onDestroy() {
        try {
            unregisterReceiver(noisyReceiver)
        } catch (_: Throwable) {
        }
        abandonFocus()
        try {
            session.isActive = false
            session.release()
        } catch (_: Throwable) {
        }
        if (service === this) service = null
        super.onDestroy()
    }

    fun updatePlaybackStateOnly() {
        updateSession(updateNotification = false)
    }

    fun shutdownNow() {
        dismissNotification()
        stopSelf()
    }

    private fun createNotificationChannel() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val nm = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        if (nm.getNotificationChannel(CHANNEL_ID) != null) return
        val ch = NotificationChannel(
            CHANNEL_ID,
            "播放控制",
            NotificationManager.IMPORTANCE_LOW
        ).apply {
            description = "显示正在播放的歌曲，并提供播放、暂停、切歌控制"
            setShowBadge(false)
            lockscreenVisibility = Notification.VISIBILITY_PUBLIC
            enableVibration(false)
            setSound(null, null)
        }
        nm.createNotificationChannel(ch)
    }

    private fun ensureForeground() {
        val notification = buildNotification()
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            startForeground(
                NOTIFICATION_ID,
                notification,
                ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PLAYBACK
            )
        } else {
            startForeground(NOTIFICATION_ID, notification)
        }
        foregroundStarted = true
    }

    private fun updateSession(updateNotification: Boolean) {
        val metadata = MediaMetadata.Builder()
            .putString(MediaMetadata.METADATA_KEY_TITLE, title.ifEmpty { "未知歌曲" })
            .putString(MediaMetadata.METADATA_KEY_ARTIST, artist)
            .putString(MediaMetadata.METADATA_KEY_ALBUM, album)
            .putLong(MediaMetadata.METADATA_KEY_DURATION, durationMs)
            .apply {
                artwork?.let {
                    putBitmap(MediaMetadata.METADATA_KEY_ART, it)
                    putBitmap(MediaMetadata.METADATA_KEY_ALBUM_ART, it)
                }
            }
            .build()
        session.setMetadata(metadata)
        session.setPlaybackState(buildPlaybackState())
        if (updateNotification) {
            val nm = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
            nm.notify(NOTIFICATION_ID, buildNotification())
        }
    }

    private fun buildPlaybackState(): PlaybackState {
        var actions = PlaybackState.ACTION_PLAY or
            PlaybackState.ACTION_PAUSE or
            PlaybackState.ACTION_PLAY_PAUSE or
            PlaybackState.ACTION_SKIP_TO_NEXT or
            PlaybackState.ACTION_SKIP_TO_PREVIOUS or
            PlaybackState.ACTION_STOP
        if (durationMs > 0) actions = actions or PlaybackState.ACTION_SEEK_TO
        val state = if (playing) PlaybackState.STATE_PLAYING else PlaybackState.STATE_PAUSED
        val pos = if (durationMs > 0) min(positionMs, durationMs) else positionMs
        return PlaybackState.Builder()
            .setActions(actions)
            .setState(state, max(0L, pos), if (playing) 1f else 0f)
            .build()
    }

    private fun buildNotification(): Notification {
        val nm = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            createNotificationChannel()
            if (nm.getNotificationChannel(CHANNEL_ID) == null) createNotificationChannel()
        }
        val contentIntent = PendingIntent.getActivity(
            this,
            100,
            Intent(this, MainActivity::class.java).apply {
                flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
            },
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )
        val prevIntent = controlIntent(ACTION_PREV, 101)
        val toggleIntent = controlIntent(ACTION_TOGGLE, 102)
        val nextIntent = controlIntent(ACTION_NEXT, 103)
        val dismissIntent = controlIntent(ACTION_DISMISS, 104)
        val playPauseIcon =
            if (playing) R.drawable.ic_stat_pause else R.drawable.ic_stat_play
        val playPauseLabel = if (playing) "暂停" else "播放"

        val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Notification.Builder(this, CHANNEL_ID)
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(this)
        }
        builder
            .setSmallIcon(R.drawable.ic_stat_music)
            .setContentTitle(title.ifEmpty { "未知歌曲" })
            .setContentText(
                when {
                    artist.isNotEmpty() && album.isNotEmpty() -> "$artist · $album"
                    artist.isNotEmpty() -> artist
                    album.isNotEmpty() -> album
                    else -> "音乐"
                }
            )
            .setContentIntent(contentIntent)
            .setDeleteIntent(dismissIntent)
            .setVisibility(Notification.VISIBILITY_PUBLIC)
            .setOnlyAlertOnce(true)
            .setShowWhen(false)
            .setOngoing(playing)
            .setAutoCancel(false)
            .setLargeIcon(artwork)
            .addAction(
                Notification.Action.Builder(
                    android.graphics.drawable.Icon.createWithResource(
                        this,
                        R.drawable.ic_stat_prev
                    ),
                    "上一首",
                    prevIntent
                ).build()
            )
            .addAction(
                Notification.Action.Builder(
                    android.graphics.drawable.Icon.createWithResource(this, playPauseIcon),
                    playPauseLabel,
                    toggleIntent
                ).build()
            )
            .addAction(
                Notification.Action.Builder(
                    android.graphics.drawable.Icon.createWithResource(
                        this,
                        R.drawable.ic_stat_next
                    ),
                    "下一首",
                    nextIntent
                ).build()
            )
            .setStyle(
                Notification.MediaStyle()
                    .setMediaSession(session.sessionToken)
                    .setShowActionsInCompactView(0, 1, 2)
            )
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            builder.setForegroundServiceBehavior(Notification.FOREGROUND_SERVICE_IMMEDIATE)
        }
        return builder.build()
    }

    private fun controlIntent(action: String, requestCode: Int): PendingIntent {
        val intent = Intent(this, PlaybackMediaService::class.java).setAction(action)
        return PendingIntent.getService(
            this,
            requestCode,
            intent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )
    }

    private fun dismissNotification() {
        val nm = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        nm.cancel(NOTIFICATION_ID)
        if (foregroundStarted) {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
                stopForeground(STOP_FOREGROUND_REMOVE)
            } else {
                @Suppress("DEPRECATION")
                stopForeground(true)
            }
            foregroundStarted = false
        }
        active = false
        stopSelf()
    }

    private fun requestFocusIfNeeded() {
        if (hasAudioFocus) return
        val attrs = AudioAttributes.Builder()
            .setUsage(AudioAttributes.USAGE_MEDIA)
            .setContentType(AudioAttributes.CONTENT_TYPE_MUSIC)
            .build()
        val res = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val req = audioFocusRequest ?: AudioFocusRequest.Builder(
                AudioManager.AUDIOFOCUS_GAIN
            )
                .setAudioAttributes(attrs)
                .setWillPauseWhenDucked(true)
                .setOnAudioFocusChangeListener(focusListener)
                .build().also { audioFocusRequest = it }
            audioManager.requestAudioFocus(req)
        } else {
            @Suppress("DEPRECATION")
            audioManager.requestAudioFocus(
                focusListener,
                AudioManager.STREAM_MUSIC,
                AudioManager.AUDIOFOCUS_GAIN
            )
        }
        hasAudioFocus = (res == AudioManager.AUDIOFOCUS_REQUEST_GRANTED)
        if (!hasAudioFocus) {
            // 系统拒绝音频焦点时直接让 Flutter 侧暂停，避免和别的音频同时响。
            PlatformBridge.sendMediaAction(3)
        }
    }

    private fun abandonFocus() {
        if (!hasAudioFocus) return
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            audioFocusRequest?.let { audioManager.abandonAudioFocusRequest(it) }
        } else {
            @Suppress("DEPRECATION")
            audioManager.abandonAudioFocus(focusListener)
        }
        hasAudioFocus = false
    }
}