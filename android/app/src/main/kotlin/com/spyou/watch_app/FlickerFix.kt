package com.spyou.watch_app

import android.app.Application
import android.content.Context
import android.content.Intent
import io.flutter.FlutterInjector
import io.flutter.embedding.engine.renderer.FlutterRenderer
import io.flutter.embedding.engine.renderer.FlutterUiDisplayListener
import java.io.File

/**
 * The TV setting "Fix screen flickering": draw the app with Skia instead of Impeller.
 *
 * Some TV graphics drivers leave strips of old frames on screen under Impeller (#247).
 * The renderer is fixed once Flutter starts, so the choice is a marker file read at
 * process start. It lives in noBackupFilesDir so it never follows the user to another device.
 *
 * If a launch with the fix on never draws a frame, the next launch turns it off again.
 */
class FlickerFix(dir: File) {
    private val on = File(dir, "flicker_fix_on")
    private val starting = File(dir, "flicker_fix_starting")

    var enabled: Boolean
        get() = on.exists()
        set(value) {
            starting.delete()
            if (value) on.touch() else on.delete()
        }

    /** True when this launch should use the fix. Turns it off if the last launch never drew. */
    fun beginLaunch(): Boolean {
        if (!enabled) return false
        if (starting.exists()) {
            enabled = false
            return false
        }
        return true
    }

    fun markStarting() { starting.touch() }
    fun markStarted() { starting.delete() }

    /** A TV with full storage can refuse the file; that must not stop the app from opening. */
    private fun File.touch() { runCatching { createNewFile() } }

    companion object {
        /** Whether this process is really running on Skia. */
        @Volatile var active = false
            private set

        fun of(context: Context) = FlickerFix(context.noBackupFilesDir)

        /** Must run before anything starts Flutter, background work included. */
        fun applyAtProcessStart(app: Application) {
            val fix = of(app)
            if (!runCatching { fix.beginLaunch() }.getOrDefault(false)) return
            fix.markStarting()
            val loader = FlutterInjector.instance().flutterLoader()
            loader.startInitialization(app)
            loader.ensureInitializationComplete(app, arrayOf("--enable-impeller=false"))
            active = true
            // A background start never draws, so only the screen itself counts from here.
            fix.markStarted()
        }

        /** Call before the engine is created, so a crash while creating it counts too. */
        fun screenStarting(context: Context) {
            if (active) of(context).markStarting()
        }

        /** The fix has worked once a frame is shown. */
        fun watchFirstFrame(context: Context, renderer: FlutterRenderer) {
            if (!active) return
            val fix = of(context)
            if (renderer.isDisplayingFlutterUi) return fix.markStarted()
            renderer.addIsDisplayingFlutterUiListener(object : FlutterUiDisplayListener {
                override fun onFlutterUiDisplayed() {
                    fix.markStarted()
                    renderer.removeIsDisplayingFlutterUiListener(this)
                }

                override fun onFlutterUiNoLongerDisplayed() {}
            })
        }

        /** The renderer can't change while running, so reopen the app in a new process. */
        fun restartApp(context: Context) {
            val pm = context.packageManager
            val launch = pm.getLeanbackLaunchIntentForPackage(context.packageName)
                ?: pm.getLaunchIntentForPackage(context.packageName) ?: return
            context.startActivity(Intent.makeRestartActivityTask(launch.component))
            Runtime.getRuntime().exit(0)
        }
    }
}
