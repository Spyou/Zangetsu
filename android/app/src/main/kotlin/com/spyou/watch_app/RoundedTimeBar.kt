package com.spyou.watch_app

import android.content.Context
import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.Path
import android.graphics.RectF
import android.util.AttributeSet
import android.view.MotionEvent
import android.view.View
import androidx.media3.ui.TimeBar
import java.util.concurrent.CopyOnWriteArrayList

/**
 * Flat capsule seek bar for the TV player: edge to edge (no hidden side padding,
 * so it lines up with the title and times), rounded ends on the track and on
 * the played part. Implements media3's [TimeBar] so the activity's scrub
 * listener keeps working for touch; D-pad seeking is handled by the activity.
 */
class RoundedTimeBar @JvmOverloads constructor(
    context: Context,
    attrs: AttributeSet? = null,
) : View(context, attrs), TimeBar {

    private val listeners = CopyOnWriteArrayList<TimeBar.OnScrubListener>()
    private val paint = Paint(Paint.ANTI_ALIAS_FLAG)
    private val rect = RectF()
    private val clip = Path()
    private val density = resources.displayMetrics.density
    private val barH = 5f * density

    private var duration = 0L
    private var position = 0L
    private var buffered = 0L
    private var dragging = false
    private var dragPos = 0L

    private var segments: List<Pair<Long, Long>> = emptyList()
    private var playedColor = 0xFFFFFFFF.toInt()
    private var bufferedColor = 0x66FFFFFF
    private var unplayedColor = 0x33FFFFFF
    private var knobColor = 0xFFFFFFFF.toInt()
    private val segmentColor = 0x99FFFFFF.toInt() // 60% white: between buffered and played
    private val tickColor = 0x73000000          // 45% black

    fun setPlayedColor(c: Int) { playedColor = c; invalidate() }

    /** Intro / ending stretches (ms): a lighter grey stretch with thin dark ticks, no colour. */
    fun setSegments(list: List<Pair<Long, Long>>) { segments = list; invalidate() }
    fun setScrubberColor(c: Int) { knobColor = c; invalidate() }

    override fun addListener(l: TimeBar.OnScrubListener) { listeners.add(l) }
    override fun removeListener(l: TimeBar.OnScrubListener) { listeners.remove(l) }
    override fun setKeyTimeIncrement(time: Long) {}
    override fun setKeyCountIncrement(count: Int) {}
    override fun setPosition(p: Long) { position = p; invalidate() }
    override fun setBufferedPosition(p: Long) { buffered = p; invalidate() }
    override fun setDuration(d: Long) { duration = d; invalidate() }
    override fun getPreferredUpdateDelay() = 500L
    override fun setAdGroupTimesMs(times: LongArray?, played: BooleanArray?, count: Int) {}

    private fun frac(p: Long) = if (duration <= 0) 0f else (p.toFloat() / duration).coerceIn(0f, 1f)

    override fun onDraw(canvas: Canvas) {
        val w = width.toFloat()
        val top = (height - barH) / 2f
        val r = barH / 2f
        rect.set(0f, top, w, top + barH)
        clip.reset()
        clip.addRoundRect(rect, r, r, Path.Direction.CW)
        canvas.save()
        canvas.clipPath(clip)
        paint.color = unplayedColor
        canvas.drawRect(rect, paint)
        paint.color = bufferedColor
        canvas.drawRect(0f, top, w * frac(buffered), top + barH, paint)
        paint.color = segmentColor
        for ((s, e) in segments) {
            rect.set(w * frac(s), top, w * frac(e), top + barH)
            canvas.drawRect(rect, paint)
        }
        val x = w * frac(if (dragging) dragPos else position)
        paint.color = playedColor
        // Played part ends in a round cap so the bar reads as one seamless pill.
        rect.set(-r, top, x.coerceAtLeast(r), top + barH)
        canvas.drawRoundRect(rect, r, r, paint)
        // Thin dark ticks keep the stretch visible on the played part too.
        paint.color = tickColor
        val tick = 2f * density
        for ((s, e) in segments) {
            canvas.drawRect(w * frac(s), top, w * frac(s) + tick, top + barH, paint)
            canvas.drawRect(w * frac(e) - tick, top, w * frac(e), top + barH, paint)
        }
        canvas.restore()
        if (dragging) {
            paint.color = knobColor
            canvas.drawCircle(x.coerceIn(0f, w), height / 2f, 7f * density, paint)
        }
    }

    private fun posAt(x: Float) = ((x / width.coerceAtLeast(1)).coerceIn(0f, 1f) * duration).toLong()

    override fun onTouchEvent(e: MotionEvent): Boolean {
        if (duration <= 0 || !isEnabled) return false
        when (e.actionMasked) {
            MotionEvent.ACTION_DOWN -> {
                dragging = true
                dragPos = posAt(e.x)
                parent?.requestDisallowInterceptTouchEvent(true)
                listeners.forEach { it.onScrubStart(this, dragPos) }
            }
            MotionEvent.ACTION_MOVE -> if (dragging) {
                dragPos = posAt(e.x)
                listeners.forEach { it.onScrubMove(this, dragPos) }
            }
            MotionEvent.ACTION_UP, MotionEvent.ACTION_CANCEL -> if (dragging) {
                dragging = false
                val cancel = e.actionMasked == MotionEvent.ACTION_CANCEL
                listeners.forEach { it.onScrubStop(this, dragPos, cancel) }
            }
        }
        invalidate()
        return true
    }
}
