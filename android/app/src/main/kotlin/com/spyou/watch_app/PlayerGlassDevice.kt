package com.spyou.watch_app

import android.app.ActivityManager
import android.content.Context
import android.content.res.Configuration
import android.os.Build

internal object PlayerGlassDevice {
    private const val MIN_RAM_BYTES = 6L * 1024 * 1024 * 1024

    fun supportsLiveBlur(sdk: Int, lowRam: Boolean, totalRam: Long, television: Boolean): Boolean =
        sdk >= 31 && !lowRam && totalRam >= MIN_RAM_BYTES && !television

    fun supportsLiveBlur(context: Context): Boolean {
        val configuration = context.resources.configuration
        val television = (configuration.uiMode and Configuration.UI_MODE_TYPE_MASK) ==
            Configuration.UI_MODE_TYPE_TELEVISION ||
            context.packageManager.hasSystemFeature("android.software.leanback") ||
            context.packageManager.hasSystemFeature("android.hardware.type.television")
        val manager = context.getSystemService(Context.ACTIVITY_SERVICE) as? ActivityManager
            ?: return false
        val memory = ActivityManager.MemoryInfo()
        manager.getMemoryInfo(memory)
        return supportsLiveBlur(Build.VERSION.SDK_INT, manager.isLowRamDevice, memory.totalMem, television)
    }

    fun useLiveBlur(
        mode: Any?,
        supported: Boolean,
        protectedSurface: Boolean?,
        controlsVisible: Boolean,
    ): Boolean = PhonePlayerIntent.normalizePlayerGlassBlur(mode) != "off" &&
        supported && protectedSurface == false && controlsVisible
}
