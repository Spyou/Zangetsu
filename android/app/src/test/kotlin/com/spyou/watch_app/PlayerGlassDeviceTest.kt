package com.spyou.watch_app

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class PlayerGlassDeviceTest {
    @Test fun verifiesDeviceMinimums() {
        val threshold = 6L * 1024 * 1024 * 1024
        assertTrue(PlayerGlassDevice.supportsLiveBlur(31, false, threshold, false))
        assertFalse(PlayerGlassDevice.supportsLiveBlur(30, false, threshold, false))
        assertFalse(PlayerGlassDevice.supportsLiveBlur(31, true, threshold, false))
        assertFalse(PlayerGlassDevice.supportsLiveBlur(31, false, threshold - 1, false))
        assertFalse(PlayerGlassDevice.supportsLiveBlur(31, false, threshold, true))
    }

    @Test fun rejectsHiddenAndProtectedSurfaces() {
        for (mode in listOf("auto", "live")) {
            assertTrue(PlayerGlassDevice.useLiveBlur(mode, true, false, true))
            assertFalse(PlayerGlassDevice.useLiveBlur(mode, false, false, true))
            assertFalse(PlayerGlassDevice.useLiveBlur(mode, true, false, false))
            assertFalse(PlayerGlassDevice.useLiveBlur(mode, true, true, true))
            assertFalse(PlayerGlassDevice.useLiveBlur(mode, true, null, true))
        }
        assertFalse(PlayerGlassDevice.useLiveBlur("off", true, false, true))
    }
}
