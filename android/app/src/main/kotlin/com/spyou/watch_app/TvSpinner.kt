package com.spyou.watch_app

import android.animation.ValueAnimator
import android.content.Context
import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.RectF
import android.util.AttributeSet
import android.view.View
import android.view.animation.LinearInterpolator
import kotlin.math.PI
import kotlin.math.cos

/**
 * White loading ring for the TV player: a faint track plus an arc that turns
 * and breathes. Drawn by hand because the platform ProgressBar drawable renders
 * as a static closed ring on some TV ROMs. Only animates while visible.
 */
class TvSpinner @JvmOverloads constructor(
    context: Context,
    attrs: AttributeSet? = null,
) : View(context, attrs) {

    private val paint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        style = Paint.Style.STROKE
        strokeCap = Paint.Cap.ROUND
    }
    private val oval = RectF()
    private var t = 0f
    private val anim = ValueAnimator.ofFloat(0f, 1f).apply {
        duration = 1400
        repeatCount = ValueAnimator.INFINITE
        interpolator = LinearInterpolator()
        addUpdateListener { t = it.animatedValue as Float; invalidate() }
    }

    private fun sync() {
        if (isAttachedToWindow && visibility == VISIBLE) { if (!anim.isStarted) anim.start() } else anim.cancel()
    }

    override fun onAttachedToWindow() { super.onAttachedToWindow(); sync() }
    override fun onDetachedFromWindow() { anim.cancel(); super.onDetachedFromWindow() }
    override fun onVisibilityChanged(changedView: View, visibility: Int) { super.onVisibilityChanged(changedView, visibility); sync() }

    override fun onDraw(canvas: Canvas) {
        val stroke = width / 11f
        paint.strokeWidth = stroke
        val inset = stroke / 2f + 1f
        oval.set(inset, inset, width - inset, height - inset)
        paint.color = 0x33FFFFFF
        canvas.drawArc(oval, 0f, 360f, false, paint)
        paint.color = 0xFFFFFFFF.toInt()
        val sweep = 50f + 220f * (0.5f - 0.5f * cos(2.0 * PI * t).toFloat())
        canvas.drawArc(oval, -90f + 720f * t, sweep, false, paint)
    }
}
