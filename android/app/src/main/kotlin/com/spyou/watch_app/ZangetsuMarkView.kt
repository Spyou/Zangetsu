package com.spyou.watch_app

import android.content.Context
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.Path
import android.util.AttributeSet
import android.view.View
import androidx.core.graphics.PathParser

/**
 * The finished Zangetsu mark (white crescent and blade, red slash): the same
 * artwork as the Home app-bar logo, drawn from vector shapes so it stays sharp
 * at any size. Drawn once; the loader only fades and scales it.
 */
class ZangetsuMarkView @JvmOverloads constructor(
    context: Context,
    attrs: AttributeSet? = null,
) : View(context, attrs) {

    private val crescent = parse(ZangetsuMarkPaths.CRESCENT)
    private val blade = parse(ZangetsuMarkPaths.BLADE)
    private val slash = parse(ZangetsuMarkPaths.SLASH)
    private val fill = Paint(Paint.ANTI_ALIAS_FLAG)

    override fun onMeasure(widthSpec: Int, heightSpec: Int) {
        val side = minOf(
            MeasureSpec.getSize(widthSpec).takeIf { MeasureSpec.getMode(widthSpec) != MeasureSpec.UNSPECIFIED } ?: Int.MAX_VALUE,
            MeasureSpec.getSize(heightSpec).takeIf { MeasureSpec.getMode(heightSpec) != MeasureSpec.UNSPECIFIED } ?: Int.MAX_VALUE,
        ).takeIf { it != Int.MAX_VALUE } ?: 0
        setMeasuredDimension(side, side)
    }

    override fun onDraw(canvas: Canvas) {
        val s = width / ZangetsuMarkPaths.SIDE
        if (s <= 0f) return
        canvas.scale(s, s)
        fill.color = Color.WHITE
        canvas.drawPath(crescent, fill)
        canvas.drawPath(blade, fill)
        fill.color = RED
        canvas.drawPath(slash, fill)
    }

    private companion object {
        val RED = 0xFFF80C19.toInt()

        fun parse(d: String) = PathParser.createPathFromPathData(d).apply {
            fillType = Path.FillType.EVEN_ODD
        }
    }
}
