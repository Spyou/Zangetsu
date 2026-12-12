package com.spyou.watch_app.download

import android.app.Notification
import android.app.NotificationManager
import android.content.Context
import android.os.Build
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.filters.SdkSuppress
import androidx.test.platform.app.InstrumentationRegistry
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith

@RunWith(AndroidJUnit4::class)
@SdkSuppress(minSdkVersion = 36)
class DownloadProgressStyleTest {
    @Test fun buildFrameworkProgressNotificationWithPromotionDisabled() {
        val instrumentation = InstrumentationRegistry.getInstrumentation()
        val context = instrumentation.targetContext
        instrumentation.runOnMainSync {
            val coordinator = DownloadNotifications(context)
            coordinator.enabled = false
            coordinator.foreground(DownloadNotifications.HLS)
            coordinator.event("hls", "progress", mapOf(
                "id" to "fixture", "title" to "Fixture video",
                "progress" to 0.42, "bytes" to 420_000,
            ))
            val notification = coordinator.build()
            assertTrue(Build.VERSION.SDK_INT >= 36)
            assertEquals(Notification.ProgressStyle::class.java.name,
                notification.extras.getString(Notification.EXTRA_TEMPLATE))
            assertEquals(Notification.VISIBILITY_PRIVATE, notification.visibility)
            assertFalse(notification.extras.getBoolean("android.requestPromotedOngoing"))
            assertTrue(notification.extras.getCharSequence(Notification.EXTRA_TEXT).toString().contains("42%"))
            coordinator.foregroundStopped(DownloadNotifications.HLS)
            context.getSystemService(NotificationManager::class.java).cancel(DownloadNotifications.HLS)
        }
    }
}
