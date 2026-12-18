package com.rinagi.music

import android.content.Context
import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.PixelFormat
import android.graphics.Rect
import android.graphics.Typeface
import android.os.Build
import android.provider.Settings
import android.text.TextPaint
import android.text.TextUtils
import android.util.TypedValue
import android.view.Gravity
import android.view.MotionEvent
import android.view.View
import android.view.WindowInsets
import android.view.WindowManager
import android.widget.LinearLayout
import android.widget.TextView
import kotlin.math.abs
import kotlin.math.ceil
import kotlin.math.max
import kotlin.math.min

/**
 * Android 系统悬浮歌词：TYPE_APPLICATION_OVERLAY 下的纯透明悬浮字幕，
 * 与 Windows 桌面版保持同一套视觉：无底框、文字居中、逐字卡拉 OK 双色进度，
 * 拖动时靠近左右/上下边缘或水平/垂直中线自动吸附。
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
    private var locked = false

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

        val bounds = workBounds(app, wm)
        val cardWidth = min(
            max(dp(app, 220), bounds.width() - dp(app, 24)),
            dp(app, 460)
        )
        val root = LinearLayout(app).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(dp(app, 12), dp(app, 6), dp(app, 12), dp(app, 6))
            // 桌面版是无底框的纯文字悬浮字幕：这里同样不再绘制胶囊卡片背景。
            setBackgroundColor(0x00000000)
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
            gravity = Gravity.CENTER_HORIZONTAL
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
            flags = windowFlags()
            format = PixelFormat.TRANSLUCENT
            gravity = Gravity.TOP or Gravity.START
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                // 悬浮歌词是自由定位窗口：不让系统按状态栏/导航栏再做一次偏移，
                // 坐标统一使用 workBounds() 的整屏坐标系。
                fitInsetsTypes = 0
            }
        }

        // 位置：优先用 Flutter 传来的保存坐标；没有则用本地拖动坐标；再没有就顶部居中。
        val prefs = app.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        val savedX = prefs.getInt("x", Int.MIN_VALUE)
        val savedY = prefs.getInt("y", Int.MIN_VALUE)
        val estH = estimateHeight(app)
        var px = when {
            x >= 0 -> x
            savedX != Int.MIN_VALUE -> savedX
            else -> bounds.centerX() - cardWidth / 2
        }
        var py = when {
            y >= 0 -> y
            savedY != Int.MIN_VALUE -> savedY
            else -> bounds.top + dp(app, 48)
        }
        px = px.coerceIn(bounds.left, max(bounds.left, bounds.right - cardWidth))
        py = py.coerceIn(bounds.top, max(bounds.top, bounds.bottom - estH))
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
                        val viewH = viewHeight(v, app)
                        val nx = snapAxis(
                            startX + dx.toInt(), lp.width, viewH,
                            bounds.left, bounds.right, bounds.top, bounds.bottom, true
                        )
                        val ny = snapAxis(
                            startY + dy.toInt(), lp.width, viewH,
                            bounds.left, bounds.right, bounds.top, bounds.bottom, false
                        )
                        if (nx != lp.x || ny != lp.y) {
                            lp.x = nx
                            lp.y = ny
                            try {
                                wm.updateViewLayout(root, lp)
                            } catch (_: Throwable) {
                            }
                        }
                        return true
                    }
                    MotionEvent.ACTION_UP, MotionEvent.ACTION_CANCEL -> {
                        if (moved) {
                            val viewH = viewHeight(v, app)
                            lp.x = snapAxis(
                                lp.x, lp.width, viewH,
                                bounds.left, bounds.right, bounds.top, bounds.bottom, true
                            )
                            lp.y = snapAxis(
                                lp.y, lp.width, viewH,
                                bounds.left, bounds.right, bounds.top, bounds.bottom, false
                            )
                            try {
                                wm.updateViewLayout(root, lp)
                            } catch (_: Throwable) {
                            }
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
        root.addOnLayoutChangeListener { _, _, _, _, _, _, _, _, _ -> clampWindow() }
        applyConfig()
        update(lastMain, lastSub, lastProgress)
        root.post { clampWindow() }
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
        val bounds = workBounds(app, wm)
        val viewH = card?.let { viewHeight(it, app) } ?: estimateHeight(app)
        lp.x = x.coerceIn(bounds.left, max(bounds.left, bounds.right - lp.width))
        lp.y = y.coerceIn(bounds.top, max(bounds.top, bounds.bottom - viewH))
        try {
            card?.let { wm.updateViewLayout(it, lp) }
        } catch (_: Throwable) {
        }
    }

    /** 悬浮窗基础 flags：整屏坐标系 + 不可抢焦点；锁定时额外加 NOT_TOUCHABLE 让触摸穿透。 */
    private fun windowFlags(): Int {
        var flags = WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or
            WindowManager.LayoutParams.FLAG_LAYOUT_IN_SCREEN
        if (locked) flags = flags or WindowManager.LayoutParams.FLAG_NOT_TOUCHABLE
        return flags
    }

    private fun applyLockFlags() {
        val root = card ?: return
        val lp = params ?: return
        val wm = windowManager ?: return
        val want = windowFlags()
        if (lp.flags != want) {
            lp.flags = want
            try {
                wm.updateViewLayout(root, lp)
            } catch (_: Throwable) {
            }
        }
    }

    private fun viewHeight(v: View, app: Context): Int =
        if (v.height > 0) v.height else estimateHeight(app)

    /** 估算悬浮窗高度（首帧尚未 measure 时用于边界约束；measure 完成后以实际高度为准）。 */
    private fun estimateHeight(app: Context): Int {
        val dm = app.resources.displayMetrics
        val scale = if (style == 2) 1.30f else 1.15f
        val mainSp = fontSize * scale
        val mainH = ceil(mainSp * dm.scaledDensity * 1.35f).toInt() + dp(app, 4)
        val subVisible = showSub && style != 0
        val subSp = max(11f, fontSize * 0.62f)
        val subH = if (subVisible) {
            ceil(subSp * dm.scaledDensity * 1.35f).toInt() + dp(app, 8)
        } else 0
        return dp(app, 12) + mainH + subH
    }

    /** 把当前悬浮窗限制在可视工作区内（含字号/样式变化与屏幕旋转后的重新收敛）。 */
    private fun clampWindow() {
        val app = appContext ?: return
        val root = card ?: return
        val lp = params ?: return
        val wm = windowManager ?: return
        val bounds = workBounds(app, wm)
        val viewW = if (lp.width > 0) lp.width else max(root.width, 1)
        val viewH = viewHeight(root, app)
        val nx = lp.x.coerceIn(bounds.left, max(bounds.left, bounds.right - viewW))
        val ny = lp.y.coerceIn(bounds.top, max(bounds.top, bounds.bottom - viewH))
        if (nx != lp.x || ny != lp.y) {
            lp.x = nx
            lp.y = ny
            try {
                wm.updateViewLayout(root, lp)
            } catch (_: Throwable) {
            }
        }
    }

    /**
     * 拖动吸附：靠近左右/上下边缘或水平/垂直中线时吸过去，与桌面版
     * （SNAP_PX / CENTER_SNAP_PX）同一手感；屏幕旋转或字号变化后也会限制在可视区内。
     */
    private fun snapAxis(
        raw: Int,
        width: Int,
        height: Int,
        left: Int,
        right: Int,
        top: Int,
        bottom: Int,
        horizontal: Boolean
    ): Int {
        val app = appContext ?: return raw
        val min = if (horizontal) left else top
        val max = if (horizontal) max(left, right - width) else max(top, bottom - height)
        var pos = raw.coerceIn(min, max)
        val edgeSnap = dp(app, 16)
        val centerSnap = dp(app, 20)
        val center = (min + max) / 2
        var best = pos
        var bestDist = Int.MAX_VALUE
        for (candidate in intArrayOf(min, max, center)) {
            val dist = abs(pos - candidate)
            val limit = if (candidate == center) centerSnap else edgeSnap
            if (dist <= limit && dist < bestDist) {
                best = candidate
                bestDist = dist
            }
        }
        pos = best
        return pos
    }

    /** 悬浮窗可用的屏幕工作区（避开状态栏与导航栏），坐标与 WindowManager.LayoutParams 一致。 */
    private fun workBounds(app: Context, wm: WindowManager): Rect {
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                val metrics = wm.maximumWindowMetrics
                val b = metrics.bounds
                val insets = metrics.windowInsets.getInsetsIgnoringVisibility(
                    WindowInsets.Type.statusBars() or
                        WindowInsets.Type.navigationBars() or
                        WindowInsets.Type.displayCutout()
                )
                return Rect(
                    b.left + insets.left,
                    b.top + insets.top,
                    b.right - insets.right,
                    b.bottom - insets.bottom
                )
            }
        } catch (_: Throwable) {
        }
        val dm = app.resources.displayMetrics
        var top = 0
        var bottom = dm.heightPixels
        try {
            val res = app.resources
            val topId = res.getIdentifier("status_bar_height", "dimen", "android")
            if (topId > 0) top = res.getDimensionPixelSize(topId)
            val navId = res.getIdentifier("navigation_bar_height", "dimen", "android")
            if (navId > 0) bottom -= res.getDimensionPixelSize(navId)
        } catch (_: Throwable) {
        }
        return Rect(0, top, dm.widthPixels, max(top + 1, bottom))
    }

    fun setConfig(
        fontSize: Int,
        opacity: Int,
        showSub: Boolean,
        style: Int,
        weight: Int,
        locked: Boolean = false
    ) {
        this.fontSize = fontSize.coerceIn(12, 72)
        this.opacity = opacity.coerceIn(10, 100)
        this.showSub = showSub
        this.style = style.coerceIn(0, 2)
        this.weight = weight.coerceIn(0, 4)
        this.locked = locked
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
        applyLockFlags()

        val scale = when (style) {
            2 -> 1.30f
            else -> 1.15f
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
        // 字号 / 样式 / 副行变化会改变窗口高度，重新收敛到底部安全区内。
        root.post { clampWindow() }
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
        val textW = basePaint.measureText(displayText, 0, displayText.length)
        // 与桌面版一致：整行文字在悬浮窗内水平居中。
        val startX = max(0f, (width - textW) / 2f)
        canvas.drawText(displayText, 0, displayText.length, startX, baseline, basePaint)
        if (progress > 0f) {
            val clipW = textW * progress
            canvas.save()
            canvas.clipRect(startX, 0f, startX + clipW, height.toFloat())
            canvas.drawText(displayText, 0, displayText.length, startX, baseline, hiPaint)
            canvas.restore()
        }
    }
}