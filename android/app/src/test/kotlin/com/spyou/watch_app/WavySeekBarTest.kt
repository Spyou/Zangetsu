package com.spyou.watch_app

import android.content.Context
import android.graphics.Bitmap
import android.graphics.Canvas
import android.view.View
import androidx.test.core.app.ApplicationProvider
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(manifest = Config.NONE, sdk = [34])
class WavySeekBarTest {
    @Test
    fun `ribbon math stays strictly above baseY and flattens at endpoints or zero amp`() {
        val baseY = 40f
        val ampPx = 20f
        for (spec in WavySeekBar.RIBBON_SPECS) {
            assertTrue(spec.ampDp in 8.5f..10.0f)
            for (i in 0..100) {
                val u = i / 100f
                val y = WavySeekBar.ribbonY(
                    baseY = baseY,
                    u = u,
                    phase = 1.4f,
                    ampMultiplier = 1f,
                    ampPx = ampPx,
                    spec = spec,
                )
                assertTrue("Expected $y <= $baseY", y <= baseY + 1e-4f)
                assertTrue("Expected $y >= ${baseY - ampPx}", y >= baseY - ampPx - 1e-4f)
                assertEquals(
                    baseY,
                    WavySeekBar.ribbonY(baseY, u, 1.4f, 0f, ampPx, spec),
                    1e-5f,
                )
            }
            assertEquals(baseY, WavySeekBar.ribbonY(baseY, 0f, 1.4f, 1f, ampPx, spec), 1e-5f)
            assertEquals(baseY, WavySeekBar.ribbonY(baseY, 1f, 1.4f, 1f, ampPx, spec), 1e-5f)
        }
    }

    @Test
    fun `wavyEnabled draws cleanly for zero, partial, and full progress`() {
        val context = ApplicationProvider.getApplicationContext<Context>()
        val bar = WavySeekBar(context).apply {
            max = 1000
            setPadding(20, 0, 20, 0)
            setWavyEnabled(true)
            setAccentColor(0xFF9B6DFF.toInt())
            measure(
                View.MeasureSpec.makeMeasureSpec(600, View.MeasureSpec.EXACTLY),
                View.MeasureSpec.makeMeasureSpec(52, View.MeasureSpec.EXACTLY),
            )
            layout(0, 0, 600, 52)
        }
        val bmp = Bitmap.createBitmap(600, 52, Bitmap.Config.ARGB_8888)
        val canvas = Canvas(bmp)
        for (p in listOf(0, 20, 500, 1000)) {
            bar.progress = p
            bar.secondaryProgress = (p + 150).coerceAtMost(1000)
            bar.draw(canvas)
        }
        bar.setWavyEnabled(false)
        bar.draw(canvas)
        bmp.recycle()
        assertEquals("seekbarStyle", PhonePlayerIntent.EXTRA_SEEKBAR_STYLE)
    }
}
