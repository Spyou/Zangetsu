package com.spyou.watch_app

import android.content.Context
import android.view.View
import android.view.ViewGroup
import androidx.test.core.app.ApplicationProvider
import org.junit.Assert.assertEquals
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34])
class GlassHostLayoutTest {
    @Test
    fun attachingVideoLayerDoesNotChangePillMeasurement() {
        val context = ApplicationProvider.getApplicationContext<Context>()
        val view = View(context).apply { layoutParams = ViewGroup.LayoutParams(140, 48) }
        val host = GlassHostLayout(context, view)
        val width = View.MeasureSpec.makeMeasureSpec(1080, View.MeasureSpec.AT_MOST)
        val height = View.MeasureSpec.makeMeasureSpec(600, View.MeasureSpec.AT_MOST)

        fun verifyMeasurement() {
            host.measure(width, height)
            host.layout(0, 0, host.measuredWidth, host.measuredHeight)
            assertEquals(140, host.measuredWidth)
            assertEquals(48, host.measuredHeight)
        }

        verifyMeasurement()
        val layer = GlassVideoBackdrop.Layer(host) { null }
        host.setBackdrop(layer)
        verifyMeasurement()
        assertEquals(0, layer.left)
        assertEquals(0, layer.top)
        assertEquals(host.width, layer.right)
        assertEquals(host.height, layer.bottom)
        host.setBackdrop(null)
        verifyMeasurement()
    }
}
