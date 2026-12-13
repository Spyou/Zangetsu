package com.spyou.watch_app.download

import com.spyou.watch_app.R

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.provider.Settings
import android.text.format.Formatter
import androidx.core.app.NotificationCompat
import com.spyou.watch_app.MainActivity
import kotlin.math.ceil

/** The download engines report progress here on the Android main looper. */
internal class DownloadNotifications(private val context: Context) {
    internal data class Transfer(
        val id: String,
        val engine: String,
        val title: String = "Zangetsu",
        val subtitle: String = "",
        val state: String = "queued",
        val progress: Double? = null,
        val bytes: Long? = null,
        val total: Long? = null,
        val speed: Double? = null,
        val samples: Int = 0,
    )

    private val manager = context.getSystemService(NotificationManager::class.java)
    private val handler = Handler(Looper.getMainLooper())
    private val transfers = linkedMapOf<String, Transfer>()
    private val preferences = context.getSharedPreferences("download_notifications", Context.MODE_PRIVATE)
    private val mainUpdate = Runnable { publish() }
    private var updateScheduled = false
    private var lastUpdate = -1000L
    private var foregroundIds = linkedSetOf<Int>()
    private var dismissed = false
    private var lastNotificationId: Int? = null
    private var openRequested = false
    var torrentControl: ((String, String) -> Unit)? = null

    var enabled: Boolean
        get() = preferences.getBoolean("promote", true)
        set(value) {
            preferences.edit().putBoolean("promote", value).apply()
            publish()
        }

    fun requestOpen() { openRequested = true }
    fun consumeOpen(): Boolean = openRequested.also { openRequested = false }

    fun promotionSettings(): Boolean {
        if (Build.VERSION.SDK_INT < 36) return false
        val intent = Intent(Settings.ACTION_APP_NOTIFICATION_PROMOTION_SETTINGS)
            .putExtra(Settings.EXTRA_APP_PACKAGE, context.packageName)
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        return try {
            context.startActivity(intent)
            true
        } catch (_: android.content.ActivityNotFoundException) {
            false
        } catch (_: SecurityException) {
            false
        }
    }

    fun foreground(id: Int): Notification {
        foregroundIds.add(id)
        if (Build.VERSION.SDK_INT >= 26) {
            manager.createNotificationChannel(
                NotificationChannel(CHANNEL, context.getString(R.string.dl_channel_name), NotificationManager.IMPORTANCE_LOW),
            )
        }
        handler.post(mainUpdate)
        return if (foregroundIds.first() == id) build() else build(quietService = true)
    }

    fun foregroundStopped(id: Int) {
        foregroundIds.remove(id)
        if (id == HLS) {
            transfers.values.removeAll {
                it.engine == "hls" && it.state !in setOf("paused", "failed")
            }
        }
        handler.post(mainUpdate)
    }

    fun event(engine: String, event: String, data: Map<*, *>) {
        val id = data["id"] as? String ?: return
        if (!validId(id)) return
        val old = transfers[id] ?: Transfer(id, engine)
        var keyChanged = false
        if (event in setOf("done", "canceled") || data["canceled"] == true) {
            keyChanged = transfers.remove(id) != null
        } else {
            val state = if (event == "progress") "downloading" else event
            val speed = (data["speed"] as? Number)?.toDouble()?.takeIf { it > 0 && it.isFinite() }
            val bytes = (data["bytes"] as? Number)?.toLong()?.takeIf { it >= 0 }
            val progress = (data["progress"] as? Number)?.toDouble()?.takeIf { it in 0.0..1.0 }
            if (transfers.isEmpty()) dismissed = false
            keyChanged = old.state != state || !transfers.containsKey(id)
            transfers[id] = old.copy(
                engine = engine,
                title = (data["title"] as? String)?.take(150) ?: old.title,
                subtitle = (data["subtitle"] as? String)?.take(80) ?: old.subtitle,
                state = state,
                progress = progress ?: old.progress,
                bytes = bytes ?: old.bytes,
                total = (data["total"] as? Number)?.toLong()?.takeIf { it > 0 } ?: old.total,
                speed = if (speed == null) null else (old.speed?.let { 0.7 * it + 0.3 * speed } ?: speed),
                samples = if (speed == null) 0 else (old.samples + 1).coerceAtMost(3),
            )
        }
        val delay = 1000L - (SystemClock.elapsedRealtime() - lastUpdate)
        if (keyChanged || delay <= 0) {
            publish()
        } else if (!updateScheduled) {
            updateScheduled = true
            handler.postDelayed(mainUpdate, delay)
        }
    }

    fun action(command: String, id: String?) {
        if (command == "dismiss") {
            dismissed = true
            return
        }
        val validId = id?.takeIf(::validId) ?: return
        val transfer = transfers[validId]
        if (transfer == null) {
            // An immutable action may outlive the app process. The worker
            // verifies the ID and command against its persisted HLS journal.
            if (command in setOf("resume", "cancel", "retry", "pause")) {
                HlsDownloadService.control(context, command, validId)
            }
            return
        }
        when (command) {
            "pause", "resume", "cancel", "retry" -> {
                if (command !in availableControls(transfer)) return
                if (transfer.engine == "hls") HlsDownloadService.control(context, command, transfer.id)
                if (transfer.engine == "torrent") torrentControl?.invoke(command, transfer.id)
            }
            else -> return
        }
        publish()
    }

    private fun publish() {
        handler.removeCallbacks(mainUpdate)
        updateScheduled = false
        lastUpdate = SystemClock.elapsedRealtime()
        val next = foregroundIds.firstOrNull()
            ?: STANDALONE.takeIf { transfers.values.any { it.engine == "hls" } && !dismissed }
        val previous = lastNotificationId
        if (previous != null && previous != next && previous !in foregroundIds) {
            manager.cancel(previous)
        }
        lastNotificationId = next
        // Android owns a dismissed foreground notice. Keep running the
        // service without reposting it on the next progress tick.
        if (dismissed && previous == next) return
        if (Build.VERSION.SDK_INT >= 24 && !manager.areNotificationsEnabled()) return
        try {
            if (next != null) manager.notify(next, build())
            if (next != previous) {
                for (id in foregroundIds) if (id != next) manager.notify(id, build(quietService = true))
            }
        } catch (_: SecurityException) {
            // Foreground services remain usable if notification permission is denied.
        }
    }

    internal fun build(quietService: Boolean = false): Notification {
        val active = transfers.values.filter { it.state != "paused" && it.state != "failed" }
        val available = if (quietService) emptyList() else
            active.ifEmpty { transfers.values.toList().takeLast(1) }
        val selected = available.singleOrNull()
        val running = available.count { it.state == "downloading" || it.state == "finalizing" }
        val queued = available.count { it.state == "queued" }
        val title = when {
            selected != null -> selected.title
            available.size > 1 -> context.getString(R.string.dl_n_items, available.size)
            else -> "Zangetsu"
        }
        val state = selected?.state ?: "downloading"
        val percent = percent(selected)
        val body = if (selected != null) details(selected, percent) else if (available.isNotEmpty()) {
            val transferred = available.mapNotNull { it.bytes }
            val speed = available.mapNotNull { it.speed }.sum()
            listOfNotNull(
                context.getString(R.string.dl_active_queued, running, queued),
                transferred.takeIf { it.isNotEmpty() }?.sum()?.let { context.getString(R.string.dl_size_downloaded, size(it)) },
                speed.takeIf { it > 0 }?.toLong()?.let { "${size(it)}/s" },
            ).joinToString(" · ")
        } else context.getString(R.string.dl_preparing_all)
        val open = openIntent()
        val ongoing = foregroundIds.isNotEmpty() || state == "downloading"
        val publicVersion = NotificationCompat.Builder(context, CHANNEL)
            .setSmallIcon(android.R.drawable.stat_sys_download)
            .setContentTitle("Zangetsu")
            .setContentText(context.getString(R.string.dl_activity))
            .setVisibility(NotificationCompat.VISIBILITY_PUBLIC)
            .build()
        val actions = mutableListOf<Pair<String, PendingIntent>>()
        if (selected != null) {
            for (command in availableControls(selected)) {
                actions += controlLabel(command) to actionIntent(command, selected.id)
            }
        }
        actions += context.getString(R.string.dl_open) to open
        if (Build.VERSION.SDK_INT >= 36) {
            val builder = Notification.Builder(context, CHANNEL)
                .setSmallIcon(android.R.drawable.stat_sys_download)
                .setContentTitle(title)
                .setSubText(selected?.subtitle?.takeIf { it.isNotBlank() })
                .setContentText(body)
                .setContentIntent(open)
                .setDeleteIntent(actionIntent("dismiss", null))
                .setOnlyAlertOnce(true)
                .setShowWhen(false)
                .setOngoing(ongoing)
                .setVisibility(Notification.VISIBILITY_PRIVATE)
                .setPublicVersion(publicVersion)
                .setStyle(Notification.ProgressStyle().setStyledByProgress(false)
                    .setProgressIndeterminate(percent == null)
                    .setProgress(percent ?: 0))
            for ((label, action) in actions) {
                builder.addAction(Notification.Action.Builder(null, label, action).build())
            }
            val activelyDownloading = available.count { it.state == "downloading" }
            val requested = enabled && !dismissed && activelyDownloading > 0 && canPromote()
            if (requested) {
                builder.addExtras(Bundle().apply { putBoolean(PROMOTION_EXTRA, true) })
                if (percent != null) {
                    builder.setShortCriticalText("$percent%")
                } else if (available.size > 1) {
                    builder.setShortCriticalText(context.getString(R.string.dl_short_count, activelyDownloading))
                }
            }
            val notification = builder.build()
            if (!requested || notification.hasPromotableCharacteristics()) return notification
            return builder.addExtras(Bundle().apply { putBoolean(PROMOTION_EXTRA, false) }).build()
        }
        return NotificationCompat.Builder(context, CHANNEL)
            .setSmallIcon(android.R.drawable.stat_sys_download)
            .setContentTitle(title)
            .setSubText(selected?.subtitle?.takeIf { it.isNotBlank() })
            .setContentText(body)
            .setStyle(NotificationCompat.BigTextStyle().bigText(body))
            .setContentIntent(open)
            .setDeleteIntent(actionIntent("dismiss", null))
            .setOnlyAlertOnce(true)
            .setShowWhen(false)
            .setOngoing(ongoing)
            .setSilent(true)
            .setVisibility(NotificationCompat.VISIBILITY_PRIVATE)
            .setPublicVersion(publicVersion)
            .setProgress(100, percent ?: 0, percent == null)
            .apply { for ((label, action) in actions) addAction(0, label, action) }
            .build()
    }

    private fun controlLabel(command: String): String = context.getString(when (command) {
        "pause" -> R.string.dl_pause
        "resume" -> R.string.dl_resume
        "cancel" -> R.string.dl_cancel
        else -> R.string.dl_retry
    })

    private fun availableControls(transfer: Transfer): List<String> = when (transfer.engine) {
        "hls" -> controls(transfer.state)
        "torrent" -> if (torrentControl != null && transfer.state in setOf("downloading", "paused"))
            controls(transfer.state) else emptyList()
        else -> emptyList()
    }

    private fun details(transfer: Transfer, percent: Int?): String {
        if (transfer.state != "downloading") return when (transfer.state) {
            "queued" -> context.getString(R.string.dl_state_queued)
            "paused" -> context.getString(R.string.dl_state_paused)
            "waitingForNetwork" -> context.getString(R.string.dl_state_waiting)
            "retrying" -> context.getString(R.string.dl_state_retrying)
            "finalizing" -> context.getString(R.string.dl_state_finalizing)
            "failed" -> context.getString(R.string.dl_state_failed)
            else -> context.getString(R.string.dl_state_preparing)
        }
        val bytes = transfer.bytes
        val total = transfer.total
        val speed = transfer.speed
        return listOfNotNull(
            percent?.let { "$it%" },
            bytes?.let { if (total != null) "${size(it)} / ${size(total)}" else context.getString(R.string.dl_size_downloaded, size(it)) },
            speed?.toLong()?.let { "${size(it)}/s" },
            etaSeconds(transfer)?.let { if (it < 60) context.getString(R.string.dl_sec_left, it.toInt()) else context.getString(R.string.dl_min_left, ceil(it / 60.0).toInt()) },
        ).joinToString(" · ").ifEmpty { context.getString(R.string.dl_state_downloading) }
    }

    private fun size(bytes: Long): String = Formatter.formatShortFileSize(context, bytes)

    private fun canPromote(): Boolean = Build.VERSION.SDK_INT >= 36 &&
        manager.areNotificationsEnabled() && manager.canPostPromotedNotifications()

    private fun openIntent(): PendingIntent = PendingIntent.getActivity(
        context, 0,
        Intent(context, MainActivity::class.java)
            .setAction(OPEN)
            .addFlags(Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_SINGLE_TOP),
        PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
    )

    private fun actionIntent(command: String, id: String?): PendingIntent = PendingIntent.getBroadcast(
        context, 0,
        Intent(context, DownloadNotificationReceiver::class.java)
            .setAction("com.spyou.watch_app.download.$command")
            .setData(android.net.Uri.Builder().scheme("zangetsu-download").authority(command)
                .appendPath(id ?: "").build())
            .putExtra("id", id),
        PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
    )

    companion object {
        const val HLS = 4202
        const val TORRENT = 4201
        const val OPEN = "com.spyou.watch_app.download.OPEN"
        private const val STANDALONE = 4203
        private const val CHANNEL = "zangetsu_downloads"
        // Public extras key supported on API 36. The Builder setter is 36.1.
        private const val PROMOTION_EXTRA = "android.requestPromotedOngoing"
        private val identifier = Regex("[A-Za-z0-9_.-]{1,240}")
        private var instance: DownloadNotifications? = null
        fun from(context: Context): DownloadNotifications =
            instance ?: DownloadNotifications(context.applicationContext).also { instance = it }

        fun validId(id: String): Boolean = id != "." && id != ".." && identifier.matches(id)
        fun controls(state: String): List<String> = when (state) {
            "downloading", "retrying", "waitingForNetwork", "queued" -> listOf("pause", "cancel")
            "paused" -> listOf("resume", "cancel")
            "failed" -> listOf("retry")
            else -> emptyList()
        }

        fun percent(transfer: Transfer?): Int? = transfer?.takeIf { it.state == "downloading" }
            ?.progress?.takeIf { it >= 0 && it < 1 }?.let { (it * 100).toInt() }

        fun etaSeconds(transfer: Transfer): Long? {
            val bytes = transfer.bytes ?: return null
            val total = transfer.total ?: return null
            val speed = transfer.speed ?: return null
            if (transfer.samples < 3 || speed <= 0 || bytes >= total) return null
            return ceil((total - bytes) / speed).toLong().takeIf { it in 1..7200 }
        }
    }
}

class DownloadNotificationReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val action = intent.action ?: return
        val prefix = "com.spyou.watch_app.download."
        if (!action.startsWith(prefix)) return
        DownloadNotifications.from(context).action(action.removePrefix(prefix), intent.getStringExtra("id"))
    }
}
