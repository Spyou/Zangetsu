package com.spyou.watch_app

import android.content.Context
import android.content.Intent
import android.os.Looper
import android.view.View
import androidx.test.core.app.ApplicationProvider
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config
import java.nio.ByteBuffer
import java.util.concurrent.TimeUnit

@RunWith(RobolectricTestRunner::class)
@Config(manifest = Config.NONE, sdk = [34])
class EpisodeCardViewTest {
    private val context = ApplicationProvider.getApplicationContext<Context>()
    // Timers only run for a view that is on a screen.
    private fun shownCard() = Robolectric.buildActivity(android.app.Activity::class.java).setup().get()
        .let { activity -> EpisodeCardView(activity).also(activity::setContentView) }
    private fun info(n: String?) = EpisodeCardView.Info(n, "Show", "Name", "Episode $n")
    private fun pass(ms: Long) = shadowOf(Looper.getMainLooper()).idleFor(ms, TimeUnit.MILLISECONDS)

    @Test
    fun `a fast video never shows the card`() {
        val card = shownCard()
        var revealed = false
        card.onRevealed = { revealed = true }
        card.start(info("7"), solid = true)
        assertEquals(View.VISIBLE, card.visibility)
        pass(EpisodeCardView.HOLD_MS - 50)
        card.leave()
        pass(2_000)
        assertFalse(revealed)
        assertEquals(View.GONE, card.visibility)
    }

    @Test
    fun `a slow video shows it and an error clears it at once`() {
        val card = shownCard()
        card.start(info("7"), solid = false)
        assertFalse(card.isUp)
        pass(EpisodeCardView.HOLD_MS + 10)
        assertTrue(card.isUp)
        card.dismiss()
        assertFalse(card.isActive)
        assertEquals(View.GONE, card.visibility)
    }

    @Test
    fun `with motion off it goes as soon as the video is ready`() {
        val card = shownCard().apply { still = true }
        card.start(info("8"), from = "7", solid = false)
        pass(EpisodeCardView.HOLD_MS + 10)
        assertTrue(card.isUp)
        card.leave()
        assertEquals(View.GONE, card.visibility)
    }

    @Test
    fun `a card the app already shows carries on without the hold`() {
        val card = shownCard()
        card.start(info("7"), solid = true, shownMs = 1_200)
        assertTrue(card.isUp)
    }

    @Test
    fun `episode numbers read naturally`() {
        assertEquals("7", EpisodeCardView.numberText(7.0))
        assertEquals("12.5", EpisodeCardView.numberText(12.5))
        assertEquals("0", EpisodeCardView.numberText(0.0))
        assertNull(EpisodeCardView.numberText(null))
        assertNull(EpisodeCardView.numberText(Double.NaN))
    }

    @Test
    fun `player opens on the card and an error replaces it`() {
        val intent = Intent(context, PhonePlayerActivity::class.java)
            .putExtra(PhonePlayerIntent.EXTRA_URL, "file:///dev/null")
            .putExtra(PhonePlayerIntent.EXTRA_TITLE, "Show")
            .putExtra(PhonePlayerIntent.EXTRA_EP_LABELS, arrayOf("Pilot"))
            .putExtra(PhonePlayerIntent.EXTRA_POSITION, 760_000L)
        val controller = Robolectric.buildActivity(PhonePlayerActivity::class.java, intent).create()
        val activity = controller.get()
        assertTrue(activity.episodeCard.isActive)
        assertEquals("Resuming from 12:40", activity.episodeCard.status)
        assertEquals(EpisodeCardView.Info(null, "Show", "Pilot", ""), activity.cardInfo(0))
        activity.showLoadError("No")
        assertFalse(activity.episodeCard.isActive)
        assertEquals(View.VISIBLE, activity.loadingOverlay.visibility)
        assertEquals(View.VISIBLE, activity.loadingActions.visibility)
        controller.destroy()
    }

    @Test
    fun `retrying a failed next episode clears the error for the card`() {
        val messenger = object : BinaryMessenger {
            override fun send(channel: String, message: ByteBuffer?) = Unit
            override fun send(channel: String, message: ByteBuffer?, callback: BinaryMessenger.BinaryReply?) = Unit
            override fun setMessageHandler(channel: String, handler: BinaryMessenger.BinaryMessageHandler?) = Unit
        }
        val channel = PhonePlayerBridge::class.java.getDeclaredField("channel").apply { isAccessible = true }
        channel.set(null, MethodChannel(messenger, "test"))
        val intent = Intent(context, PhonePlayerActivity::class.java)
            .putExtra(PhonePlayerIntent.EXTRA_URL, "file:///dev/null")
            .putExtra(PhonePlayerIntent.EXTRA_EP_COUNT, 2)
            .putExtra(PhonePlayerIntent.EXTRA_EP_LABELS, arrayOf("One", "Two"))
        val controller = Robolectric.buildActivity(PhonePlayerActivity::class.java, intent).create()
        try {
            val activity = controller.get()
            activity.hideLoading()
            activity.loadEpisode(1)
            assertTrue(activity.episodeCard.isActive)
            activity.failSwitch()
            assertEquals(View.VISIBLE, activity.loadingOverlay.visibility)
            assertFalse(activity.episodeCard.isActive)
            activity.loadEpisode(1)
            assertEquals(View.GONE, activity.loadingOverlay.visibility)
            assertEquals(View.GONE, activity.loadingActions.visibility)
            assertTrue(activity.episodeCard.isActive)
        } finally {
            controller.destroy()
            channel.set(null, null)
        }
    }
}
