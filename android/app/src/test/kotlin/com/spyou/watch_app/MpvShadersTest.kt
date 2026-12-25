package com.spyou.watch_app

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class MpvShadersTest {
    @Test
    fun `1080p upscales on a 1080p screen, 1440p does not`() {
        assertTrue(MpvEngine.upscales(1920, 1080, 1920, 1080))
        assertTrue(MpvEngine.upscales(1080, 1920, 1080, 1920))
        assertFalse(MpvEngine.upscales(2560, 1440, 2400, 1080))
        assertFalse(MpvEngine.upscales(3840, 2160, 2400, 1080))
        assertFalse(MpvEngine.upscales(0, 0, 1920, 1080))
    }
}
