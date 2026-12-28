package com.spyou.watch_app.mihon

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class TvPointerTest {
    @Test
    fun `a single press is fine enough to land on the box, holding is faster but capped`() {
        assertTrue(pointerStepDp(0) <= 12)
        assertTrue(pointerStepDp(5) > pointerStepDp(0))
        assertEquals(pointerStepDp(50), pointerStepDp(500))
    }
}
