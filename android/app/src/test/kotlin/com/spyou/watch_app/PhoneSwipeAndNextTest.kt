package com.spyou.watch_app

import android.content.Context
import android.content.Intent
import androidx.test.core.app.ApplicationProvider
import org.junit.Assert.assertEquals
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(manifest = Config.NONE, sdk = [34], qualifiers = "port")
class PhoneSwipeAndNextTest {
    private fun mode(horizontal: Boolean, rotates: Boolean = false, seekOn: Boolean = true, slideOn: Boolean = true) =
        PhoneGestureMath.swipeMode(horizontal, rotates, seekOn, slideOn)

    @Test fun eachSettingTurnsOffOnlyItsOwnSwipe() {
        assertEquals(1, mode(horizontal = true, slideOn = false))
        assertEquals(4, mode(horizontal = true, seekOn = false))
        assertEquals(2, mode(horizontal = false, seekOn = false))
        assertEquals(4, mode(horizontal = false, slideOn = false))
        assertEquals(3, mode(horizontal = false, rotates = true, seekOn = false, slideOn = false))
    }

    @Test fun nextFollowsTheListAndFallsBackToTheFollowingEpisode() {
        val context = ApplicationProvider.getApplicationContext<Context>()
        val controller = Robolectric.buildActivity(PhonePlayerActivity::class.java,
            Intent(context, PhonePlayerActivity::class.java)
                .putExtra(PhonePlayerIntent.EXTRA_URL, "file:///dev/null")
                .putExtra(PhonePlayerIntent.EXTRA_NEXT_EPISODES, intArrayOf(3, 2)))
            .create()
        try {
            val activity = controller.get()
            activity.currentIndex = 0
            assertEquals(3, activity.nextIndex())
            activity.currentIndex = 5
            assertEquals(6, activity.nextIndex())
            activity.nextEpisodes = null
            activity.currentIndex = 0
            assertEquals(1, activity.nextIndex())
        } finally {
            controller.destroy()
        }
    }
}
