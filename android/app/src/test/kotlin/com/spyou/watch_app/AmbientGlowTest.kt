package com.spyou.watch_app

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class AmbientGlowTest {
    @Test
    fun `white frame glows white with a darker lower half`() {
        val (top, bottom) = ambientGlowColors(IntArray(16) { 0xFFFFFFFF.toInt() })
        assertEquals(0xFFFFFFFF.toInt(), top)
        assertEquals(140, (bottom shr 16) and 0xFF)
    }

    @Test
    fun `black frame stays a near-black lift`() {
        val (top, bottom) = ambientGlowColors(IntArray(16) { 0xFF000000.toInt() })
        assertEquals(22, top and 0xFF)
        assertEquals(12, bottom and 0xFF)
    }

    @Test
    fun `average of black and white lands in the middle`() {
        val pixels = IntArray(8) { 0xFF000000.toInt() } + IntArray(8) { 0xFFFFFFFF.toInt() }
        val (top, _) = ambientGlowColors(pixels)
        assertEquals(149, top and 0xFF)
    }

    @Test
    fun `4 by 3 video in a 16 by 9 view crops the side bars`() {
        val (x, y, w, h) = videoSampleRect(32, 18, 4, 3)
        assertEquals(4, x)
        assertEquals(0, y)
        assertEquals(24, w)
        assertEquals(18, h)
    }

    @Test
    fun `wide video crops top and bottom bars`() {
        val (x, y, w, h) = videoSampleRect(32, 18, 21, 9)
        assertEquals(0, x)
        assertEquals(2, y)
        assertEquals(32, w)
        assertEquals(14, h)
    }

    @Test
    fun `landscape ambient runs only when all guardrails hold`() {
        assertTrue(
            shouldRunLandscapeAmbient(
                ambientEnabled = true,
                isLandscape = true,
                watchPage = false,
                inPip = false,
                docked = false,
                resizeModeFit = true,
                resumed = true,
            ),
        )
        assertFalse(
            shouldRunLandscapeAmbient(
                ambientEnabled = false,
                isLandscape = true,
                watchPage = false,
                inPip = false,
                docked = false,
                resizeModeFit = true,
            ),
        )
        assertFalse(
            shouldRunLandscapeAmbient(
                ambientEnabled = true,
                isLandscape = false,
                watchPage = false,
                inPip = false,
                docked = false,
                resizeModeFit = true,
            ),
        )
        assertFalse(
            shouldRunLandscapeAmbient(
                ambientEnabled = true,
                isLandscape = true,
                watchPage = true,
                inPip = false,
                docked = false,
                resizeModeFit = true,
            ),
        )
        assertFalse(
            shouldRunLandscapeAmbient(
                ambientEnabled = true,
                isLandscape = true,
                watchPage = false,
                inPip = true,
                docked = false,
                resizeModeFit = true,
            ),
        )
        assertFalse(
            shouldRunLandscapeAmbient(
                ambientEnabled = true,
                isLandscape = true,
                watchPage = false,
                inPip = false,
                docked = true,
                resizeModeFit = true,
            ),
        )
        assertFalse(
            shouldRunLandscapeAmbient(
                ambientEnabled = true,
                isLandscape = true,
                watchPage = false,
                inPip = false,
                docked = false,
                resizeModeFit = false,
            ),
        )
        assertFalse(
            shouldRunLandscapeAmbient(
                ambientEnabled = true,
                isLandscape = true,
                watchPage = false,
                inPip = false,
                docked = false,
                resizeModeFit = true,
                resumed = false,
            ),
        )
    }

    @Test
    fun `edge sampling isolates left, right, top, and bottom zones independently`() {
        // 4x4 frame: left col pure red, right col pure blue, middle cols pure green.
        val pixels = IntArray(16)
        val red = 0xFFC83232.toInt()
        val blue = 0xFF3232C8.toInt()
        val green = 0xFF32C832.toInt()
        for (y in 0 until 4) {
            pixels[y * 4 + 0] = red
            pixels[y * 4 + 1] = green
            pixels[y * 4 + 2] = green
            pixels[y * 4 + 3] = blue
        }
        val edges = ambientEdgeGlowColors(pixels, 4, 4)
        // Left strip samples col 0 (red-dominant), right strip samples col 3 (blue-dominant).
        assertTrue(((edges.left shr 16) and 0xFF) > (edges.left and 0xFF))
        assertTrue((edges.right and 0xFF) > ((edges.right shr 16) and 0xFF))
        // Top and bottom strips span all 4 cols (green-dominant).
        assertTrue(((edges.top shr 8) and 0xFF) > ((edges.top shr 16) and 0xFF))
        assertEquals(edges.top, edges.bottom)
        assertTrue(ambientEdgeLuminance(edges) >= 28)

        val empty = ambientEdgeGlowColors(IntArray(0), 0, 0)
        assertEquals(0xFF000000.toInt(), empty.left)
        assertEquals(0xFF000000.toInt(), empty.right)
        assertEquals(0xFF000000.toInt(), empty.top)
        assertEquals(0xFF000000.toInt(), empty.bottom)
    }

    @Test
    fun `landscape sampling cadence, 16x10 crop rect, cinema tone, and deadband-scene-cut behave as tuned`() {
        assertEquals(300L, landscapeAmbientIntervalMs(isLowRamDevice = false))
        assertEquals(1_200L, landscapeAmbientIntervalMs(isLowRamDevice = true))
        assertEquals(750L, LANDSCAPE_AMBIENT_FADE_MS)
        assertEquals(480L, LANDSCAPE_AMBIENT_SCENE_CUT_FADE_MS)
        assertEquals(16, LANDSCAPE_SAMPLE_WIDTH)
        assertEquals(10, LANDSCAPE_SAMPLE_HEIGHT)

        // Bright white frame is softly compressed to muted cinema tone (<200) instead of neon white.
        val whiteCinema = cinemaMoodColor(255, 255, 255)
        assertTrue((whiteCinema and 0xFF) in 160..195)

        // 16x10 frame with black pillarbox bars on cols 0..1 and 14..15;
        // cropRect excludes those bars so left/right pick up the inner picture's 20% strips
        // and leftTop/leftBottom capture vertical halves independently.
        val pixels = IntArray(16 * 10) { 0xFF000000.toInt() }
        for (y in 0 until 10) {
            for (x in 2 until 14) {
                pixels[y * 16 + x] = when {
                    x < 6 && y < 5 -> 0xFFD03030.toInt()
                    x < 6 -> 0xFF30D030.toInt()
                    x >= 10 -> 0xFF3030D0.toInt()
                    else -> 0xFF707070.toInt()
                }
            }
        }
        val cropped = ambientEdgeGlowColors(pixels, 16, 10, cropX = 2, cropY = 0, cropW = 12, cropH = 10)
        assertTrue(((cropped.leftTop shr 16) and 0xFF) > (cropped.leftTop and 0xFF))
        assertTrue(((cropped.leftBottom shr 8) and 0xFF) > ((cropped.leftBottom shr 16) and 0xFF))
        assertTrue((cropped.right and 0xFF) > ((cropped.right shr 16) and 0xFF))

        // Deadband (<10) ignored; moderate change (10..35) smoothed via 0.35 EMA over 750ms;
        // scene cut (>=36) snapped directly over 480ms.
        val base = AmbientEdgeColors(
            left = 0xFF404040.toInt(),
            right = 0xFF404040.toInt(),
            top = 0xFF404040.toInt(),
            bottom = 0xFF404040.toInt(),
        )
        val tinyJitter = base.copy(left = 0xFF464040.toInt())
        assertEquals(null, resolveAmbientEdgeTransition(base, tinyJitter, ready = true))

        val moderate = base.copy(left = 0xFF584040.toInt()) // delta = 24
        val modTransition = resolveAmbientEdgeTransition(base, moderate, ready = true)!!
        assertEquals(750L, modTransition.durationMs)
        // 0x40 (64) + (0x58 (88) - 64) * 0.35 = 72
        assertEquals(72, (modTransition.colors.left shr 16) and 0xFF)

        val sceneCut = base.copy(left = 0xFFB04040.toInt()) // delta = 112
        val cutTransition = resolveAmbientEdgeTransition(base, sceneCut, ready = true)!!
        assertEquals(480L, cutTransition.durationMs)
        assertEquals(0xFFB04040.toInt(), cutTransition.colors.left)
    }
}
