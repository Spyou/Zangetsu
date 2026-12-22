package com.spyou.watch_app

import androidx.media3.ui.PlayerView

/** What the bridge and MainActivity ask of whichever phone player screen is on top. */
interface PhonePlayerHost {
    val sessionId: Long
    val docked: Boolean
    fun completeDockHandoff()
    fun dockCommand(command: String): Boolean
    fun attachDockView(view: PlayerView)
    fun detachDockView(view: PlayerView)
    fun onDockPipControl(control: String)
    fun onMetadataUpdate(description: String?)
    fun showToast(message: String)
    fun setStatus(text: String)
    fun addLocalSubtitle(path: String, label: String, language: String?, remember: Boolean = true)
    fun updateSubtitlePreference(value: String)
    fun updateSubtitleStyle(
        scale: Float, position: Int, foreground: Int, background: Int,
        outlineType: String, outlineWidth: Float, edgeColor: Int, fontPath: String?,
    )
    fun reopenPausedPip()
    fun pauseDock()
    fun finish()
}

/** The foreground phone player screen (ExoPlayer or mpv; both are [PhonePlayerActivity]). */
object PhonePlayers {
    fun active(): PhonePlayerHost? = PhonePlayerActivity.active
}
