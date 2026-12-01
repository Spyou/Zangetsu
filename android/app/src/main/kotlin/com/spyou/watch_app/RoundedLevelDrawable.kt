package com.spyou.watch_app

import android.graphics.Canvas
import android.graphics.ColorFilter
import android.graphics.Paint
import android.graphics.PixelFormat
import android.graphics.drawable.Drawable

/**
 * A progress layer that stays rounded at both ends.
 *
 * The stock approach (a rounded shape inside a ClipDrawable) cuts the shape off
 * at the current level, so its moving end comes out flat. This draws a fresh
 * rounded bar from the left edge to the current level instead, which is what
 * the seek bar's buffered line needs.
 */
internal class RoundedLevelDrawable(
    color: Int,
    private val barHeightPx: Int,
) : Drawable() {
    private val paint = Paint(Paint.ANTI_ALIAS_FLAG).apply { this.color = color }

    // The colour carries its own transparency (white at 55%). The system sets
    // this drawable's alpha to 255 when it is attached, so scale from the
    // colour's own alpha instead of replacing it, or the line comes out solid.
    private val baseAlpha = android.graphics.Color.alpha(color)

    override fun onLevelChange(level: Int): Boolean {
        invalidateSelf()
        return true
    }

    override fun draw(canvas: Canvas) {
        val b = bounds
        val width = b.width() * level / 10_000f
        if (width <= 0f) return
        val h = barHeightPx.toFloat()
        val top = b.exactCenterY() - h / 2f
        val radius = h / 2f
        // Never narrower than the corner radius, so a tiny buffer is still a dot.
        canvas.drawRoundRect(
            b.left.toFloat(), top,
            b.left + maxOf(width, h), top + h,
            radius, radius, paint,
        )
    }

    override fun setAlpha(alpha: Int) {
        paint.alpha = baseAlpha * alpha / 255
        invalidateSelf()
    }

    override fun setColorFilter(filter: ColorFilter?) {
        paint.colorFilter = filter
        invalidateSelf()
    }

    @Deprecated("Deprecated in Java")
    override fun getOpacity(): Int = PixelFormat.TRANSLUCENT
}
