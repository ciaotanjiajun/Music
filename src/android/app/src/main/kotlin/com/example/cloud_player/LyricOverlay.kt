package com.example.cloud_player

import android.content.Context
import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.PixelFormat
import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import android.os.Build
import android.provider.Settings
import android.text.TextPaint
import android.text.TextUtils
import android.util.TypedValue
import android.view.Gravity
import android.view.MotionEvent
import android.view.View
import android.view.WindowManager
import android.widget.LinearLayout
import android.widget.TextView
import kotlin.math.abs
import kotlin.math.ceil
import kotlin.math.max
import kotlin.math.min

/**
 * Android 系统悬浮歌词：用 TYPE_APPLICATION_OVERLAY 画一张可拖动的胶囊卡片，
 * 主行是卡拉 OK 双色进度（已唱高亮 / 未唱底色），副行显示译文或歌手。
 *
 * 不依赖任何第三方库；配置（字号/透明度/副行/样式/粗细/颜色）全部由 Flutter
 * 侧通过 music/platform 通道实时推过来。位置拖动后保存在本地 SharedPreferences。
 */
object LyricOverlay {
    private const val PREFS = "music_float_lyric"

    private var appContext: Context? = null
    private var windowManager: WindowManager? = null
    private var card: LinearLayout? = null
    private var lineView: KaraokeLineView? = null
    private var subView: TextView? = null
    private var params: WindowManager.LayoutParams? = null
    private var shown = false

    private var fontSize = 22
    private var opacity = 100
    private var showSub = true
    private var style = 1
    private var weight = 2

    private var baseColor = 0xFFFFFFFF.toInt()
    private var hiColor = 0xFFD0BCFF.toInt()
    private var subColor = 0xFFCAC4D0.toInt()

    private var lastMain = ""
    private var lastSub = ""
    private var lastProgress = 0f

    fun show(ctx: Context, x: Int, y: Int, w: Int, h: Int): Boolean {
        appContext = ctx.applicationContext
        val app = appContext ?: return false
        if (!Settings.canDrawOverlays(app)) return false
        val wm = app.getSystemService(Context.WINDOW_SERVICE) as WindowManager
        windowManager = wm

        if (shown && card != null) {
            applyPosition(x, y)
            applyConfig()
            return true
        }

        val dm = app.resources.displayMetrics
        val density = dm.density
        val cardWidth = min(dm.widthPixels - dp(app, 24), dp(app, 460)).coerceAtLeast(dp(app, 220))

        val root = LinearLayout(app).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(dp(app, 18), dp(app, 11), dp(app, 18), dp(app, 11))
            background = GradientDrawable().apply {
                cornerRadius = dp(app, 22).toFloat()
                setColor(0xE6111114.toInt())
            }
        }
        val line = KaraokeLineView(app)
        root.addView(
            line,
            LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.MATCH_PARENT,
                LinearLayout.LayoutParams.WRAP_CONTENT
            )
        )
        val sub = TextView(app).apply {
            maxLines = 1
            ellipsize = TextUtils.TruncateAt.END
            includeFontPadding = false
        }
        root.addView(
            sub,
            LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.MATCH_PARENT,
                LinearLayout.LayoutParams.WRAP_CONTENT
            ).apply { topMargin = dp(app, 4) }
        )

        val lp = WindowManager.LayoutParams().apply {
            this.width = cardWidth
            this.height = WindowManager.LayoutParams.WRAP_CONTENT
            type = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                WindowManager.LayoutParams.TYPE_APPLICATION_OVERLAY
            } else {
                @Suppress("DEPRECATION")
                WindowManager.LayoutParams.TYPE_PHONE
            }
            flags = WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or
                WindowManager.LayoutParams.FLAG_LAYOUT_NO_LIMITS
            format = PixelFormat.TRANSLUCENT
            gravity = Gravity.TOP or Gravity.START
        }

        // 位置：优先用 Flutter 传来的保存坐标；没有则用本地拖动坐标；再没有就顶部居中。
        val prefs = app.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        val savedX = prefs.getInt("x", Int.MIN_VALUE)
        val savedY = prefs.getInt("y", Int.MIN_VALUE)
        var px = when {
            x >= 0 -> x
            savedX != Int.MIN_VALUE -> savedX
            else -> (dm.widthPixels - cardWidth) / 2
        }
        var py = when {
            y >= 0 -> y
            savedY != Int.MIN_VALUE -> savedY
            else -> dp(app, 72)
        }
        px = px.coerceIn(0, max(0, dm.widthPixels - cardWidth))
        py = py.coerceIn(0, max(0, dm.heightPixels - dp(app, 96)))
        lp.x = px
        lp.y = py

        root.setOnTouchListener(object : View.OnTouchListener {
            private var downRawX = 0f
            private var downRawY = 0f
            private var startX = 0
            private var startY = 0
            private var moved = false

            override fun onTouch(v: View, event: MotionEvent): Boolean {
                when (event.actionMasked) {
                    MotionEvent.ACTION_DOWN -> {
                        downRawX = event.rawX
                        downRawY = event.rawY
                        startX = lp.x
                        startY = lp.y
                        moved = false
                        return true
                    }
                    MotionEvent.ACTION_MOVE -> {
                        val dx = event.rawX - downRawX
                        val dy = event.rawY - downRawY
                        if (abs(dx) > dp(app, 3) || abs(dy) > dp(app, 3)) moved = true
                        val metrics = app.resources.displayMetrics
                        val maxX = max(0, metrics.widthPixels - lp.width)
                        val viewH = if (v.height > 0) v.height else dp(app, 72)
                        val maxY = max(0, metrics.heightPixels - viewH)
                        lp.x = (startX + dx).toInt().coerceIn(0, maxX)
                        lp.y = (startY + dy).toInt().coerceIn(0, maxY)
                        try {
                            wm.updateViewLayout(root, lp)
                        } catch (_: Throwable) {
                        }
                        return true
                    }
                    MotionEvent.ACTION_UP, MotionEvent.ACTION_CANCEL -> {
                        if (moved) {
                            prefs.edit().putInt("x", lp.x).putInt("y", lp.y).apply()
                        }
                        return true
                    }
                }
                return false
            }
        })

        try {
            wm.addView(root, lp)
        } catch (_: Throwable) {
            return false
        }
        card = root
        lineView = line
        subView = sub
        params = lp
        shown = true
        applyConfig()
        update(lastMain, lastSub, lastProgress)
        return true
    }

    fun update(main: String, sub: String, progress: Float) {
        lastMain = main
        lastSub = sub
        lastProgress = progress.coerceIn(0f, 1f)
        if (!shown) return
        lineView?.setLine(lastMain, lastProgress)
        val sv = subView ?: return
        val visibleSub = showSub && style != 0 && lastSub.isNotEmpty()
        sv.visibility = if (visibleSub) View.VISIBLE else View.GONE
        if (visibleSub) sv.text = lastSub
    }

    fun setPosition(x: Int, y: Int) {
        applyPosition(x, y)
    }

    private fun applyPosition(x: Int, y: Int) {
        val app = appContext ?: return
        val lp = params ?: return
        val wm = windowManager ?: return
        if (x < 0 && y < 0) return
        val dm = app.resources.displayMetrics
        val viewH = if (card?.height ?: 0 > 0) card!!.height else dp(app, 72)
        lp.x = x.coerceIn(0, max(0, dm.widthPixels - lp.width))
        lp.y = y.coerceIn(0, max(0, dm.heightPixels - viewH))
        try {
            card?.let { wm.updateViewLayout(it, lp) }
        } catch (_: Throwable) {
        }
    }

    fun setConfig(
        fontSize: Int,
        opacity: Int,
        showSub: Boolean,
        style: Int,
        weight: Int
    ) {
        this.fontSize = fontSize.coerceIn(12, 72)
        this.opacity = opacity.coerceIn(10, 100)
        this.showSub = showSub
        this.style = style.coerceIn(0, 2)
        this.weight = weight.coerceIn(0, 4)
        applyConfig()
    }

    fun setColors(base: Int, hi: Int, sub: Int) {
        baseColor = base
        hiColor = hi
        subColor = sub
        applyConfig()
    }

    private fun applyConfig() {
        val app = appContext ?: return
        val root = card ?: return
        val line = lineView ?: return
        val sub = subView ?: return
        root.alpha = opacity / 100f

        val scale = when (style) {
            2 -> 1.25f
            0 -> 1.05f
            else -> 1.0f
        }
        val mainSp = fontSize * scale
        val bold = weight >= 2
        line.setStyle(mainSp, bold, baseColor, hiColor)
        line.setLine(lastMain, lastProgress)

        val visibleSub = showSub && style != 0 && lastSub.isNotEmpty()
        sub.visibility = if (visibleSub) View.VISIBLE else View.GONE
        if (visibleSub) {
            sub.text = lastSub
            sub.setTextSize(TypedValue.COMPLEX_UNIT_SP, max(11f, fontSize * 0.62f))
            sub.setTextColor(subColor)
            sub.typeface = if (weight >= 3) Typeface.DEFAULT_BOLD else Typeface.DEFAULT
        }
    }

    fun hide() {
        val wm = windowManager
        val root = card
        if (root != null && wm != null) {
            try {
                wm.removeView(root)
            } catch (_: Throwable) {
            }
        }
        card = null
        lineView = null
        subView = null
        params = null
        shown = false
    }

    private fun dp(ctx: Context, v: Int): Int =
        TypedValue.applyDimension(
            TypedValue.COMPLEX_UNIT_DIP,
            v.toFloat(),
            ctx.resources.displayMetrics
        ).toInt()
}

/** 单行卡拉 OK 歌词：底层画未唱底色，按 progress 裁剪绘制高亮色。 */
class KaraokeLineView(context: Context) : View(context) {
    private val basePaint = TextPaint(Paint.ANTI_ALIAS_FLAG)
    private val hiPaint = TextPaint(Paint.ANTI_ALIAS_FLAG)
    private var rawText = ""
    private var displayText: CharSequence = ""
    private var progress = 0f
    private var textSizePx = 22f * context.resources.displayMetrics.scaledDensity

    init {
        updatePaints()
    }

    private fun updatePaints() {
        basePaint.textSize = textSizePx
        hiPaint.textSize = textSizePx
        val tf = Typeface.create(
            Typeface.DEFAULT,
            if (bold) Typeface.BOLD else Typeface.NORMAL
        )
        basePaint.typeface = tf
        hiPaint.typeface = tf
    }

    private var bold = false

    fun setStyle(sizeSp: Float, isBold: Boolean, baseColor: Int, hiColor: Int) {
        val px = sizeSp * context.resources.displayMetrics.scaledDensity
        val changed = px != textSizePx || isBold != bold
        textSizePx = px
        bold = isBold
        basePaint.color = baseColor
        hiPaint.color = hiColor
        updatePaints()
        if (changed) {
            reEllipsize(width.coerceAtLeast(1))
            requestLayout()
        }
        invalidate()
    }

    fun setLine(text: String, p: Float) {
        val newProgress = p.coerceIn(0f, 1f)
        val textChanged = text != rawText
        rawText = text
        if (textChanged) {
            reEllipsize(width.coerceAtLeast(1))
            requestLayout()
        }
        if (textChanged || abs(newProgress - progress) > 0.002f) {
            progress = newProgress
            invalidate()
        }
    }

    private fun reEllipsize(maxWidth: Int) {
        displayText = if (rawText.isEmpty()) {
            ""
        } else {
            TextUtils.ellipsize(
                rawText,
                basePaint,
                maxWidth.toFloat().coerceAtLeast(1f),
                TextUtils.TruncateAt.END
            )
        }
    }

    override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
        val w = MeasureSpec.getSize(widthMeasureSpec)
        val widthMode = MeasureSpec.getMode(widthMeasureSpec)
        val measuredW = if (widthMode == MeasureSpec.UNSPECIFIED) 400 else w
        reEllipsize(measuredW)
        val fm = basePaint.fontMetrics
        val textH = ceil((fm.descent - fm.ascent).toDouble()).toInt()
        val pad = (4 * context.resources.displayMetrics.density).toInt()
        setMeasuredDimension(measuredW, textH + pad)
    }

    override fun onDraw(canvas: Canvas) {
        super.onDraw(canvas)
        if (displayText.isEmpty()) return
        val fm = basePaint.fontMetrics
        val baseline = -fm.ascent
        canvas.drawText(displayText, 0, displayText.length, 0f, baseline, basePaint)
        if (progress > 0f) {
            val textW = basePaint.measureText(displayText, 0, displayText.length)
            val clipW = textW * progress
            canvas.save()
            canvas.clipRect(0f, 0f, clipW, height.toFloat())
            canvas.drawText(displayText, 0, displayText.length, 0f, baseline, hiPaint)
            canvas.restore()
        }
    }
}