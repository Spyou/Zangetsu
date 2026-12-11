package com.spyou.watch_app

import android.content.Context
import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.RadialGradient
import android.graphics.Shader
import android.util.AttributeSet
import android.view.View

/**
 * The soft black pool behind the loader's mark: the same five-step fall-off as
 * the Flutter loader (a little lighter, because the Android loader sits on top
 * of the player's own dark scrim). Five steps, so there is no visible edge.
 */
class LoadingFadeView @JvmOverloads constructor(
    context: Context,
    attrs: AttributeSet? = null,
) : View(context, attrs) {
    private val paint = Paint(Paint.ANTI_ALIAS_FLAG)

    init {
        importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO
    }

    override fun onSizeChanged(w: Int, h: Int, oldw: Int, oldh: Int) {
        // Never past half the short side, so the overlay's edge can't cut it off.
        val radius = minOf(w, h) / 2f * 0.9f
        paint.shader = if (radius <= 0f) null else RadialGradient(
            w / 2f, h / 2f, radius, COLORS, STOPS, Shader.TileMode.CLAMP,
        )
    }

    override fun onDraw(canvas: Canvas) {
        canvas.drawRect(0f, 0f, width.toFloat(), height.toFloat(), paint)
    }

    private companion object {
        // Lighter than the Flutter loader: this one sits on top of the player's own
        // dark scrim, so the two add up.
        val COLORS = intArrayOf(0x38000000, 0x29000000, 0x17000000, 0x09000000, 0x00000000)
        val STOPS = floatArrayOf(0f, 0.3f, 0.55f, 0.8f, 1f)
    }
}
