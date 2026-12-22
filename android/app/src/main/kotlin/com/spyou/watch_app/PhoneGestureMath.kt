package com.spyou.watch_app

/**
 * How far a finger has to travel for the player's swipe gestures, as plain
 * functions so the feel can be tuned and tested in one place. The mpv player
 * has the same numbers in gesture_math.dart.
 */
internal object PhoneGestureMath {
    /**
     * Time covered by one swipe across the whole width: a minute for an
     * episode, a minute and a half from half an hour, two minutes from an hour,
     * and never more than the video itself. The seek bar is for long jumps; a
     * swipe is for fine moves.
     */
    fun scrubSpanMs(durationMs: Long): Long {
        if (durationMs <= 0L) return 0L
        val span = when {
            durationMs >= 3_600_000L -> 120_000L
            durationMs >= 1_800_000L -> 90_000L
            else -> 60_000L
        }
        return span.coerceAtMost(durationMs)
    }

    /** Where a horizontal drag of [dxPx] lands, starting from [baseMs]. */
    fun scrubTargetMs(baseMs: Long, dxPx: Float, widthPx: Float, durationMs: Long): Long {
        if (durationMs <= 0L || widthPx <= 0f) return baseMs
        val delta = (dxPx / widthPx * scrubSpanMs(durationMs)).toLong()
        return (baseMs + delta).coerceIn(0L, durationMs)
    }

    /** A swipe of one full height moves brightness or volume by 0.65 of its range. */
    private const val SLIDE_SENSITIVITY = 0.65f

    /** Heights of finger travel that cover the whole 0..1 range (about 1.5). */
    const val SLIDE_HEIGHTS = 1f / SLIDE_SENSITIVITY

    /** A swipe must be this much more along one axis than the other to count. */
    const val DOMINANCE_RATIO = 1.2f

    /** A vertical swipe must travel at least this part of the height to start. */
    const val VERTICAL_START_FRACTION = 0.06f

    /** The 0..1 value after dragging up by [dragUpPx] from [start]. */
    fun slideValue(start: Float, dragUpPx: Float, heightPx: Float, heights: Float = SLIDE_HEIGHTS): Float {
        if (heightPx <= 0f || heights <= 0f) return start
        return (start + dragUpPx / (heightPx * heights)).coerceIn(0f, 1f)
    }

    /** What a swipe does: 1 seek, 2 brightness / volume, 3 rotate, 4 nothing (turned off in Settings). */
    fun swipeMode(horizontal: Boolean, rotates: Boolean, seekOn: Boolean, slideOn: Boolean): Int = when {
        horizontal -> if (seekOn) 1 else 4
        rotates -> 3
        else -> if (slideOn) 2 else 4
    }
}
