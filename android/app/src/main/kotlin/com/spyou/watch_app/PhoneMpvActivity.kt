package com.spyou.watch_app

import android.app.Activity
import android.animation.ValueAnimator
import android.app.ActivityManager
import android.content.Intent
import android.content.pm.ActivityInfo
import android.content.res.ColorStateList
import android.content.res.Configuration
import android.graphics.Matrix
import android.media.AudioManager
import android.os.Build
import android.os.Bundle
import android.provider.Settings
import android.view.Gravity
import android.view.HapticFeedbackConstants
import android.view.MotionEvent
import android.view.TextureView
import android.view.View
import android.view.ViewGroup
import android.view.ViewStub
import android.view.ViewOutlineProvider
import android.view.WindowManager
import android.view.animation.DecelerateInterpolator
import android.widget.Button
import android.widget.CheckBox
import android.widget.FrameLayout
import android.widget.LinearLayout
import android.widget.ProgressBar
import android.widget.TextView
import androidx.core.graphics.Insets
import androidx.core.view.ViewCompat
import androidx.core.view.WindowInsetsCompat
import androidx.media3.common.C
import androidx.media3.common.MediaItem
import androidx.media3.common.MimeTypes
import androidx.media3.common.PlaybackException
import androidx.media3.common.PlaybackParameters
import androidx.media3.common.Player
import androidx.media3.common.TrackSelectionOverride
import androidx.media3.common.Tracks
import androidx.media3.common.VideoSize
import androidx.media3.common.text.Cue
import androidx.media3.common.util.UnstableApi
import androidx.media3.datasource.DefaultDataSource
import androidx.media3.datasource.DefaultHttpDataSource
import androidx.media3.exoplayer.DefaultRenderersFactory
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.exoplayer.RenderersFactory
import androidx.media3.exoplayer.source.DefaultMediaSourceFactory
import androidx.media3.ui.AspectRatioFrameLayout
import androidx.media3.ui.CaptionStyleCompat
import androidx.media3.ui.PlayerView
import com.spyou.watch_app.cast.CastManager
import io.github.anilbeesetti.nextlib.media3ext.ffdecoder.NextRenderersFactory
import java.util.Locale

/**
 * The phone player screen with libmpv as the video engine. Everything else (UI, menus, dock,
 * progress, subtitles menus) is [PhonePlayerActivity]; this class only swaps the engine parts.
 */
@UnstableApi
class PhoneMpvActivity : PhonePlayerActivity() {

    private var videoSurface: android.view.SurfaceView? = null

    override fun ambientView(): View? = videoSurface

    override fun zoomView(): View? = videoSurface

    // Same effect as Exo's matrix (scale about the centre, then move): a SurfaceView takes
    // scale and translation, which is a cheap composite instead of a redraw inside mpv.
    override fun applyZoom(m: android.graphics.Matrix?) {
        val v = videoSurface ?: return
        v.pivotX = v.width / 2f
        v.pivotY = v.height / 2f
        val z = if (m == null) 1f else zoom
        v.scaleX = z
        v.scaleY = z
        v.translationX = if (m == null) 0f else panX
        v.translationY = if (m == null) 0f else panY
    }

    override val switchPlayerLabel: Int get() = R.string.phone_player_menu_switch_to_exo

    /** mpv draws into its own SurfaceView inside the PlayerView content frame (fit/fill/zoom keep working). */
    override fun attachVideoOutput(engine: VideoEngine) {
        videoSurface = (engine as MpvEngine).createSurface()
        moveVideoTo(playerView)
    }

    /** Puts mpv's picture inside [target]'s content frame. */
    private fun moveVideoTo(target: PlayerView) {
        val surface = videoSurface ?: return
        val frame = target.findViewById<AspectRatioFrameLayout>(androidx.media3.ui.R.id.exo_content_frame) ?: return
        (surface.parent as? android.view.ViewGroup)?.removeView(surface)
        frame.addView(surface, 0, FrameLayout.LayoutParams(
            FrameLayout.LayoutParams.MATCH_PARENT, FrameLayout.LayoutParams.MATCH_PARENT))
        target.findViewById<View>(androidx.media3.ui.R.id.exo_shutter)?.visibility = View.GONE
        player?.videoSize?.takeIf { it.width > 0 && it.height > 0 }
            ?.let { frame.setAspectRatio(it.width.toFloat() / it.height) }
    }

    override fun attachDockView(view: PlayerView) {
        if (!docked || isFinishing) return
        dockView = view
        moveVideoTo(view)
    }

    override fun detachDockView(view: PlayerView) {
        if (dockView !== view) return
        dockView = null
        moveVideoTo(playerView)
    }

    override fun createPlayer(mode: String): VideoEngine {
        val all = runCatching {
            val j = org.json.JSONObject(intent.getStringExtra("mpvOptions") ?: "{}")
            j.keys().asSequence().associateWith { j.getString(it) }
        }.getOrDefault(emptyMap())
        // styledSubtitles is ours, not an mpv option.
        val engine = MpvEngine(this, all - "styledSubtitles", styledAtStart = all["styledSubtitles"] == "yes")
        engine.setListener(object : MpvEngine.Listener {
            override fun onFirstFrame() {
                playbackStarted = true
                sendDiscordPresence()
                PhonePlayerBridge.channel?.invokeMethod(
                    "playbackStarted",
                    mapOf(
                        "index" to currentIndex,
                        "sessionId" to sessionId,
                        "docked" to (docked && dockView != null),
                    ),
                )
                hideLoading()
                showParentalGuide()
                triggerAmbientSample(immediate = true)
            }

            override fun onTracksChanged(tracks: Tracks) {
                if ((player as? MpvEngine)?.qualitiesKnown == true) applyQualityPreference(tracks)
                applyAudioPreference(tracks)
                applySubtitlePreference(tracks)
                maybeAutoTranslate(tracks)
            }

            override fun onCues(cues: List<Cue>) {
                renderSubtitleCues(cues)
            }

            override fun onStateChanged(state: Int) {
                NextEpisodePrecache.setYield(state == Player.STATE_BUFFERING)
                // Natural end: report it so the episode counts as watched even
                // when the stream never told us its length.
                if (state == Player.STATE_ENDED) sendProgress()
                syncPlayIcon()
                sendDiscordPresence()
                updateKeepScreenOn()
                setBuffering(
                    state == Player.STATE_BUFFERING &&
                        loadingOverlay.visibility != View.VISIBLE,
                )
                if (state == Player.STATE_READY) {
                    playbackError = false
                }
                // "End of episode" sleep timer stops here instead of moving on.
                if (state == Player.STATE_ENDED && sleepEndOfEpisode) {
                    fireSleepTimer()
                } else if (state == Player.STATE_ENDED &&
                    autoplayNext &&
                    !switching &&
                    currentIndex + 1 < episodeCount
                ) {
                    loadEpisode(nextIndex())
                }
            }

            override fun onPlayWhenReadyChanged(playWhenReady: Boolean) {
                (seek as? WavySeekBar)?.setPlayingState(playWhenReady)
                syncPlayIcon()
                sendDiscordPresence()
                updateKeepScreenOn()
                updateDockPip()
                if (docked) PhonePlayerBridge.channel?.invokeMethod(
                    "dockPlayingChanged", mapOf("sessionId" to sessionId, "playing" to playWhenReady),
                )
                bumpControls()
                pip.setState(playWhenReady, player?.videoSize?.width ?: 0, player?.videoSize?.height ?: 0)
            }

            override fun onVideoSize(width: Int, height: Int) {
                // PlayerView sizes its picture from the player's video size; with no
                // ExoPlayer attached we tell its content frame the aspect ourselves, so
                // fit / fill / zoom keep working.
                (dockView ?: playerView).findViewById<AspectRatioFrameLayout>(androidx.media3.ui.R.id.exo_content_frame)
                    ?.setAspectRatio(width.toFloat() / height)
                updateDockPip()
                pip.setState(player?.isPlaying == true, width, height)
                refreshEpisodeLine()
            }

            override fun onSeekDone() {
                triggerAmbientSample(immediate = true, delayMs = 120L)
            }

            override fun onError(message: String) {
                playbackError = true
                setBuffering(false)
                // An expired link comes back as 403: ask for fresh links, like the Exo screen does.
                failover(message.contains("403"))
            }
        })
        return engine
    }

    override fun startPlayback(
        engine: VideoEngine,
        url: String,
        headers: Map<String, String>,
        subs: List<MediaItem.SubtitleConfiguration>,
        mime: String?,
        positionMs: Long,
        drmKid: String?,
        drmKey: String?,
    ) {
        // libmpv can't decrypt ClearKey: hand that episode to ExoPlayer.
        if (!drmKid.isNullOrEmpty() || !drmKey.isNullOrEmpty()) {
            toast(getString(R.string.phone_player_switching_player))
            handler.post { requestManualSwitch() }
            return
        }
        // libmpv can't open a magnet either. Dart starts the torrent and gives back a local
        // stream (it also shows the peers / buffering lines while it waits).
        torrentMime = mime == "application/x-bittorrent"
        if (isTorrent(url)) {
            openTorrent(engine as MpvEngine, url, positionMs, subs)
            return
        }
        // Moving off a torrent: let Dart stop it instead of leaving it running until close.
        if (torrentActive) {
            torrentActive = false
            PhonePlayerBridge.channel?.invokeMethod("stopTorrent", mapOf("sessionId" to sessionId))
        }
        (engine as MpvEngine).open(url, headers, positionMs,
            subs = subs.map { Triple(it.uri.toString(), it.label?.toString(), it.language) })
    }

    private var torrentActive = false

    override val handlesTorrents: Boolean get() = true

    override fun styledSubtitles(): Boolean? = (player as? MpvEngine)?.styled

    override fun setStyledSubtitles(on: Boolean) {
        (player as? MpvEngine)?.setStyled(on)
        PhonePlayerBridge.channel?.invokeMethod("setStyledSubtitles", mapOf("sessionId" to sessionId, "value" to on))
        toast(getString(if (on) R.string.phone_player_styled_on else R.string.phone_player_styled_off))
    }

    override fun startTimeoutMs(url: String): Long = if (isTorrent(url)) 240_000L else 30_000L

    private fun openTorrent(
        engine: MpvEngine,
        url: String,
        positionMs: Long,
        subs: List<MediaItem.SubtitleConfiguration>,
    ) {
        setLoadingStatus(getString(R.string.phone_player_finding_peers))
        torrentActive = true
        val generation = mediaGeneration
        val channel = PhonePlayerBridge.channel ?: return
        channel.invokeMethod("resolveTorrent", mapOf("sessionId" to sessionId, "url" to url),
            object : io.flutter.plugin.common.MethodChannel.Result {
                override fun success(result: Any?) {
                    val local = (result as? Map<*, *>)?.get("url") as? String
                    if (!uiAlive() || generation != mediaGeneration || player !== engine) return
                    if (local.isNullOrEmpty()) { failed(getString(R.string.phone_player_torrent_failed)); return }
                    engine.open(local, emptyMap(), positionMs,
                        subs = subs.map { Triple(it.uri.toString(), it.label?.toString(), it.language) })
                }
                override fun error(code: String, message: String?, details: Any?) {
                    if (uiAlive() && generation == mediaGeneration) failed(message ?: getString(R.string.phone_player_torrent_failed))
                }
                override fun notImplemented() = failed(getString(R.string.phone_player_torrent_failed))

                private fun failed(message: String) {
                    toast(message)
                    playbackError = true
                    setBuffering(false)
                    failover(false)
                }
            })
    }

    // Dart tags torrent-container sources whose link is an ordinary web URL.
    private var torrentMime = false

    private fun isTorrent(url: String): Boolean {
        if (torrentMime) return true
        val u = url.trim().lowercase()
        return u.startsWith("magnet:") || u.endsWith(".torrent")
    }

    override fun canAttachSubtitle() = true

    override fun insertSubtitle(engine: VideoEngine, selected: MediaItem.SubtitleConfiguration) {
        (engine as MpvEngine).addSubtitle(selected.uri.toString(), selected.label?.toString(), selected.language)
    }

    // mpv moves any subtitle track (embedded or external) with sub-delay.
    override fun showSubtitleDelay() {
        PhonePlayerSheet(this)
            .setTitle(getString(R.string.phone_player_subtitle_delay))
            .setDelayControl(delayMs) { total -> delayMs = total; (player as? MpvEngine)?.setSubtitleDelay(total) }
            .setOnDismissListener { bumpControls() }
            .showForPlayer()
    }

    override fun enhanceStatus(): EnhanceStatus? {
        val w = player?.videoSize?.width ?: 0
        val h = player?.videoSize?.height ?: 0
        val short = minOf(w, h)
        val upscales = enhance.upscale &&
            MpvEngine.upscales(w, h, videoSurface?.width ?: 0, videoSurface?.height ?: 0)
        if (!upscales && !enhance.sharpen) return null
        return EnhanceStatus(short, if (upscales) short * 2 else short, enhance.sharpen)
    }

    // mpv swaps shaders while playing.
    override fun applyEnhance() { (player as? MpvEngine)?.setShaders(enhance.shaders) }

    // The decoder is an mpv property, so no player is rebuilt: set it and keep playing.
    override fun switchDecoder(mode: String): Boolean {
        val mpv = player as? MpvEngine ?: return false
        decoderOverride = mode
        mpv.setDecoder(mode)
        return true
    }

    // Nothing to rebuild: mpv takes the decoder as a property, and a second engine would
    // have no picture surface (the black-screen-after-decoder-change bug).
    override fun replaceDecoderPlayer(mode: String): VideoEngine {
        val mpv = checkNotNull(player) as MpvEngine
        mpv.setDecoder(mode)
        return mpv
    }
}
