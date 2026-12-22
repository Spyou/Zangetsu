package com.spyou.watch_app

import android.content.Context
import android.content.Intent
import android.os.Looper
import android.view.View
import android.view.ViewGroup
import androidx.test.core.app.ApplicationProvider
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMethodCodec
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.android.controller.ActivityController
import org.robolectric.annotation.Config
import java.nio.ByteBuffer
import java.util.concurrent.TimeUnit

@RunWith(RobolectricTestRunner::class)
@Config(manifest = Config.NONE, sdk = [34])
class TvEpisodeCardTest {
    private val context = ApplicationProvider.getApplicationContext<Context>()
    private var answer: BinaryMessenger.BinaryReply? = null
    private lateinit var controller: ActivityController<TvPlayerActivity>
    private val activity get() = controller.get()
    private val card get() = activity.episodeCard
    private val controls get() = activity.findViewById<View>(R.id.controls)
    private val spinner get() = activity.findViewById<View>(R.id.loading)
    private fun pass(ms: Long) = shadowOf(Looper.getMainLooper()).idleFor(ms, TimeUnit.MILLISECONDS)

    @Before
    fun setUp() {
        MainActivity.tvBridge = MethodChannel(object : BinaryMessenger {
            override fun send(channel: String, message: ByteBuffer?) = Unit
            override fun send(channel: String, message: ByteBuffer?, callback: BinaryMessenger.BinaryReply?) {
                message?.rewind()
                val call = message?.let(StandardMethodCodec.INSTANCE::decodeMethodCall)
                if (call?.method == "resolveEpisode") answer = callback
            }
            override fun setMessageHandler(channel: String, handler: BinaryMessenger.BinaryMessageHandler?) = Unit
        }, "test")
        TvPlayerActivity.cardData = mapOf("isMovie" to false, "still" to true, "episodes" to listOf(
            mapOf("index" to 0, "cardNumber" to 7.0, "cardName" to "The River", "season" to 2),
            mapOf("index" to 1, "cardNumber" to 8.0, "cardName" to null, "season" to 2),
        ))
    }

    @After
    fun tearDown() {
        if (::controller.isInitialized) controller.destroy()
        MainActivity.tvBridge = null
        TvPlayerActivity.cardData = emptyMap()
    }

    private fun open(position: Long = 0L, url: String? = "file:///dev/null", shown: Boolean = true) {
        controller = Robolectric.buildActivity(TvPlayerActivity::class.java, Intent(context, TvPlayerActivity::class.java)
            .putExtra(TvPlayerActivity.EXTRA_URL, url)
            .putExtra(TvPlayerActivity.EXTRA_RESOLVE_ON_OPEN, url == null)
            .putExtra(TvPlayerActivity.EXTRA_TITLE, "Show")
            .putExtra(TvPlayerActivity.EXTRA_EP_COUNT, 2)
            .putExtra(TvPlayerActivity.EXTRA_POSITION, position)).create()
        if (shown) controller.start().resume().visible()
    }

    private fun next() {
        // The stand-in file fails at once; carry on as if episode one were playing.
        TvPlayerActivity::class.java.getDeclaredField("switching")
            .apply { isAccessible = true }.setBoolean(activity, false)
        TvPlayerActivity::class.java
            .getDeclaredMethod("loadEpisode", Int::class.java, Boolean::class.java)
            .apply { isAccessible = true }.invoke(activity, 1, false)
    }

    private fun reply(value: Any?) {
        val sent = StandardMethodCodec.INSTANCE.encodeSuccessEnvelope(value)
        sent.flip()
        answer!!.reply(sent)
    }

    @Test
    fun `opens on the card, under the controls and never focusable`() {
        open(position = 760_000L, shown = false)
        assertTrue(card.isActive)
        assertFalse(card.isFocusable)
        assertEquals("Resuming from 12:40", card.status)
        assertEquals(EpisodeCardView.Info("7", "Show", "The River", "Season 2 · Episode 7"), activity.cardInfo(0))
        assertEquals("Show", activity.cardInfo(1).name)
        assertEquals(View.GONE, spinner.visibility)
        assertEquals(0f, card.translationZ)
        val root = card.parent as ViewGroup
        assertTrue(root.indexOfChild(card) < root.indexOfChild(controls))
    }

    @Test
    fun `says finding, then resuming once the source is known`() {
        open(url = null)
        assertEquals("Finding sources…", card.status)
        reply(mapOf("url" to "file:///dev/null", "positionMs" to 760_000))
        assertEquals("Resuming from 12:40", card.status)
        assertTrue(card.isActive)
    }

    @Test
    fun `next episode covers the old picture without a spinner`() {
        open()
        card.dismiss()
        next()
        assertTrue(card.isActive)
        assertFalse(card.isUp)
        pass(EpisodeCardView.HOLD_MS + 10)
        assertTrue(card.isUp)
        assertEquals(View.GONE, spinner.visibility)
        assertEquals(View.GONE, controls.visibility)
    }

    @Test
    fun `a next episode that cannot be found gives the old one back`() {
        open()
        card.dismiss()
        next()
        pass(EpisodeCardView.HOLD_MS + 10)
        reply(null)
        assertFalse(card.isActive)
        assertEquals(View.GONE, spinner.visibility)
        assertEquals(View.VISIBLE, controls.visibility)
        assertFalse(activity.isFinishing)
        next()
        assertTrue(card.isActive)
    }

    @Test
    fun `a movie shows only its name`() {
        TvPlayerActivity.cardData = mapOf("isMovie" to true)
        open()
        assertEquals(EpisodeCardView.Info(null, "Show", "Show", ""), activity.cardInfo(0))
    }
}
