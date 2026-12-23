package com.spyou.watch_app

import android.animation.ValueAnimator
import android.content.Context
import android.graphics.Canvas
import android.graphics.LinearGradient
import android.graphics.Paint
import android.graphics.Path
import android.graphics.Shader
import android.graphics.Typeface
import android.graphics.drawable.Drawable
import android.os.Build
import android.os.SystemClock
import android.text.Layout
import android.text.StaticLayout
import android.text.TextPaint
import android.text.TextUtils
import android.view.View
import kotlin.math.PI
import kotlin.math.sin

/**
 * The card shown while an episode loads: its number painted in like brush ink,
 * a red cut, the names, and the status with the download speed.
 *
 * It only ever covers loading. The video is prepared behind it and [leave] runs
 * on the first frame, so nothing waits for the card. A video that is ready
 * within [HOLD_MS] never shows it at all.
 */
internal class EpisodeCardView(context: Context) : View(context) {
    data class Info(val number: String?, val show: String, val name: String, val meta: String)

    /** No motion: Performance mode, or animations are off on the phone. */
    var still = false

    /**
     * Sits under the controls even the first time, with larger small print: a TV
     * is driven by a remote and read from across the room.
     */
    var tv = false

    /** The card is about to cover the screen, after the short hold. */
    var onRevealed: () -> Unit = {}

    /** True while the player's buttons are over the card; its text steps back for them. */
    var behindControls: () -> Boolean = { false }
    private var back = 0f

    var status = ""
        set(value) { field = value; statusShown = null; invalidate() }
    var speed = ""
        set(value) { field = value; statusShown = null; invalidate() }

    /** Up, or about to be. */
    val isActive get() = state == HOLD || state == UP
    val isUp get() = state == UP

    private var state = OFF
    private var info = Info(null, "", "", "")
    private var from: String? = null

    /** How much is already watched (0..1), as a red part of the loading line. */
    var progress = 0f
    private var solid = false
    private var enterAt = 0L
    private var leaveAt = 0L
    private var art: Drawable? = null
    private var artAt = 0L

    private val reveal = Runnable {
        state = UP
        enterAt = SystemClock.uptimeMillis()
        onRevealed()
        invalidate()
    }

    init {
        visibility = GONE
    }

    /**
     * Covers the screen at once when [solid] (nothing has played yet). Otherwise
     * the old picture stays until the hold is over, and [from] rolls to the new number.
     * [shownMs] is how long the app has already shown the same card: this one carries on.
     */
    fun start(info: Info, from: String? = null, solid: Boolean, shownMs: Long = -1L) {
        removeCallbacks(reveal)
        val already = state == UP
        this.info = info
        this.from = from?.takeIf { info.number != null && it != info.number }
        this.solid = solid || already
        speed = ""
        contentDescription = listOf(info.show, info.name, info.meta).filter { it.isNotBlank() }.distinct().joinToString(", ")
        visibility = VISIBLE
        // The first card sits above the loading screen; later ones stay under the
        // controls, so a tap still brings up Back and Server.
        translationZ = if (solid && !tv) 1f else 0f
        built = false
        back = 0f
        if (already || shownMs >= 0) {
            reveal.run()
            enterAt -= maxOf(shownMs, 0L)
        } else {
            state = HOLD
            postDelayed(reveal, HOLD_MS)
        }
        invalidate()
    }

    /** The first frame is on screen. */
    fun leave() {
        removeCallbacks(reveal)
        if (state != UP || still || !animated()) { dismiss(); return }
        state = LEAVING
        leaveAt = SystemClock.uptimeMillis()
        invalidate()
    }

    fun dismiss() {
        removeCallbacks(reveal)
        state = OFF
        visibility = GONE
    }

    /** Fades in, unless the app's card already showed it ([fade] false). */
    fun setArtwork(value: Drawable?, fade: Boolean = true) {
        art = value?.constantState?.newDrawable()?.mutate() ?: value
        artAt = if (fade) SystemClock.uptimeMillis() else 0L
        invalidate()
    }

    override fun onDetachedFromWindow() {
        dismiss()
        super.onDetachedFromWindow()
    }

    // ── Layout ────────────────────────────────────────────────────────────

    private var built = false
    private var k = 1f
    private var rtl = false
    private var colX = 0f
    private var colW = 0f
    private var ruleX = 0f
    private var ruleY = 0f
    private var numberX = 0f
    private var numberY = 0f
    private var numberH = 0f
    private var lineY = 0f
    private var statusY = 0f
    private var statusShown: String? = null
    private var rows: List<Pair<Float, StaticLayout>> = emptyList()
    private val rule = Path()
    private val ink = Path()

    private val font = nunito(context)
    private fun paint(color: Int, weight: Int) = TextPaint(Paint.ANTI_ALIAS_FLAG).apply {
        this.color = color
        typeface = font ?: Typeface.DEFAULT_BOLD
        if (font != null && Build.VERSION.SDK_INT >= 26) fontVariationSettings = "'wght' $weight"
    }
    /** The number and the name: one fixed weight, so it is the same on every Android. */
    private fun titlePaint() = TextPaint(Paint.ANTI_ALIAS_FLAG).apply {
        color = INK
        typeface = rubik(context) ?: Typeface.DEFAULT_BOLD
    }
    private val numberPaint = titlePaint().apply { letterSpacing = -0.02f }
    private val showPaint = paint(SOFT, 700)
    private val namePaint = titlePaint()
    private val metaPaint = paint(SOFT, 500)
    private val statusPaint = paint(DIM, 500)
    private val speedPaint = paint(INK, 700)
    private val rulePaint = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = RED }
    private val linePaint = Paint(Paint.ANTI_ALIAS_FLAG)
    private val shadePaint = Paint()

    override fun onSizeChanged(w: Int, h: Int, oldw: Int, oldh: Int) {
        built = false
    }

    override fun onRtlPropertiesChanged(layoutDirection: Int) {
        built = false
    }

    private fun build() {
        built = true
        statusShown = null
        val density = resources.displayMetrics.density
        val w = width.toFloat()
        val h = height.toFloat()
        rtl = layoutDirection == LAYOUT_DIRECTION_RTL
        // The small portrait video box gets its own proportions, not a shrunken page.
        val small = w < 500 * density
        k = if (small) minOf(w / 316f, h / 178f, 1.3f * density) else minOf(w / 760f, h / 352f, 1.6f * density)
        val film = info.number == null
        ruleX = w * (if (small) (if (film) 0.07f else 0.37f) else (if (film) 0.084f else 0.363f))
        colX = ruleX + k * (if (small) 17 else 36)
        colW = (w - colX - k * (if (small) 16 else 44)).coerceAtLeast(1f)

        info.number?.let { number ->
            val room = ruleX - k * (if (small) 32 else 64)
            numberPaint.textSize = k * (if (small) 118 else 250)
            // The one being replaced has to fit as well.
            val widest = maxOf(numberPaint.measureText(number), from?.let(numberPaint::measureText) ?: 0f)
            if (widest > room) numberPaint.textSize *= room / widest
            numberH = numberPaint.textSize * 0.72f
            numberX = ruleX - k * (if (small) 11 else 26)
            numberY = (h + numberH) / 2f
            buildInk(numberPaint.measureText(number) * 1.1f)
        }

        // On a tall screen the cut stays as long as the card, not the screen.
        val ruleH = minOf(h * 0.78f, k * (if (small) 160 else 317))
        ruleY = (h - ruleH) / 2f
        val half = k * (if (small) 1.5f else 2.5f)
        rule.rewind()
        rule.moveTo(0f, 0f)
        rule.quadTo(half * 1.6f, ruleH * 0.45f, 0f, ruleH)
        rule.quadTo(-half * 1.6f, ruleH * 0.45f, 0f, 0f)

        showPaint.textSize = k * (if (small) 12 else if (tv) 18 else 16)
        namePaint.textSize = k * (if (small) 19 else 38)
        metaPaint.textSize = k * (if (small) 12 else if (tv) 18 else 16)
        statusPaint.textSize = k * (if (small) 11 else if (tv) 15 else 13)
        speedPaint.textSize = statusPaint.textSize

        // On the watch page the show's name is already right below the box.
        val withShow = info.show != info.name && (!small || h > 260 * density)
        var y = 0f
        val out = ArrayList<Pair<Float, StaticLayout>>(3)
        fun row(text: String, paint: TextPaint, lines: Int, gap: Float) {
            if (text.isBlank()) return
            val layout = text(text, paint, lines)
            if (out.isNotEmpty()) y += gap * k
            out.add(y to layout)
            y += layout.height
        }
        if (withShow) row(info.show, showPaint, 1, 0f)
        row(info.name, namePaint, 2, 3f)
        row(info.meta, metaPaint, 1, if (small) 3f else 6f)
        val lineGap = k * (if (small) 13 else 22)
        val statusGap = k * (if (small) 5 else 8)
        val statusH = statusPaint.fontMetrics.run { descent - ascent }
        val top = (h - (y + lineGap + 3 * k + statusGap + statusH)) / 2f
        rows = out.map { (at, layout) -> top + at to layout }
        lineY = top + y + lineGap
        statusY = lineY + 3 * k + statusGap - statusPaint.fontMetrics.ascent

        shadePaint.shader = LinearGradient(0f, 0f, w, 0f,
            if (rtl) SHADE_THIN else SHADE, if (rtl) SHADE else SHADE_THIN, Shader.TileMode.CLAMP)
    }

    private fun text(value: String, paint: TextPaint, lines: Int): StaticLayout {
        fun make(align: Layout.Alignment) = StaticLayout.Builder
            .obtain(value, 0, value.length, paint, colW.toInt().coerceAtLeast(1))
            .setAlignment(align).setMaxLines(lines).setEllipsize(TextUtils.TruncateAt.END)
            .setIncludePad(false).build()
        val normal = make(Layout.Alignment.ALIGN_NORMAL)
        // A Latin title in an Arabic layout (or the reverse) still hugs the red cut.
        val textRtl = normal.getParagraphDirection(0) == Layout.DIR_RIGHT_TO_LEFT
        return if (textRtl == rtl) normal else make(Layout.Alignment.ALIGN_OPPOSITE)
    }

    /** A block with a ragged, dripping lower edge that is pulled down over the number. */
    private fun buildInk(w: Float) {
        val seed = java.util.Random(41)
        val streaks = 46
        val step = w / streaks
        ink.rewind()
        ink.moveTo(0f, -numberH)
        for (i in 0 until streaks) {
            val deep = numberH * (1.12f + 0.1f * sin(i * 0.3f) + 0.22f * seed.nextFloat())
            ink.lineTo(i * step, numberH * 1.08f)
            ink.lineTo((i + 0.5f) * step, deep)
        }
        ink.lineTo(w, numberH * 1.08f)
        ink.lineTo(w, -numberH)
        ink.close()
    }

    // ── Drawing ───────────────────────────────────────────────────────────

    private fun animated() = Build.VERSION.SDK_INT < 26 || ValueAnimator.areAnimatorsEnabled()

    override fun onDraw(canvas: Canvas) {
        if (state == OFF || width == 0 || height == 0) return
        if (state == HOLD) {
            if (solid) canvas.drawColor(BLACK)
            return
        }
        if (!built) build()
        val now = SystemClock.uptimeMillis()
        val moving = !still && animated()
        val t = if (moving) now - enterAt else 100_000L
        val gone = if (state == LEAVING) now - leaveAt else -1L
        if (gone >= LEAVE_MS) { post { if (state == LEAVING) dismiss() }; return }

        val w = width.toFloat()
        val h = height.toFloat()
        val cover = (if (solid) 1f else part(t, 0, 160)) * (1f - part(gone, 50, LEAVE_MS))
        canvas.drawColor(alpha(BLACK, cover))
        art?.let {
            val shown = if (moving) part(now - maxOf(artAt, enterAt), 0, 600) else 1f
            drawArt(canvas, it, ART * shown * cover * (1f - part(gone, 0, 100)))
        }
        shadePaint.alpha = (255 * cover).toInt()
        canvas.drawRect(0f, 0f, w, h, shadePaint)

        val step = if (moving) 0.12f else 1f
        back = (back + if (translationZ == 0f && behindControls()) step else -step).coerceIn(0f, 1f)
        val content = cover * (1f - part(gone, 0, 90)) * (1f - 0.85f * back)
        val rolled = from != null
        drawNumber(canvas, t, content, rolled)

        val cut = (if (rolled) 1f else ease(part(t, 100, 520))) * (1f - part(gone, 0, 120))
        rulePaint.alpha = (255 * cover * (1f - 0.85f * back)).toInt()
        canvas.save()
        canvas.translate(side(ruleX), ruleY)
        canvas.scale(1f, cut)
        canvas.drawPath(rule, rulePaint)
        canvas.restore()

        rows.forEachIndexed { i, (y, layout) ->
            val p = if (rolled) part(t, 60, 260) else ease(part(t, 300 + 80L * i, 680 + 80L * i))
            layout.paint.alpha = (255 * p * content).toInt()
            canvas.save()
            canvas.translate(columnLeft() + (if (rolled) 0f else (p - 1f) * 16 * k * (if (rtl) -1 else 1)), y)
            layout.draw(canvas)
            canvas.restore()
        }
        drawStatus(canvas, now, moving, content * (if (rolled) part(t, 60, 260) else ease(part(t, 540, 900))))
        if (moving) postInvalidateOnAnimation()
    }

    private fun drawArt(canvas: Canvas, art: Drawable, opacity: Float) {
        val iw = art.intrinsicWidth
        val ih = art.intrinsicHeight
        if (iw <= 0 || ih <= 0 || opacity <= 0f) return
        val scale = maxOf(width / iw.toFloat(), height / ih.toFloat())
        val dw = (iw * scale / 2).toInt() + 1
        val dh = (ih * scale / 2).toInt() + 1
        art.setBounds(width / 2 - dw, height / 2 - dh, width / 2 + dw, height / 2 + dh)
        art.alpha = (255 * opacity).toInt()
        canvas.save()
        canvas.clipRect(0, 0, width, height)
        art.draw(canvas)
        canvas.restore()
    }

    private fun drawNumber(canvas: Canvas, t: Long, content: Float, rolled: Boolean) {
        val number = info.number ?: return
        numberPaint.textAlign = if (rtl) Paint.Align.LEFT else Paint.Align.RIGHT
        val x = side(numberX)
        val old = from
        if (rolled && old != null) {
            val p = ease(part(t, 180, 520))
            val up = if ((number.toDoubleOrNull() ?: 0.0) >= (old.toDoubleOrNull() ?: 0.0)) 1 else -1
            if (p < 1f) {
                numberPaint.alpha = (255 * content * (1f - p)).toInt()
                canvas.drawText(old, x, numberY - up * p * numberH * 0.6f, numberPaint)
            }
            numberPaint.alpha = (255 * content * p).toInt()
            canvas.drawText(number, x, numberY + up * (1f - p) * numberH * 0.6f, numberPaint)
            return
        }
        numberPaint.alpha = (255 * content).toInt()
        val p = ease(part(t, 120, 740))
        if (p >= 1f) { canvas.drawText(number, x, numberY, numberPaint); return }
        val inkW = numberPaint.measureText(number) * 1.05f
        val left = if (rtl) x else x - inkW
        val down = (1f - p) * numberH * 1.45f
        canvas.save()
        canvas.translate(left, numberY - numberH - down)
        canvas.clipPath(ink)
        canvas.translate(-left, -(numberY - numberH - down))
        canvas.drawText(number, x, numberY, numberPaint)
        canvas.restore()
    }

    private fun drawStatus(canvas: Canvas, now: Long, moving: Boolean, opacity: Float) {
        val left = columnLeft()
        val lineW = if (width < 500 * resources.displayMetrics.density) colW else minOf(colW, 260 * k)
        val x = if (rtl) left + colW - lineW else left
        val r = 1.5f * k
        linePaint.color = alpha(0xFFFFFFFF.toInt(), 0.16f * opacity)
        canvas.drawRoundRect(x, lineY, x + lineW, lineY + 2 * r, r, r, linePaint)
        if (progress > 0f) {
            val done = lineW * progress.coerceIn(0f, 1f)
            linePaint.color = alpha(RED, opacity)
            canvas.drawRoundRect(if (rtl) x + lineW - done else x, lineY, if (rtl) x + lineW else x + done, lineY + 2 * r, r, r, linePaint)
        }
        if (moving) {
            val loop = (now % 1150L) / 1150f
            val at = (0.5f - 0.5f * kotlin.math.cos(loop * PI.toFloat())) * 1.4f - 0.4f
            val a = if (rtl) x + lineW * (0.6f - at) else x + lineW * at
            linePaint.color = alpha(INK, opacity)
            canvas.drawRoundRect(maxOf(a, x), lineY, minOf(a + lineW * 0.4f, x + lineW), lineY + 2 * r, r, r, linePaint)
        }
        val speedW = if (speed.isEmpty()) 0f else speedPaint.measureText(speed) + 10 * k
        val shown = statusShown
            ?: TextUtils.ellipsize(status, statusPaint, (lineW - speedW).coerceAtLeast(0f), TextUtils.TruncateAt.END)
                .toString().also { statusShown = it }
        statusPaint.alpha = (255 * opacity).toInt()
        speedPaint.alpha = statusPaint.alpha
        statusPaint.textAlign = if (rtl) Paint.Align.RIGHT else Paint.Align.LEFT
        speedPaint.textAlign = if (rtl) Paint.Align.LEFT else Paint.Align.RIGHT
        canvas.drawText(shown, if (rtl) x + lineW else x, statusY, statusPaint)
        if (speed.isNotEmpty()) canvas.drawText(speed, if (rtl) x else x + lineW, statusY, speedPaint)
    }

    private fun side(x: Float) = if (rtl) width - x else x
    private fun columnLeft() = if (rtl) width - colX - colW else colX

    companion object {
        /** A video ready sooner than this goes straight on screen, with no card. */
        const val HOLD_MS = 400L
        const val LEAVE_MS = 200L
        private const val OFF = 0
        private const val HOLD = 1
        private const val UP = 2
        private const val LEAVING = 3

        private const val ART = 0.3f
        private const val BLACK = 0xFF0A0A0B.toInt()
        private const val INK = 0xFFF4F2EA.toInt()
        private const val SOFT = 0xFFC9C5BA.toInt()
        private const val DIM = 0xFFAAA69B.toInt()
        private const val RED = 0xFFE0182A.toInt()
        private const val SHADE = 0xD90A0A0B.toInt()
        private const val SHADE_THIN = 0x550A0A0B

        private var loaded: Typeface? = null
        private fun nunito(context: Context): Typeface? = loaded ?: runCatching {
            Typeface.createFromAsset(context.assets, "flutter_assets/assets/fonts/Nunito-Regular.ttf")
        }.getOrNull()?.also { loaded = it }

        private var titleLoaded: Typeface? = null
        private fun rubik(context: Context): Typeface? = titleLoaded ?: runCatching {
            Typeface.createFromAsset(context.assets, "flutter_assets/assets/fonts/Rubik-SemiBold.ttf")
        }.getOrNull()?.also { titleLoaded = it }

        private fun part(t: Long, start: Long, end: Long) = ((t - start).toFloat() / (end - start)).coerceIn(0f, 1f)
        private fun ease(x: Float) = 1f - (1f - x) * (1f - x) * (1f - x)
        private fun alpha(color: Int, a: Float) =
            (color and 0xFFFFFF) or (((color ushr 24) * a.coerceIn(0f, 1f)).toInt() shl 24)

        /**
         * What the card says about episode [index]. [rows] is what Dart sent per
         * episode; [label] is the plain episode line for one it knows nothing about.
         */
        fun info(context: Context, show: String, isMovie: Boolean, rows: Any?, index: Int, label: String?): Info {
            if (isMovie) return Info(null, show, show, "")
            val row = (rows as? List<*>)?.firstOrNull { (it as? Map<*, *>)?.get("index") == index } as? Map<*, *>
            val number = numberText((row?.get("cardNumber") as? Number)?.toDouble())
            val name = (row?.get("cardName") as? String).orEmpty()
                .ifBlank { if (number == null) label.orEmpty() else "" }.ifBlank { show }
            val meta = listOfNotNull(
                (row?.get("season") as? Number)?.let { context.getString(R.string.phone_player_card_season, it.toInt()) },
                number?.let { context.getString(R.string.phone_player_card_episode, it) },
            ).joinToString(" · ")
            return Info(number, show, name, meta)
        }

        /** 7.0 is "7", 12.5 stays "12.5". */
        fun numberText(value: Double?): String? = when {
            value == null || value < 0 || value.isNaN() || value.isInfinite() -> null
            value == Math.floor(value) -> value.toLong().toString()
            else -> value.toString()
        }
    }
}
