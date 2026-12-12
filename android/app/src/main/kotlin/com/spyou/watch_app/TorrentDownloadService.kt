package com.spyou.watch_app

import android.app.Service
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.IBinder
import com.spyou.watch_app.download.DownloadNotifications

/**
 * Minimal foreground service whose ONLY job is to keep the app process alive
 * while a torrent download is running, so [TorrentDownloadEngine]'s session +
 * threads keep going when the app is backgrounded/closed. It owns no torrent
 * logic. Started/stopped by the engine on the active-download count 0↔1.
 */
class TorrentDownloadService : Service() {
    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val n = DownloadNotifications.from(this).foreground(DownloadNotifications.TORRENT)
        if (Build.VERSION.SDK_INT >= 34) {
            startForeground(DownloadNotifications.TORRENT, n, ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC)
        } else {
            startForeground(DownloadNotifications.TORRENT, n)
        }
        return START_NOT_STICKY
    }

    override fun onTimeout(startId: Int, fgsType: Int) {
        stopSelf()
    }

    override fun onDestroy() {
        DownloadNotifications.from(this).foregroundStopped(DownloadNotifications.TORRENT)
        super.onDestroy()
    }
}
