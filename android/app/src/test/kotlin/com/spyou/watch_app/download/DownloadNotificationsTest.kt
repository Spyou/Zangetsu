package com.spyou.watch_app.download

import android.app.Notification
import android.app.NotificationManager
import android.content.Context
import android.os.Looper
import androidx.test.core.app.ApplicationProvider
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config
import java.time.Duration

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [33])
class DownloadNotificationsTest {
    private val context = ApplicationProvider.getApplicationContext<Context>()

    @Test fun `legacy notification renders progress and redacts lock screen title`() {
        val notifications = DownloadNotifications(context)
        assertTrue(notifications.enabled)
        notifications.foreground(DownloadNotifications.HLS)
        notifications.event("hls", "progress", mapOf(
            "id" to "episode_1", "title" to "Fixture show", "subtitle" to "S01 E03 · 1080p",
            "progress" to 0.68, "bytes" to 544_000_000, "total" to 800_000_000,
        ))
        val notification = notifications.build()
        assertEquals("Fixture show", notification.extras.getCharSequence(Notification.EXTRA_TITLE))
        assertEquals(68, notification.extras.getInt(Notification.EXTRA_PROGRESS))
        assertEquals(Notification.VISIBILITY_PRIVATE, notification.visibility)
        assertEquals("Zangetsu", notification.publicVersion.extras.getCharSequence(Notification.EXTRA_TITLE))
        assertFalse(notification.extras.getBoolean("android.requestPromotedOngoing"))
        assertEquals(listOf("Pause", "Cancel", "Downloads"), notification.actions.map { it.title.toString() })
    }

    @Test fun `aggregate counts tasks and finalization has no percentage`() {
        val notifications = DownloadNotifications(context)
        notifications.foreground(DownloadNotifications.HLS)
        notifications.event("hls", "progress", mapOf("id" to "one", "progress" to 0.8))
        notifications.event("torrent", "queued", mapOf("id" to "two"))
        val aggregate = notifications.build()
        assertTrue(aggregate.extras.getBoolean(Notification.EXTRA_PROGRESS_INDETERMINATE))
        assertTrue(aggregate.extras.getCharSequence(Notification.EXTRA_TEXT).toString().contains("1 active · 1 queued"))
        notifications.event("torrent", "done", mapOf("id" to "two"))
        notifications.event("hls", "finalizing", mapOf("id" to "one", "progress" to 1.0))
        assertEquals("Finalizing download", notifications.build().extras.getCharSequence(Notification.EXTRA_TEXT))
        assertEquals(listOf("Downloads"), notifications.build().actions.map { it.title.toString() })
    }

    @Test fun `coalesces progress and dismissing a card does not cancel tasks`() {
        val notifications = DownloadNotifications(context)
        val manager = context.getSystemService(NotificationManager::class.java)
        notifications.foreground(DownloadNotifications.HLS)
        val looper = shadowOf(Looper.getMainLooper())
        looper.idle()
        notifications.event("hls", "progress", mapOf("id" to "episode", "progress" to 0.1))
        notifications.event("hls", "progress", mapOf("id" to "episode", "progress" to 0.2))
        assertEquals(10, shadowOf(manager).getNotification(DownloadNotifications.HLS).extras.getInt(Notification.EXTRA_PROGRESS))
        looper.idleFor(Duration.ofSeconds(1))
        assertEquals(20, shadowOf(manager).getNotification(DownloadNotifications.HLS).extras.getInt(Notification.EXTRA_PROGRESS))
        notifications.action("dismiss", null)
        manager.cancel(DownloadNotifications.HLS)
        notifications.event("hls", "progress", mapOf("id" to "episode", "progress" to 0.3))
        looper.idleFor(Duration.ofSeconds(1))
        assertEquals(30, notifications.build().extras.getInt(Notification.EXTRA_PROGRESS))
        assertNull(shadowOf(manager).getNotification(DownloadNotifications.HLS))
        notifications.event("hls", "done", mapOf("id" to "episode"))
        notifications.foregroundStopped(DownloadNotifications.HLS)
        manager.cancel(DownloadNotifications.HLS)
        looper.idle()
        assertEquals(0, manager.activeNotifications.size)
    }

    @Test fun `ETA requires known remaining bytes and multiple samples`() {
        val transfer = DownloadNotifications.Transfer(
            "episode", "hls", state = "downloading", speed = 2_000_000.0, samples = 3,
        )
        assertNull(DownloadNotifications.etaSeconds(transfer))
        val measured = transfer.copy(bytes = 20_000_000, total = 100_000_000)
        assertEquals(40L, DownloadNotifications.etaSeconds(measured))
        assertNull(DownloadNotifications.etaSeconds(measured.copy(samples = 1)))
    }
}
