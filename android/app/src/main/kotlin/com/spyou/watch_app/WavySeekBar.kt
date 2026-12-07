package com.spyou.watch_app

import android.animation.Animator
import android.animation.AnimatorListenerAdapter
import android.animation.ValueAnimator
import android.content.Context
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.Path
import android.graphics.RectF
import android.os.Build
import android.os.SystemClock
import android.provider.Settings
import android.util.AttributeSet
import android.view.View
import android.view.animation.DecelerateInterpolator
import android.widget.SeekBar
import androidx.annotation.ColorInt
import kotlin.math.PI
import kotlin.math.ceil
import kotlin.math.max
import kotlin.math.min
import kotlin.math.pow
import kotlin.math.sin

/**
 * Custom [SeekBar] rendering the 3-ribbon flowing aurora wave on the played
 * segment while delegating 100% to [SeekBar.onDraw] when [wavyEnabled] is false.
 *
 * Keeps the standard [SeekBar] widget contract so touch handling, TalkBack
 * accessibility, RTL `layoutDirection="ltr"`, [PhoneSeekPreview] alignment,
 * and existing instrumentation/Robolectric tests work without modification.
 */
class WavySeekBar @JvmOverloads constructor(
    context: Context,
    attrs: AttributeSet? = null,
    defStyleAttr: Int = android.R.attr.seekBarStyle,
) : SeekBar(context, attrs, defStyleAttr) {

    data class RibbonSpec(
        val strokeDp: Float,
        val whiteBlend: Float,
        val alpha: Float,
        val ampDp: Float,
        val freq: Float,
        val phaseScale: Float,
        val phaseOffset: Float,
    )

    companion object {
        const val PHASE_PERIOD = (10.0 * PI).toFloat()
        const val MIN_WAVE_SPAN_DP = 24f
        private const val PHASE_SPEED_RAD_PER_SEC = 2.8f

        /** Draw order: Back → Mid → Front so the front ribbon paints on top. */
        val RIBBON_SPECS = listOf(
            // Ribbon 3 (Back)
            RibbonSpec(
                strokeDp = 1.3f,
                whiteBlend = 0.25f,
                alpha = 0.30f,
                ampDp = 10.0f,
                freq = 0.95f,
                phaseScale = 0.6f,
                phaseOffset = 2.5f,
            ),
            // Ribbon 2 (Mid)
            RibbonSpec(
                strokeDp = 1.6f,
                whiteBlend = 0.40f,
                alpha = 0.58f,
                ampDp = 8.5f,
                freq = 1.25f,
                phaseScale = 0.8f,
                phaseOffset = 1.3f,
            ),
            // Ribbon 1 (Front)
            RibbonSpec(
                strokeDp = 2.0f,
                whiteBlend = 0.0f,
                alpha = 0.95f,
                ampDp = 9.0f,
                freq = 1.6f,
                phaseScale = 1.0f,
                phaseOffset = 0.0f,
            ),
        )

        /** Smooth end-taper envelope: `sin(π * u)^1.4`, clamped against FP drift. */
        fun envelope(u: Float): Float {
            val s = sin(PI * u.coerceIn(0f, 1f)).toFloat()
            if (s <= 0f) return 0f
            return s.pow(1.4f)
        }

        /** Vertical coordinate for [spec] at normalised `u ∈ [0, 1]`. */
        fun ribbonY(
            baseY: Float,
            u: Float,
            phase: Float,
            ampMultiplier: Float,
            ampPx: Float,
            spec: RibbonSpec,
        ): Float {
            val env = envelope(u)
            val wave = 0.5f + 0.5f * sin(
                (u * 2.0 * PI * spec.freq - phase * spec.phaseScale + spec.phaseOffset).toFloat(),
            )
            return baseY - wave * ampPx * env * ampMultiplier
        }

        fun blendWithWhite(@ColorInt color: Int, fraction: Float): Int {
            val f = fraction.coerceIn(0f, 1f)
            val a = Color.alpha(color)
            val r = (Color.red(color) + (255 - Color.red(color)) * f).toInt().coerceIn(0, 255)
            val g = (Color.green(color) + (255 - Color.green(color)) * f).toInt().coerceIn(0, 255)
            val b = (Color.blue(color) + (255 - Color.blue(color)) * f).toInt().coerceIn(0, 255)
            return Color.argb(a, r, g, b)
        }

        fun withAlphaFactor(@ColorInt color: Int, alpha: Float): Int {
            val a = (255f * alpha.coerceIn(0f, 1f) + 0.5f).toInt().coerceIn(0, 255)
            return Color.argb(a, Color.red(color), Color.green(color), Color.blue(color))
        }
    }

    private val density = resources.displayMetrics.density
    private val fillPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply { style = Paint.Style.FILL }
    private val ringPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        style = Paint.Style.STROKE
        strokeWidth = dp(1.5f)
    }
    private val ribbonPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        style = Paint.Style.STROKE
        strokeCap = Paint.Cap.ROUND
        strokeJoin = Paint.Join.ROUND
    }
    private val ribbonPath = Path()
    private val rect = RectF()

    var wavyEnabled: Boolean = false
        private set

    @ColorInt
    private var accentColor: Int = 0xFFFF4D57.toInt()
    private var playingState: Boolean = false
    private var hudVisible: Boolean = true
    private var scrubbingState: Boolean = false

    private var phase: Float = 0f
    private var ampMultiplier: Float = 0f
    private var lastFrameMs: Long = 0L

    private var phaseAnimator: ValueAnimator? = null
    private var ampAnimator: ValueAnimator? = null
    private var targetAmp: Float = 0f

    private fun dp(v: Float): Float = v * density

    private val wantsWave: Boolean
        get() = wavyEnabled && playingState && !scrubbingState

    fun setWavyEnabled(enabled: Boolean) {
        if (wavyEnabled == enabled) return
        wavyEnabled = enabled
        if (!enabled) {
            stopAllAnimations()
            ampMultiplier = 0f
            targetAmp = 0f
        } else {
            ampMultiplier = if (wantsWave) 1f else 0f
            targetAmp = ampMultiplier
            syncAnimators()
        }
        invalidate()
    }

    fun setAccentColor(@ColorInt color: Int) {
        if (accentColor == color) return
        accentColor = color
        if (wavyEnabled) invalidate()
    }

    fun setPlayingState(playing: Boolean) {
        if (playingState == playing) return
        playingState = playing
        syncAnimators()
    }

    fun setHudVisible(visible: Boolean) {
        if (hudVisible == visible) return
        hudVisible = visible
        syncAnimators()
    }

    fun setScrubbing(scrubbing: Boolean) {
        if (scrubbingState == scrubbing) return
        scrubbingState = scrubbing
        syncAnimators()
    }

    private fun animatorsDisabled(): Boolean {
        val scale = runCatching {
            Settings.Global.getFloat(
                context.contentResolver,
                Settings.Global.ANIMATOR_DURATION_SCALE,
                1f,
            )
        }.getOrDefault(1f)
        if (scale <= 0f) return true
        return Build.VERSION.SDK_INT >= Build.VERSION_CODES.O && !ValueAnimator.areAnimatorsEnabled()
    }

    private fun syncAnimators() {
        if (!wavyEnabled) {
            stopAllAnimations()
            return
        }
        val activeHud = hudVisible && isAttachedToWindow && isShown
        val target = if (wantsWave) 1f else 0f

        if (!activeHud || animatorsDisabled()) {
            stopAllAnimations()
            if (animatorsDisabled()) {
                phase = 0f
                ampMultiplier = target
                targetAmp = target
                invalidate()
            }
            return
        }

        if (targetAmp != target || (ampAnimator == null && kotlin.math.abs(ampMultiplier - target) > 0.001f)) {
            targetAmp = target
            ampAnimator?.cancel()
            ampAnimator = ValueAnimator.ofFloat(ampMultiplier, target).apply {
                duration = 240L
                interpolator = DecelerateInterpolator()
                addUpdateListener { anim ->
                    ampMultiplier = anim.animatedValue as Float
                    invalidate()
                }
                addListener(object : AnimatorListenerAdapter() {
                    override fun onAnimationEnd(animation: Animator) {
                        ampAnimator = null
                        if (!wantsWave && ampMultiplier <= 0.001f) {
                            stopPhaseAnimator()
                        }
                    }
                })
                start()
            }
        }

        if (wantsWave || ampAnimator != null || ampMultiplier > 0.001f) {
            startPhaseAnimator()
        } else {
            stopPhaseAnimator()
        }
    }

    private fun startPhaseAnimator() {
        if (phaseAnimator != null) return
        lastFrameMs = SystemClock.uptimeMillis()
        phaseAnimator = ValueAnimator.ofFloat(0f, 1f).apply {
            duration = 1000L
            repeatCount = ValueAnimator.INFINITE
            addUpdateListener {
                val now = SystemClock.uptimeMillis()
                val dt = ((now - lastFrameMs).coerceIn(0L, 50L)) / 1000f
                lastFrameMs = now
                phase = (phase + dt * PHASE_SPEED_RAD_PER_SEC) % PHASE_PERIOD
                invalidate()
            }
            start()
        }
    }

    private fun stopPhaseAnimator() {
        phaseAnimator?.cancel()
        phaseAnimator = null
        lastFrameMs = 0L
    }

    private fun stopAllAnimations() {
        stopPhaseAnimator()
        ampAnimator?.cancel()
        ampAnimator = null
    }

    override fun onAttachedToWindow() {
        super.onAttachedToWindow()
        syncAnimators()
    }

    override fun onDetachedFromWindow() {
        stopAllAnimations()
        super.onDetachedFromWindow()
    }

    override fun onVisibilityChanged(changedView: View, visibility: Int) {
        super.onVisibilityChanged(changedView, visibility)
        syncAnimators()
    }

    override fun onWindowVisibilityChanged(visibility: Int) {
        super.onWindowVisibilityChanged(visibility)
        syncAnimators()
    }

    @Synchronized
    override fun onDraw(canvas: Canvas) {
        if (!wavyEnabled) {
            super.onDraw(canvas)
            return
        }

        val trackLeft = paddingLeft.toFloat()
        val trackRight = (width - paddingRight).toFloat().coerceAtLeast(trackLeft)
        val trackWidth = trackRight - trackLeft
        if (trackWidth <= 0f) return

        val h = height.toFloat()
        val baseY = if (h >= dp(22f)) {
            (h * 0.5f + dp(1f)).coerceIn(dp(11f), h - dp(10f))
        } else {
            h * 0.5f
        }
        val barH = dp(4f)
        val halfBar = barH * 0.5f
        val barTop = baseY - halfBar
        val barBottom = baseY + halfBar

        // 1. Straight remaining track (white @ 18%).
        fillPaint.color = 0x2EFFFFFF
        rect.set(trackLeft, barTop, trackRight, barBottom)
        canvas.drawRoundRect(rect, halfBar, halfBar, fillPaint)

        // 2. Straight buffered track (white @ 40%).
        val maxVal = max(1, max)
        val bufferedFrac = (secondaryProgress.toFloat() / maxVal).coerceIn(0f, 1f)
        if (bufferedFrac > 0f) {
            val bufferedRight = trackLeft + trackWidth * bufferedFrac
            val bufR = min(halfBar, (bufferedRight - trackLeft) * 0.5f)
            fillPaint.color = 0x66FFFFFF
            rect.set(trackLeft, barTop, bufferedRight, barBottom)
            canvas.drawRoundRect(rect, bufR, bufR, fillPaint)
        }

        // 3. Solid straight base played track (4dp rounded in primary @ 100%).
        val progressFrac = (progress.toFloat() / maxVal).coerceIn(0f, 1f)
        val thumbX = trackWidth * progressFrac
        if (thumbX > 0f) {
            val activeRight = trackLeft + thumbX
            val playR = min(halfBar, thumbX * 0.5f)
            fillPaint.color = accentColor
            rect.set(trackLeft, barTop, activeRight, barBottom)
            canvas.drawRoundRect(rect, playR, playR, fillPaint)
        }

        // 4. 3 overlapping flowing ribbons strictly above baseY.
        val minSpanPx = dp(MIN_WAVE_SPAN_DP)
        if (thumbX >= minSpanPx && ampMultiplier > 0.001f) {
            val steps = ceil((thumbX / dp(1.5f)).toDouble()).toInt().coerceIn(24, 240)
            for (spec in RIBBON_SPECS) {
                ribbonPath.reset()
                val ampPx = dp(spec.ampDp)
                for (i in 0..steps) {
                    val u = i.toFloat() / steps
                    val x = trackLeft + thumbX * u
                    val y = ribbonY(
                        baseY = baseY,
                        u = u,
                        phase = phase,
                        ampMultiplier = ampMultiplier,
                        ampPx = ampPx,
                        spec = spec,
                    )
                    if (i == 0) ribbonPath.moveTo(x, y) else ribbonPath.lineTo(x, y)
                }
                val tinted = if (spec.whiteBlend > 0f) {
                    blendWithWhite(accentColor, spec.whiteBlend)
                } else {
                    accentColor
                }
                ribbonPaint.color = withAlphaFactor(tinted, spec.alpha)
                ribbonPaint.strokeWidth = dp(spec.strokeDp)
                canvas.drawPath(ribbonPath, ribbonPaint)
            }
        }

        // 5. Layered halo thumb: 20dp halo (28%) + 12dp center + 1.5dp white ring.
        val cx = trackLeft + thumbX
        fillPaint.color = withAlphaFactor(accentColor, 0.28f)
        canvas.drawCircle(cx, baseY, dp(10f), fillPaint)

        fillPaint.color = accentColor
        canvas.drawCircle(cx, baseY, dp(6f), fillPaint)

        ringPaint.color = 0xEBFFFFFF.toInt()
        ringPaint.strokeWidth = dp(1.5f)
        canvas.drawCircle(cx, baseY, dp(6f), ringPaint)
    }
}
