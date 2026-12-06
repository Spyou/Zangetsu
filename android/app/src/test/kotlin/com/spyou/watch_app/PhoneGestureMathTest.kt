package com.spyou.watch_app

import org.junit.Assert.assertEquals
import org.junit.Test

class PhoneGestureMathTest {
    private val min = 60_000L

    @Test fun spanGrowsWithTheVideo() {
        assertEquals(min, PhoneGestureMath.scrubSpanMs(25 * min))
        assertEquals(min, PhoneGestureMath.scrubSpanMs(10 * min))
        assertEquals(90_000L, PhoneGestureMath.scrubSpanMs(30 * min))
        assertEquals(90_000L, PhoneGestureMath.scrubSpanMs(59 * min))
        assertEquals(2 * min, PhoneGestureMath.scrubSpanMs(60 * min))
        assertEquals(2 * min, PhoneGestureMath.scrubSpanMs(180 * min))
    }

    @Test fun spanNeverPassesTheVideo() {
        assertEquals(30_000L, PhoneGestureMath.scrubSpanMs(30_000L))
        assertEquals(0L, PhoneGestureMath.scrubSpanMs(0L))
    }

    @Test fun aSmallSwipeIsASmallMove() {
        // 10% of the width on a 25 minute episode is 6 seconds, not minutes.
        assertEquals(100_000L + 6_000L, PhoneGestureMath.scrubTargetMs(100_000L, 100f, 1000f, 25 * min))
        assertEquals(100_000L - 6_000L, PhoneGestureMath.scrubTargetMs(100_000L, -100f, 1000f, 25 * min))
    }

    @Test fun targetStaysInsideTheVideo() {
        assertEquals(0L, PhoneGestureMath.scrubTargetMs(5_000L, -1000f, 1000f, 25 * min))
        assertEquals(25 * min, PhoneGestureMath.scrubTargetMs(25 * min - 5_000L, 1000f, 1000f, 25 * min))
    }

    @Test fun noDurationOrWidthMeansNoMove() {
        assertEquals(7L, PhoneGestureMath.scrubTargetMs(7L, 100f, 1000f, 0L))
        assertEquals(7L, PhoneGestureMath.scrubTargetMs(7L, 100f, 0f, 25 * min))
    }

    @Test fun slideCoversTheRangeInAboutOneAndAHalfHeights() {
        // 40px of a 400px height moves the value by 6.5%.
        assertEquals(0.565f, PhoneGestureMath.slideValue(0.5f, 40f, 400f), 1e-5f)
        // A full height of travel moves it by 0.65, so the range takes about 1.5 heights.
        assertEquals(0.65f, PhoneGestureMath.slideValue(0f, 400f, 400f), 1e-5f)
        assertEquals(1f, PhoneGestureMath.slideValue(0f, 400f / 0.65f, 400f), 1e-5f)
        assertEquals(0f, PhoneGestureMath.slideValue(0.5f, -400f, 400f), 1e-6f)
        assertEquals(0.5f, PhoneGestureMath.slideValue(0.5f, 40f, 0f), 1e-6f)
    }
}
