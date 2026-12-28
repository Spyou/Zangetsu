package com.spyou.watch_app.mihon

import android.app.Activity
import android.graphics.Color
import android.graphics.drawable.GradientDrawable
import android.os.SystemClock
import android.view.InputDevice
import android.view.KeyEvent
import android.view.MotionEvent
import android.view.View
import android.view.ViewGroup
import android.webkit.WebView

/** How far one press moves the pointer, in dp. Holding the key speeds it up. */
internal fun pointerStepDp(repeatCount: Int): Int = (12 + repeatCount * 3).coerceAtMost(48)

/**
 * A pointer the remote can move over [web]: arrows move it, OK taps.
 *
 * Cloudflare's "Verify you are human" box lives in a sealed frame that D-pad
 * focus skips, so without this a TV viewer can see the box but not tick it.
 */
internal class TvPointer(private val activity: Activity, private val web: WebView) {
    private val density = activity.resources.displayMetrics.density
    private val size = (22 * density).toInt()
    private var tapStartedAt = 0L
    private val dot = View(activity).apply {
        background = GradientDrawable().apply {
            shape = GradientDrawable.OVAL
            setColor(0x99F48120.toInt())
            setStroke((2 * density).toInt(), Color.WHITE)
        }
        elevation = 8 * density
        importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
    }

    init {
        activity.addContentView(dot, ViewGroup.LayoutParams(size, size))
        dot.post {
            val area = dot.parent as View
            // Cloudflare puts its box on the left.
            moveTo(area.width / 5f, area.height / 2f)
        }
    }

    private val x get() = dot.x + size / 2f
    private val y get() = dot.y + size / 2f

    private fun moveTo(x: Float, y: Float) {
        val area = dot.parent as View
        dot.x = x.coerceIn(0f, area.width.toFloat() - 1) - size / 2f
        dot.y = y.coerceIn(0f, area.height.toFloat() - 1) - size / 2f
    }

    /** True when the key was the pointer's to use. */
    fun onKey(event: KeyEvent): Boolean {
        val down = event.action == KeyEvent.ACTION_DOWN
        val step = pointerStepDp(event.repeatCount) * density
        when (event.keyCode) {
            KeyEvent.KEYCODE_DPAD_LEFT -> if (down) moveTo(x - step, y)
            KeyEvent.KEYCODE_DPAD_RIGHT -> if (down) moveTo(x + step, y)
            KeyEvent.KEYCODE_DPAD_UP -> if (down) moveVertically(-step)
            KeyEvent.KEYCODE_DPAD_DOWN -> if (down) moveVertically(step)
            KeyEvent.KEYCODE_DPAD_CENTER, KeyEvent.KEYCODE_ENTER,
            KeyEvent.KEYCODE_NUMPAD_ENTER, KeyEvent.KEYCODE_BUTTON_A,
            -> if (event.repeatCount == 0) tap(down)
            else -> return false
        }
        return true
    }

    /** At the top or bottom edge the page scrolls instead. */
    private fun moveVertically(dy: Float) {
        val edge = (dot.parent as View).height - 1
        val atEdge = if (dy < 0) y <= web.top + size else y >= edge
        if (atEdge && web.canScrollVertically(dy.toInt())) web.scrollBy(0, dy.toInt()) else moveTo(x, y + dy)
    }

    private fun tap(down: Boolean) {
        val now = SystemClock.uptimeMillis()
        if (down) tapStartedAt = now
        val area = IntArray(2).also { (dot.parent as View).getLocationInWindow(it) }
        val touch = MotionEvent.obtain(
            tapStartedAt, now,
            if (down) MotionEvent.ACTION_DOWN else MotionEvent.ACTION_UP,
            x + area[0], y + area[1], 0,
        ).apply { source = InputDevice.SOURCE_TOUCHSCREEN }
        activity.dispatchTouchEvent(touch)
        touch.recycle()
    }
}
