package com.spyou.watch_app

import android.content.Context
import android.content.Intent
import android.net.Uri
import androidx.media3.common.C
import androidx.media3.common.Format
import androidx.media3.common.MediaItem
import androidx.media3.common.TrackGroup
import androidx.media3.common.Tracks
import androidx.media3.common.VideoSize
import androidx.test.core.app.ApplicationProvider
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMethodCodec
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.shadows.ShadowDialog
import org.robolectric.shadows.ShadowLooper
import org.robolectric.shadows.ShadowSystemClock
import java.lang.reflect.Proxy
import java.nio.ByteBuffer
import java.time.Duration

@RunWith(RobolectricTestRunner::class)
@Config(manifest = Config.NONE, sdk = [34], qualifiers = "port")
class PhonePlayerSettingsTest {
    private fun player(mode: String?, check: (PhonePlayerActivity) -> Unit) {
        val context = ApplicationProvider.getApplicationContext<Context>()
        val controller = Robolectric.buildActivity(PhonePlayerActivity::class.java, Intent(context, PhonePlayerActivity::class.java)
            .putExtra(PhonePlayerIntent.EXTRA_URL, "file:///dev/null")
            .putExtra(PhonePlayerIntent.EXTRA_CLOSE_CONFIRMATION, mode)).create()
        try {
            controller.get().playbackStarted = true
            controller.get().loadingActions.visibility = android.view.View.GONE
            check(controller.get())
        } finally {
            controller.destroy()
        }
    }

    @Test fun directClosesAtOnce() = player("direct") { it.requestClose(); assertTrue(it.isFinishing) }

    @Test fun aMissingSettingClosesAtOnce() = player(null) { it.requestClose(); assertTrue(it.isFinishing) }

    @Test fun doubleBackNeedsASecondPressSoonAfter() = player("double_back") {
        ShadowSystemClock.advanceBy(Duration.ofSeconds(5))
        it.requestClose()
        assertFalse(it.isFinishing)
        ShadowSystemClock.advanceBy(Duration.ofSeconds(3))
        it.requestClose()
        assertFalse("too late to count as the second press", it.isFinishing)
        ShadowSystemClock.advanceBy(Duration.ofMillis(500))
        it.requestClose()
        assertTrue(it.isFinishing)
    }

    @Test fun confirmAsksFirst() = player("confirm") {
        it.requestClose()
        assertFalse(it.isFinishing)
        val dialog = ShadowDialog.getLatestDialog() as android.app.AlertDialog
        dialog.getButton(android.app.AlertDialog.BUTTON_POSITIVE).performClick()
        ShadowLooper.idleMainLooper()
        assertTrue(it.isFinishing)
    }

    @Test fun nothingToConfirmBeforePlaybackStarts() = player("confirm") {
        it.playbackStarted = false
        it.requestClose()
        assertTrue(it.isFinishing)
    }

    @Test fun aTranslationOnlyLandsOnItsOwnEpisode() = player("direct") {
        it.currentIndex = 2
        it.switching = false
        assertTrue(it.acceptsSubtitleFor(2, automatic = true))
        assertFalse(it.acceptsSubtitleFor(1, automatic = true))
        it.switching = true
        assertFalse(it.acceptsSubtitleFor(2, automatic = false))
    }

    /** What the player asked Dart to translate, given its subtitle files as language to label. */
    private fun translated(to: String, preference: String, vararg files: Pair<String, String>): List<String?> {
        val urls = mutableListOf<String?>()
        val messenger = object : BinaryMessenger {
            override fun send(channel: String, message: ByteBuffer?) = Unit
            override fun send(channel: String, message: ByteBuffer?, callback: BinaryMessenger.BinaryReply?) {
                message!!.rewind()
                val call = StandardMethodCodec.INSTANCE.decodeMethodCall(message)
                if (call.method == "autoTranslateSubtitle") urls += call.argument<String>("url")
            }
            override fun setMessageHandler(channel: String, handler: BinaryMessenger.BinaryMessageHandler?) = Unit
        }
        val field = PhonePlayerBridge::class.java.getDeclaredField("channel").apply { isAccessible = true }
        val before = field.get(PhonePlayerBridge)
        field.set(PhonePlayerBridge, MethodChannel(messenger, "test"))
        try {
            player("direct") { activity ->
                activity.intent.putExtra(PhonePlayerIntent.EXTRA_AUTO_TRANSLATE_TO, to)
                activity.subtitlePreference = preference
                val configs = files.map { (language, label) ->
                    MediaItem.SubtitleConfiguration.Builder(Uri.parse("https://subs.test/$language.srt"))
                        .setLanguage(language).setLabel(label).build()
                }
                val tracks = Tracks(files.map { (language, label) ->
                    val format = Format.Builder().setSampleMimeType("application/x-subrip").setLanguage(language).setLabel(label).build()
                    Tracks.Group(TrackGroup(language, format), false, intArrayOf(C.FORMAT_HANDLED), booleanArrayOf(false))
                })
                val item = MediaItem.Builder().setUri("https://video.test/a.mkv").setSubtitleConfigurations(configs).build()
                val real = activity.player
                activity.player = Proxy.newProxyInstance(javaClass.classLoader, arrayOf(VideoEngine::class.java)) { _, method, _ ->
                    when (method.name) {
                        "getCurrentMediaItem" -> item
                        "getCurrentTracks" -> tracks
                        "getVideoSize" -> VideoSize(1920, 800)
                        else -> error(method.name)
                    }
                } as VideoEngine
                try {
                    activity.maybeAutoTranslate(tracks)
                    activity.maybeAutoTranslate(tracks)
                    activity.intent.putExtra(PhonePlayerIntent.EXTRA_SHOW_QUALITY, true)
                    assertEquals("1080p", activity.qualityLabel())
                } finally {
                    activity.player = real
                }
            }
        } finally {
            field.set(PhonePlayerBridge, before)
        }
        return urls
    }

    @Test fun autoTranslateRunsOnceAndOnlyWhenNeeded() {
        val spanish = "es" to "Spanish"
        val french = "fr" to "French"
        assertEquals(listOf("https://subs.test/es.srt"), translated("hi", "", spanish, french))
        assertEquals("the preferred one is translated", listOf("https://subs.test/fr.srt"), translated("hi", "fr", spanish, french))
        assertEquals("already there", emptyList<String?>(), translated("hi", "", spanish, "hi" to "Hindi"))
        assertEquals("setting is off", emptyList<String?>(), translated("", "", spanish))
        assertEquals("subtitles are off", emptyList<String?>(), translated("hi", "off", spanish))
    }
}
