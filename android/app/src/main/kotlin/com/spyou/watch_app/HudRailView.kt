package com.spyou.watch_app

import android.content.Context
import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.RectF
import android.view.View

/**
 * The thin vertical bar of the brightness / volume indicator: a faint track
 * with the level filling up from the bottom. No background of its own.
 */
internal class HudRailView(context: Context, private val fillColor: Int) : View(context) {
    var progress = 0
        set(value) {
            val clamped = value.coerceIn(0, 100)
            if (clamped != field) {
                field = clamped
                invalidate()
            }
        }

    private val track = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = 0x4DFFFFFF }
    private val fill = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = fillColor }
    private val rect = RectF()

    override fun onDraw(canvas: Canvas) {
        val r = width / 2f
        rect.set(0f, 0f, width.toFloat(), height.toFloat())
        canvas.drawRoundRect(rect, r, r, track)
        val top = height * (1f - progress / 100f)
        if (progress > 0) {
            rect.set(0f, top, width.toFloat(), height.toFloat())
            canvas.drawRoundRect(rect, r, r, fill)
        }
    }
}
