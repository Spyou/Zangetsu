package com.spyou.watch_app

import android.content.Context
import android.graphics.Canvas
import android.view.View
import android.view.ViewGroup
import android.widget.FrameLayout

/** A pill sized by its controls. The backdrop draws within the resulting bounds. */
internal class GlassHostLayout(context: Context, private val content: View) : FrameLayout(context) {
    private val glass = GlassPillDrawable()
    private var backdrop: View? = null

    init {
        outlineProvider = object : android.view.ViewOutlineProvider() {
            override fun getOutline(view: View, outline: android.graphics.Outline) {
                glass.getOutline(outline)
            }
        }
        elevation = 4f * resources.displayMetrics.density
        if (android.os.Build.VERSION.SDK_INT >= 28) {
            outlineAmbientShadowColor = 0x45000000
            outlineSpotShadowColor = 0x45000000
        }
        val params = content.layoutParams
        addView(content, LayoutParams(
            params?.width ?: ViewGroup.LayoutParams.WRAP_CONTENT,
            params?.height ?: ViewGroup.LayoutParams.WRAP_CONTENT,
        ))
    }

    fun setBackdrop(layer: View?) {
        if (backdrop === layer) return
        backdrop?.let(::removeView)
        backdrop = layer
        glass.live = layer != null
        invalidate()
        if (layer != null) {
            addView(layer, 0, LayoutParams(0, 0))
        }
    }

    override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
        measureChild(content, widthMeasureSpec, heightMeasureSpec)
        setMeasuredDimension(
            resolveSizeAndState(content.measuredWidth, widthMeasureSpec, content.measuredState),
            resolveSizeAndState(
                content.measuredHeight, heightMeasureSpec,
                content.measuredState shl View.MEASURED_HEIGHT_STATE_SHIFT,
            ),
        )
        backdrop?.measure(
            MeasureSpec.makeMeasureSpec(measuredWidth, MeasureSpec.EXACTLY),
            MeasureSpec.makeMeasureSpec(measuredHeight, MeasureSpec.EXACTLY),
        )
    }

    override fun onLayout(changed: Boolean, left: Int, top: Int, right: Int, bottom: Int) {
        backdrop?.layout(0, 0, width, height)
        val x = (width - content.measuredWidth) / 2
        val y = (height - content.measuredHeight) / 2
        content.layout(x, y, x + content.measuredWidth, y + content.measuredHeight)
        glass.setBounds(0, 0, width, height)
        if (changed) invalidateOutline()
    }

    override fun dispatchDraw(canvas: Canvas) {
        val time = drawingTime
        backdrop?.let { drawChild(canvas, it, time) }
        glass.draw(canvas)
        if (content.visibility == View.VISIBLE) drawChild(canvas, content, time)
    }
}
