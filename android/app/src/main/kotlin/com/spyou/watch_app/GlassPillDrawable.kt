package com.spyou.watch_app

import android.content.res.Resources
import android.graphics.Canvas
import android.graphics.ColorFilter
import android.graphics.LinearGradient
import android.graphics.Paint
import android.graphics.PixelFormat
import android.graphics.Rect
import android.graphics.RectF
import android.graphics.Shader
import android.graphics.drawable.Drawable

internal class GlassPillDrawable : Drawable() {
    private val shape = RectF()
    private val bevel = RectF()
    private val tint = Paint(Paint.ANTI_ALIAS_FLAG)
    private val sheen = Paint(Paint.ANTI_ALIAS_FLAG)
    private val rim = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        style = Paint.Style.STROKE
        strokeWidth = 1.2f * Resources.getSystem().displayMetrics.density
    }
    private var liteTint: Shader? = null
    private var liveTint: Shader? = null
    var live = false
        set(value) {
            if (field == value) return
            field = value
            tint.shader = if (value) liveTint else liteTint
            invalidateSelf()
        }

    override fun onBoundsChange(bounds: Rect) {
        shape.set(bounds)
        bevel.set(shape)
        val halfStroke = rim.strokeWidth / 2f
        bevel.inset(halfStroke, halfStroke)
        if (shape.isEmpty || bevel.isEmpty) return
        fun vertical(top: Int, bottom: Int, end: Float = shape.bottom) =
            LinearGradient(0f, shape.top, 0f, end, top, bottom, Shader.TileMode.CLAMP)
        liveTint = vertical(0x381A1A20, 0x4A101014)
        liteTint = vertical(0x4D24262E, 0x6614161C)
        tint.shader = if (live) liveTint else liteTint
        sheen.shader = vertical(0x24FFFFFF, 0x00FFFFFF, shape.top + shape.height() * .28f)
        rim.shader = LinearGradient(
            bevel.left, bevel.top, bevel.right, bevel.bottom,
            intArrayOf(0x8CFFFFFF.toInt(), 0x24FFFFFF, 0x1FFFFFFF, 0x66FFFFFF),
            floatArrayOf(0f, .40f, .65f, 1f), Shader.TileMode.CLAMP,
        )
    }

    override fun draw(canvas: Canvas) {
        if (bevel.isEmpty) return
        val radius = shape.height() / 2f
        canvas.drawRoundRect(shape, radius, radius, tint)
        canvas.drawRoundRect(shape, radius, radius, sheen)
        val bevelRadius = bevel.height() / 2f
        canvas.drawRoundRect(bevel, bevelRadius, bevelRadius, rim)
    }

    override fun getOutline(outline: android.graphics.Outline) {
        if (!bounds.isEmpty) {
            outline.setRoundRect(bounds, bounds.height() / 2f)
            outline.alpha = 1f
        }
    }

    override fun setAlpha(alpha: Int) {
        tint.alpha = alpha
        sheen.alpha = alpha
        rim.alpha = alpha
        invalidateSelf()
    }

    override fun setColorFilter(filter: ColorFilter?) {
        tint.colorFilter = filter
        sheen.colorFilter = filter
        rim.colorFilter = filter
        invalidateSelf()
    }

    @Deprecated("Deprecated by Android")
    override fun getOpacity(): Int = PixelFormat.TRANSLUCENT
}
