package com.spyou.watch_app

import android.content.Context
import android.content.Intent
import android.content.res.Configuration
import android.view.Gravity
import android.view.LayoutInflater
import android.view.View
import android.view.ViewStub
import android.widget.FrameLayout
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.TextView
import androidx.core.graphics.Insets
import androidx.core.view.ViewCompat
import androidx.core.view.WindowInsetsCompat
import androidx.media3.ui.PlayerView
import androidx.test.core.app.ApplicationProvider
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34])
class PhonePlayerGlassLayoutTest {
    @Test
    @Config(qualifiers = "land")
    fun glassRetainsPlayerBindingInLandscape() = verifyStructure()

    @Test
    @Config(qualifiers = "ldrtl-port")
    fun glassRetainsPlayerBindingInPortraitRtl() = verifyStructure()

    @Test
    @Config(manifest = Config.NONE, qualifiers = "land")
    fun boundDocksStayCompactAfterOrientationLayout() {
        val context = ApplicationProvider.getApplicationContext<Context>()
        val intent = Intent(context, PhonePlayerActivity::class.java)
            .putExtra(PhonePlayerIntent.EXTRA_URL, "file:///dev/null")
            .putExtra(PhonePlayerIntent.EXTRA_PLAYER_UI_STYLE, "glass_dock")
        val controller = Robolectric.buildActivity(PhonePlayerActivity::class.java, intent).create()
        val activity = controller.get()
        try {
            val top = activity.findViewById<LinearLayout>(R.id.top_bar)
            val transport = activity.findViewById<LinearLayout>(R.id.transport_row)
            val timer = activity.findViewById<TextView>(R.id.time_chip)
            val wrap = LinearLayout.LayoutParams.WRAP_CONTENT
            val density = activity.resources.displayMetrics.density
            fun dp(value: Int) = (value * density + 0.5f).toInt()

            fun verifyGlyph(button: ImageView, target: Int, glyph: Int) {
                assertEquals(ImageView.ScaleType.FIT_CENTER, button.scaleType)
                assertEquals(dp(target) - dp(glyph), button.paddingLeft + button.paddingRight)
                assertEquals(dp(target) - dp(glyph), button.paddingTop + button.paddingBottom)
                assertEquals(dp(24), button.drawable.intrinsicWidth)
                assertEquals(dp(24), button.drawable.intrinsicHeight)
            }

            val verify = {
                assertEquals(2, top.childCount)
                assertEquals(Gravity.END or Gravity.CENTER_VERTICAL, top.gravity)
                assertEquals(wrap, top.getChildAt(0).layoutParams.width)
                assertEquals(wrap, top.getChildAt(0).layoutParams.height)
                assertTrue(top.getChildAt(1) is GlassHostLayout)
                verifyGlyph(top.getChildAt(1).findViewById(R.id.btn_back), 48, 22)
                val topDock = (top.getChildAt(0) as FrameLayout).getChildAt(0) as LinearLayout
                for (index in 0 until topDock.childCount) {
                    verifyGlyph(topDock.getChildAt(index) as ImageView, 46, 22)
                }
                assertEquals(dp(10), (top.getChildAt(1).layoutParams as LinearLayout.LayoutParams).marginStart)
                top.measure(
                    View.MeasureSpec.makeMeasureSpec(dp(600), View.MeasureSpec.EXACTLY),
                    View.MeasureSpec.makeMeasureSpec(0, View.MeasureSpec.UNSPECIFIED),
                )
                assertEquals(dp(48), top.getChildAt(0).measuredHeight)
                assertEquals(dp(48), top.getChildAt(1).measuredHeight)

                val params = transport.layoutParams as FrameLayout.LayoutParams
                assertEquals(wrap, params.width)
                assertEquals(wrap, params.height)
                assertEquals(Gravity.CENTER, params.gravity)
                val discs = (0 until transport.childCount)
                    .map(transport::getChildAt).filter { it.visibility == View.VISIBLE }
                assertTrue(discs.all { it is GlassHostLayout })
                verifyGlyph((discs[0] as FrameLayout).getChildAt(0) as ImageView, 52, 28)
                verifyGlyph(discs[1].findViewById(R.id.btn_play), 60, 32)
                verifyGlyph((discs[2] as FrameLayout).getChildAt(0) as ImageView, 52, 28)
                assertEquals(listOf(dp(52), dp(60), dp(52)), discs.map { it.layoutParams.width })
                assertEquals(listOf(dp(52), dp(60), dp(52)), discs.map { it.layoutParams.height })
                val playParams = discs[1].layoutParams as LinearLayout.LayoutParams
                assertEquals(dp(48), playParams.marginStart)
                assertEquals(dp(48), playParams.marginEnd)
                assertEquals(dp(16), timer.paddingStart)
                assertEquals(0, timer.paddingTop)
                assertEquals(View.GONE, activity.findViewById<View>(R.id.quick_actions).visibility)
                val bottom = activity.findViewById<LinearLayout>(R.id.bottom_bar)
                val header = bottom.getChildAt(bottom.indexOfChild(activity.findViewById(R.id.seek)) - 1) as LinearLayout
                assertEquals(Gravity.BOTTOM, header.gravity and Gravity.VERTICAL_GRAVITY_MASK)
                assertEquals(1f, (header.getChildAt(0).layoutParams as LinearLayout.LayoutParams).weight, 0f)
                assertEquals(dp(4), (header.layoutParams as LinearLayout.LayoutParams).bottomMargin)
                val pill = timer.parent as View
                val row = pill.parent as LinearLayout
                assertEquals(pill, row.getChildAt(row.childCount - 1))
                assertEquals(1f, (row.getChildAt(1).layoutParams as LinearLayout.LayoutParams).weight, 0f)
                row.layoutDirection = View.LAYOUT_DIRECTION_LTR
                val width = dp(600)
                row.measure(
                    View.MeasureSpec.makeMeasureSpec(width, View.MeasureSpec.EXACTLY),
                    View.MeasureSpec.makeMeasureSpec(0, View.MeasureSpec.UNSPECIFIED),
                )
                row.layout(0, 0, width, row.measuredHeight)
                assertEquals(width, pill.right)
                assertEquals(dp(46), row.getChildAt(0).measuredHeight)
                val scroll = row.getChildAt(0) as FrameLayout
                val bottomDock = (scroll.getChildAt(0) as FrameLayout).getChildAt(0) as LinearLayout
                for (index in 0 until bottomDock.childCount) {
                    verifyGlyph(bottomDock.getChildAt(index) as ImageView, 46, 22)
                }
                assertEquals(dp(46), pill.measuredHeight)
                val seekParams = activity.findViewById<View>(R.id.seek).layoutParams as LinearLayout.LayoutParams
                assertEquals(dp(8), seekParams.bottomMargin)

                val insets = WindowInsetsCompat.Builder()
                    .setInsets(WindowInsetsCompat.Type.systemBars(), Insets.of(dp(32), dp(4), dp(5), dp(6)))
                    .build()
                ViewCompat.dispatchApplyWindowInsets(activity.findViewById(R.id.controls), insets)
                val topParams = top.layoutParams as FrameLayout.LayoutParams
                val bottomParams = bottom.layoutParams as FrameLayout.LayoutParams
                for (bar in listOf(topParams, bottomParams)) {
                    assertEquals(dp(32) + dp(20), bar.marginStart)
                    assertEquals(bar.marginStart, bar.marginEnd)
                }
                assertEquals(dp(4) + dp(14), topParams.topMargin)
                assertEquals(dp(6) + dp(16), bottomParams.bottomMargin)
                val segment = PhonePlayerActivity::class.java.getDeclaredField("segmentButton")
                    .apply { isAccessible = true }.get(activity) as FrameLayout
                val segmentParams = segment.layoutParams as FrameLayout.LayoutParams
                assertEquals(bottomParams.marginEnd, segmentParams.marginEnd)
                assertEquals(View.GONE, segment.getChildAt(1).visibility)
            }

            verify()
            val video = activity.findViewById<View>(R.id.player_view)
            val back = activity.findViewById<View>(R.id.btn_back)
            fun rotate(orientation: Int) {
                val config = Configuration(activity.resources.configuration).apply {
                    this.orientation = orientation
                }
                @Suppress("DEPRECATION")
                activity.resources.updateConfiguration(config, activity.resources.displayMetrics)
                activity.onConfigurationChanged(config)
            }

            repeat(2) {
                rotate(Configuration.ORIENTATION_PORTRAIT)
                assertTrue((0 until top.childCount).none { top.getChildAt(it) is GlassHostLayout })
                assertEquals(top, back.parent)
                assertNotNull(activity.findViewById<View>(R.id.btn_more))
                assertEquals(View.VISIBLE, activity.findViewById<View>(R.id.watch_info).visibility)
                assertEquals(video, activity.findViewById<View>(R.id.player_view))

                rotate(Configuration.ORIENTATION_LANDSCAPE)
                assertEquals(View.GONE, activity.findViewById<View>(R.id.watch_info).visibility)
                assertEquals(video, activity.findViewById<View>(R.id.player_view))
                verify()
            }
        } finally {
            controller.destroy()
        }
    }

    private fun verifyStructure() {
        val context = ApplicationProvider.getApplicationContext<Context>()
        val root = LayoutInflater.from(context).inflate(R.layout.phone_player_glass, null)
        assertTrue(root.findViewById<View>(R.id.player_view) is PlayerView)
        assertTrue(root.findViewById<View>(R.id.player_root) is FrameLayout)
        assertTrue(root.findViewById<View>(R.id.seek) is WavySeekBar)
        assertTrue(root.findViewById<View>(R.id.watch_info_stub) is ViewStub)
        for (id in listOf(R.id.controls, R.id.time_chip, R.id.btn_back, R.id.btn_more,
            R.id.btn_previous, R.id.btn_next, R.id.btn_play, R.id.loading, R.id.quick_actions)) {
            assertNotNull(root.findViewById<View>(id))
        }
    }
}
