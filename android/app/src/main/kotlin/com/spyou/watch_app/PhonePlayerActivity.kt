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
import android.graphics.Color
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
 * The phone's own native video player.
 *
 * Exists because libmpv fails to link on Android 8 and older — media_kit never
 * initialises there, so the Flutter player comes up white. Reached only when
 * Settings → Playback → the experimental player toggle is on.
 *
 * Nothing about the TV player is shared or subclassed: that file belongs to
 * someone else, and a base class would mean two people editing one file and
 * each able to break the other's platform. The engine setup below is therefore
 * deliberately duplicated, and a decoding or buffering fix has to be made in
 * both places.
 */
@UnstableApi
open class PhonePlayerActivity : Activity(), PhonePlayerHost {

    companion object {
        /** Resting top margin of the content-warnings card (controls hidden). */
        private const val GUIDE_TOP_DP = 24

        private const val TAG = "PhonePlayer"
        private const val REQUEST_SUBTITLE_FILE = 7311
        private const val ROTATION_PULL_DISTANCE_DP = 64

        internal fun megaSkipTarget(position: Long, duration: Long, seconds: Int): Long? {
            if (duration <= 0) return null
            val start = position.coerceIn(0L, duration)
            return start + minOf(seconds.coerceIn(5, 180) * 1000L, duration - start)
        }

        /** Foreground player, so the bridge can push late updates. */
        @JvmStatic
        @Volatile
        var active: PhonePlayerActivity? = null
    }

    internal var player: VideoEngine? = null
    internal lateinit var playerView: PlayerView
    internal lateinit var loading: View

    internal lateinit var loadingOverlay: View
    internal lateinit var loadingBackdrop: android.widget.ImageView
    internal lateinit var episodeCard: EpisodeCardView
    internal lateinit var loadingEpisode: android.widget.TextView
    internal lateinit var loadingStatus: android.widget.TextView
    internal var loadingSpeed: android.widget.TextView? = null

    // Live download speed on the startup loader: the app's own received-bytes
    // counter, sampled once a second. (ExoPlayer's per-request samples were
    // tiny and bursty — 11 KB/s next to 5 MB/s — so they made a poor monitor.)
    internal var lastRxBytes = -1L
    internal var lastRxAt = 0L
    internal var speedSeenAt = 0L
    internal val speedTick = object : Runnable {
        override fun run() {
            val view = loadingSpeed
            if (view != null && loadingUp()) {
                val rx = android.net.TrafficStats.getUidRxBytes(android.os.Process.myUid())
                val now = android.os.SystemClock.elapsedRealtime()
                if (rx != android.net.TrafficStats.UNSUPPORTED.toLong() && lastRxBytes >= 0 && now > lastRxAt) {
                    val perSec = (rx - lastRxBytes) * 1000.0 / (now - lastRxAt)
                    if (perSec >= 1024) {
                        view.text = if (perSec >= 1024 * 1024) "%.1f MB/s".format(perSec / (1024 * 1024))
                        else "${(perSec / 1024).toInt()} KB/s"
                        view.visibility = View.VISIBLE
                        episodeCard.speed = view.text.toString()
                        speedSeenAt = now
                    } else if (now - speedSeenAt > SPEED_HOLD_MS) {
                        // Invisible, not gone: the slot stays so nothing shifts. A short
                        // dip keeps the last value rather than blinking.
                        view.visibility = View.INVISIBLE
                        episodeCard.speed = ""
                    }
                }
                lastRxBytes = rx
                lastRxAt = now
            } else {
                lastRxBytes = -1L
            }
            handler.postDelayed(this, 1000)
        }
    }
    internal lateinit var loadingActions: View
    internal lateinit var loadingTitlePulse: PlaybackTitlePulse

    internal val resolveTimeout = Runnable {
        if (switching) {
            mediaGeneration++
            failSwitch(getString(R.string.phone_player_error_timeout))
        }
    }

    /** A source that buffers forever must not look like a frozen app. */
    /** How long a stream may take to show a first frame. Torrents need much longer. */
    internal open fun startTimeoutMs(url: String): Long = 30_000L

    internal val startTimeout = Runnable {
        if (!playbackStarted) failover()
    }

    internal lateinit var controls: android.widget.FrameLayout
    internal lateinit var quickActions: ViewGroup
    internal lateinit var btnPlay: android.widget.ImageView
    internal lateinit var seek: android.widget.SeekBar
    internal lateinit var seekPreview: PhoneSeekPreview
    internal lateinit var timeText: android.widget.TextView
    internal lateinit var titleText: android.widget.TextView
    internal lateinit var episodeText: android.widget.TextView

    internal val handler = android.os.Handler(android.os.Looper.getMainLooper())

    internal val glassStyle by lazy {
        PhonePlayerIntent.normalizePlayerUiStyle(
            intent.getStringExtra(PhonePlayerIntent.EXTRA_PLAYER_UI_STYLE),
        ) == "glass_dock"
    }
    internal val glassDeviceSupported by lazy { PlayerGlassDevice.supportsLiveBlur(this) }
    internal var glassHudReady = false
    internal var restoreClassicHud: (() -> Unit)? = null
    internal val glassHudActive get() = restoreClassicHud != null
    internal var playerRespectNotch = false
    internal var glassSideInset = 0
    internal var glassBottomInset = 0
    internal val glassHosts = mutableListOf<GlassHostLayout>()
    internal var glassResumed = false
    internal var glassProtection: Boolean? = null
    internal var glassDrmSource = false
    internal var glassEndsAt: TextView? = null
    internal var glassEpisode: TextView? = null
    internal var glassNext: View? = null
    internal val glassStrings by lazy {
        PhonePlayerIntent.headersFromArray(intent.getStringArrayExtra(PhonePlayerIntent.EXTRA_GLASS_STRINGS))
    }
    internal val glassBackdrop by lazy {
        GlassVideoBackdrop(handler, ::textureView, {
            glassHudActive && glassResumed && !docked && !isInPictureInPictureMode && !controlsLocked &&
                window.attributes.flags and WindowManager.LayoutParams.FLAG_SECURE == 0 &&
                PlayerGlassDevice.useLiveBlur(
                    intent.getStringExtra(PhonePlayerIntent.EXTRA_PLAYER_GLASS_BLUR),
                    glassDeviceSupported,
                    glassProtection,
                    controls.visibility == View.VISIBLE,
                )
        }, { glassHosts })
    }
    internal val hideRunnable = Runnable { hideControls() }
    internal var scrubbing = false
    internal var controlsHiding = false
    internal var wavySeekbar = false

    // ── MPV-parity touch gestures ──────────────────────────────────────────
    // Same set as the MPV player: tap toggles chrome; double-tap sides seek
    // (accumulating, with a transient label); horizontal swipe scrubs with a
    // time bubble; vertical swipe left/right adjusts brightness/volume with a
    // Netflix-style HUD; pinch zooms the TextureView (1–4x, pans when zoomed).
    internal var gestureMode = 0 // 0 idle, 1 horizontal scrub, 2 vertical slide, 3 rotate, 4 turned off
    internal var singleFingerRotation = false
    internal var rotationDownX = 0f
    internal var rotationDownY = 0f
    // Smoothed downward speed (px/s) of the single finger, for flick-to-minimize.
    internal var pullLastY = 0f
    internal var pullLastTime = 0L
    internal var pullVelocity = 0f
    internal var speedBeforeHold: PlaybackParameters? = null
    internal var downX = 0f
    internal var downY = 0f
    internal var hSeekBase = 0L
    internal var hSeekTarget = 0L
    internal var vStart = 0f
    internal var vIsBrightness = true
    internal var lastHudPct = -1
    internal val pointers = LinkedHashMap<Int, Pair<Float, Float>>()
    internal var pinchActive = false
    internal var pinchEndAt = 0L
    internal var pinchBaseSpan = 0f
    internal var pinchBaseZoom = 1f
    internal var zoom = 1f
    internal var panX = 0f
    internal var panY = 0f
    internal var dblAccumL = 0L
    internal var dblAccumR = 0L
    internal val resetDbl =
        Runnable {
            dblAccumL = 0L
            dblAccumR = 0L
            dblLeft.visibility = View.GONE
            dblRight.visibility = View.GONE
        }
    internal val hideHud =
        Runnable {
            hudPill.visibility = View.GONE
            seekBubble.visibility = View.GONE
        }
    // Brightness / volume indicator: a bare vertical rail on the side opposite the
    // swiping finger (brightness right, volume left), no background.
    internal lateinit var hudPill: LinearLayout
    internal lateinit var hudBar: HudRailView
    internal lateinit var hudLabel: TextView
    internal lateinit var hudIcon: android.widget.ImageView
    internal lateinit var seekBubble: TextView
    internal lateinit var holdSpeedBadge: TextView
    internal lateinit var rotationPullHint: LinearLayout
    internal lateinit var rotationPullArrow: TextView
    internal lateinit var rotationPullProgress: ProgressBar
    internal lateinit var dblLeft: TextView
    internal lateinit var dblRight: TextView

    internal var lastPresenceAt = 0L
    internal var lastProgressAt = 0L
    internal val ticker = object : Runnable {
        override fun run() {
            syncProgress()
            // A slow heartbeat keeps live tracking (Simkl) advancing during
            // continuous playback; events alone only report the first second.
            val now = android.os.SystemClock.elapsedRealtime()
            if (now - lastPresenceAt >= 10_000L) {
                lastPresenceAt = now
                if (player?.isPlaying == true) sendDiscordPresence()
            }
            // Keeps Continue Watching and the finish-line check moving during
            // playback, so a killed app loses seconds, not the whole episode.
            if (now - lastProgressAt >= 5_000L) {
                lastProgressAt = now
                if (player?.isPlaying == true) sendProgress(periodic = true)
            }
            if (!scrubbing && ::seekPreview.isInitialized) {
                player?.let { seekPreview.warm(it.currentPosition, it.duration) }
            }
            handler.postDelayed(this, 250L)
        }
    }

    internal data class SkipSegment(val start: Long, val end: Long, val label: Int, val auto: Boolean)

    internal lateinit var segmentButton: FrameLayout
    internal lateinit var parentalGuide: ParentalGuideOverlay
    internal var guideShownFor = -1
    internal var guideShift: android.animation.ObjectAnimator? = null
    internal lateinit var segmentLabel: TextView
    internal lateinit var segmentFill: TextView
    internal var segmentProgress = 0
    internal val segmentTimer by lazy {
        android.animation.ValueAnimator.ofInt(0, 10_000).apply {
            duration = 10_000L
            interpolator = android.view.animation.LinearInterpolator()
            addUpdateListener {
                val progress = it.animatedValue as Int
                segmentProgress = progress
                updateSegmentFill()
                if (progress == 10_000 && !segmentControlsVisible()) {
                    segmentButton.visibility = View.GONE
                }
            }
        }
    }
    internal var activeSegment: SkipSegment? = null
    internal var skipSegments = emptyList<SkipSegment>()
    internal var showSegmentButton = false
    internal var skipsRequested = false
    internal val autoSkipped = mutableSetOf<Long>()

    // Up Next card: a countdown pill near the end of an episode.
    internal lateinit var nextUpTheme: PhoneNextUpTheme
    internal lateinit var nextUpStrings: PhoneNextUpStrings
    internal lateinit var nextUpImages: PhoneWatchImages
    internal lateinit var nextUpCard: ViewGroup
    internal lateinit var nextUpThumb: android.widget.ImageView
    internal lateinit var nextUpHeaderText: TextView
    internal lateinit var nextUpTitleText: TextView
    internal lateinit var nextUpPlayBtn: android.widget.ImageButton
    internal lateinit var nextUpCancelBtn: android.widget.ImageButton
    internal lateinit var nextUpProgressBar: View
    internal var nextUpVisible = false
    internal var nextUpTargetIndex = -1
    internal var nextUpDismissedForEpisode = false
    /** The card was opened by tapping Next, not by the credits. */
    internal var nextUpManual = false
    internal var showNextPopup = true
    internal var nextCountdownSecs = 6
    internal var nextUpCountdownTotalMs = 6_000L
    internal var nextUpCountdownEndAtMs = 0L
    internal var episodeThumbs: Array<String> = emptyArray()
    internal var coverUrl = ""
    internal var nextUpLastTickMs = 0L
    internal var episodeNumbers: IntArray = IntArray(0)
    internal var episodeCleanTitles: Array<String> = emptyArray()
    internal val nextUpTick = object : Runnable {
        override fun run() {
            tickNextUpCountdown()
        }
    }

    internal var currentIndex = 0
    // The selected episode can change while the previous stream is still loaded.
    internal var loadedEpisodeIndex = 0
    /** True once the first stream has produced frames: later episode taps
     * resolve inside the miniplayer instead of the fullscreen loader. */
    internal var everPlayed = false
    internal var playbackError = false
    internal var reported = false

    // ── Portrait watch page ──────────────────────────────────────────────
    // Same session concept as the Flutter page: the video+controls area
    // (player_root) stays the live player; the info panel below is
    // presentation only. Fullscreen (landscape) hides the panel and expands
    // the same container — ExoPlayer and PlayerView are never rebuilt.
    final override var sessionId = 0L
        private set
    internal var playerOrientation = "landscape"
    internal var watchPage = false
    internal var portraitFullscreen = false
    internal var orientationObserver: PhoneOrientationObserver? = null
    internal var categories: List<String> = emptyList()
    internal var currentCategory = "sub"
    internal var pendingDesc: String? = null
    internal var descExpanded = false
    internal var watchInfo: ViewGroup? = null
    internal var watchPanel: PhoneWatchPage? = null

    internal var episodeCount = 1
    internal var episodeLabels: Array<String> = emptyArray()
    internal var isMovie = false
    internal var switching = false
    internal var mediaGeneration = 0
    internal var failoverInFlight = false
    internal var engineFallbackRequested = false
    internal val pip by lazy { PipController(this) }
    final override var docked = false
        private set
    internal var dockView: PlayerView? = null
    internal var restoringDock = false

    internal var inAppMiniPlayerEnabled = true

    internal fun canMinimize() =
        inAppMiniPlayerEnabled && !docked && player?.currentMediaItem != null && !isInPictureInPictureMode

    internal fun minimizeToApp(morphed: Boolean = false): Boolean {
        if (!canMinimize()) return false
        val host = PhonePlayerBridge.dockHost()?.takeUnless { it.isFinishing || it.isDestroyed }
            ?: return false
        // Android can put a player restored from PiP in a separate task.
        val hostTask = if (host.taskId != taskId) {
            @Suppress("DEPRECATION")
            getSystemService(ActivityManager::class.java)?.appTasks
                ?.firstOrNull { it.taskInfo.id == host.taskId } ?: return false
        } else {
            null
        }
        docked = true
        // Only stop sampling: repainting the background here covers the app
        // behind the shrinking card for a few frames.
        stopAmbient()
        pip.autoEnter = false
        updateDockPip()
        PhonePlayerBridge.channel?.invokeMethod(
            "playerDocked",
            mapOf(
                "sessionId" to sessionId,
                "playing" to (player?.isPlaying == true),
                // The card already sits in the dock's spot: no entrance replay.
                "morphed" to morphed,
            ),
        )
        val bringHostToFront = Runnable {
            if (hostTask != null) {
                hostTask.moveToFront()
            } else {
                startActivity(Intent(this, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_REORDER_TO_FRONT))
            }
            // The card is already where the mini player sits; no cross-fade.
            @Suppress("DEPRECATION")
            if (morphed) overridePendingTransition(0, 0)
        }
        if (morphed) {
            // Leaving now would blank the card until Flutter's mini player has
            // its first frame. Keep the card up, frozen on its last frame, and
            // swap once the app says its mini player is on screen.
            freezeVideoFrame()
            pendingHostFront = bringHostToFront
            handler.postDelayed(handoffRunnable, 1500)
        } else {
            bringHostToFront.run()
        }
        return true
    }

    internal var pendingHostFront: Runnable? = null
    internal val handoffRunnable = Runnable { completeDockHandoff() }
    internal var dockFreeze: android.widget.ImageView? = null

    /** Called when the app's mini player is visible (or after a short timeout). */
    internal fun cancelDockHandoff() {
        handler.removeCallbacks(handoffRunnable)
        pendingHostFront = null
    }

    override fun completeDockHandoff() {
        handler.removeCallbacks(handoffRunnable)
        val front = pendingHostFront ?: return
        pendingHostFront = null
        if (!isFinishing && docked) front.run()
    }

    /** The player's video moves to the app's mini player, so the card keeps a still
     * of the current frame until it leaves. */
    internal fun freezeVideoFrame() {
        val surface = playerView.videoSurfaceView as? android.view.TextureView ?: return
        if (surface.width <= 0 || surface.height <= 0) return
        val bitmap = runCatching { surface.getBitmap(surface.width / 2, surface.height / 2) }.getOrNull()
            ?: return
        val still = android.widget.ImageView(this).apply {
            setImageBitmap(bitmap)
            scaleType = android.widget.ImageView.ScaleType.FIT_CENTER
        }
        playerView.overlayFrameLayout?.addView(
            still,
            FrameLayout.LayoutParams(FrameLayout.LayoutParams.MATCH_PARENT, FrameLayout.LayoutParams.MATCH_PARENT),
        )
        dockFreeze = still
    }

    internal fun updateDockPip() {
        if (!docked || restoringDock) return
        val activePlayer = player ?: return
        val size = activePlayer.videoSize
        PhonePlayerBridge.dockHost()?.updatePhoneDockPip(
            autoPipEnabled, activePlayer.isPlaying, size.width, size.height,
        )
    }

    internal var pausedFromPip = false

    override fun reopenPausedPip() {
        if (!pausedFromPip || isFinishing || isDestroyed || isInPictureInPictureMode) return
        pausedFromPip = false
        startActivity(Intent(this, javaClass).addFlags(
            Intent.FLAG_ACTIVITY_REORDER_TO_FRONT or Intent.FLAG_ACTIVITY_NO_USER_ACTION,
        ))
    }

    override fun pauseDock() {
        if (docked) player?.pause()
    }

    override fun onDockPipControl(control: String) {
        val activePlayer = player ?: return
        when (control) {
            PipController.DISMISSED -> {
                activePlayer.pause()
                sendProgress()
            }
            PipController.PLAY_PAUSE -> togglePlay()
            PipController.REWIND -> activePlayer.seekTo((activePlayer.currentPosition - 10_000L).coerceAtLeast(0L))
            PipController.FORWARD -> activePlayer.seekTo(activePlayer.currentPosition + 10_000L)
        }
    }

    override fun attachDockView(view: PlayerView) {
        if (!docked || isFinishing) return
        val activePlayer = (player as? ExoEngine)?.exo ?: return
        val previous = dockView ?: playerView
        dockView = view
        PlayerView.switchTargetView(activePlayer, previous, view)
        fixEffectSize()
        scheduleSoftwareSurfaceRefresh()
    }

    override fun detachDockView(view: PlayerView) {
        if (dockView !== view) return
        dockView = null
        (player as? ExoEngine)?.let { PlayerView.switchTargetView(it.exo, view, playerView) }
        fixEffectSize()
        scheduleSoftwareSurfaceRefresh()
    }

    override fun dockCommand(command: String): Boolean {
        if (!docked || isFinishing) return false
        when (command) {
            "toggleDockPlayback" -> togglePlay()
            "closeDock" -> { cancelDockHandoff(); finish() }
            "restoreDock" -> {
                // Reordering also counts as leaving MainActivity on some devices.
                restoringDock = true
                cancelDockHandoff()
                PhonePlayerBridge.dockHost()?.clearPhoneDockPip(restoring = true)
                // Come back sitting in the mini player's spot, then open out.
                val morphIn = canMorph()
                if (morphIn) applyMinimize(1f)
                startActivity(Intent(this, javaClass).addFlags(
                    Intent.FLAG_ACTIVITY_REORDER_TO_FRONT or Intent.FLAG_ACTIVITY_NO_USER_ACTION,
                ))
                @Suppress("DEPRECATION")
                if (morphIn) overridePendingTransition(0, 0)
            }
            else -> return false
        }
        return true
    }

    internal var autoPipEnabled = false
    internal var currentUrl = ""
    internal val attemptedUrls = mutableSetOf<String>()
    internal var refreshedForbiddenLinks = false
    internal var autoplayNext = true
    internal var ambientEnabled = true
    internal var ambientLandscape = false
    internal var seekMs = 10_000L
    internal var megaSkipEnabled = true
    internal var megaSkipSeconds = 85
    internal var keepScreenOn = true
    internal var subtitlePreference = ""
    internal var subtitleScale = 1f
    internal var subtitlePosition = 95
    internal var subtitleBackground = android.graphics.Color.TRANSPARENT
    internal var subtitleForeground = android.graphics.Color.WHITE
    internal var subtitleOutlineType = "soft"
    internal var subtitleOutlineWidth = 2f
    internal var subtitleEdgeColor = android.graphics.Color.BLACK
    internal var subtitleFontPath: String? = null
    internal var subtitleTypeface: android.graphics.Typeface? = null
    internal var subtitleStyleDialog: android.app.Dialog? = null
    internal var subtitlePreferenceApplied = false
    internal var preferredQuality = QUALITY_AUTO
    internal var nextEpisodes: IntArray? = null

    /** The episode's own line, without the quality that may be shown after it. */
    internal var episodeLine = ""
        set(value) { field = value; refreshEpisodeLine() }
    private var autoTranslateTried = false
    private var lastCloseRequest = 0L
    private var closeDialog: android.app.AlertDialog? = null

    /** The episode Next and autoplay open: the one after this, or past the filler. */
    internal fun nextIndex(): Int = nextEpisodes?.getOrNull(currentIndex) ?: (currentIndex + 1)
    internal var qualityPreferenceApplied = false
    internal var audioPreference = ""
    private var audioTried: TrackSelectionOverride? = null
    internal var pendingAddonSubtitleId: String? = null
    internal var currentSourceFactory: DefaultMediaSourceFactory? = null
    internal var playbackDiskCache: androidx.media3.datasource.cache.Cache? = null
    internal var playbackStarted = false
    internal var resizeIndex = 0
    internal var controlLayout = PhonePlayerControlLayout()
    internal var controlsLocked = false
        private set
    internal var unlockControl: View? = null
    internal var unlockVignette: View? = null

    internal val hideUnlockHint = Runnable { setUnlockHintVisible(false) }

    /**
     * Fades the "Tap to unlock" hint (and the light vignette behind it) in or
     * out. While locked it hides itself after a moment; a tap brings it back.
     */
    internal fun setUnlockHintVisible(visible: Boolean) {
        handler.removeCallbacks(hideUnlockHint)
        for (v in listOfNotNull(unlockControl, unlockVignette)) {
            v.animate().cancel()
            if (visible) {
                if (v.visibility != View.VISIBLE) { v.alpha = 0f; v.visibility = View.VISIBLE }
                v.animate().alpha(1f).setDuration(200L).start()
            } else {
                v.animate().alpha(0f).setDuration(200L)
                    .withEndAction { if (v.alpha == 0f) v.visibility = View.GONE }.start()
            }
        }
        if (visible && controlsLocked) handler.postDelayed(hideUnlockHint, 2500L)
    }
    internal val controlIconFont by lazy {
        runCatching {
            android.graphics.Typeface.createFromAsset(assets, "flutter_assets/fonts/MaterialIcons-Regular.otf")
        }.getOrNull()
    }

    internal var mirrors: List<Map<String, Any?>> = emptyList()
    internal var castManager: CastManager? = null
    internal var castSupported = false
    internal var episodePanel: PhoneEpisodePanel? = null
    internal var moreDialog: android.app.Dialog? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        playerRespectNotch = intent.getBooleanExtra(PhonePlayerIntent.EXTRA_PLAYER_RESPECT_NOTCH, false)
        controlLayout = PhonePlayerControlLayout.fromJson(intent.getStringExtra(PhonePlayerIntent.EXTRA_CONTROLS))
        megaSkipEnabled = intent.getBooleanExtra(PhonePlayerIntent.EXTRA_MEGA_SKIP, true)
        megaSkipSeconds = intent.getIntExtra(PhonePlayerIntent.EXTRA_MEGA_SKIP_SECONDS, 85).coerceIn(5, 180)
        keepScreenOn = intent.getBooleanExtra(PhonePlayerIntent.EXTRA_KEEP_SCREEN_ON, true)
        autoPipEnabled = intent.getBooleanExtra(PhonePlayerIntent.EXTRA_AUTO_PIP, false)
        inAppMiniPlayerEnabled = intent.getBooleanExtra(PhonePlayerIntent.EXTRA_IN_APP_MINI_PLAYER, true)
        pip.onControl = { control ->
            when (control) {
                PipController.PLAY_PAUSE -> togglePlay()
                PipController.REWIND -> player?.seekTo(((player?.currentPosition ?: 0L) - 10_000L).coerceAtLeast(0L))
                PipController.FORWARD -> player?.seekTo((player?.currentPosition ?: 0L) + 10_000L)
            }
        }
        pip.autoEnter = autoPipEnabled
        pip.register()
        sessionId = intent.getLongExtra(PhonePlayerIntent.EXTRA_SESSION, 0L)
        playerOrientation = when (intent.getStringExtra(PhonePlayerIntent.EXTRA_ORIENTATION)) {
            "portrait" -> "portrait"
            "system" -> "system"
            else -> "landscape"
        }
        watchPage = playerOrientation == "portrait" ||
            (playerOrientation == "system" &&
                resources.configuration.orientation == Configuration.ORIENTATION_PORTRAIT)
        categories = intent.getStringArrayExtra(PhonePlayerIntent.EXTRA_CATEGORIES)?.toList() ?: emptyList()
        currentCategory = intent.getStringExtra(PhonePlayerIntent.EXTRA_CATEGORY) ?: "sub"
        pendingDesc = intent.getStringExtra(PhonePlayerIntent.EXTRA_SHOW_DESC)
        // Set before inflation so the activity starts in the selected phone orientation.
        requestedOrientation = when (playerOrientation) {
            "portrait" -> ActivityInfo.SCREEN_ORIENTATION_PORTRAIT
            "system" -> ActivityInfo.SCREEN_ORIENTATION_UNSPECIFIED
            // Both landscape sides; plain LANDSCAPE pins one side only.
            else -> ActivityInfo.SCREEN_ORIENTATION_SENSOR_LANDSCAPE
        }
        if (playerOrientation == "system") {
            // The observer only reports a turn once the phone is clearly upright
            // or clearly on its side (dead zone between), so a small tilt never
            // flips the player. Hold the settled posture until the next turn.
            orientationObserver = PhoneOrientationObserver(this) {
                if (portraitFullscreen) return@PhoneOrientationObserver
                requestedOrientation = if (it == Configuration.ORIENTATION_LANDSCAPE)
                    ActivityInfo.SCREEN_ORIENTATION_SENSOR_LANDSCAPE
                else ActivityInfo.SCREEN_ORIENTATION_PORTRAIT
            }
        }
        if (keepScreenOn) {
            window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        } else {
            window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        }
        goImmersive()

        val url = intent.getStringExtra(PhonePlayerIntent.EXTRA_URL).orEmpty()

        setContentView(R.layout.phone_player)
        playerView = findViewById(R.id.player_view)
        playerView.keepSubtitlesInViewport()
        fun label(color: Int) = TextView(this).apply {
            gravity = Gravity.CENTER
            minHeight = dp(44)
            setPadding(dp(14), 0, dp(14), 0)
            textSize = 13f
            setTextColor(color)
            importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
        }
        segmentLabel = label(android.graphics.Color.WHITE)
        segmentFill = label(android.graphics.Color.BLACK).apply {
            setBackgroundColor(android.graphics.Color.WHITE)
            addOnLayoutChangeListener { _, _, _, _, _, _, _, _, _ -> updateSegmentFill() }
        }
        segmentButton = FrameLayout(this).apply {
            visibility = View.GONE
            background = android.graphics.drawable.GradientDrawable().apply {
                setColor(0xC2000000.toInt())
                cornerRadius = dp(22).toFloat()
            }
            clipToOutline = true
            isFocusable = true
            addView(segmentLabel, FrameLayout.LayoutParams(
                ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT,
            ))
            addView(segmentFill, FrameLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT,
            ))
            setOnClickListener {
                val segment = activeSegment ?: return@setOnClickListener
                autoSkipped.add(segment.start)
                player?.seekTo(segment.end)
                updateSegmentButton(null)
            }
        }
        val stage = findViewById<FrameLayout>(R.id.player_root)
        parentalGuide = ParentalGuideOverlay(this)
        stage.addView(parentalGuide, stage.indexOfChild(findViewById<View>(R.id.loading)), FrameLayout.LayoutParams(
            ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT,
        ).apply {
            gravity = Gravity.TOP or Gravity.START
        })
        applyGuideMargins()
        stage.addView(segmentButton, stage.indexOfChild(findViewById<View>(R.id.loading)), FrameLayout.LayoutParams(
            ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT,
            Gravity.BOTTOM or Gravity.END,
        ).apply {
            marginEnd = dp(16)
            bottomMargin = dp(56)
        })
        initNextUpCard(stage)
        loading = findViewById(R.id.loading)
        loadingOverlay = findViewById(R.id.loading_overlay)
        loadingBackdrop = findViewById(R.id.loading_backdrop)
        loadingEpisode = findViewById(R.id.loading_episode)
        // The loader carries only the logo / show name + status; the episode line
        // ("Episode 1 · S1 · E1") stays off it. Text is still set, just never shown.
        loadingEpisode.visibility = View.GONE
        loadingStatus = findViewById(R.id.loading_status)
        loadingSpeed = findViewById(R.id.loading_speed)
        loadingActions = findViewById(R.id.loading_actions)
        findViewById<View>(R.id.btn_loading_retry).setOnClickListener {
            switching = false
            loadEpisode(currentIndex)
        }
        findViewById<View>(R.id.btn_loading_back).setOnClickListener { finish() }
        findViewById<View>(R.id.loading_mark).contentDescription =
            intent.getStringExtra(PhonePlayerIntent.EXTRA_TITLE) ?: ""
        loadingEpisode.text = intent.getStringExtra(PhonePlayerIntent.EXTRA_EP_LABEL) ?: ""
        loadingTitlePulse = findViewById(R.id.loading_title_pulse)
        // The episode card covers the loader here; the loader itself is only seen
        // when a video fails, for its message and buttons.
        loadingTitlePulse.visibility = View.GONE
        episodeCard = EpisodeCardView(this).apply {
            still = PhonePlayerBridge.watchDataFor(intent.getLongExtra(PhonePlayerIntent.EXTRA_SESSION, 0L))["still"] == true
            behindControls = { controls.visibility == View.VISIBLE && !controlsHiding }
            onRevealed = {
                if (everPlayed) {
                    handler.removeCallbacks(hideRunnable)
                    controlsHiding = false
                    controls.animate().cancel()
                    controls.visibility = View.GONE
                    loading.visibility = View.GONE
                }
            }
        }
        stage.addView(episodeCard, stage.indexOfChild(findViewById(R.id.controls)), FrameLayout.LayoutParams(
            ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT,
        ))
        val artworkHeaders = PhonePlayerIntent.headersFromArray(
            intent.getStringArrayExtra("loadingArtworkHeaders"),
        ).orEmpty()
        loadingBackdrop.loadPlaybackArtwork(
            intent.getStringExtra("loadingArtwork"),
            artworkHeaders,
        ) { if (!artworkHandedOver) episodeCard.setArtwork(loadingBackdrop.drawable) }
        controls = findViewById(R.id.controls)
        // No horizontal cutout inset on the controls, same as the mpv player.
        // The camera sits mid-edge, well clear of the top and bottom bars, and
        // honouring its inset only shunted the whole control set sideways: a
        // wide gap on the camera side, a thin one opposite, and the play button
        // off the screen centre. The shadows and the controls now both run
        // edge to edge with equal margins.
        quickActions = findViewById(R.id.quick_actions)
        btnPlay = findViewById(R.id.btn_play)
        seek = findViewById(R.id.seek)
        timeText = findViewById(R.id.time_chip)
        timeText.setOnClickListener {
            showRemaining = !showRemaining
            player?.let { p -> if (p.duration > 0) timeText.text = timeLabel(p.currentPosition, p.duration) }
            bumpControls()
        }
        titleText = findViewById(R.id.title)
        episodeText = findViewById(R.id.episode_label)
        isMovie = intent.getBooleanExtra(PhonePlayerIntent.EXTRA_IS_MOVIE, false)

        titleText.text = intent.getStringExtra(PhonePlayerIntent.EXTRA_TITLE) ?: ""
        episodeLine = if (isMovie) "" else (intent.getStringExtra(PhonePlayerIntent.EXTRA_EP_LABEL) ?: "")
        currentIndex = intent.getIntExtra(PhonePlayerIntent.EXTRA_START_INDEX, 0)
        loadedEpisodeIndex = currentIndex
        episodeCount = intent.getIntExtra(PhonePlayerIntent.EXTRA_EP_COUNT, 1)
        episodeLabels = intent.getStringArrayExtra(PhonePlayerIntent.EXTRA_EP_LABELS) ?: emptyArray()
        autoplayNext = intent.getBooleanExtra(PhonePlayerIntent.EXTRA_AUTOPLAY_NEXT, true)
        showNextPopup = intent.getBooleanExtra(PhonePlayerIntent.EXTRA_SHOW_NEXT_POPUP, true)
        nextCountdownSecs = intent.getIntExtra(PhonePlayerIntent.EXTRA_NEXT_COUNTDOWN_SECS, 6).coerceIn(3, 30)
        episodeThumbs = intent.getStringArrayExtra(PhonePlayerIntent.EXTRA_EP_THUMBS) ?: emptyArray()
        coverUrl = intent.getStringExtra(PhonePlayerIntent.EXTRA_COVER).orEmpty()
        episodeNumbers = intent.getIntArrayExtra(PhonePlayerIntent.EXTRA_EP_NUMBERS) ?: IntArray(0)
        episodeCleanTitles = intent.getStringArrayExtra(PhonePlayerIntent.EXTRA_EP_CLEAN_TITLES) ?: emptyArray()
        nextUpTheme = PhoneNextUpTheme.fromIntent(
            intent,
            intent.getIntExtra(PhonePlayerIntent.EXTRA_ACCENT, getColor(R.color.phone_player_accent)),
        )
        nextUpStrings = PhoneNextUpStrings.fromIntent(intent)
        nextUpImages = PhoneWatchImages(
            this,
            PhonePlayerIntent.headersFromArray(intent.getStringArrayExtra(PhonePlayerIntent.EXTRA_COVER_HEADERS)),
        )
        styleNextUpCard()
        ambientEnabled = intent.getBooleanExtra(PhonePlayerIntent.EXTRA_AMBIENT_ENABLED, true)
        ambientLandscape = intent.getBooleanExtra(PhonePlayerIntent.EXTRA_AMBIENT_LANDSCAPE, false)
        // Opening aspect: the cycle order here is Fit, Stretch (FILL), Zoom.
        resizeIndex = when (intent.getStringExtra(PhonePlayerIntent.EXTRA_DEFAULT_ASPECT)) {
            "stretch" -> 1
            "zoom" -> 2
            else -> 0
        }
        playerView.resizeMode = intArrayOf(AspectRatioFrameLayout.RESIZE_MODE_FIT,
            AspectRatioFrameLayout.RESIZE_MODE_FILL, AspectRatioFrameLayout.RESIZE_MODE_ZOOM)[resizeIndex]
        val seekbarStyleExtra = intent.getStringExtra(PhonePlayerIntent.EXTRA_SEEKBAR_STYLE)
        wavySeekbar = seekbarStyleExtra == "wavy"
        seekMs = (intent.getIntExtra(PhonePlayerIntent.EXTRA_SEEK_SECONDS, 10) * 1000L)
            .coerceAtLeast(1_000L)
        subtitlePreference = intent.getStringExtra(PhonePlayerIntent.EXTRA_SUB_PREFERENCE).orEmpty()
        nextEpisodes = intent.getIntArrayExtra(PhonePlayerIntent.EXTRA_NEXT_EPISODES)
        audioPreference = intent.getStringExtra(PhonePlayerIntent.EXTRA_AUDIO_PREFERENCE).orEmpty()
        preferredQuality = intent.getIntExtra(PhonePlayerIntent.EXTRA_PREFERRED_QUALITY, QUALITY_AUTO)
        subtitleScale = intent.getFloatExtra(PhonePlayerIntent.EXTRA_SUB_SCALE, 1f)
        subtitlePosition = intent.getIntExtra(PhonePlayerIntent.EXTRA_SUB_POSITION, 95)
        subtitleBackground = intent.getIntExtra(
            PhonePlayerIntent.EXTRA_SUB_BG_COLOR, android.graphics.Color.TRANSPARENT,
        )
        subtitleForeground = intent.getIntExtra(PhonePlayerIntent.EXTRA_SUB_FG, android.graphics.Color.WHITE)
        subtitleOutlineType = intent.getStringExtra(PhonePlayerIntent.EXTRA_SUB_OUTLINE_TYPE) ?: "soft"
        subtitleOutlineWidth = intent.getFloatExtra(PhonePlayerIntent.EXTRA_SUB_OUTLINE_WIDTH, 2f)
        subtitleEdgeColor = intent.getIntExtra(PhonePlayerIntent.EXTRA_SUB_EDGE_COLOR, android.graphics.Color.BLACK)
        updateSubtitleFont(intent.getStringExtra(PhonePlayerIntent.EXTRA_SUB_FONT))

        bindWatchInfo()
        updateOrientationLayout()

        findViewById<View>(R.id.btn_back).setOnClickListener {
            if (pendingHostFront != null) return@setOnClickListener
            if (!showWatchPage() && !minimizeWithMorph()) requestClose()
        }
        btnPlay.setOnClickListener { togglePlay() }
        findViewById<View>(R.id.btn_previous).setOnClickListener {
            bumpControls()
            if (glassSeekCard()) seekBy(-10_000)
            else if (currentIndex > 0) loadEpisode(currentIndex - 1)
        }
        findViewById<View>(R.id.btn_next).setOnClickListener {
            bumpControls()
            if (glassSeekCard()) seekBy(10_000) else onNextTapped()
        }
        findViewById<View>(R.id.btn_more).setOnClickListener {
            bumpControls()
            showMoreMenu()
        }
        // The XML inflates the two-row actions; the portrait mini-card swaps
        // in its single-row variant before anything binds to it.
        if (isPortraitCard()) inflateQuickActions() else bindQuickActions()
        val cast = CastManager(this)
        castManager = cast
        castSupported = runCatching { cast.init() }.getOrDefault(false)
        if (!isPortraitCard()) applyFullscreenControls()
        updateEpisodeNavigation()
        glassHudReady = true
        syncGlassHud()

        seekPreview = PhoneSeekPreview(stage, seek)
        seek.setOnSeekBarChangeListener(object : android.widget.SeekBar.OnSeekBarChangeListener {
            override fun onProgressChanged(sb: android.widget.SeekBar, value: Int, fromUser: Boolean) {
                if (!fromUser) return
                val d = player?.duration ?: 0L
                if (d > 0) {
                    val pos = d * value / 1000
                    timeText.text = timeLabel(pos, d)
                    sb.contentDescription = getString(R.string.phone_player_desc_seek) + ", " + fmt(pos) + " of " + fmt(d)
                    if (scrubbing) seekPreview.show(pos, fmt(pos))
                }
            }

            override fun onStartTrackingTouch(sb: android.widget.SeekBar) {
                scrubbing = true
                (sb as? WavySeekBar)?.setScrubbing(true)
                // Cancel the auto-hide: a slow scrub must not lose the bar.
                restoreControls()
                handler.removeCallbacks(hideRunnable)
                val duration = player?.duration ?: 0L
                if (duration > 0) {
                    val position = duration * sb.progress / 1000
                    seekPreview.show(position, fmt(position))
                }
            }

            override fun onStopTrackingTouch(sb: android.widget.SeekBar) {
                scrubbing = false
                (sb as? WavySeekBar)?.setScrubbing(false)
                seekPreview.hide()
                val d = player?.duration ?: 0L
                if (d > 0) {
                    player?.seekTo(d * sb.progress / 1000)
                    triggerAmbientSample(immediate = true, delayMs = 120L)
                }
                bumpControls()
            }
        })

        val taps = android.view.GestureDetector(
            this,
            object : android.view.GestureDetector.SimpleOnGestureListener() {
                override fun onLongPress(e: MotionEvent) {
                    if (controlsLocked || gestureMode != 0 || pinchActive ||
                        !intent.getBooleanExtra(PhonePlayerIntent.EXTRA_HOLD_SPEED, true)
                    ) return
                    val p = player ?: return
                    if (!p.playWhenReady) return
                    val previous = p.playbackParameters
                    speedBeforeHold = previous
                    p.playbackParameters = PlaybackParameters(2f, previous.pitch)
                    holdSpeedBadge.visibility = View.VISIBLE
                }

                override fun onSingleTapConfirmed(e: android.view.MotionEvent): Boolean {
                    if (controls.visibility == View.VISIBLE) hideControls() else showControls()
                    return true
                }

                override fun onDoubleTap(e: android.view.MotionEvent): Boolean {
                    // Left third back, right third forward; the middle is the
                    // play button's territory and is left alone.
                    val third = playerView.width / 3f
                    when {
                        e.x < third -> {
                            seekBy(-seekMs)
                            flashSeekLabel(-1)
                        }
                        e.x > third * 2 -> {
                            seekBy(seekMs)
                            flashSeekLabel(1)
                        }
                        else -> togglePlay()
                    }
                    return true
                }
            },
        )
        createGestureOverlays()
        findViewById<View>(R.id.player_root).setOnTouchListener { v, ev ->
            if (controlsLocked) {
                if (ev.actionMasked == MotionEvent.ACTION_UP) {
                    setUnlockHintVisible(unlockControl?.visibility != View.VISIBLE)
                }
            } else handlePlayerTouch(v, ev, taps)
            true
        }

        showControls()
        // onResume (always called right after onCreate) starts the ticker;
        // starting it here too would double-post it.

        playerView.useController = false
        active = this

        defaultDecoderMode = initialDecoderMode()
        val engine = createPlayer(defaultDecoderMode)
        player = engine
        handler.postDelayed(speedTick, 1000)
        attachVideoOutput(engine)
        playerView.subtitleView?.apply {
            // Styles stay on so the outline spans survive; our cues carry only
            // plain text plus those spans, so nothing from the file leaks in.
            setApplyEmbeddedStyles(true)
            setApplyEmbeddedFontSizes(false)
        }
        applySubtitleStyle()
        engine.playbackParameters =
            PlaybackParameters(intent.getFloatExtra(PhonePlayerIntent.EXTRA_SPEED, 1f))

        if (url.isEmpty()) {
            // No pre-resolved stream: the loading screen is already up and the
            // first resolve happens over the channel, like an episode switch.
            loadEpisode(currentIndex)
        } else {
            startFirstCard(currentIndex)
            setLoadingStatus(startingStatus(intent.getLongExtra(PhonePlayerIntent.EXTRA_POSITION, 0L)))
            loadStream(
                url = url,
                headers = PhonePlayerIntent.headersFromArray(
                    intent.getStringArrayExtra(PhonePlayerIntent.EXTRA_HEADERS),
                ),
                subs = subtitlesFromIntent(),
                mime = intent.getStringExtra(PhonePlayerIntent.EXTRA_MIME),
                positionMs = intent.getLongExtra(PhonePlayerIntent.EXTRA_POSITION, 0L),
                drmKid = intent.getStringExtra(PhonePlayerIntent.EXTRA_DRM_KID),
                drmKey = intent.getStringExtra(PhonePlayerIntent.EXTRA_DRM_KEY),
            )
        }
    }

    /** Where the picture goes. ExoPlayer draws through PlayerView; the mpv screen overrides this. */
    protected open fun attachVideoOutput(engine: VideoEngine) {
        playerView.player = (engine as ExoEngine).exo
    }

    protected open fun createPlayer(mode: String): VideoEngine {
        val exo = ExoPlayer.Builder(this, renderersFactory(mode))
            .setLoadControl(
                BufferPresets.loadControl(
                    intent.getIntExtra(PhonePlayerIntent.EXTRA_BUF_MIN_MS, 0),
                    intent.getIntExtra(PhonePlayerIntent.EXTRA_BUF_MAX_MS, 0),
                    intent.getIntExtra(PhonePlayerIntent.EXTRA_BUF_BYTES, 0),
                    intent.getIntExtra(PhonePlayerIntent.EXTRA_BUF_BACK_MS, 0),
                    maxHeapBytes = Runtime.getRuntime().maxMemory(),
                    startBufferMs = intent.getIntExtra(PhonePlayerIntent.EXTRA_BUF_START_MS, 0),
                    rebufferMs = intent.getIntExtra(PhonePlayerIntent.EXTRA_BUF_REBUFFER_MS, 0),
                ),
            )
            .build()
        val engine = ExoEngine(exo)
        addEnhanceEffect(engine)
        exo.addListener(object : Player.Listener {
            override fun onRenderedFirstFrame() {
                playbackStarted = true
                // Still nothing from the effect: this decoder doesn't run effects.
                if (player === engine && enhanceStarting) {
                    enhanceStarting = false
                    enhanceSheet?.setTitle(enhanceTitle())
                }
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

            // Force cues onto the user's vertical Position (0=top … 100=bottom).
            // Bottom padding alone can't do this: most VTT/SRT cues set their
            // own line and ignore it. Same helper the TV player uses.
            override fun onEvents(source: Player, events: Player.Events) {
                // PlayerView writes the raw cues in onCues, including after a
                // seek. Apply styling after all individual callbacks finish.
                if (player === source && events.contains(Player.EVENT_CUES)) {
                    renderSubtitleCues(source.currentCues.cues)
                }
            }

            override fun onPlaybackStateChanged(state: Int) {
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

            override fun onPlayWhenReadyChanged(playWhenReady: Boolean, reason: Int) {
                syncPlayIcon()
                sendDiscordPresence()
            }

            override fun onPositionDiscontinuity(oldPosition: Player.PositionInfo, newPosition: Player.PositionInfo, reason: Int) {
                sendDiscordPresence()
                if (reason == Player.DISCONTINUITY_REASON_SEEK ||
                    reason == Player.DISCONTINUITY_REASON_SEEK_ADJUSTMENT
                ) {
                    triggerAmbientSample(immediate = true, delayMs = 120L)
                }
            }

            override fun onTracksChanged(tracks: Tracks) {
                if (glassStyle) {
                    glassProtection = if (tracks.groups.isEmpty()) null else glassDrmSource ||
                        tracks.groups.any { group ->
                            (0 until group.length).any { group.getTrackFormat(it).drmInitData != null }
                        }
                    glassBackdrop.refresh()
                }
                applyQualityPreference(tracks)
                applyAudioPreference(tracks)
                val pending = pendingAddonSubtitleId
                if (pending != null) {
                    for (group in tracks.groups.filter { it.type == C.TRACK_TYPE_TEXT }) {
                        for (index in 0 until group.length) {
                            if (group.getTrackFormat(index).id == pending) {
                                pendingAddonSubtitleId = null
                                selectTextTrack(TrackSelectionOverride(group.mediaTrackGroup, index))
                                return
                            }
                        }
                    }
                    return
                }
                applySubtitlePreference(tracks)
                maybeAutoTranslate(tracks)
            }

            override fun onSurfaceSizeChanged(width: Int, height: Int) {
                if (player !== engine || !engine.hasEffects || width <= 0 || height <= 0) return
                fixEffectSize()
                // ExoPlayer sends the view's size to the renderer right after this callback; ours has to be last.
                handler.postAtFrontOfQueue { if (player === engine) fixEffectSize() }
            }

            override fun onPlayerError(error: PlaybackException) {
                if (player !== engine) return
                // Anime4K broke, not the server: carry on here without it.
                if (engine.hasEffects && !enhanceFailed &&
                    (error.errorCode == PlaybackException.ERROR_CODE_VIDEO_FRAME_PROCESSOR_INIT_FAILED ||
                        error.errorCode == PlaybackException.ERROR_CODE_VIDEO_FRAME_PROCESSING_FAILED)
                ) {
                    android.util.Log.w("PhonePlayer", "Anime4K failed, playing without it", error)
                    enhanceFailed = true
                    handler.post(rebuildForEnhance)
                    return
                }
                if (mode != "sw" &&
                    error.errorCode in PlaybackException.ERROR_CODE_DECODER_INIT_FAILED..
                        PlaybackException.ERROR_CODE_DECODING_FORMAT_UNSUPPORTED &&
                    !switching && !failoverInFlight && !engineFallbackRequested
                ) {
                    val item = exo.currentMediaItem
                    handler.post {
                        if (player !== engine || !uiAlive()) return@post
                        if (exo.currentMediaItem !== item) return@post
                        if (switchDecoder("sw")) {
                            toast(getString(R.string.phone_player_decoder_fallback))
                        } else {
                            playbackError = true
                            setBuffering(false)
                            failover()
                        }
                    }
                    return
                }
                playbackError = true
                setBuffering(false)
                val forbidden = generateSequence<Throwable>(error) { it.cause }
                    .filterIsInstance<androidx.media3.datasource.HttpDataSource.InvalidResponseCodeException>()
                    .any { it.responseCode == 403 }
                failover(forbidden)
            }

            override fun onIsPlayingChanged(isPlaying: Boolean) {
                (seek as? WavySeekBar)?.setPlayingState(isPlaying)
                sendDiscordPresence()
                updateKeepScreenOn()
                syncPlayIcon()
                updateDockPip()
                if (docked) PhonePlayerBridge.channel?.invokeMethod(
                    "dockPlayingChanged", mapOf("sessionId" to sessionId, "playing" to isPlaying),
                )
                bumpControls()
                pip.setState(isPlaying, player?.videoSize?.width ?: 0, player?.videoSize?.height ?: 0)
            }

            override fun onVideoSizeChanged(videoSize: VideoSize) {
                updateDockPip()
                pip.setState(player?.isPlaying == true, videoSize.width, videoSize.height)
                refreshEpisodeLine()
            }
        })
        exo.addAnalyticsListener(object : androidx.media3.exoplayer.analytics.AnalyticsListener {
            override fun onVideoInputFormatChanged(
                eventTime: androidx.media3.exoplayer.analytics.AnalyticsListener.EventTime,
                format: androidx.media3.common.Format,
                decoderReuseEvaluation: androidx.media3.exoplayer.DecoderReuseEvaluation?,
            ) {
                if (player !== engine || !engine.hasEffects) return
                fixEffectSize()
                updateDockPip()
                pip.setState(engine.isPlaying, format.width, format.height)
                refreshEpisodeLine()
            }
        })

        return engine
    }

    internal fun setLoadingStatus(text: String) {
        loadingStatus.text = text
        episodeCard.status = text
    }

    /** The loader or the episode card is up. */
    internal fun loadingUp() = loadingOverlay.visibility == View.VISIBLE || episodeCard.isActive

    private var handoffUsed = false
    private var artworkHandedOver = false

    /** What the app's own card (Continue Watching) had reached, when there was one. */
    private fun cardHandoff(): Map<String, Any?>? =
        PhonePlayerBridge.watchDataFor(intent.getLongExtra(PhonePlayerIntent.EXTRA_SESSION, 0L))
            .takeIf { it["cardShownMs"] is Number }

    /** The card before anything has played. It carries on from the app's card once. */
    private fun startFirstCard(index: Int) {
        val handoff = if (handoffUsed) null else cardHandoff()
        handoffUsed = true
        episodeCard.progress = (handoff?.get("cardProgress") as? Number)?.toFloat() ?: 0f
        episodeCard.start(cardInfo(index), solid = true, shownMs = (handoff?.get("cardShownMs") as? Number)?.toLong() ?: -1L)
        (handoff?.get("cardArtwork") as? String)?.let(::readPlaybackArtworkFile)?.let {
            artworkHandedOver = true
            episodeCard.setArtwork(android.graphics.drawable.BitmapDrawable(resources, it), fade = false)
        }
    }

    internal fun startingStatus(positionMs: Long): String =
        if (positionMs >= 10_000L) getString(R.string.phone_player_card_resuming, fmt(positionMs))
        else getString(R.string.phone_player_status_starting)

    internal fun cardInfo(index: Int) = EpisodeCardView.info(
        this, intent.getStringExtra(PhonePlayerIntent.EXTRA_TITLE).orEmpty(), isMovie,
        PhonePlayerBridge.watchDataFor(intent.getLongExtra(PhonePlayerIntent.EXTRA_SESSION, 0L))["episodes"],
        index, episodeLabels.getOrNull(index),
    )

    internal fun showLoading(index: Int) {
        if (glassStyle) glassBackdrop.stop()
        handler.removeCallbacks(resolveTimeout)
        // The control chrome duplicates the loading title and reads through the
        // scrim; it comes back on the first tap after playback starts.
        handler.removeCallbacks(hideRunnable)
        controlsHiding = false
        controls.animate().cancel()
        controls.visibility = View.GONE
        loadingOverlay.visibility = View.VISIBLE
        startFirstCard(index)
        loadingActions.visibility = View.GONE
        // An error hides the speed line outright; give its slot back so the first
        // reading after a retry doesn't make the layout jump.
        loadingSpeed?.visibility = View.INVISIBLE
        setLoadErrorHeading(false)
        loadingStatus.visibility = View.VISIBLE
        loadingEpisode.text = episodeLabels.getOrNull(index) ?: episodeLine
        setLoadingStatus(getString(R.string.phone_player_status_finding))
        setBuffering(false)
    }

    /** The center pause button is the same solid accent circle the indicator
     *  draws over; hide it while buffering or the morph reads as one blob. */
    internal fun setBuffering(visible: Boolean) {
        val busy = visible || (isPortraitCard() && !playbackStarted && loadingActions.visibility != View.VISIBLE)
        loading.visibility =
            if (busy && loadingOverlay.visibility != View.VISIBLE && !episodeCard.isUp) View.VISIBLE else View.GONE
        btnPlay.visibility = if (busy) View.INVISIBLE else View.VISIBLE
    }

    internal fun hideLoading() {
        handler.removeCallbacks(resolveTimeout)
        handler.removeCallbacks(startTimeout)
        loadingOverlay.visibility = View.GONE
        loadingSpeed?.visibility = View.GONE
        episodeCard.leave()
        setBuffering(false)
        everPlayed = true
    }

    internal fun showLoadError(message: String) {
        handler.removeCallbacks(resolveTimeout)
        handler.removeCallbacks(startTimeout)
        loadingOverlay.visibility = View.VISIBLE
        loadingStatus.visibility = View.VISIBLE
        setLoadingStatus(message)
        if (message == getString(R.string.phone_player_error_load)) loadingStatus.visibility = View.GONE
        loadingActions.visibility = View.VISIBLE
        setLoadErrorHeading(true)
        loadingSpeed?.visibility = View.GONE
        episodeCard.dismiss()
        setBuffering(false)
    }

    internal fun setLoadErrorHeading(visible: Boolean) {
        findViewById<View>(R.id.loading_error_title).visibility = if (visible) View.VISIBLE else View.GONE
        loadingStatus.layoutParams = (loadingStatus.layoutParams as ViewGroup.MarginLayoutParams).apply {
            topMargin = dp(if (visible) 4 else 16)
        }
    }

    /**
     * Glass style on the portrait card: the two side buttons are the same
     * back/forward 10 s as the landscape HUD, not previous/next episode.
     */
    internal fun glassSeekCard() = glassStyle && watchPage &&
        resources.configuration.orientation == Configuration.ORIENTATION_PORTRAIT

    internal fun updateEpisodeNavigation() {
        applyTransportButtons()
        updateGlassNext()
        refreshWatchInfo()
    }

    internal fun applyTransportButtons() {
        val prev = findViewById<View>(R.id.btn_previous)
        val next = findViewById<View>(R.id.btn_next)
        if (glassSeekCard()) {
            for (v in listOf(prev, next)) {
                v.visibility = View.VISIBLE
                v.isEnabled = true
                v.alpha = 1f
                v.isFocusable = true
            }
            return
        }
        val hasPrev = currentIndex > 0
        val hasNext = currentIndex + 1 < episodeCount
        prev.visibility = if (glassHudActive) View.GONE else if (hasPrev && !isMovie) View.VISIBLE else View.INVISIBLE
        next.visibility = if (glassHudActive) View.GONE else if (hasNext && !isMovie) View.VISIBLE else View.INVISIBLE
        prev.isEnabled = hasPrev
        next.isEnabled = hasNext
        prev.alpha = if (hasPrev) 1f else 0.4f
        next.alpha = if (hasNext) 1f else 0.4f
        prev.isFocusable = hasPrev
        next.isFocusable = hasNext
    }

    /** Like the classic Next: only when there is a next episode. */
    internal fun updateGlassNext() {
        glassNext?.visibility = if (!isMovie && currentIndex + 1 < episodeCount) View.VISIBLE else View.GONE
    }

    internal fun controlSpec(key: String): Triple<Int, Int, () -> Unit>? = when (key) {
        "speed" -> Triple(R.id.quick_speed, R.string.phone_player_title_speed, { showSpeedMenu() })
        "tracks" -> Triple(R.id.quick_tracks, R.string.phone_player_title_tracks, { showTracksMenu() })
        "quality" -> Triple(R.id.quick_quality, R.string.phone_player_title_quality, { showQualityMenu() })
        "sources" -> Triple(R.id.quick_sources, R.string.phone_player_title_sources, { showSourceMenu() })
        "more" -> Triple(R.id.quick_more, R.string.phone_player_title_more, { showMoreMenu() })
        "episodes" -> if (isMovie) null else
            Triple(R.id.quick_episodes, R.string.phone_player_title_episodes, { showEpisodeMenu() })
        "rotate" -> Triple(R.id.btn_rotate, R.string.phone_player_menu_rotate, { toggleRotation() })
        "fit" -> Triple(R.id.quick_display, R.string.phone_player_menu_display, { cycleDisplayMode() })
        "cast" -> if (castSupported) Triple(R.id.quick_cast, R.string.phone_player_menu_cast, { pickCast() }) else null
        "info" -> Triple(R.id.quick_info, R.string.phone_player_title_playback_info, { showInfo() })
        "translate" -> Triple(R.id.quick_translate, R.string.phone_player_menu_translate, { translateSubtitle() })
        "enhance" -> Triple(R.id.quick_enhance, R.string.phone_player_menu_enhance, { showEnhanceMenu() })
        "lock" -> Triple(R.id.btn_controls_lock, R.string.phone_player_lock_controls, { setControlsLocked(true) })
        "settings" -> Triple(R.id.btn_controls_settings, R.string.phone_player_arrange_controls, { showControlArrangement() })
        else -> null
    }

    internal val fullscreenIcons = mutableMapOf<String, android.graphics.drawable.Drawable>()

    internal fun fullscreenIcon(key: String): android.graphics.drawable.Drawable? {
        fullscreenIcons[key]?.let { return it }
        val font = controlIconFont ?: return null
        val glyph = PhonePlayerControlLayout.iconCodePoints[key] ?: return null
        val size = dp(when (key) { "play", "pause" -> 34; "previous", "next" -> 26; else -> 24 })
        val bitmap = android.graphics.Bitmap.createBitmap(size, size, android.graphics.Bitmap.Config.ARGB_8888)
        bitmap.density = resources.displayMetrics.densityDpi
        val paint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
            typeface = font
            textSize = size.toFloat()
            color = android.graphics.Color.WHITE
            textAlign = android.graphics.Paint.Align.CENTER
        }
        android.graphics.Canvas(bitmap).drawText(String(Character.toChars(glyph)), size / 2f,
            size / 2f - (paint.ascent() + paint.descent()) / 2f, paint)
        return android.graphics.drawable.BitmapDrawable(resources, bitmap).also { fullscreenIcons[key] = it }
    }

    internal fun controlButton(key: String): View? {
        val (viewId, label, action) = controlSpec(key) ?: return null
        val fallback = when (key) {
            "speed" -> R.drawable.phone_player_speed
            "tracks" -> R.drawable.phone_player_tracks
            "quality" -> R.drawable.phone_player_quality
            "sources" -> R.drawable.phone_player_sources
            "more" -> R.drawable.phone_player_more
            "episodes" -> R.drawable.phone_player_episodes
            "rotate" -> R.drawable.phone_player_rotate
            "fit" -> R.drawable.phone_player_display
            "cast" -> R.drawable.phone_player_cast
            "info" -> R.drawable.phone_player_info
            "translate" -> R.drawable.sheet_ic_translate
            "enhance" -> R.drawable.sheet_m_quality
            "lock" -> android.R.drawable.ic_lock_lock
            else -> android.R.drawable.ic_menu_preferences
        }
        return android.widget.ImageButton(this).apply {
            id = viewId
            setImageDrawable(fullscreenIcon(key) ?: getDrawable(fallback))
            setPadding(dp(12), dp(12), dp(12), dp(12))
            scaleType = android.widget.ImageView.ScaleType.CENTER_INSIDE
            imageTintList = android.content.res.ColorStateList.valueOf(android.graphics.Color.WHITE)
            contentDescription = getString(label)
            if (android.os.Build.VERSION.SDK_INT >= 26) tooltipText = getString(label)
            isClickable = true
            isFocusable = true
            background = android.graphics.drawable.RippleDrawable(
                android.content.res.ColorStateList.valueOf(0x33FFFFFF), null,
                android.graphics.drawable.GradientDrawable().apply {
                    shape = android.graphics.drawable.GradientDrawable.OVAL
                    setColor(android.graphics.Color.WHITE)
                },
            )
            setOnClickListener { bumpControls(); action() }
        }
    }

    internal fun applyFullscreenControls() {
        if (glassHudActive) return
        if (isPortraitCard()) return
        val topBar = controls.findViewById<LinearLayout>(R.id.top_bar)
        var top = topBar.findViewById<LinearLayout>(R.id.fullscreen_top_actions)
        if (top == null) {
            top = LinearLayout(this).apply {
                id = R.id.fullscreen_top_actions
                orientation = LinearLayout.HORIZONTAL
                gravity = Gravity.CENTER_VERTICAL
            }
            topBar.addView(top, LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.WRAP_CONTENT, dp(48)))
        }
        top.visibility = View.VISIBLE
        controls.findViewById<View>(R.id.btn_more)?.visibility = View.GONE
        fun fill(group: LinearLayout, keys: List<String>) {
            group.removeAllViews()
            for (key in keys) controlButton(key)?.let {
                group.addView(it, LinearLayout.LayoutParams(dp(48), dp(48)))
            }
            group.visibility = if (group.childCount == 0) View.GONE else View.VISIBLE
        }
        fill(top, controlLayout.top + listOf("lock", "settings"))
        val left = quickActions.findViewById<LinearLayout>(R.id.fullscreen_actions_left) ?: return
        val right = quickActions.findViewById<LinearLayout>(R.id.fullscreen_actions_right) ?: return
        fill(left, controlLayout.left)
        fill(right, controlLayout.right)
        // The same 48dp controls scroll on narrow windows instead of shrinking hit targets.
        (left.parent as View).minimumWidth = dp((left.childCount + right.childCount) * 48 + 16)
    }

    internal fun showControlArrangement() {
        handler.removeCallbacks(hideRunnable)
        val keys = listOf("speed", "tracks", "quality", "sources", "more", "episodes", "rotate", "fit", "cast", "info", "translate")
            .filter { it != "episodes" || !isMovie }
        val labels = keys.map { key ->
            val label = when (key) {
                "cast" -> getString(R.string.phone_player_menu_cast)
                else -> getString(controlSpec(key)!!.second)
            }
            val slot = controlLayout.asMap().entries.firstOrNull { key in it.value }?.key ?: "hidden"
            "$label · ${controlSlotLabel(slot)}"
        }.toTypedArray()
        PhonePlayerSheet(this)
            .setTitle(R.string.phone_player_arrange_controls)
            .setItems(labels) { _, index ->
                val key = keys[index]
                val slots = listOf("top", "left", "right", "hidden")
                val current = controlLayout.asMap().entries.firstOrNull { key in it.value }?.key ?: "hidden"
                PhonePlayerSheet(this)
                    .setTitle(labels[index].substringBefore(" · "))
                    .setSingleChoiceItems(slots.map { controlSlotLabel(it) }.toTypedArray(), slots.indexOf(current)) { dialog, choice ->
                        dialog.dismiss()
                        val next = controlLayout.move(key, slots[choice])
                        if (next == null) {
                            toast(getString(R.string.phone_player_controls_limit))
                            return@setSingleChoiceItems
                        }
                        val channel = PhonePlayerBridge.channel
                        if (channel == null) {
                            toast(getString(R.string.phone_player_controls_save_error))
                            return@setSingleChoiceItems
                        }
                        channel.invokeMethod("saveControlLayout", next.asMap() + ("sessionId" to sessionId), object : io.flutter.plugin.common.MethodChannel.Result {
                            override fun success(result: Any?) {
                                if (!uiAlive()) return
                                if (result == true) {
                                    controlLayout = next
                                    applyFullscreenControls()
                                    bumpControls()
                                } else toast(getString(R.string.phone_player_controls_save_error))
                            }
                            override fun error(code: String, message: String?, details: Any?) {
                                if (uiAlive()) toast(getString(R.string.phone_player_controls_save_error))
                            }
                            override fun notImplemented() {
                                if (uiAlive()) toast(getString(R.string.phone_player_controls_save_error))
                            }
                        })
                    }.setOnDismissListener { bumpControls() }.show()
            }.setOnDismissListener { bumpControls() }.show()
    }

    internal fun controlSlotLabel(slot: String) = getString(when (slot) {
        "top" -> R.string.phone_player_controls_top
        "left" -> R.string.phone_player_controls_left
        "right" -> R.string.phone_player_controls_right
        else -> R.string.phone_player_controls_hidden
    })

    internal fun setControlsLocked(locked: Boolean) {
        if (glassStyle && locked) glassBackdrop.stop()
        if (locked) {
            restoreSpeedAfterHold()
            updateSegmentButton(null)
            if (::nextUpCard.isInitialized) nextUpCard.visibility = View.GONE
        } else if (::nextUpCard.isInitialized && nextUpVisible) {
            nextUpCard.visibility = View.VISIBLE
        }
        controlsLocked = locked
        if (unlockControl == null) {
            val column = LinearLayout(this).apply {
                id = R.id.btn_controls_unlock
                orientation = LinearLayout.VERTICAL
                gravity = Gravity.CENTER
                isClickable = true
                isFocusable = true
                contentDescription = getString(R.string.phone_player_unlock_controls)
                setOnClickListener { setControlsLocked(false) }
            }
            column.addView(TextView(this).apply {
                text = String(Character.toChars(PhonePlayerControlLayout.iconCodePoints.getValue("unlock")))
                typeface = controlIconFont
                textSize = 24f
                setTextColor(android.graphics.Color.WHITE)
                gravity = Gravity.CENTER
                background = getDrawable(R.drawable.phone_player_transport_disc)
            }, LinearLayout.LayoutParams(dp(48), dp(48)))
            column.addView(TextView(this).apply {
                text = getString(R.string.phone_player_unlock_controls)
                textSize = 13f
                setTextColor(android.graphics.Color.WHITE)
                setShadowLayer(dp(4).toFloat(), 0f, dp(1).toFloat(), 0xCC000000.toInt())
                setPadding(0, dp(8), 0, 0)
                maxLines = 1
            }, LinearLayout.LayoutParams(
                // Its own wrap-content width: left to the default (match-parent)
                // it was squeezed to the icon's 48dp and "Tap to unlock" wrapped,
                // with the second line cut off.
                ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT))
            // Soft dark vignette so the hint reads on any picture; it isn't
            // clickable, so taps still reach the player's own listener.
            val vignette = View(this).apply {
                setBackgroundResource(R.drawable.phone_player_lock_vignette)
                isClickable = false
                isFocusable = false
            }
            (findViewById<View>(R.id.player_root) as ViewGroup).addView(vignette,
                FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT,
                    ViewGroup.LayoutParams.MATCH_PARENT))
            unlockVignette = vignette
            (findViewById<View>(R.id.player_root) as ViewGroup).addView(column,
                FrameLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT,
                    ViewGroup.LayoutParams.WRAP_CONTENT, Gravity.CENTER))
            unlockControl = column
        }
        setUnlockHintVisible(locked)
        if (locked) {
            handler.removeCallbacks(hideRunnable)
            controls.animate().cancel()
            controlsHiding = false
            controls.visibility = View.GONE
        } else { restoreControls(); bumpControls() }
    }

    internal fun bindQuickActions() {
        if (glassHudActive) return
        if (quickActions.findViewById<View>(R.id.fullscreen_actions_left) != null) {
            applyFullscreenControls()
            return
        }
        quickActions.findViewById<View>(R.id.btn_rotate).setOnClickListener { toggleRotation() }
        quickActions.findViewById<View>(R.id.quick_episodes)?.apply {
            visibility = if (isMovie) View.GONE else View.VISIBLE
            setOnClickListener { showEpisodeMenu() }
        }
        quickActions.findViewById<View>(R.id.quick_sources).setOnClickListener { showSourceMenu() }
        quickActions.findViewById<View>(R.id.quick_tracks).setOnClickListener { showTracksMenu() }
        quickActions.findViewById<View>(R.id.quick_quality).setOnClickListener { showQualityMenu() }
        quickActions.findViewById<View>(R.id.quick_speed).setOnClickListener { showSpeedMenu() }
        quickActions.findViewById<View>(R.id.quick_display).setOnClickListener { showDisplayMenu() }
    }

    override fun onConfigurationChanged(newConfig: Configuration) {
        if (glassStyle) glassBackdrop.stop()
        restoreSpeedAfterHold()
        resetRotationPull(animate = false)
        super.onConfigurationChanged(newConfig)
        moreDialog?.dismiss()
        episodePanel?.dismiss()
        watchPage = !portraitFullscreen && newConfig.orientation == Configuration.ORIENTATION_PORTRAIT
        updateOrientationLayout()
        inflateQuickActions()
    }

    /** dp→px for the appearance-only layout tweaks below. */
    internal fun dp(value: Int) =
        (value * resources.displayMetrics.density + 0.5f).toInt()

    internal fun dpF(value: Float): Float = value * resources.displayMetrics.density

    // ── Up Next card ───────────────────────────────────────────────────────

    internal fun initNextUpCard(stage: FrameLayout) {
        val view = layoutInflater.inflate(R.layout.phone_next_up_popup, stage, false) as ViewGroup
        nextUpCard = view
        nextUpThumb = view.findViewById(R.id.next_up_thumb)
        nextUpHeaderText = view.findViewById(R.id.next_up_header)
        nextUpTitleText = view.findViewById(R.id.next_up_title)
        nextUpPlayBtn = view.findViewById(R.id.next_up_play)
        nextUpCancelBtn = view.findViewById(R.id.next_up_cancel)
        nextUpProgressBar = view.findViewById(R.id.next_up_progress)

        nextUpCard.clipToOutline = true
        nextUpCard.outlineProvider = object : android.view.ViewOutlineProvider() {
            override fun getOutline(v: View, outline: android.graphics.Outline) {
                outline.setRoundRect(0, 0, v.width, v.height, v.height / 2f)
            }
        }
        nextUpCard.elevation = dpF(6f)
        nextUpThumb.clipToOutline = true
        nextUpThumb.outlineProvider = object : android.view.ViewOutlineProvider() {
            override fun getOutline(v: View, outline: android.graphics.Outline) {
                outline.setOval(0, 0, v.width, v.height)
            }
        }
        nextUpProgressBar.pivotX = 0f

        val playNow = View.OnClickListener {
            val target = nextUpTargetIndex
            if (uiAlive() && nextUpVisible && target >= 0) advanceFromNextUp(target)
        }
        nextUpPlayBtn.setOnClickListener(playNow)
        nextUpCard.setOnClickListener(playNow)
        nextUpCancelBtn.setOnClickListener {
            // Cancelling a card Next opened must not silence the end-of-episode one.
            if (uiAlive()) dismissNextUp(keepDismissed = !nextUpManual)
        }

        stage.addView(
            nextUpCard,
            stage.indexOfChild(findViewById<View>(R.id.loading)),
            FrameLayout.LayoutParams(dp(256), dp(60), Gravity.BOTTOM or Gravity.START).apply {
                marginStart = dp(44)
                bottomMargin = dp(24)
            },
        )
    }

    internal fun styleNextUpCard() {
        if (!::nextUpCard.isInitialized) return
        nextUpCard.background = android.graphics.drawable.GradientDrawable().apply {
            shape = android.graphics.drawable.GradientDrawable.RECTANGLE
            cornerRadius = dpF(999f)
            setColor(nextUpTheme.surfaceContainerHigh)
            setStroke(dp(1), nextUpTheme.outlineVariant)
        }
        nextUpThumb.background = android.graphics.drawable.GradientDrawable().apply {
            shape = android.graphics.drawable.GradientDrawable.OVAL
            setColor(nextUpTheme.surfaceContainerHighest)
        }
        nextUpHeaderText.setTextColor(nextUpTheme.primary)
        nextUpTitleText.setTextColor(nextUpTheme.onSurface)
        nextUpProgressBar.setBackgroundColor(nextUpTheme.primary)
        nextUpPlayBtn.background = android.graphics.drawable.GradientDrawable().apply {
            shape = android.graphics.drawable.GradientDrawable.OVAL
            setColor(nextUpTheme.primary)
        }
        nextUpPlayBtn.imageTintList = ColorStateList.valueOf(android.graphics.Color.WHITE)
        nextUpCancelBtn.background = android.graphics.drawable.GradientDrawable().apply {
            shape = android.graphics.drawable.GradientDrawable.OVAL
            setColor(nextUpTheme.surfaceContainerHighest)
            setStroke(dp(1), nextUpTheme.outlineVariant)
        }
        nextUpCancelBtn.imageTintList = ColorStateList.valueOf(
            androidx.core.graphics.ColorUtils.setAlphaComponent(nextUpTheme.onSurface, 210),
        )
    }

    /** Sits above the controls when they are up, and in the corner when they are not. */
    internal fun updateNextUpPlacement(animate: Boolean) {
        if (!::nextUpCard.isInitialized) return
        val stage = findViewById<View>(R.id.player_root) ?: return
        val mini = isPortraitCard()
        val controlsUp = controls.visibility == View.VISIBLE && !controlsHiding
        val targetWidth = if (mini) {
            minOf(dp(256), (stage.width - dp(24)).coerceAtLeast(dp(180)))
        } else {
            dp(256)
        }
        val targetStart = dp(if (mini) 12 else 44)
        var targetBottom = dp(if (mini) (if (controlsUp) 48 else 12) else (if (controlsUp) 120 else 24))
        if (!mini && controlsUp && timeText.height > 0 && stage.height > 0) {
            val timeLoc = IntArray(2)
            val stageLoc = IntArray(2)
            timeText.getLocationInWindow(timeLoc)
            stage.getLocationInWindow(stageLoc)
            val measured = stageLoc[1] + stage.height - timeLoc[1] + dp(8)
            if (measured >= dp(88)) targetBottom = measured
        }
        val lp = nextUpCard.layoutParams as FrameLayout.LayoutParams
        if (lp.width != targetWidth || lp.height != dp(60) || lp.marginStart != targetStart ||
            lp.bottomMargin != targetBottom
        ) {
            lp.width = targetWidth
            lp.height = dp(60)
            lp.marginStart = targetStart
            lp.bottomMargin = targetBottom
            nextUpCard.layoutParams = lp
        }
        if (animate && nextUpVisible) {
            nextUpCard.animate().cancel()
            nextUpCard.translationY = 0f
        }
    }

    /** Shows the card when the credits start (or near the end) and counts down. */
    internal fun syncNextUpTrigger(p: VideoEngine, posMs: Long, durationMs: Long) {
        if (isMovie || switching || !playbackStarted || p.playbackState != Player.STATE_READY ||
            loadedEpisodeIndex != currentIndex || currentIndex + 1 >= episodeCount
        ) {
            return
        }
        val triggerMs = PhoneNextUpHelpers.resolveOutroTriggerMs(
            skipSegments.filter { it.label == R.string.phone_player_skip_ending }.map { it.start },
            durationMs,
            nextCountdownSecs,
        )
        if (nextUpVisible) {
            // Sought back before the credits: the card has no business being here.
            if (!nextUpManual && triggerMs != null && posMs + 3_000L < triggerMs) {
                dismissNextUp(keepDismissed = false)
            }
            return
        }
        if (!autoplayNext || !showNextPopup || sleepEndOfEpisode || nextUpDismissedForEpisode ||
            controlsLocked || isInPictureInPictureMode || docked || !p.isPlaying
        ) {
            return
        }
        if (triggerMs != null && posMs >= triggerMs) startNextUpCountdown(nextIndex())
    }

    /**
     * Next button: with the Up Next card on, open the card first and play when
     * its countdown ends (or Play is tapped). A second tap while a Next card is
     * already counting does nothing; a card the credits opened plays at once.
     */
    internal fun onNextTapped() {
        val target = nextIndex()
        if (nextUpVisible) {
            if (!nextUpManual) loadEpisode(target)
            return
        }
        if (!showNextPopup || isMovie || controlsLocked || sleepEndOfEpisode || docked ||
            isInPictureInPictureMode || target >= episodeCount || switching
        ) {
            loadEpisode(target)
            return
        }
        // Warm the next episode's links while the card counts down.
        PhonePlayerBridge.channel?.invokeMethod("preheatNext", mapOf("index" to currentIndex))
        startNextUpCountdown(target, manual = true)
    }

    internal fun startNextUpCountdown(targetIndex: Int, manual: Boolean = false) {
        if (targetIndex < 0 || targetIndex >= episodeCount || isMovie || switching) return
        nextUpManual = manual
        nextUpTargetIndex = targetIndex
        nextUpVisible = true
        nextUpCountdownTotalMs = nextCountdownSecs * 1000L
        nextUpLastTickMs = android.os.SystemClock.elapsedRealtime()
        nextUpCountdownEndAtMs = nextUpLastTickMs + nextUpCountdownTotalMs

        val epNum = episodeNumbers.getOrNull(targetIndex) ?: (targetIndex + 1)
        nextUpTitleText.text = PhoneNextUpHelpers.formatTitle(
            epNumber = epNum,
            cleanTitle = episodeCleanTitles.getOrNull(targetIndex),
            fallbackLabel = episodeLabels.getOrNull(targetIndex),
            showTitle = titleText.text?.toString(),
            epPrefix = nextUpStrings.epPrefix(epNum),
        )
        val thumbUrl = episodeThumbs.getOrNull(targetIndex).orEmpty().ifEmpty { coverUrl }
        if (thumbUrl.isNotEmpty()) nextUpImages.load(nextUpThumb, thumbUrl) else nextUpImages.clear(nextUpThumb)

        updateNextUpPlacement(animate = false)
        nextUpProgressBar.scaleX = 1f
        nextUpCard.visibility = View.VISIBLE
        nextUpCard.alpha = 0f
        nextUpCard.animate().alpha(1f).setDuration(180L).start()
        handler.removeCallbacks(nextUpTick)
        handler.post(nextUpTick)
    }

    internal fun tickNextUpCountdown() {
        if (!uiAlive() || !nextUpVisible) return
        // The card only makes sense while this episode is playing on its own.
        if ((!autoplayNext && !nextUpManual) || sleepEndOfEpisode || docked ||
            isInPictureInPictureMode || switching
        ) {
            hideNextUpCard()
            return
        }
        val now = android.os.SystemClock.elapsedRealtime()
        // Paused, buffering or locked: the end-of-episode countdown waits instead
        // of running out. A card Next opened runs straight through.
        if (!nextUpManual && (player?.isPlaying != true || controlsLocked)) {
            nextUpCountdownEndAtMs += now - nextUpLastTickMs
        }
        nextUpLastTickMs = now
        val remainingMs = (nextUpCountdownEndAtMs - now).coerceAtLeast(0L)
        nextUpHeaderText.text = nextUpStrings.header(((remainingMs + 999L) / 1000L).toInt())
        nextUpProgressBar.scaleX = (remainingMs.toFloat() / nextUpCountdownTotalMs.toFloat()).coerceIn(0f, 1f)
        if (remainingMs <= 0L) {
            advanceFromNextUp(nextUpTargetIndex)
            return
        }
        handler.postDelayed(nextUpTick, 50L)
    }

    /** Same switch as the end-of-episode autoplay: ask for the episode and play it. */
    internal fun advanceFromNextUp(target: Int) {
        hideNextUpCard()
        if (target > currentIndex) loadEpisode(target)
    }

    internal fun dismissNextUp(keepDismissed: Boolean = true) {
        if (keepDismissed) nextUpDismissedForEpisode = true
        hideNextUpCard()
    }

    internal fun hideNextUpCard() {
        handler.removeCallbacks(nextUpTick)
        nextUpVisible = false
        nextUpManual = false
        nextUpTargetIndex = -1
        if (::nextUpCard.isInitialized) {
            nextUpCard.animate().cancel()
            nextUpCard.visibility = View.GONE
        }
    }

    /** Mini-card layout: the portrait watch page fits top bar + transport +
     * single action row + time + seek with no overlap (the card is only as
     * tall as the 16:9 stage). Landscape keeps the full-size chrome. */
    internal fun isPortraitCard() =
        watchPage && resources.configuration.orientation == Configuration.ORIENTATION_PORTRAIT

    internal fun quickActionsLayoutRes() =
        if (isPortraitCard()) R.layout.phone_player_quick_actions_portrait
        else R.layout.phone_player_quick_actions

    internal fun inflateQuickActions() {
        if (glassHudActive) return
        val parent = quickActions.parent as ViewGroup
        val index = parent.indexOfChild(quickActions)
        parent.removeViewAt(index)
        quickActions = layoutInflater.inflate(quickActionsLayoutRes(), parent, false) as ViewGroup
        parent.addView(quickActions, index)
        bindQuickActions()
        quickActions.visibility = if (isPortraitCard()) View.GONE else View.VISIBLE
    }

    internal fun updateFullscreenTimeRow(mini: Boolean) {
        val row = timeText.parent as LinearLayout
        row.gravity = Gravity.START or Gravity.CENTER_VERTICAL
        var skip = row.findViewById<View>(R.id.quick_mega_skip)
        if (skip == null && !mini && megaSkipEnabled) {
            row.addView(android.widget.Space(this).apply { id = R.id.fullscreen_time_spacer },
                LinearLayout.LayoutParams(0, 1, 1f))
            val pill = LinearLayout(this).apply {
                id = R.id.quick_mega_skip
                orientation = LinearLayout.HORIZONTAL
                gravity = Gravity.CENTER
                setPadding(dp(10), 0, dp(12), 0)
                background = android.graphics.drawable.GradientDrawable().apply {
                    setColor(0x4D000000)
                    cornerRadius = dp(13).toFloat()
                }
                isClickable = true
                isFocusable = true
                contentDescription = getString(R.string.phone_player_mega_skip_description, megaSkipSeconds)
                setOnClickListener {
                    val active = player ?: return@setOnClickListener
                    val target = megaSkipTarget(active.currentPosition, active.duration, megaSkipSeconds)
                        ?: return@setOnClickListener
                    active.seekTo(target)
                    bumpControls()
                }
            }
            pill.addView(android.widget.ImageView(this).apply {
                setImageDrawable(fullscreenIcon("megaSkip") ?: getDrawable(R.drawable.phone_player_next))
                imageTintList = android.content.res.ColorStateList.valueOf(android.graphics.Color.WHITE)
            }, LinearLayout.LayoutParams(dp(18), dp(18)))
            pill.addView(TextView(this).apply {
                text = getString(R.string.phone_player_mega_skip_label, megaSkipSeconds)
                textSize = 13.5f
                typeface = android.graphics.Typeface.create("sans-serif-medium", android.graphics.Typeface.NORMAL)
                includeFontPadding = false
                setTextColor(android.graphics.Color.WHITE)
                setPadding(dp(5), 0, 0, 0)
            })
            row.addView(pill, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, dp(28)))
            skip = pill
        }
        val visibility = if (!mini && megaSkipEnabled) View.VISIBLE else View.GONE
        skip?.visibility = visibility
        row.findViewById<View>(R.id.fullscreen_time_spacer)?.visibility = visibility
    }

    internal fun updateOrientationLayout() {
        if (glassHudActive && !shouldUseGlassHud()) unbindGlassDock()
        goImmersive()
        val portrait =
            resources.configuration.orientation == Configuration.ORIENTATION_PORTRAIT
        val video = findViewById<View>(R.id.player_root)
        val root = findViewById<View>(R.id.watch_root)
        if (portrait && watchPage) {
            val edgeToEdge = intent.getBooleanExtra(PhonePlayerIntent.EXTRA_PORTRAIT_VIDEO_EDGE_TO_EDGE, false)
            val w = resources.displayMetrics.widthPixels
            val m = if (edgeToEdge) 0 else dp(12)
            video.layoutParams = video.layoutParams.apply {
                height = minOf((w - 2 * m) * 9 / 16, (resources.displayMetrics.heightPixels * .38f).toInt()).coerceAtLeast(1)
                if (this is android.widget.LinearLayout.LayoutParams) {
                    setMargins(m, dp(4), m, 0)
                }
            }
            if (edgeToEdge) video.setBackgroundColor(android.graphics.Color.BLACK)
            else video.background = getDrawable(R.drawable.phone_player_video_card)
            cardRadiusPx = if (edgeToEdge) 0f else dp(18).toFloat()
            restoreCardClip(video)
            val info = ensureWatchInfo()
            info?.visibility = View.VISIBLE
            updateAmbientState()
        } else {
            val lp = video.layoutParams
            lp.height = ViewGroup.LayoutParams.MATCH_PARENT
            if (lp is android.widget.LinearLayout.LayoutParams) {
                lp.setMargins(0, 0, 0, 0)
            }
            video.layoutParams = lp
            video.background = null
            cardRadiusPx = 0f
            restoreCardClip(video)
            watchInfo?.visibility = View.GONE
            updateAmbientState()
        }
        val topScrim = controls.findViewById<View>(R.id.top_scrim)
        topScrim.setBackgroundResource(if (portrait && watchPage)
            R.drawable.phone_player_scrim_top else R.drawable.phone_player_fullscreen_scrim_top)
        topScrim.layoutParams = topScrim.layoutParams.apply {
            height = resources.getDimensionPixelSize(
                if (portrait && watchPage) R.dimen.phone_player_top_scrim_height_portrait
                else R.dimen.phone_player_top_scrim_height,
            )
        }
        val bottomScrim = controls.findViewById<View>(R.id.bottom_scrim)
        bottomScrim.setBackgroundResource(if (portrait && watchPage)
            R.drawable.phone_player_scrim_bottom else R.drawable.phone_player_fullscreen_scrim_bottom)
        bottomScrim.layoutParams = bottomScrim.layoutParams.apply {
            height = resources.getDimensionPixelSize(
                if (portrait && watchPage) R.dimen.phone_player_bottom_scrim_height_portrait
                else R.dimen.phone_player_bottom_scrim_height,
            )
        }
        val topBar = controls.findViewById<View>(R.id.top_bar)
        val topBarParams = topBar.layoutParams as android.widget.FrameLayout.LayoutParams
        val mini = portrait && watchPage
        if (!glassHudActive) updateFullscreenTimeRow(mini)
        for ((id, key, fallback) in listOf(
            Triple(R.id.btn_back, "back", R.drawable.phone_player_back),
            Triple(R.id.btn_previous, "previous", R.drawable.phone_player_previous),
            Triple(R.id.btn_next, "next", R.drawable.phone_player_next),
        )) {
            val seekIcon = if (glassSeekCard() && id == R.id.btn_previous) R.drawable.phone_player_glass_rewind_10
                else if (glassSeekCard() && id == R.id.btn_next) R.drawable.phone_player_glass_forward_10
                else 0
            controls.findViewById<android.widget.ImageView>(id).setImageDrawable(
                if (seekIcon != 0) getDrawable(seekIcon)
                else if (glassHudActive && id == R.id.btn_back) getDrawable(R.drawable.phone_player_glass_back)
                else fullscreenIcon(if (mini && key == "back") "miniBack" else key) ?: getDrawable(fallback),
            )
        }
        // Portrait card insets the stage, so the bar hugs the card edge like
        // the MPV mini-player back (landscape keeps the fullscreen margins).
        // The title, episode and ⋮ live again inches below in the info panel,
        // so the mini card keeps only Back — otherwise top bar + transport +
        // actions + seek cannot fit the 16:9 stage without overlapping.
        val topSide = if (mini) dp(6) else
            resources.getDimensionPixelSize(R.dimen.phone_player_top_bar_side_margin)
        topBarParams.marginStart = topSide
        topBarParams.marginEnd = topSide
        topBarParams.topMargin = if (mini) dp(6) else
            resources.getDimensionPixelSize(R.dimen.phone_player_top_bar_top_margin)
        topBarParams.bottomMargin = if (mini) 0 else dp(8)
        topBar.layoutParams = topBarParams
        val topPadding = 0
        topBar.setPadding(topPadding, topPadding, topPadding, topPadding)
        if (!glassHudActive) {
            controls.findViewById<View>(R.id.title)?.visibility =
                if (mini) View.GONE else View.VISIBLE
        }
        controls.findViewById<View>(R.id.episode_label)?.visibility =
            if (mini || (isMovie && qualityLabel().isEmpty())) View.GONE else View.VISIBLE
        if (!glassHudActive) {
            controls.findViewById<View>(R.id.fullscreen_top_actions)?.visibility =
                if (mini) View.GONE else View.VISIBLE
            controls.findViewById<View>(R.id.btn_more)?.visibility =
                if (mini) View.GONE else View.VISIBLE
        }
        // Mini-player back glyph reads smaller (18dp); fullscreen keeps 24dp.
        val backPad = dp(if (mini) 7 else 12)
        if (!glassHudActive) {
            controls.findViewById<View>(R.id.btn_back).apply {
                layoutParams = layoutParams.apply { width = dp(if (mini) 32 else 48); height = width }
                background = if (mini) android.graphics.drawable.GradientDrawable().apply {
                    shape = android.graphics.drawable.GradientDrawable.OVAL; setColor(0x80000000.toInt())
                } else getDrawable(R.drawable.phone_player_icon_ripple)
            }
            controls.findViewById<android.widget.ImageView>(R.id.btn_back)?.setPadding(backPad, backPad, backPad, backPad)
        }
        // The mini card stacks bar → transport → actions → time → seek with no
        // overlap; fullscreen centers the transport over the picture.
        val transport = controls.findViewById<View>(R.id.transport_row)
        val transportParams = transport.layoutParams as android.widget.FrameLayout.LayoutParams
        transportParams.gravity = if (mini)
            android.view.Gravity.TOP or android.view.Gravity.CENTER_HORIZONTAL
        else android.view.Gravity.CENTER
        transportParams.topMargin = if (mini) ((video.layoutParams.height - dp(116)) * .75f).toInt().coerceAtLeast(0) else 0
        for (id in listOf(R.id.btn_previous, R.id.btn_next)) {
            controls.findViewById<View>(id).apply {
                layoutParams = (layoutParams as android.widget.LinearLayout.LayoutParams).apply {
                    width = dp(if (mini) 44 else 46); height = width
                    if (id == R.id.btn_previous) marginEnd = dp(if (mini) 16 else 24)
                    else marginStart = dp(if (mini) 16 else 24)
                }
            }
        }
        val loadingParams = loading.layoutParams as android.widget.FrameLayout.LayoutParams
        loadingParams.gravity = if (mini) Gravity.TOP or Gravity.CENTER_HORIZONTAL else Gravity.CENTER
        loadingParams.topMargin = if (mini) transportParams.topMargin else 0
        loading.layoutParams = loadingParams
        transport.layoutParams = transportParams
        // Slightly smaller play disc in the mini card so the stack fits.
        if (!glassHudActive) {
            val playBox = btnPlay.parent as View
            val playBoxParams = playBox.layoutParams
            playBoxParams.width = dp(if (mini) 56 else 58)
            playBoxParams.height = dp(if (mini) 56 else 58)
            playBox.layoutParams = playBoxParams
            val playPad = dp(12)
            btnPlay.setPadding(playPad, playPad, playPad, playPad)
        }
        // Match the compact fullscreen seek row without changing the mini card.
        val bottomBar = controls.findViewById<View>(R.id.bottom_bar)
        bottomBar.setPadding(dp(4), 0, dp(4), 0)
        val seekBar = controls.findViewById<View>(R.id.seek)
        val seekParams = seekBar.layoutParams
        seekParams.height = dp(if (mini) 24 else 26)
        seekBar.layoutParams = seekParams
        val accentInt = intent.getIntExtra(PhonePlayerIntent.EXTRA_ACCENT, getColor(R.color.phone_player_accent))
        val wavySeek = seek as? WavySeekBar
        if (wavySeekbar && wavySeek != null) {
            val haloDiameter = dp(20)
            seek.thumb = android.graphics.drawable.ShapeDrawable(
                android.graphics.drawable.shapes.OvalShape(),
            ).apply {
                intrinsicWidth = haloDiameter
                intrinsicHeight = haloDiameter
                alpha = 0
            }
            seek.progressDrawable = android.graphics.drawable.ColorDrawable(android.graphics.Color.TRANSPARENT)
            val radius = seek.thumb.intrinsicWidth / 2
            seek.setPadding(radius, 0, radius, 0)
            seek.thumbOffset = radius
            seek.splitTrack = false
            seek.thumbTintList = null
            seek.progressTintList = null
            wavySeek.setAccentColor(accentInt)
            wavySeek.setWavyEnabled(true)
            wavySeek.setPlayingState(player?.isPlaying == true)
            wavySeek.setHudVisible(controls.visibility == View.VISIBLE && !controlsHiding)
            wavySeek.setScrubbing(scrubbing)
        } else {
            wavySeek?.setWavyEnabled(false)
            seek.thumb = getDrawable(if (mini) R.drawable.phone_watch_seek_thumb else R.drawable.phone_player_seek_thumb)
            seek.progressDrawable = getDrawable(if (mini) R.drawable.phone_watch_seek_track else R.drawable.phone_player_seek_track)
            // The buffered line, drawn rounded at both ends (the XML clip cut it flat).
            (seek.progressDrawable.mutate() as? android.graphics.drawable.LayerDrawable)
                ?.setDrawableByLayerId(
                    android.R.id.secondaryProgress,
                    RoundedLevelDrawable(getColor(R.color.phone_player_buffered), dp(if (mini) 3 else 6)),
                )
            val radius = seek.thumb.intrinsicWidth / 2
            seek.setPadding(radius, dp(if (mini) 7 else 6), radius, dp(if (mini) 7 else 6))
            seek.thumbOffset = radius
            val accent = ColorStateList.valueOf(accentInt)
            seek.thumbTintList = accent
            seek.progressTintList = accent
        }
        val timeRow = timeText.parent as ViewGroup
        val bar = bottomBar as ViewGroup
        if (!glassHudActive) {
            bar.removeView(timeRow)
            bar.addView(timeRow, if (mini) 1 else 0)
        }
        timeRow.setPadding(0, 0, 0, 0)
        timeText.apply {
            textSize = if (mini) 13f else 12.5f
            typeface = android.graphics.Typeface.create(if (mini) "sans-serif" else "sans-serif-medium", if (mini) android.graphics.Typeface.NORMAL else android.graphics.Typeface.BOLD)
            background = if (mini) null else getDrawable(R.drawable.phone_player_time_chip)
            setPadding(dp(if (mini) 0 else 8), dp(if (mini) 0 else 2), dp(if (mini) 0 else 8), dp(if (mini) 0 else 2))
        }
        quickActions.visibility = if (glassHudActive || mini) View.GONE else View.VISIBLE
        var expand = timeRow.findViewById<View>(R.id.watch_expand)
        if (expand == null && mini && !glassHudActive) {
            expand = android.widget.ImageButton(this).apply {
                id = R.id.watch_expand
                setImageDrawable(fullscreenIcon("fullscreen"))
                background = null
                setPadding(dp(4), dp(4), dp(4), dp(4))
                contentDescription = getString(R.string.phone_player_watch_fullscreen)
                setOnClickListener { toggleRotation() }
            }
            timeRow.addView(expand, LinearLayout.LayoutParams(dp(32), dp(32)))
        }
        expand?.visibility = if (mini) View.VISIBLE else View.GONE
        var miniSpace = timeRow.findViewWithTag<View>("mini_time_spacer")
        if (miniSpace == null && mini && expand != null) {
            miniSpace = android.widget.Space(this).apply { tag = "mini_time_spacer" }
            timeRow.addView(miniSpace, timeRow.indexOfChild(expand), LinearLayout.LayoutParams(0, 1, 1f))
        }
        miniSpace?.visibility = if (mini) View.VISIBLE else View.GONE
        val bottomBarParams = bottomBar.layoutParams as android.widget.FrameLayout.LayoutParams
        bottomBarParams.marginStart = dp(if (mini) 12 else 40)
        bottomBarParams.marginEnd = dp(if (mini) 12 else 40)
        bottomBarParams.bottomMargin = if (mini) dp(4) else
            resources.getDimensionPixelSize(R.dimen.phone_player_bottom_bar_bottom_margin)
        bottomBar.layoutParams = bottomBarParams
        if (mini) {
            timeText.setTextColor(android.graphics.Color.WHITE)
            timeText.text = timeLabel(player?.currentPosition ?: 0L, (player?.duration ?: 0L).coerceAtLeast(0L))
        }
        if (!glassHudActive) styleGlassPortraitCard(glassStyle && mini)
        applyTransportButtons()
        if (::parentalGuide.isInitialized) {
            applyGuideMargins()
            syncGuidePlacement(animate = false)
        }
        if (::nextUpCard.isInitialized) updateNextUpPlacement(animate = false)
        syncGlassHud()
    }

    /** Portrait card: same glass look on the buttons that stay, no layout change. */
    internal fun styleGlassPortraitCard(glass: Boolean) {
        val disc = { if (glass) GlassPillDrawable() else getDrawable(R.drawable.phone_player_transport_disc) }
        for (view in listOf<View>(btnPlay, controls.findViewById(R.id.btn_previous), controls.findViewById(R.id.btn_next))) {
            view.background = disc()
        }
        if (glass) controls.findViewById<View>(R.id.btn_back).background = GlassPillDrawable()
    }

    internal fun shouldUseGlassHud() = glassStyle && glassHudReady && !watchPage &&
        resources.configuration.orientation == Configuration.ORIENTATION_LANDSCAPE

    internal fun syncGlassHud() {
        if (!shouldUseGlassHud()) return
        if (!glassHudActive) bindGlassDock()
        styleGlassDock()
        applyGlassInsets(ViewCompat.getRootWindowInsets(controls))
        player?.let(::updateGlassMetadata)
    }

    internal fun saveHudChildren(parent: ViewGroup): () -> Unit {
        val children = (0 until parent.childCount).map { index ->
            parent.getChildAt(index).let { view -> Triple(view, view.layoutParams, view.visibility) }
        }
        return {
            parent.removeAllViews()
            for ((view, params, visibility) in children) {
                (view.parent as? ViewGroup)?.removeView(view)
                view.visibility = visibility
                parent.addView(view, params)
            }
        }
    }

    internal fun unbindGlassDock() {
        glassBackdrop.stop()
        ViewCompat.setOnApplyWindowInsetsListener(controls, null)
        controls.findViewById<View>(R.id.bottom_bar).removeOnLayoutChangeListener(glassBottomLayoutListener)
        val restore = restoreClassicHud
        restoreClassicHud = null
        restore?.invoke()
        glassHosts.clear()
        glassEpisode = null
        glassEndsAt = null
        glassNext = null
        segmentFill.visibility = View.VISIBLE
        segmentButton.background = android.graphics.drawable.GradientDrawable().apply {
            setColor(0xC2000000.toInt())
            cornerRadius = dp(22).toFloat()
        }
        timeText.fontFeatureSettings = null
        val params = segmentButton.layoutParams as FrameLayout.LayoutParams
        params.marginEnd = dp(16)
        segmentButton.layoutParams = params
        updateSegmentButton(activeSegment)
        updateEpisodeNavigation()
    }

    internal fun bindGlassDock() {
        val top = controls.findViewById<LinearLayout>(R.id.top_bar)
        val back = top.findViewById<android.widget.ImageView>(R.id.btn_back)
        val transport = controls.findViewById<LinearLayout>(R.id.transport_row)
        val bar = controls.findViewById<LinearLayout>(R.id.bottom_bar)
        val timeRow = timeText.parent as ViewGroup
        val playBox = btnPlay.parent as ViewGroup
        val restoreTop = saveHudChildren(top)
        val restoreTransport = saveHudChildren(transport)
        val restoreBar = saveHudChildren(bar)
        val restoreTimeRow = saveHudChildren(timeRow)
        val restorePlayBox = saveHudChildren(playBox)
        val hudGroups = listOf(controls, top, transport, bar)
        val originalClipChildren = hudGroups.map { it.clipChildren }
        for (group in hudGroups) group.clipChildren = false
        val classicGravity = top.gravity
        val classicPlayBackground = btnPlay.background
        val classicPlayScaleType = btnPlay.scaleType
        val classicPlayTint = btnPlay.imageTintList
        val classicBackScaleType = back.scaleType
        val classicBackTint = back.imageTintList
        val classicTimeColors = timeText.textColors
        restoreClassicHud = {
            timeText.setTextColor(classicTimeColors)
            restoreTop()
            restoreTransport()
            restorePlayBox()
            restoreBar()
            restoreTimeRow()
            top.gravity = classicGravity
            for ((index, group) in hudGroups.withIndex()) {
                group.clipChildren = originalClipChildren[index]
            }
            timeRow.visibility = View.VISIBLE
            btnPlay.background = classicPlayBackground
            btnPlay.scaleType = classicPlayScaleType
            back.scaleType = classicBackScaleType
            btnPlay.imageTintList = classicPlayTint
            back.imageTintList = classicBackTint
            for (button in listOf(back, btnPlay)) {
                button.setOnTouchListener(null)
                button.animate().cancel()
                button.scaleX = 1f
                button.scaleY = 1f
            }
            syncPlayIcon(animate = false)
        }
        top.removeAllViews()

        val dock = LinearLayout(this).apply {
            layoutParams = LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, dp(52))
            gravity = Gravity.CENTER_VERTICAL
            setPaddingRelative(dp(10), 0, dp(10), 0)
        }
        if (packageManager.hasSystemFeature(android.content.pm.PackageManager.FEATURE_PICTURE_IN_PICTURE)) {
            dock.addView(glassButton(R.drawable.phone_player_glass_pip, getString(R.string.phone_player_menu_pip), size = 50) {
                glassBackdrop.stop()
                pip.enter(null)
            })
        }
        dock.addView(glassButton(R.drawable.phone_player_glass_rotate, getString(R.string.phone_player_menu_rotate), size = 50) {
            toggleRotation()
        })
        if (castSupported) {
            dock.addView(glassButton(R.drawable.phone_player_glass_cast, getString(R.string.phone_player_menu_cast), size = 50) {
                pickCast()
            })
        }
        dock.addView(glassButton(R.drawable.phone_player_glass_settings, getString(R.string.phone_player_glass_settings), size = 50) {
            showGlassSettings()
        })
        dock.addView(glassButton(R.drawable.phone_player_glass_lock, getString(R.string.phone_player_lock_controls), size = 50) {
            setControlsLocked(true)
        })
        top.gravity = Gravity.END or Gravity.CENTER_VERTICAL
        top.addView(glassHost(dock))
        back.background = getDrawable(R.drawable.phone_player_icon_ripple)
        back.setImageResource(R.drawable.phone_player_glass_back)
        styleGlassIcon(back, target = 52, glyph = 22)
        back.layoutParams = LinearLayout.LayoutParams(dp(52), dp(52))
        top.addView(glassHost(back), LinearLayout.LayoutParams(dp(52), dp(52)).apply {
            marginStart = dp(12)
        })

        val previous = transport.findViewById<View>(R.id.btn_previous)
        val next = transport.findViewById<View>(R.id.btn_next)
        previous.visibility = View.GONE
        next.visibility = View.GONE
        val playIndex = transport.indexOfChild(playBox)
        playBox.removeView(btnPlay)
        transport.removeView(playBox)
        btnPlay.background = null
        styleGlassIcon(btnPlay, target = 70, glyph = 36)
        syncPlayIcon(animate = false)
        btnPlay.layoutParams = LinearLayout.LayoutParams(dp(70), dp(70))
        transport.addView(glassHost(btnPlay), playIndex, LinearLayout.LayoutParams(dp(70), dp(70)).apply {
            marginStart = dp(68)
            marginEnd = dp(68)
        })
        val rewind = glassButton(R.drawable.phone_player_glass_rewind_10,
            glassStrings["rewind"] ?: getString(R.string.phone_player_glass_rewind)) { seekBy(-10_000) }
        val forward = glassButton(R.drawable.phone_player_glass_forward_10,
            glassStrings["forward"] ?: getString(R.string.phone_player_glass_forward)) { seekBy(10_000) }
        transport.addView(glassTransportHost(rewind), 0)
        transport.addView(glassTransportHost(forward))

        val header = LinearLayout(this).apply {
            layoutParams = glassRowParams(ViewGroup.LayoutParams.MATCH_PARENT).apply {
                bottomMargin = dp(10)
            }
            gravity = Gravity.BOTTOM
        }
        val titleArea = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
        val glassTitle = glassLabel().apply {
            text = titleText.text
            textSize = 22f
            setTypeface(typeface, android.graphics.Typeface.BOLD)
        }
        titleArea.addView(glassTitle, glassRowParams())
        if (intent.getBooleanExtra(PhonePlayerIntent.EXTRA_GLASS_TITLE_LOGO, false)) {
            val logo = android.widget.ImageView(this).apply {
                visibility = View.GONE
                scaleType = android.widget.ImageView.ScaleType.FIT_START
                contentDescription = titleText.text
            }
            titleArea.addView(logo, 0, LinearLayout.LayoutParams(dp(200), dp(46)))
            val headers = PhonePlayerIntent.headersFromArray(
                intent.getStringArrayExtra(PhonePlayerIntent.EXTRA_GLASS_LOGO_HEADERS),
            )
            logo.loadPlaybackArtwork(intent.getStringExtra("loadingLogo"), headers) {
                logo.visibility = View.VISIBLE
                glassTitle.visibility = View.GONE
            }
        }
        glassEpisode = glassLabel().apply {
            textSize = 14.5f
            typeface = android.graphics.Typeface.DEFAULT
            setTextColor(0xEBFFFFFF.toInt())
            text = glassEpisodeCaption()
            visibility = if (text.isEmpty()) View.GONE else View.VISIBLE
            titleArea.addView(this, glassRowParams().apply { topMargin = dp(4) })
        }
        header.addView(titleArea, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f))
        glassEndsAt = glassLabel().apply {
            textSize = 13.5f
            typeface = android.graphics.Typeface.DEFAULT
            setTextColor(0xD9FFFFFF.toInt())
            visibility = View.GONE
            addOnLayoutChangeListener(glassBottomLayoutListener)
            header.addView(this, glassRowParams().apply { marginStart = dp(12) })
        }
        bar.addView(header, bar.indexOfChild(seek))
        bar.addOnLayoutChangeListener(glassBottomLayoutListener)

        val row = LinearLayout(this).apply {
            layoutParams = glassRowParams(ViewGroup.LayoutParams.MATCH_PARENT)
            gravity = Gravity.CENTER_VERTICAL
            clipChildren = false
        }
        val actions = LinearLayout(this).apply {
            layoutParams = LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, dp(50))
            gravity = Gravity.CENTER_VERTICAL
            setPaddingRelative(dp(10), 0, dp(10), 0)
        }
        glassNext = glassButton(R.drawable.phone_player_glass_next, getString(R.string.phone_player_desc_next)) {
            onNextTapped()
        }
        actions.addView(glassNext)
        updateGlassNext()
        actions.addView(glassButton(R.drawable.phone_player_glass_fit, getString(R.string.phone_player_menu_display)) {
            cycleDisplayMode()
        })
        actions.addView(glassButton(R.drawable.phone_player_glass_cc, getString(R.string.phone_player_menu_subtitles)) {
            showSubtitleMenu()
        })
        actions.addView(glassButton(R.drawable.phone_player_glass_headphones, getString(R.string.phone_player_title_tracks)) {
            showTracksMenu()
        })
        actions.addView(glassButton(R.drawable.phone_player_glass_layers, getString(R.string.phone_player_menu_sources)) {
            showSourceMenu()
        })
        actions.addView(glassButton(R.drawable.phone_player_glass_more, getString(R.string.phone_player_title_more)) {
            showMoreMenu()
        })
        timeRow.removeView(timeText)
        timeRow.visibility = View.GONE
        timeText.layoutParams = LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, dp(50))
        timeText.gravity = Gravity.CENTER
        val timePill = glassHost(timeText).apply { layoutParams.height = dp(50) }
        val scroll = object : android.widget.HorizontalScrollView(this) {
            override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
                val mode = View.MeasureSpec.getMode(widthMeasureSpec)
                if (mode == View.MeasureSpec.UNSPECIFIED) {
                    super.onMeasure(widthMeasureSpec, heightMeasureSpec)
                    return
                }
                val available = View.MeasureSpec.getSize(widthMeasureSpec)
                timePill.measure(
                    View.MeasureSpec.makeMeasureSpec(available, View.MeasureSpec.AT_MOST),
                    heightMeasureSpec,
                )
                val dockWidth = (available - timePill.measuredWidth - dp(12)).coerceAtLeast(0)
                super.onMeasure(
                    View.MeasureSpec.makeMeasureSpec(dockWidth, View.MeasureSpec.AT_MOST),
                    heightMeasureSpec,
                )
            }
        }.apply {
            isHorizontalScrollBarEnabled = false
            clipToPadding = false
            addView(glassHost(actions), FrameLayout.LayoutParams(
                ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT,
            ))
        }
        row.addView(scroll, glassRowParams())
        row.addView(View(this), LinearLayout.LayoutParams(0, 0, 1f))
        row.addView(timePill)
        bar.addView(row, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, dp(50)))
        seek.layoutParams = LinearLayout.LayoutParams(seek.layoutParams as LinearLayout.LayoutParams).apply {
            bottomMargin = dp(12)
        }
        styleGlassDock()
        ViewCompat.setOnApplyWindowInsetsListener(controls) { _, insets ->
            applyGlassInsets(insets)
            insets
        }
        applyGlassInsets(ViewCompat.getRootWindowInsets(controls))
        ViewCompat.requestApplyInsets(controls)
    }

    internal fun applyGlassInsets(windowInsets: WindowInsetsCompat?) {
        if (resources.configuration.orientation != Configuration.ORIENTATION_LANDSCAPE) return
        val systemBars = WindowInsetsCompat.Type.systemBars()
        val mask = if (playerRespectNotch) {
            systemBars or WindowInsetsCompat.Type.displayCutout()
        } else {
            systemBars
        }
        val insets = windowInsets?.getInsets(mask) ?: Insets.NONE
        val side = maxOf(insets.left, insets.right, dp(20))
        glassSideInset = side
        glassBottomInset = insets.bottom + dp(14)
        val top = controls.findViewById<View>(R.id.top_bar)
        val bottom = controls.findViewById<View>(R.id.bottom_bar)
        top.layoutParams = (top.layoutParams as FrameLayout.LayoutParams).apply {
            marginStart = side
            marginEnd = side
            topMargin = insets.top + dp(12)
        }
        bottom.layoutParams = (bottom.layoutParams as FrameLayout.LayoutParams).apply {
            marginStart = side
            marginEnd = side
            bottomMargin = glassBottomInset
        }
        bottom.setPaddingRelative(0, bottom.paddingTop, 0, bottom.paddingBottom)
        placeGlassSegment()
    }

    internal fun showGlassSettings() {
        val actions = listOf<Pair<Int, () -> Unit>>(
            R.string.phone_player_title_speed to { showSpeedMenu() },
            R.string.phone_player_title_quality to { showQualityMenu() },
            R.string.phone_player_menu_display to { showDisplayMenu() },
            R.string.phone_player_menu_decoder to { showDecoderMenu() },
            R.string.phone_player_menu_enhance to { showEnhanceMenu() },
            (if (ambientEnabled || ambientLandscape) R.string.phone_player_menu_ambient_on
                else R.string.phone_player_menu_ambient_off) to { toggleAmbient() },
        ).filter { it.first != 0 }
        PhonePlayerSheet(this)
            .setTitle(getString(R.string.phone_player_glass_settings))
            .setItems(actions.map { getString(it.first) }.toTypedArray()) { dialog, index ->
                dialog.dismiss()
                actions[index].second()
            }
            .setOnDismissListener { bumpControls() }
            .showForPlayer()
    }

    internal fun glassLabel() = TextView(this).apply {
        setTextColor(android.graphics.Color.WHITE)
        maxLines = 1
        ellipsize = android.text.TextUtils.TruncateAt.END
    }

    internal fun glassRowParams(width: Int = ViewGroup.LayoutParams.WRAP_CONTENT) =
        LinearLayout.LayoutParams(width, ViewGroup.LayoutParams.WRAP_CONTENT)

    internal fun glassHost(view: View) = GlassHostLayout(this, view).apply {
        layoutParams = glassRowParams()
        glassHosts.add(this)
    }

    internal fun glassTransportHost(button: android.widget.ImageView): GlassHostLayout {
        val size = dp(60)
        button.layoutParams = LinearLayout.LayoutParams(size, size)
        styleGlassIcon(button, target = 60, glyph = 28)
        return glassHost(button).apply {
            layoutParams = LinearLayout.LayoutParams(size, size)
        }
    }

    internal fun glassButton(icon: Int, label: String, size: Int = 48, action: () -> Unit) =
        android.widget.ImageButton(this).apply {
            layoutParams = LinearLayout.LayoutParams(dp(size), dp(size))
            setImageResource(icon)
            imageTintList = ColorStateList.valueOf(android.graphics.Color.WHITE)
            background = getDrawable(R.drawable.phone_player_icon_ripple)
            styleGlassIcon(this, target = size, glyph = 22)
            contentDescription = label
            setOnClickListener { bumpControls(); action() }
        }

    internal fun styleGlassIcon(button: android.widget.ImageView, target: Int, glyph: Int) {
        val totalPadding = dp(target) - dp(glyph)
        val leading = totalPadding / 2
        val trailing = totalPadding - leading
        button.scaleType = android.widget.ImageView.ScaleType.FIT_CENTER
        button.imageTintList = ColorStateList.valueOf(android.graphics.Color.WHITE)
        button.setPadding(leading, leading, trailing, trailing)
        button.setOnTouchListener { view, event ->
            val scale = when (event.actionMasked) {
                MotionEvent.ACTION_DOWN -> if (view.isEnabled) .93f else 1f
                MotionEvent.ACTION_UP, MotionEvent.ACTION_CANCEL -> 1f
                else -> return@setOnTouchListener false
            }
            view.animate().scaleX(scale).scaleY(scale).setDuration(90L)
                .setInterpolator(glassDecelerate).start()
            false
        }
    }

    internal fun styleGlassDock() {
        val transport = controls.findViewById<LinearLayout>(R.id.transport_row)
        transport.layoutParams = FrameLayout.LayoutParams(
            ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT, Gravity.CENTER,
        )
        timeText.background = null
        timeText.typeface = android.graphics.Typeface.DEFAULT
        timeText.fontFeatureSettings = "tnum"
        timeText.textSize = 14.5f
        timeText.setTextColor(0xF2FFFFFF.toInt())
        timeText.setPadding(dp(20), 0, dp(20), 0)
        seek.setPadding(0, seek.paddingTop, 0, seek.paddingBottom)
        quickActions.visibility = View.GONE
        controls.findViewById<View>(R.id.btn_previous).visibility = View.GONE
        controls.findViewById<View>(R.id.btn_next).visibility = View.GONE
        segmentFill.visibility = View.GONE
        segmentButton.background = GlassPillDrawable()
        glassBackdrop.refresh()
    }

    internal fun glassEpisodeCaption() = withQuality(
        intent.getStringArrayExtra(PhonePlayerIntent.EXTRA_GLASS_EPISODE_LABELS)
            ?.getOrNull(currentIndex)?.takeIf(String::isNotBlank)
            ?: episodeLine,
    )

    /** The size being played right now ("1080p"), when Show quality label is on. */
    internal fun qualityLabel(): String {
        if (!intent.getBooleanExtra(PhonePlayerIntent.EXTRA_SHOW_QUALITY, false)) return ""
        val size = player?.videoSize ?: return ""
        val quality = VideoRung(size.width, size.height, 0).quality
        return if (quality > 0) "${quality}p" else ""
    }

    private fun withQuality(line: String) =
        listOf(if (isMovie) "" else line, qualityLabel()).filter { it.isNotEmpty() }.joinToString(" · ")

    /** Redraws the line under the title. The quality is only known once the video has a size. */
    internal fun refreshEpisodeLine() {
        episodeText.text = withQuality(episodeLine)
        episodeText.visibility = if ((isMovie && episodeText.text.isEmpty()) || isPortraitCard()) View.GONE else View.VISIBLE
        glassEpisode?.apply {
            text = glassEpisodeCaption()
            visibility = if (text.isEmpty()) View.GONE else View.VISIBLE
        }
    }

    internal fun updateGlassMetadata(p: VideoEngine) {
        glassEpisode?.apply {
            text = glassEpisodeCaption()
            visibility = if (text.isEmpty()) View.GONE else View.VISIBLE
        }
        val endsAt = glassEndsAt ?: return
        val rate = p.playbackParameters.speed
        if (p.isCurrentMediaItemLive || p.duration <= 0 || rate <= 0 || isPortraitCard()) {
            endsAt.visibility = View.GONE
        } else {
            endsAt.visibility = View.VISIBLE
            val remaining = ((p.duration - p.currentPosition).coerceAtLeast(0) / rate).toLong()
            val time = java.text.SimpleDateFormat("HH:mm", java.util.Locale.getDefault())
                .format(java.util.Date(System.currentTimeMillis() + remaining))
            endsAt.text = glassStrings["endsAt"]?.replace("%1\$s", time)
                ?: getString(R.string.phone_player_glass_ends_at, time)
        }
    }

    /** Late enrichment from Dart; session-checked in [PhonePlayerBridge]. */
    override fun onMetadataUpdate(description: String?) {
        pendingDesc = description
        applyPendingDesc()
    }

    internal fun applyPendingDesc() {
        val info = watchPanel?.header ?: return
        val desc = watchPanel?.row(currentIndex)?.description?.ifBlank { null } ?: pendingDesc?.trim().orEmpty()
        info.findViewById<TextView>(R.id.watch_description)?.apply {
            visibility = if (desc.isEmpty()) View.GONE else View.VISIBLE
            PhoneWatchMotion.text(this, desc)
        }
        info.findViewById<TextView>(R.id.watch_see_more)?.apply {
            visibility = if (desc.isEmpty()) View.GONE else View.VISIBLE
            text = getString(R.string.phone_player_watch_see_more)
        }
        info.findViewById<View>(R.id.watch_description_card).visibility = if (desc.isEmpty()) View.GONE else View.VISIBLE
        descExpanded = false
    }

    internal fun bindWatchInfo() {
        // Panel content refreshes from player state; this only wires static
        // structure once the stub exists (see updateOrientationLayout).
        refreshWatchInfo()
    }

    internal var ambientHandler: android.os.Handler? = null
    internal var ambientDrawable: android.graphics.drawable.GradientDrawable? = null
    internal var ambientLayer: android.graphics.drawable.LayerDrawable? = null
    internal var ambientInfoDrawable: android.graphics.drawable.GradientDrawable? = null
    internal var landscapeAmbientDrawable: LandscapeAmbientDrawable? = null
    internal var ambientAnimator: android.animation.ValueAnimator? = null
    internal var ambientTopColor = android.graphics.Color.BLACK
    internal var ambientBottomColor = android.graphics.Color.BLACK
    internal var ambientEdgeColors = AmbientEdgeColors()
    internal var ambientTargetEdgeColors = AmbientEdgeColors()
    internal val landscapeAmbientInterpolator = android.view.animation.PathInterpolator(0.4f, 0f, 0.2f, 1f)
    internal var ambientReady = false
    internal var isActivityResumed = false
    internal var inPipMode = false
    internal var forceNextAmbientSample = false
    internal var ambientSampleBitmap: android.graphics.Bitmap? = null
    internal val ambientPixelBuffer = IntArray(LANDSCAPE_SAMPLE_WIDTH * LANDSCAPE_SAMPLE_HEIGHT)
    internal val isLowRamDevice: Boolean by lazy {
        getSystemService(ActivityManager::class.java)?.isLowRamDevice == true
    }

    internal fun isPortraitWatchPage(): Boolean =
        resources.configuration.orientation == Configuration.ORIENTATION_PORTRAIT && watchPage

    internal fun ambientIntervalMs(): Long =
        if (isLandscapeAmbientActive()) landscapeAmbientIntervalMs(isLowRamDevice) else 6_000L

    internal fun triggerAmbientSample(immediate: Boolean = false, delayMs: Long = 0L) {
        if (!shouldRunAmbient()) return
        if (immediate) forceNextAmbientSample = true
        val h = ambientHandler ?: handler.also { ambientHandler = it }
        h.removeCallbacks(ambientRunnable)
        if (delayMs > 0L) {
            h.postDelayed(ambientRunnable, delayMs)
        } else {
            h.post(ambientRunnable)
        }
    }

    internal fun isLandscapeAmbientActive(): Boolean =
        shouldRunLandscapeAmbient(
            ambientEnabled = ambientLandscape,
            isLandscape = resources.configuration.orientation == Configuration.ORIENTATION_LANDSCAPE,
            watchPage = watchPage,
            inPip = isInPictureInPictureMode || inPipMode,
            docked = docked,
            resizeModeFit = playerView.resizeMode == AspectRatioFrameLayout.RESIZE_MODE_FIT,
            resumed = isActivityResumed,
        )

    internal fun shouldRunAmbient(): Boolean =
        uiAlive() && isActivityResumed && !(isInPictureInPictureMode || inPipMode) && !docked &&
            ((isPortraitWatchPage() && ambientEnabled) || isLandscapeAmbientActive())

    internal fun updateAmbientState() {
        if (!::playerView.isInitialized) return
        val root = findViewById<View>(R.id.watch_root) ?: return
        if (isPortraitWatchPage()) {
            val switchedFromLandscape = root.background is LandscapeAmbientDrawable
            playerView.setBackgroundColor(android.graphics.Color.TRANSPARENT)
            playerView.setShutterBackgroundColor(android.graphics.Color.BLACK)
            // Reattach the glow if a previous layout pass flattened it to black;
            // a fresh page starts unfaded. Off (ambientEnabled == false) stays
            // plain black and never (re)starts sampling.
            val ambient = if (ambientEnabled || isLandscapeAmbientActive()) ambientLayer else null
            if (ambient != null) {
                ambientDrawable?.alpha = 255
                ambientInfoDrawable?.alpha = 255
                root.background = ambient
            } else {
                root.setBackgroundColor(android.graphics.Color.BLACK)
                // applyAmbientColors only ever SETS this background from the
                // sampling loop — stopping that loop leaves whatever glow it
                // last painted here, so clear it explicitly.
                watchPanel?.header?.background = null
            }
            if (switchedFromLandscape) stopAmbient()
            if (shouldRunAmbient()) startAmbient() else stopAmbient()
            return
        }

        if (isLandscapeAmbientActive()) {
            val wasLandscape = root.background is LandscapeAmbientDrawable
            val drawable = landscapeAmbientDrawable ?: LandscapeAmbientDrawable().also {
                landscapeAmbientDrawable = it
            }
            if (ambientReady) {
                drawable.setEdgeColors(ambientEdgeColors)
            }
            root.background = drawable
            playerView.setBackgroundColor(android.graphics.Color.TRANSPARENT)
            playerView.setShutterBackgroundColor(android.graphics.Color.TRANSPARENT)
            if (!wasLandscape) {
                stopAmbient()
                forceNextAmbientSample = true
            }
            if (shouldRunAmbient()) startAmbient() else stopAmbient()
        } else {
            root.setBackgroundColor(getColor(R.color.phone_player_background))
            playerView.setBackgroundColor(android.graphics.Color.TRANSPARENT)
            playerView.setShutterBackgroundColor(android.graphics.Color.BLACK)
            stopAmbient()
        }
    }

    internal val ambientRunnable = object : Runnable {
        override fun run() {
            if (!shouldRunAmbient()) return
            val intervalMs = ambientIntervalMs()
            val forced = forceNextAmbientSample
            forceNextAmbientSample = false
            // A paused picture never changes — resampling it only burns
            // battery for identical colors (mpv's sampler does the same).
            if (player?.isPlaying != true && ambientReady && !forced) {
                ambientHandler?.postDelayed(this, intervalMs)
                return
            }
            val view = ambientView()
            val vw = view?.width ?: 0
            val vh = view?.height ?: 0
            if (view != null && vw > 0 && vh > 0) {
                val vs = if (playerView.resizeMode == AspectRatioFrameLayout.RESIZE_MODE_FIT) {
                    player?.videoSize
                } else null
                if (isPortraitWatchPage()) {
                    val frame = runCatching {
                        grabFrame(view, 32, (32 * vh / vw).coerceAtLeast(1), null)
                    }.getOrNull()
                    if (frame != null) {
                        val r = videoSampleRect(frame.width, frame.height, vs?.width ?: 0, vs?.height ?: 0)
                        val cropped = if (r[0] != 0 || r[1] != 0 || r[2] != frame.width || r[3] != frame.height) {
                            runCatching { android.graphics.Bitmap.createBitmap(frame, r[0], r[1], r[2], r[3]) }.getOrNull()
                        } else null
                        val (top, bottom) = ambientGlowColor(cropped ?: frame)
                        cropped?.recycle()
                        frame.recycle()
                        val lum = (((top shr 16) and 0xFF) + ((top shr 8) and 0xFF) + (top and 0xFF) +
                            ((bottom shr 16) and 0xFF) + ((bottom shr 8) and 0xFF) + (bottom and 0xFF)) / 6
                        if (lum >= 28 || !ambientReady) {
                            ambientEdgeColors = AmbientEdgeColors(top, top, top, bottom)
                            ambientTargetEdgeColors = ambientEdgeColors
                            applyAmbientColors(top, bottom)
                        }
                    }
                } else if (isLandscapeAmbientActive()) {
                    val sampleBmp = ambientSampleBitmap?.takeUnless { it.isRecycled }
                        ?: android.graphics.Bitmap.createBitmap(
                            LANDSCAPE_SAMPLE_WIDTH,
                            LANDSCAPE_SAMPLE_HEIGHT,
                            android.graphics.Bitmap.Config.ARGB_8888,
                        ).also { ambientSampleBitmap = it }
                    val grabbed = runCatching { grabFrame(view, sampleBmp.width, sampleBmp.height, sampleBmp) }.getOrNull()
                    if (grabbed != null) {
                        val r = videoSampleRect(grabbed.width, grabbed.height, vs?.width ?: 0, vs?.height ?: 0)
                        val edges = ambientEdgeGlowColor(grabbed, ambientPixelBuffer, r)
                        val lum = ambientEdgeLuminance(edges)
                        if (lum >= 28 || !ambientReady) {
                            val transition = resolveAmbientEdgeTransition(
                                currentTarget = ambientTargetEdgeColors,
                                sampled = edges,
                                ready = ambientReady,
                                forced = forced,
                            )
                            if (transition != null) {
                                applyLandscapeAmbientColors(transition.colors, transition.durationMs)
                            }
                        }
                    }
                }
            }
            ambientHandler?.postDelayed(this, intervalMs)
        }
    }

    /**
     * mpv's two pieces: a radial glow bounded to just the top strip
     * (status bar through the end of the video card), plus a linear
     * wash on the header row below it. The strip is hard-bounded via a
     * LayerDrawable inset over a black base, same as mpv's own Positioned
     * box — nothing paints past it, so a corner like the card's rounded
     * bottom never picks up a residual tint (a GradientDrawable paints its
     * edge color flat everywhere past its radius; unbounded, that leaked
     * into the card's corners and made their curve visible). The hot
     * center sits inside the video card so the brightest ring is hidden
     * behind the opaque video, and the header's starting alpha is
     * computed to exactly continue the radial's tail at the boundary.
     * Colors crossfade over 900ms, same pace as mpv's AnimatedSwitcher.
     */
    internal fun applyAmbientColors(newTop: Int, newBottom: Int) {
        val root = findViewById<View>(R.id.watch_root)
        val card = findViewById<View>(R.id.player_root)
        if (root.height <= 0 || card.height <= 0) return
        val stripHeight = (card.bottom + dp(4)).coerceAtMost(root.height)
        val radius = 1.4f * minOf(root.width, stripHeight).toFloat()
        val centerYPx = card.top + card.height * 0.8f
        val drawable = ambientDrawable ?: android.graphics.drawable.GradientDrawable().also {
            it.gradientType = android.graphics.drawable.GradientDrawable.RADIAL_GRADIENT
            ambientDrawable = it
        }
        val layer = ambientLayer ?: android.graphics.drawable.LayerDrawable(arrayOf(
            android.graphics.drawable.ColorDrawable(android.graphics.Color.BLACK), drawable,
        )).also { ambientLayer = it }
        layer.setLayerInset(1, 0, 0, 0, (root.height - stripHeight).coerceAtLeast(0))
        // updateOrientationLayout may have replaced the background with a
        // flat color; reattach so the glow survives rotation.
        root.background = layer
        // The inset shrinks the radial's own bounds to the strip, so its
        // center fraction has to be measured against stripHeight, not
        // root.height — otherwise it lands in the wrong place.
        drawable.setGradientCenter(0.5f, (centerYPx / stripHeight).coerceIn(0f, 1f))
        drawable.gradientRadius = radius
        // GradientDrawable interpolates linearly from the center color to
        // the edge color over [0, radius] — same math here, so this is
        // exactly what the radial itself renders at the boundary, not a
        // guess.
        val edgeFraction = ((stripHeight - centerYPx).coerceAtLeast(0f) / radius).coerceIn(0f, 1f)
        val headerStartAlpha = (166 + (64 - 166) * edgeFraction + 0.5f).toInt().coerceIn(0, 255)
        val info = ambientInfoDrawable ?: android.graphics.drawable.GradientDrawable(
            android.graphics.drawable.GradientDrawable.Orientation.TOP_BOTTOM,
            intArrayOf(0, 0, 0),
        ).also { ambientInfoDrawable = it }
        watchPanel?.header?.background = info
        val fromTop = ambientTopColor
        val fromBottom = ambientBottomColor
        val evaluator = android.animation.ArgbEvaluator()
        ambientAnimator?.cancel()
        ambientAnimator = android.animation.ValueAnimator.ofFloat(0f, 1f).apply {
            duration = 900L
            addUpdateListener { anim ->
                val f = anim.animatedValue as Float
                val t = evaluator.evaluate(f, fromTop, newTop) as Int
                val b = evaluator.evaluate(f, fromBottom, newBottom) as Int
                drawable.setColors(intArrayOf(withAlpha(b, 166), withAlpha(t, 64)))
                info.setColors(intArrayOf(
                    withAlpha(b, headerStartAlpha),
                    withAlpha(b, headerStartAlpha / 2),
                    withAlpha(b, 0),
                ))
                // Track what's actually on screen, not the target — a tick
                // landing mid-crossfade must resume from here, not snap.
                ambientTopColor = t
                ambientBottomColor = b
            }
            start()
        }
        ambientReady = true
    }

    /** Fades the glow out over the same 180dp of scroll mpv's watch page
     * uses, so it reads as a smooth dissolve into the list instead of an
     * episode row abruptly scrolling over a still-fully-lit background. */
    internal fun installAmbientScrollFade(rv: androidx.recyclerview.widget.RecyclerView) {
        val fadeDistance = dp(180)
        rv.addOnScrollListener(object : androidx.recyclerview.widget.RecyclerView.OnScrollListener() {
            override fun onScrolled(recyclerView: androidx.recyclerview.widget.RecyclerView, dx: Int, dy: Int) {
                val offset = recyclerView.computeVerticalScrollOffset()
                val fraction = (1f - offset.toFloat() / fadeDistance).coerceIn(0f, 1f)
                ambientDrawable?.alpha = (fraction * 255).toInt()
                ambientInfoDrawable?.alpha = (fraction * 255).toInt()
            }
        })
    }

    internal fun applyLandscapeAmbientColors(
        newColors: AmbientEdgeColors,
        durationMs: Long = LANDSCAPE_AMBIENT_FADE_MS,
    ) {
        if (!isLandscapeAmbientActive()) return
        val root = findViewById<View>(R.id.watch_root) ?: return
        if (root.width <= 0 || root.height <= 0) return
        val drawable = landscapeAmbientDrawable ?: LandscapeAmbientDrawable().also {
            landscapeAmbientDrawable = it
        }
        root.background = drawable
        ambientTargetEdgeColors = newColors
        val from = ambientEdgeColors
        val evaluator = android.animation.ArgbEvaluator()
        ambientAnimator?.cancel()
        ambientAnimator = android.animation.ValueAnimator.ofFloat(0f, 1f).apply {
            duration = durationMs
            interpolator = landscapeAmbientInterpolator
            addUpdateListener { anim ->
                val f = anim.animatedValue as Float
                val interpolated = AmbientEdgeColors(
                    left = evaluator.evaluate(f, from.left, newColors.left) as Int,
                    right = evaluator.evaluate(f, from.right, newColors.right) as Int,
                    top = evaluator.evaluate(f, from.top, newColors.top) as Int,
                    bottom = evaluator.evaluate(f, from.bottom, newColors.bottom) as Int,
                    leftTop = evaluator.evaluate(f, from.leftTop, newColors.leftTop) as Int,
                    leftBottom = evaluator.evaluate(f, from.leftBottom, newColors.leftBottom) as Int,
                    rightTop = evaluator.evaluate(f, from.rightTop, newColors.rightTop) as Int,
                    rightBottom = evaluator.evaluate(f, from.rightBottom, newColors.rightBottom) as Int,
                )
                drawable.setEdgeColors(interpolated)
                ambientEdgeColors = interpolated
                ambientTopColor = interpolated.top
                ambientBottomColor = interpolated.bottom
            }
            start()
        }
        ambientReady = true
    }

    internal fun startAmbient() {
        if (ambientHandler != null || !shouldRunAmbient()) return
        ambientHandler = handler
        handler.post(ambientRunnable)
    }

    internal fun stopAmbient() {
        ambientHandler?.removeCallbacks(ambientRunnable)
        ambientHandler = null
        ambientAnimator?.cancel()
        ambientAnimator = null
    }

    /** Below the app's card there was nothing yet: the page comes up instead of popping in. */
    private fun riseUnderCard(page: View) {
        val handoff = cardHandoff() ?: return
        if (handoff["still"] == true || !rotationMotionEnabled()) return
        page.alpha = 0f
        page.translationY = 28 * resources.displayMetrics.density
        // The first frames of the player are slow; starting after them shows all of it.
        page.animate().alpha(1f).translationY(0f).setStartDelay(130).setDuration(280)
            .setInterpolator(android.view.animation.DecelerateInterpolator(1.6f)).withLayer().start()
    }

    internal fun ensureWatchInfo(): ViewGroup? {
        watchInfo?.let { return it }
        val stub = findViewById<ViewStub>(R.id.watch_info_stub) ?: return null
        val inflated = stub.inflate() as? androidx.recyclerview.widget.RecyclerView ?: return null
        watchInfo = inflated
        if (!everPlayed) riseUnderCard(inflated)
        installAmbientScrollFade(inflated)
        val panel = PhoneWatchPage(inflated, PhonePlayerBridge.watchDataFor(sessionId), episodeLabels,
            intent.getIntExtra(PhonePlayerIntent.EXTRA_ACCENT, getColor(R.color.phone_player_accent)),
            { fullscreenIcon(it)?.constantState?.newDrawable(resources)?.mutate() }) { index ->
                bumpControls()
                if (index != currentIndex) loadEpisode(index)
            }
        watchPanel = panel
        panel.onEpisodeMenu = { showWatchEpisodeMenu(it) }
        panel.onEpisodeDownload = { showWatchDownload(it) }
        val header = panel.header
        header.findViewById<View>(R.id.watch_action_server)?.setOnClickListener {
            bumpControls(); showSourceMenu()
        }
        header.findViewById<View>(R.id.watch_action_audio)?.setOnClickListener {
            bumpControls(); showTracksMenu()
        }
        header.findViewById<View>(R.id.watch_action_subtitles)?.setOnClickListener {
            bumpControls(); showTracksMenu()
        }
        header.findViewById<View>(R.id.watch_action_more)?.setOnClickListener {
            bumpControls(); showMoreMenu()
        }
        header.findViewById<View>(R.id.watch_comments)?.setOnClickListener {
            showComingSoon()
        }
        val desc = header.findViewById<TextView>(R.id.watch_description)
        val seeMore = header.findViewById<TextView>(R.id.watch_see_more)
        val toggle: () -> Unit = {
            PhoneWatchMotion.resize(header.findViewById<ViewGroup>(R.id.watch_description_card)) {
            descExpanded = !descExpanded
            desc?.maxLines = if (descExpanded) Int.MAX_VALUE else 3
            seeMore?.text = getString(
                if (descExpanded) R.string.phone_player_watch_see_less
                else R.string.phone_player_watch_see_more,
            )
            }
        }
        desc?.setOnClickListener { toggle() }
        seeMore?.setOnClickListener { toggle() }
        header.findViewById<CheckBox>(R.id.watch_autoplay)?.apply {
            isChecked = autoplayNext
            setOnCheckedChangeListener { _, checked ->
                autoplayNext = checked
                PhonePlayerBridge.channel?.invokeMethod(
                    "setAutoplayNext",
                    mapOf("value" to checked),
                )
                bumpControls()
            }
        }
        applyPendingDesc()
        refreshWatchInfo()
        return inflated
    }

    internal fun refreshWatchInfo() {
        val panel = watchPanel ?: return
        val row = panel.row(currentIndex)
        PhoneWatchMotion.text(panel.header.findViewById(R.id.watch_title), row?.title?.ifBlank { null } ?: titleText.text)
        PhoneWatchMotion.text(panel.header.findViewById(R.id.watch_episode_label), row?.subtitle?.ifBlank { null } ?: episodeLine)
        val description = row?.description?.ifBlank { null } ?: pendingDesc.orEmpty()
        panel.header.findViewById<View>(R.id.watch_description_card).visibility = if (description.isEmpty()) View.GONE else View.VISIBLE
        PhoneWatchMotion.text(panel.header.findViewById(R.id.watch_description), description)
        panel.update(currentIndex)
        refreshCommentPreview()
    }

    private var commentPreviewFor = -1
    private var commentPreviewBox: View? = null
    private var commentPreviewAsk = 0

    /** Fills the Comments card with the top comment of this episode; stays hidden if there is none or the user is signed out. */
    internal fun refreshCommentPreview(force: Boolean = false) {
        val box = watchPanel?.header?.findViewById<View>(R.id.watch_comments_preview) ?: return
        val channel = PhonePlayerBridge.channel ?: return
        val idx = currentIndex
        // A rotated page inflates a fresh header, so the same episode still needs filling in.
        if (!force && idx == commentPreviewFor && box === commentPreviewBox) return
        commentPreviewFor = idx
        commentPreviewBox = box
        val ask = ++commentPreviewAsk
        val countView = watchPanel?.header?.findViewById<TextView>(R.id.watch_comments_count)
        // A new episode starts clean; a refresh after the sheet closes keeps what is shown, so the card never collapses and re-expands.
        if (!force) {
            box.visibility = View.GONE
            countView?.visibility = View.GONE
        }
        channel.invokeMethod("commentsCall", mapOf("sessionId" to sessionId, "index" to idx, "op" to "count"),
            object : io.flutter.plugin.common.MethodChannel.Result {
                override fun success(result: Any?) {
                    if (ask != commentPreviewAsk || isDestroyed) return
                    val n = ((result as? Map<*, *>)?.get("count") as? Number)?.toInt() ?: return
                    countView?.apply { if (n > 0) { text = n.toString(); visibility = View.VISIBLE } else visibility = View.GONE }
                }
                override fun error(code: String, message: String?, details: Any?) {}
                override fun notImplemented() {}
            })
        val args = mapOf("sessionId" to sessionId, "index" to idx, "op" to "list", "sort" to "top")
        channel.invokeMethod("commentsCall", args, object : io.flutter.plugin.common.MethodChannel.Result {
            override fun success(result: Any?) {
                if (ask != commentPreviewAsk || isDestroyed) return
                val m = result as? Map<*, *>
                if (m == null || m["ok"] != true) { commentPreviewFor = -1; return }
                val first = ((m["pinned"] as? List<*>)?.firstOrNull() ?: (m["items"] as? List<*>)?.firstOrNull()) as? Map<*, *>
                val avatar = box.findViewById<TextView>(R.id.watch_comments_avatar)
                val avatarBox = box.findViewById<View>(R.id.watch_comments_avatar_box)
                val photo = box.findViewById<android.widget.ImageView>(R.id.watch_comments_photo)
                val label = box.findViewById<TextView>(R.id.watch_comments_text)
                if (first == null) {
                    avatarBox.visibility = View.GONE
                    label.layoutParams = (label.layoutParams as LinearLayout.LayoutParams).apply { marginStart = 0 }
                    label.text = getString(R.string.phone_player_comment_preview_empty)
                    box.visibility = View.VISIBLE
                    return
                }
                avatarBox.visibility = View.VISIBLE
                label.layoutParams = (label.layoutParams as LinearLayout.LayoutParams).apply { marginStart = (10 * resources.displayMetrics.density).toInt() }
                val name = (first["name"] as? String).orEmpty().trim()
                val body = (first["body"] as? String).orEmpty().replace(Regex("\\s+"), " ").trim()
                val line = when {
                    first["spoiler"] == true -> getString(R.string.phone_player_comment_preview_spoiler)
                    body.isEmpty() && first["gif"] != null -> "GIF"
                    else -> body
                }
                if (line.isEmpty()) return
                val hue = ((name.hashCode() and 0x7fffffff) % 360).toFloat()
                avatar.text = name.firstOrNull()?.uppercaseChar()?.toString() ?: "?"
                avatar.background = android.graphics.drawable.GradientDrawable().apply {
                    shape = android.graphics.drawable.GradientDrawable.OVAL
                    setColor(android.graphics.Color.HSVToColor(floatArrayOf(hue, 0.55f, 0.55f)))
                }
                label.text = line
                avatarBox.clipToOutline = true
                avatarBox.outlineProvider = object : android.view.ViewOutlineProvider() {
                    override fun getOutline(v: View, o: android.graphics.Outline) { o.setOval(0, 0, v.width, v.height) }
                }
                val photoUrl = (first["photo"] as? String)?.takeIf { it.startsWith("https://") }
                if (photo.tag != photoUrl) {
                    photo.setImageDrawable(null)
                    photo.tag = null
                    photoUrl?.let { loadCommentPhoto(it, photo) }
                }
                box.visibility = View.VISIBLE
            }
            override fun error(code: String, message: String?, details: Any?) { commentPreviewFor = -1 }
            override fun notImplemented() { commentPreviewFor = -1 }
        })
    }

    /** Same disk cache as the comments sheet, so a photo seen there shows here at once. Until it loads (or if it fails) the letter stays. */
    private fun loadCommentPhoto(url: String, view: android.widget.ImageView) {
        view.tag = url
        Thread {
            val bmp = runCatching {
                val dir = java.io.File(cacheDir, "comment_images").apply { mkdirs() }
                val file = java.io.File(dir, java.security.MessageDigest.getInstance("SHA-1")
                    .digest(url.toByteArray()).joinToString("") { "%02x".format(it) })
                val bytes = if (file.isFile && file.length() in 1..2_000_000L) file.readBytes() else {
                    val c = java.net.URL(url).openConnection() as java.net.HttpURLConnection
                    c.connectTimeout = 8000; c.readTimeout = 8000
                    val got = c.inputStream.use { it.readBytes() }.takeIf { it.size <= 2_000_000 } ?: return@runCatching null
                    file.writeBytes(got); got
                }
                val o = android.graphics.BitmapFactory.Options().apply { inJustDecodeBounds = true }
                android.graphics.BitmapFactory.decodeByteArray(bytes, 0, bytes.size, o)
                var sample = 1
                while (o.outWidth / sample > 192) sample *= 2
                android.graphics.BitmapFactory.decodeByteArray(bytes, 0, bytes.size,
                    android.graphics.BitmapFactory.Options().apply { inSampleSize = sample })
            }.getOrNull()
            runOnUiThread { if (bmp != null && !isDestroyed && view.tag == url) view.setImageBitmap(bmp) }
        }.start()
    }

    internal var watchDownloadSheet: PhoneWatchDownloadSheet? = null

    internal fun showWatchDownload(index: Int) {
        if (!isPortraitCard() || index !in episodeLabels.indices) return
        val channel = PhonePlayerBridge.channel ?: return
        watchDownloadSheet?.dismiss()
        watchDownloadSheet = PhoneWatchDownloadSheet(this, channel, sessionId, index,
            watchPanel?.row(index)?.heading ?: episodeLabels[index],
            intent.getIntExtra(PhonePlayerIntent.EXTRA_ACCENT, getColor(R.color.phone_player_accent)),
            PhonePlayerBridge.watchDataFor(sessionId), fullscreenIcon("download")).also { it.show() }
    }

    internal fun showWatchEpisodeMenu(index: Int) {
        if (!isPortraitCard() || index !in episodeLabels.indices) return
        val channel = PhonePlayerBridge.channel ?: return
        val session = sessionId
        channel.invokeMethod("watchEpisodeState", mapOf("sessionId" to session, "index" to index), object : io.flutter.plugin.common.MethodChannel.Result {
            override fun success(result: Any?) {
                if (!uiAlive() || session != sessionId || !isPortraitCard()) return
                val state = result as? Map<*, *> ?: return
                val watched = state["watched"] == true
                watchPanel?.setWatched(index, watched)
                val canPlay = watchPanel?.row(index)?.unavailable.isNullOrEmpty()
                val labels = mutableListOf(getString(if (watched) R.string.phone_player_watch_mark_unwatched else R.string.phone_player_watch_mark_watched))
                if (canPlay) labels.add(getString(R.string.phone_player_watch_play_mirror))
                PhonePlayerSheet(this@PhonePlayerActivity)
                    .setTitle(watchPanel?.row(index)?.heading ?: episodeLabels[index])
                    .setItems(labels.toTypedArray()) { _, action ->
                        if (action == 0) setWatchEpisodeWatched(index, !watched) else chooseWatchEpisodeMirror(index)
                    }.showForPlayer()
            }
            override fun error(code: String, message: String?, details: Any?) { if (uiAlive()) toast(getString(R.string.phone_player_watch_update_failed)) }
            override fun notImplemented() {}
        })
    }

    internal fun setWatchEpisodeWatched(index: Int, watched: Boolean) {
        PhonePlayerBridge.channel?.invokeMethod("setWatchEpisodeWatched", mapOf("sessionId" to sessionId, "index" to index, "watched" to watched), object : io.flutter.plugin.common.MethodChannel.Result {
            override fun success(result: Any?) {
                if (!uiAlive()) return
                if (result == true) watchPanel?.setWatched(index, watched)
                else toast(getString(R.string.phone_player_watch_update_failed))
            }
            override fun error(code: String, message: String?, details: Any?) { if (uiAlive()) toast(getString(R.string.phone_player_watch_update_failed)) }
            override fun notImplemented() {}
        })
    }

    internal fun chooseWatchEpisodeMirror(index: Int) {
        val channel = PhonePlayerBridge.channel ?: return
        val generation = mediaGeneration
        val waiting = android.app.AlertDialog.Builder(this, R.style.PhonePlayerDialog)
            .setMessage(R.string.phone_player_watch_loading_mirrors).create()
        var canceled = false
        waiting.setOnCancelListener { canceled = true }
        waiting.show()
        PhoneWatchMotion.enter(waiting)
        channel.invokeMethod("watchEpisodeMirrors", mapOf("sessionId" to sessionId, "index" to index), object : io.flutter.plugin.common.MethodChannel.Result {
            override fun success(result: Any?) {
                waiting.dismiss()
                if (canceled || !uiAlive() || generation != mediaGeneration || !isPortraitCard()) return
                val choices = mapList(result)
                if (choices.isEmpty()) { toast(getString(R.string.phone_player_error_load)); return }
                val labels = choices.mapIndexed { i, source -> (source["label"] as? String).orEmpty().ifBlank { getString(R.string.phone_player_server_n, i + 1) } }
                PhonePlayerSheet(this@PhonePlayerActivity)
                    .setTitle(R.string.phone_player_watch_play_mirror)
                    .setItems(labels.toTypedArray()) { _, which ->
                        if (!uiAlive() || generation != mediaGeneration) return@setItems
                        val selected = choices[which].toMutableMap()
                        if (index == loadedEpisodeIndex && playbackStarted) selected["positionMs"] = player?.currentPosition ?: 0L
                        sendProgress()
                        player?.pause()
                        if (index != loadedEpisodeIndex) resetZoom()
                        mirrors = choices
                        val nextGeneration = ++mediaGeneration
                        handler.removeCallbacks(resolveTimeout)
                        attemptedUrls.clear()
                        switching = true
                        applyResolved(index, selected, nextGeneration)
                        refreshWatchInfo()
                    }.showForPlayer()
            }
            override fun error(code: String, message: String?, details: Any?) { waiting.dismiss(); if (!canceled && uiAlive()) toast(getString(R.string.phone_player_error_load)) }
            override fun notImplemented() { waiting.dismiss() }
        })
    }

    internal fun android.app.AlertDialog.Builder.showForPlayer(): android.app.AlertDialog =
        show().also { if (isPortraitCard()) PhoneWatchMotion.enter(it) }

    internal fun showComingSoon() {
        handler.removeCallbacks(hideRunnable)
        PhoneCommentsSheet(this, currentIndex).show()
    }

    /** Hands the stream to the engine. ExoPlayer builds its media source here; mpv just opens the URL. */
    protected open fun startPlayback(
        engine: VideoEngine,
        url: String,
        headers: Map<String, String>,
        subs: List<MediaItem.SubtitleConfiguration>,
        mime: String?,
        positionMs: Long,
        drmKid: String?,
        drmKey: String?,
    ) {
        val p = (engine as ExoEngine).exo
        val httpFactory = DefaultHttpDataSource.Factory()
            .setAllowCrossProtocolRedirects(true)
        if (headers.isNotEmpty()) httpFactory.setDefaultRequestProperties(headers)
        val builder = MediaItem.Builder().setUri(url)
        if (!mime.isNullOrEmpty()) builder.setMimeType(mime)
        if (subs.isNotEmpty()) builder.setSubtitleConfigurations(subs)
        // DefaultDataSource picks the reader off the scheme, so a downloaded
        // file:// or content:// plays through the local readers while streams
        // keep the headers and redirect handling above.
        val upstream = DefaultDataSource.Factory(this, httpFactory)
        var dataSource: androidx.media3.datasource.DataSource.Factory = upstream
        if (PhonePlaybackCache.supports(url, mime)) {
            if (playbackDiskCache == null && intent.getBooleanExtra(PhonePlayerIntent.EXTRA_DISK_CACHE, false)) {
                playbackDiskCache = try {
                    val bytes = intent.getIntExtra(PhonePlayerIntent.EXTRA_DISK_CACHE_GB, 2)
                        .coerceIn(1, 20) * 1024L * 1024 * 1024
                    PhonePlaybackCache.acquire(this, bytes)
                } catch (_: Exception) { null }
            }
            val nativeMb = if (intent.getBooleanExtra(PhonePlayerIntent.EXTRA_NATIVE_CACHE, false)) {
                // 0 means automatic: half of the safe limit. Custom buffer sends
                // its own target, which still never goes past that limit.
                val limit = PhonePlaybackCache.nativeLimitMb(this)
                val asked = intent.getIntExtra(PhonePlayerIntent.EXTRA_NATIVE_CACHE_MB, 0)
                if (asked > 0) minOf(asked.coerceIn(32, 2000), limit) else limit / 2
            } else 0
            dataSource = PhonePlaybackCache.factory(upstream, url, headers, playbackDiskCache, nativeMb * 1024 * 1024)
        }
        dataSource = NextEpisodePrecache.wrap(this, url, dataSource)
        val sourceFactory = DefaultMediaSourceFactory(dataSource)
        // ClearKey DRM (CENC/DASH live channels). Same setup the TV player uses;
        // streams without keys skip this and play exactly as before.
        if (!drmKid.isNullOrEmpty() && !drmKey.isNullOrEmpty()) {
            val json = "{\"keys\":[{\"kty\":\"oct\",\"k\":\"$drmKey\",\"kid\":\"$drmKid\"}]," +
                "\"type\":\"temporary\"}"
            val drmManager = androidx.media3.exoplayer.drm.DefaultDrmSessionManager.Builder()
                .setUuidAndExoMediaDrmProvider(C.CLEARKEY_UUID, androidx.media3.exoplayer.drm.FrameworkMediaDrm.DEFAULT_PROVIDER)
                .setMultiSession(false)
                .build(androidx.media3.exoplayer.drm.LocalMediaDrmCallback(json.toByteArray(Charsets.UTF_8)))
            sourceFactory.setDrmSessionManagerProvider { drmManager }
        }
        currentSourceFactory = sourceFactory
        p.setMediaSource(sourceFactory.createMediaSource(builder.build()))
        if (positionMs > 0) p.seekTo(positionMs)
        p.prepare()
        p.playWhenReady = true
    }

    internal fun loadStream(
        url: String,
        headers: Map<String, String>,
        subs: List<MediaItem.SubtitleConfiguration>,
        mime: String?,
        positionMs: Long,
        drmKid: String? = null,
        drmKey: String? = null,
    ) {
        if (glassStyle) {
            glassDrmSource = !drmKid.isNullOrBlank() || !drmKey.isNullOrBlank()
            glassProtection = null
            glassBackdrop.stop()
        }
        if (loadedEpisodeIndex != currentIndex) {
            autoSkipped.clear()
            nextUpDismissedForEpisode = false
            if (decoderOverride != null) {
                if (decoderOverride != defaultDecoderMode) replaceDecoderPlayer(defaultDecoderMode)
                decoderOverride = null
            }
        }
        val p = player ?: return
        p.pause()
        skipsRequested = false
        parentalGuide.hideNow()
        resetSubtitleDelay()
        skipSegments = emptyList()
        updateSegmentButton(null)
        playbackStarted = false
        subtitlePreferenceApplied = false
        autoTranslateTried = false
        qualityPreferenceApplied = false
        audioTried = null
        pendingAddonSubtitleId = null
        currentUrl = url
        seekPreview.setSource(url, headers)
        attemptedUrls.add(url)
        loadedEpisodeIndex = currentIndex
        startPlayback(p, url, headers, subs, mime, positionMs, drmKid, drmKey)
        handler.removeCallbacks(startTimeout)
        handler.postDelayed(startTimeout, startTimeoutMs(url))
        if (intent.getBooleanExtra(PhonePlayerIntent.EXTRA_STREMIO_SUBTITLES, false)) {
            PhonePlayerBridge.channel?.invokeMethod("rememberStremioLink", mapOf(
                "sessionId" to sessionId, "index" to currentIndex, "url" to url,
            ))
        }
    }

    internal fun showEpisodeMenu() {
        if (isMovie || episodeLabels.isEmpty() || episodePanel?.isShowing == true) return
        handler.removeCallbacks(hideRunnable)
        val episodes = watchPanel?.episodes
            ?: PhoneWatchEpisode.from(PhonePlayerBridge.watchDataFor(sessionId), episodeLabels)
        episodePanel = PhoneEpisodePanel(
            this, episodes, currentIndex,
            intent.getStringExtra(PhonePlayerIntent.EXTRA_COVER).orEmpty(),
            PhonePlayerIntent.headersFromArray(intent.getStringArrayExtra(PhonePlayerIntent.EXTRA_COVER_HEADERS)),
            intent.getIntExtra(PhonePlayerIntent.EXTRA_ACCENT, getColor(R.color.phone_player_accent)),
            ::loadEpisode,
        ).apply {
            setOnDismissListener {
                episodePanel = null
                bumpControls()
            }
            show()
            if (!isPortraitCard()) {
                window?.decorView?.systemUiVisibility =
                    this@PhonePlayerActivity.window.decorView.systemUiVisibility
            }
        }
    }

    /** Ask Dart for [index]'s stream, then play it. */
    internal fun loadEpisode(index: Int) {
        if (index < 0 || index >= episodeCount || switching) return
        hideNextUpCard()
        resetZoom()
        val generation = ++mediaGeneration
        if (glassStyle) {
            glassProtection = null
            glassBackdrop.stop()
        }
        attemptedUrls.clear()
        refreshedForbiddenLinks = false
        val ch = PhonePlayerBridge.channel ?: return
        val p = player
        sendProgress()
        p?.pause() // don't leave the old episode running under the spinner
        playbackStarted = false
        updateSegmentButton(null)
        handler.removeCallbacks(startTimeout)
        switching = true
        if (!everPlayed) {
            showLoading(index)
        } else {
            // Miniplayer-contained switch (MPV watch-page parity): the page and
            // chrome stay up with the new episode's header while the source
            // resolves — no fullscreen backdrop. The index moves first so a
            // retry/failover during the switch targets the new episode
            // (progress for the old one was already saved above).
            val previous = cardInfo(currentIndex).number
            currentIndex = index
            episodeLine = episodeLabels.getOrNull(index) ?: ""
            loadingEpisode.text = episodeLine
            // Retrying after a failed switch: its message and buttons go away.
            loadingOverlay.visibility = View.GONE
            loadingActions.visibility = View.GONE
            if (!docked && !isInPictureInPictureMode) {
                setLoadingStatus(getString(R.string.phone_player_status_finding))
                episodeCard.progress = 0f
                episodeCard.start(cardInfo(index), from = previous, solid = false)
            }
            updateEpisodeNavigation()
            refreshWatchInfo()
            bumpControls()
            setBuffering(true)
        }
        // Just past Dart's 60s wait for a source the viewer picked (a slow one like
        // XD Movies needs ~30s); Dart answers sooner for everything else.
        handler.postDelayed(resolveTimeout, 65_000L)
        ch.invokeMethod(
            "resolveEpisode",
            mapOf("index" to index),
            object : io.flutter.plugin.common.MethodChannel.Result {
                override fun success(result: Any?) {
                    @Suppress("UNCHECKED_CAST")
                    val m = result as? Map<String, Any?>
                    if (generation != mediaGeneration) return
                    if (m == null) failSwitch() else applyResolved(index, m, generation)
                }
                override fun error(code: String, msg: String?, details: Any?) {
                    if (generation == mediaGeneration) failSwitch()
                }
                override fun notImplemented() {
                    if (generation == mediaGeneration) failSwitch()
                }
            },
        )
    }

    internal fun failSwitch(message: String? = null) {
        switching = false
        handler.removeCallbacks(resolveTimeout)
        showLoadError(message ?: getString(R.string.phone_player_error_load))
    }

    internal fun headersFrom(raw: Any?): Map<String, String> {
        val map = raw as? Map<*, *> ?: return emptyMap()
        val out = LinkedHashMap<String, String>()
        for ((key, value) in map) {
            if (key is String && value is String) out[key] = value
        }
        return out
    }

    @Suppress("UNCHECKED_CAST")
    internal fun applyResolved(index: Int, m: Map<String, Any?>, generation: Int) {
        if (generation != mediaGeneration) return
        val url = m["url"] as? String
        if (url.isNullOrEmpty()) { failSwitch(); return }
        handler.removeCallbacks(resolveTimeout)
        currentIndex = index
        episodeLine = m["episodeLabel"] as? String ?: episodeLabels.getOrNull(index) ?: ""
        loadingEpisode.text = episodeLine
        setLoadingStatus(startingStatus((m["positionMs"] as? Number)?.toLong() ?: 0L))
        updateEpisodeNavigation()
        loadStream(
            url = url,
            headers = headersFrom(m["headers"]),
            subs = subtitlesFrom(
                (m["subUrls"] as? List<String>) ?: emptyList(),
                (m["subLangs"] as? List<String>) ?: emptyList(),
                (m["subLabels"] as? List<String>) ?: emptyList(),
                (m["subFormats"] as? List<String>) ?: emptyList(),
                (m["subDefaults"] as? List<Boolean>) ?: emptyList(),
            ),
            mime = m["mimeType"] as? String,
            positionMs = (m["positionMs"] as? Number)?.toLong() ?: 0L,
            drmKid = m["drmKid"] as? String,
            drmKey = m["drmKey"] as? String,
        )
        switching = false // the new media's buffering drives the spinner now
        bumpControls()
    }

    internal fun showSourceMenu() {
        val ch = PhonePlayerBridge.channel ?: return
        handler.removeCallbacks(hideRunnable)
        // The list can take a while (the request queues behind a stream that is still
        // resolving), so the sheet opens at once with a loading line and fills in when it arrives.
        val index = currentIndex
        val generation = mediaGeneration
        var canceled = false
        val sheet = PhonePlayerSheet(this)
            .setTitle(getString(R.string.phone_player_title_sources))
            .setLoadingRows()
            .setOnDismissListener { canceled = true; bumpControls() }
        val dialog = sheet.showForPlayer()
        fun fail() {
            dialog.dismiss()
            if (uiAlive()) { toast(getString(R.string.phone_player_sources_failed)); bumpControls() }
        }
        ch.invokeMethod(
            "sourcesFor",
            mapOf("index" to index, "sessionId" to sessionId),
            object : io.flutter.plugin.common.MethodChannel.Result {
                override fun success(result: Any?) {
                    if (canceled) return
                    if (!uiAlive() || currentIndex != index || mediaGeneration != generation) { dialog.dismiss(); return }
                    val choices = mapList(result)
                    if (choices.isEmpty()) { fail(); return }
                    val selected = choices.indexOfFirst { it["url"] == currentUrl }
                    sheet.fillRows(choices.mapIndexed { i, source ->
                        val label = (source["label"] as? String).orEmpty().ifBlank { getString(R.string.phone_player_server_n, i + 1) }
                        val quality = (source["quality"] as? String).orEmpty()
                        PhonePlayerSheet.SheetRow(
                            if (quality.isEmpty() || label.contains(quality)) label else "$label · $quality",
                            selected = i == selected,
                            onLongClick = {
                                val url = source["url"] as? String
                                if (!url.isNullOrEmpty()) {
                                    val clipboard = getSystemService(CLIPBOARD_SERVICE) as android.content.ClipboardManager
                                    clipboard.setPrimaryClip(android.content.ClipData.newPlainText("Video link", url))
                                    toast(getString(R.string.phone_player_link_copied))
                                }
                            },
                        ) {
                            if (i != selected && currentIndex == index && mediaGeneration == generation) {
                                playMirror(choices[i])
                            }
                        }
                    })
                }

                override fun error(code: String, msg: String?, details: Any?) {
                    if (!canceled) fail()
                }

                override fun notImplemented() {
                    if (!canceled) fail()
                }
            },
        )
    }

    /** True on the mpv screen: it streams torrents, so they never need a player switch. */
    protected open val handlesTorrents: Boolean get() = false

    internal fun failover(forbidden: Boolean = false) {
        if (failoverInFlight || engineFallbackRequested) return
        val channel = PhonePlayerBridge.channel
        // A torrent can never play in ExoPlayer — yield to mpv even when the
        // auto-switch toggle is off. Mirrors Dart isTorrentUrl (magnet: / .torrent).
        val u = currentUrl.trim().lowercase()
        val isTorrent = u.startsWith("magnet:") || u.endsWith(".torrent")
        // The mpv screen plays torrents itself, so a failed one tries the next link, not ExoPlayer.
        if (handlesTorrents && isTorrent) {
            failoverMirrors(forbidden)
            return
        }
        val unplayableTorrent = isTorrent
        if ((!intent.getBooleanExtra(PhonePlayerIntent.EXTRA_AUTO_ENGINE_FALLBACK, false) && !unplayableTorrent) || channel == null) {
            failoverMirrors(forbidden)
            return
        }
        failoverInFlight = true
        val generation = mediaGeneration
        val index = currentIndex
        val url = currentUrl
        fun complete(switchEngine: Boolean) {
            if (!uiAlive()) return
            failoverInFlight = false
            if (generation != mediaGeneration || index != currentIndex || url != currentUrl) return
            if (switchEngine) {
                engineFallbackRequested = true
                finish()
            } else {
                failoverMirrors(forbidden)
            }
        }
        channel.invokeMethod("tryOtherPlayer", mapOf(
            "sessionId" to sessionId, "index" to index, "url" to url,
            "positionMs" to (player?.currentPosition ?: 0L),
        ), object : io.flutter.plugin.common.MethodChannel.Result {
            override fun success(result: Any?) = complete(result == true)
            override fun error(code: String, message: String?, details: Any?) = complete(false)
            override fun notImplemented() = complete(false)
        })
    }

    internal fun failoverMirrors(forbidden: Boolean, refresh: Boolean = false) {
        if (failoverInFlight) return
        val ch = PhonePlayerBridge.channel ?: run { finish(); return }
        failoverInFlight = true
        if (loadingUp()) {
            setLoadingStatus(getString(R.string.phone_player_status_retrying))
        } else {
            setBuffering(true)
        }
        val requestedIndex = currentIndex
        val requestedUrl = currentUrl
        val generation = mediaGeneration
        val position = player?.currentPosition ?: 0L
        ch.invokeMethod(
            "sourcesFor",
            mapOf("index" to requestedIndex, "sessionId" to sessionId, "refresh" to refresh),
            object : io.flutter.plugin.common.MethodChannel.Result {
                override fun success(result: Any?) {
                    if (!uiAlive()) return
                    if (generation != mediaGeneration ||
                        requestedIndex != currentIndex ||
                        requestedUrl != currentUrl
                    ) {
                        failoverInFlight = false
                        return
                    }
                    failoverInFlight = false
                    mirrors = mapList(result)
                    val next = mirrors.firstOrNull { source ->
                        val url = source["url"] as? String
                        url != null && url !in attemptedUrls
                    }
                    if (next == null && forbidden && !refreshedForbiddenLinks) {
                        refreshedForbiddenLinks = true
                        failoverMirrors(forbidden, refresh = true)
                    } else if (next == null) {
                        failoverFailed()
                    } else {
                        val name = (next["label"] as? String).orEmpty().trim()
                            .ifEmpty { (next["quality"] as? String).orEmpty().trim() }
                            .ifEmpty { getString(R.string.phone_player_another_server) }
                        hopToast(getString(
                            if (forbidden) R.string.phone_player_source_blocked_next
                            else R.string.phone_player_source_failed_next,
                            name,
                        ))
                        playMirror(next, position, generation)
                    }
                }

                override fun error(code: String, msg: String?, details: Any?) {
                    if (!uiAlive()) return
                    if (generation != mediaGeneration) return
                    failoverFailed()
                }

                override fun notImplemented() {
                    if (!uiAlive()) return
                    if (generation != mediaGeneration) return
                    failoverFailed()
                }
            },
        )
    }

    internal fun failoverFailed() {
        failoverInFlight = false
        if (playbackStarted) {
            toast(getString(R.string.phone_player_all_sources_failed))
            finish()
        } else {
            failSwitch(getString(R.string.phone_player_error_load))
        }
    }

    internal fun mapList(result: Any?): List<Map<String, Any?>> {
        val list = result as? List<*> ?: return emptyList()
        return list.mapNotNull { item ->
            val map = item as? Map<*, *> ?: return@mapNotNull null
            map.entries.associate { (key, value) -> key.toString() to value }
        }
    }

    internal fun uiAlive(): Boolean = !isFinishing && !isDestroyed

    /** Dart reporting progress (translation) on the player's own screen. */
    override fun setStatus(text: String) = runOnUiThread {
        if (uiAlive() && loadingUp()) setLoadingStatus(text)
    }

    override fun showToast(message: String) = runOnUiThread { toast(message) }

    private var hopToastView: TextView? = null

    /** Dark pill at the top, like the Flutter player's status toast. */
    internal fun hopToast(message: String) {
        if (!uiAlive() || !intent.getBooleanExtra(PhonePlayerIntent.EXTRA_SERVER_FAIL_TOAST, false)) return
        val root = findViewById<ViewGroup>(android.R.id.content) ?: return
        hopToastView?.let { root.removeView(it) }
        val pill = TextView(this).apply {
            text = message
            setTextColor(Color.WHITE)
            textSize = 14f
            maxLines = 2
            setPadding(dp(14), dp(8), dp(14), dp(8))
            background = android.graphics.drawable.GradientDrawable().apply {
                setColor(0xCC000000.toInt())
                cornerRadius = dpF(20f)
            }
            isClickable = false
        }
        val lp = FrameLayout.LayoutParams(
            ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT,
            Gravity.TOP or Gravity.CENTER_HORIZONTAL,
        ).apply { topMargin = dp(56); marginStart = dp(24); marginEnd = dp(24) }
        root.addView(pill, lp)
        hopToastView = pill
        handler.postDelayed({
            if (hopToastView === pill) hopToastView = null
            (pill.parent as? ViewGroup)?.removeView(pill)
        }, 2500)
    }

    internal fun toast(message: String) {
        android.widget.Toast.makeText(this, message, android.widget.Toast.LENGTH_SHORT).show()
    }

    @Suppress("UNCHECKED_CAST")
    internal fun playMirror(
        m: Map<String, Any?>,
        positionMs: Long? = null,
        generation: Int? = null,
    ) {
        val url = m["url"] as? String ?: return
        if (generation == null) mediaGeneration++
        val keep = positionMs ?: (player?.currentPosition ?: 0L)
        loadStream(
            url = url,
            headers = headersFrom(m["headers"]),
            subs = subtitlesFrom(
                (m["subUrls"] as? List<String>) ?: emptyList(),
                (m["subLangs"] as? List<String>) ?: emptyList(),
                (m["subLabels"] as? List<String>) ?: emptyList(),
                (m["subFormats"] as? List<String>) ?: emptyList(),
                (m["subDefaults"] as? List<Boolean>) ?: emptyList(),
            ),
            mime = m["mimeType"] as? String,
            positionMs = keep,
            drmKid = m["drmKid"] as? String,
            drmKey = m["drmKey"] as? String,
        )
        if (loadingUp()) {
            setLoadingStatus(getString(R.string.phone_player_status_starting))
        }
    }

    /** The qualities inside the playing stream that this phone can decode. */
    private fun videoChoices(tracks: Tracks): List<Pair<TrackSelectionOverride, VideoRung>> =
        tracks.groups.filter { it.type == C.TRACK_TYPE_VIDEO }.flatMap { g ->
            (0 until g.length).filter { g.isTrackSupported(it) }.map { i ->
                val f = g.getTrackFormat(i)
                TrackSelectionOverride(g.mediaTrackGroup, i) to VideoRung(f.width, f.height, f.bitrate)
            }
        }

    /** Starts each stream on the saved quality, once. Only picks between the qualities
     *  inside the stream that is already playing, so the server and link never change. */
    internal fun applyQualityPreference(tracks: Tracks) {
        if (qualityPreferenceApplied || tracks.groups.none { it.type == C.TRACK_TYPE_VIDEO }) return
        qualityPreferenceApplied = true
        val choices = videoChoices(tracks)
        val index = pickVideoRung(choices.map { it.second }, preferredQuality) ?: return
        selectVideoTrack(choices[index].first)
    }

    private fun selectVideoTrack(pick: TrackSelectionOverride?) {
        val p = player ?: return
        audioTried = null // another quality can bring its own audio tracks
        p.trackSelectionParameters = p.trackSelectionParameters.buildUpon()
            .clearOverridesOfType(C.TRACK_TYPE_VIDEO)
            .setTrackTypeDisabled(C.TRACK_TYPE_VIDEO, false)
            .apply { if (pick != null) addOverride(pick) }
            .build()
    }

    /** Keeps the show's saved audio track playing. Each track is asked for once, so one
     *  that cannot play is not retried forever. */
    internal fun applyAudioPreference(tracks: Tracks) {
        if (audioPreference.isEmpty()) return
        val p = player ?: return
        val choices = tracks.groups.filter { it.type == C.TRACK_TYPE_AUDIO }.flatMap { g ->
            (0 until g.length).filter { g.isTrackSupported(it) }.map { g to it }
        }
        val names = choices.map { (g, i) -> g.getTrackFormat(i).let { AudioName(it.language, it.label) } }
        val playing = choices.indexOfFirst { (g, i) -> g.isTrackSelected(i) }
        val (group, index) = choices[pickAudio(names, playing, audioPreference) ?: return]
        val pick = TrackSelectionOverride(group.mediaTrackGroup, index)
        if (pick == audioTried) return
        audioTried = pick
        setAudioTrack(pick)
    }

    /** Built from the player's own tracks: by now it knows about embedded
     *  text tracks Dart never saw. */
    internal fun applySubtitlePreference(tracks: Tracks) {
        if (subtitlePreferenceApplied) return
        val p = player ?: return
        if (subtitlePreference.isEmpty()) {
            subtitlePreferenceApplied = true
            return
        }
        if (subtitlePreference == "off") {
            p.trackSelectionParameters = p.trackSelectionParameters.buildUpon()
                .clearOverridesOfType(C.TRACK_TYPE_TEXT)
                .setTrackTypeDisabled(C.TRACK_TYPE_TEXT, true)
                .build()
            subtitlePreferenceApplied = true
            return
        }
        for (group in tracks.groups.filter { it.type == C.TRACK_TYPE_TEXT }) {
            for (index in 0 until group.length) {
                val language = group.getTrackFormat(index).language
                if (languageMatches(language)) {
                    p.trackSelectionParameters = p.trackSelectionParameters.buildUpon()
                        .clearOverridesOfType(C.TRACK_TYPE_TEXT)
                        .setTrackTypeDisabled(C.TRACK_TYPE_TEXT, false)
                        .addOverride(TrackSelectionOverride(group.mediaTrackGroup, index))
                        .build()
                    subtitlePreferenceApplied = true
                    return
                }
            }
        }
    }

    internal fun languageMatches(language: String?, preference: String = subtitlePreference): Boolean {
        val candidate = language?.replace('_', '-')?.lowercase() ?: return false
        val wanted = preference.replace('_', '-').lowercase()
        if (candidate == wanted || candidate.startsWith("$wanted-")) return true
        val wantedName = Locale.forLanguageTag(wanted)
            .getDisplayLanguage(Locale.getDefault())
        val candidateName = Locale.forLanguageTag(candidate)
            .getDisplayLanguage(Locale.getDefault())
        return wantedName.isNotEmpty() && candidateName.equals(wantedName, ignoreCase = true)
    }

    internal fun showSubtitleMenu() {
        val p = player ?: return
        handler.removeCallbacks(hideRunnable)
        val groups = p.currentTracks.groups.filter { it.type == C.TRACK_TYPE_TEXT }
        val labels = mutableListOf("Off")
        val picks = mutableListOf<TrackSelectionOverride?>(null)
        for (g in groups) {
            for (i in 0 until g.length) {
                val f = g.getTrackFormat(i)
                labels += f.label ?: f.language ?: "Track ${labels.size}"
                picks += TrackSelectionOverride(g.mediaTrackGroup, i)
            }
        }
        if (labels.size == 1) {
            android.widget.Toast
                .makeText(this, "No subtitles in this stream", android.widget.Toast.LENGTH_SHORT)
                .show()
            bumpControls()
            return
        }
        PhonePlayerSheet(this)
            .setTitle(getString(R.string.phone_player_title_subtitles))
            .setItems(labels.toTypedArray()) { _, which ->
                selectTextTrack(picks[which])
            }
            .setOnDismissListener { bumpControls() }
            .showForPlayer()
    }

    internal fun showSpeedMenu() {
        val p = player ?: return
        handler.removeCallbacks(hideRunnable)
        val rates = floatArrayOf(0.5f, 0.75f, 1f, 1.25f, 1.5f, 2f, 2.5f, 3f, 4f, 5f)
        val checked = rates.indexOfFirst { kotlin.math.abs(it - p.playbackParameters.speed) < 0.001f }
        val labels = rates.map { "${it}x" }.toTypedArray()
        PhonePlayerSheet(this)
            .setTitle(getString(R.string.phone_player_title_speed))
            .setChips(labels, checked) { dialog, which ->
                dialog.dismiss()
                p.playbackParameters = PlaybackParameters(rates[which])
                PhonePlayerBridge.channel?.invokeMethod(
                    "rememberSpeed", mapOf("sessionId" to sessionId, "speed" to rates[which].toDouble()),
                )
                bumpControls()
            }
            .setOnDismissListener { bumpControls() }
            .showForPlayer()
    }

    /** The user's pick, remembered for the show. Auto forgets it. */
    internal fun selectAudioTrack(pick: TrackSelectionOverride?) {
        val key = pick?.let {
            val f = it.mediaTrackGroup.getFormat(it.trackIndices.first())
            AudioName(f.language, f.label).key
        }.orEmpty()
        audioPreference = key
        // A track with no language or title has nothing to be remembered by.
        if (pick == null || key.isNotEmpty()) {
            PhonePlayerBridge.channel?.invokeMethod(
                "rememberAudio", mapOf("sessionId" to sessionId, "choice" to key),
            )
        }
        setAudioTrack(pick)
        bumpControls()
    }

    private fun setAudioTrack(pick: TrackSelectionOverride?) {
        val p = player ?: return
        p.trackSelectionParameters = p.trackSelectionParameters.buildUpon()
            .clearOverridesOfType(C.TRACK_TYPE_AUDIO)
            .setTrackTypeDisabled(C.TRACK_TYPE_AUDIO, false)
            .apply { if (pick != null) addOverride(pick) }
            .build()
    }

    internal fun selectTextTrack(pick: TrackSelectionOverride?) {
        val p = player ?: return
        p.trackSelectionParameters = p.trackSelectionParameters.buildUpon()
            .clearOverridesOfType(C.TRACK_TYPE_TEXT)
            .setTrackTypeDisabled(C.TRACK_TYPE_TEXT, pick == null)
            .apply { if (pick != null) addOverride(pick) }
            .build()
        reportSubtitleChoice(pick)
        bumpControls()
    }

    /** Tell Dart the user's subtitle pick so the show remembers it. 'off'
     * when track selection is disabled, else the track's BCP-47 language. */
    internal fun reportSubtitleChoice(pick: TrackSelectionOverride?) {
        val ch = PhonePlayerBridge.channel ?: return
        var choice = "off"
        val tracks = player?.currentTracks
        val group = tracks?.groups?.find { it.mediaTrackGroup == pick?.mediaTrackGroup }
        val lang = pick?.trackIndices?.firstOrNull()?.let {
            group?.getTrackFormat(it)?.language
        }
        if (pick != null && lang.isNullOrBlank()) return
        if (!lang.isNullOrEmpty()) choice = lang
        ch.invokeMethod(
            "rememberSubtitle",
            mapOf("sessionId" to sessionId, "choice" to choice),
        )
    }

    internal fun renderSubtitleCues(cues: List<Cue>) {
        val positioned = SubtitleCuePositioning.position(cues, subtitlePosition, 0.0533f * subtitleScale)
        playerView.subtitleView?.setCues(
            SubtitleOutline.apply(
                positioned,
                SubtitleOutline.look(subtitleOutlineType, subtitleOutlineWidth),
                subtitleEdgeColor,
            ),
        )
    }

    internal fun applySubtitleStyle() {
        playerView.subtitleView?.apply {
            setStyle(CaptionStyleCompat(
                subtitleForeground,
                subtitleBackground,
                android.graphics.Color.TRANSPARENT,
                // Two passes (outline, then fill); SubtitleOutline's word spans
                // draw their own halo in the first one.
                CaptionStyleCompat.EDGE_TYPE_OUTLINE,
                subtitleEdgeColor,
                subtitleTypeface,
            ))
            setFractionalTextSize(0.0533f * subtitleScale)
        }
        player?.currentCues?.let { renderSubtitleCues(it.cues) }
    }

    internal fun updateSubtitleFont(path: String?) {
        if (subtitleFontPath == path) return
        subtitleFontPath = path
        subtitleTypeface = path?.let {
            runCatching { android.graphics.Typeface.createFromFile(it) }.getOrNull()
        }
    }

    override fun updateSubtitleStyle(
        scale: Float, position: Int, foreground: Int, background: Int,
        outlineType: String, outlineWidth: Float, edgeColor: Int, fontPath: String?,
    ) {
        subtitleScale = scale.coerceIn(0.25f, 5f)
        subtitlePosition = position.coerceIn(0, 100)
        subtitleForeground = foreground
        subtitleBackground = background
        subtitleOutlineType = outlineType
        subtitleOutlineWidth = outlineWidth
        subtitleEdgeColor = edgeColor
        updateSubtitleFont(fontPath)
        applySubtitleStyle()
    }

    internal fun showSubtitleStyle() {
        if (subtitleStyleDialog?.isShowing != true) {
            subtitleStyleDialog = PhonePlayerBridge.openFlutterSheet(this, "openSubtitleStyle")
        }
    }

    /** "Arabic" for "ar"; the raw code only when the phone has no name for it. */
    internal fun languageName(code: String?): String? {
        if (code.isNullOrBlank() || code == "und") return null
        val name = Locale.forLanguageTag(code.replace('_', '-')).getDisplayLanguage(Locale.getDefault())
        return name.takeIf { it.isNotBlank() && !it.equals(code, ignoreCase = true) }?.replaceFirstChar { it.titlecase() } ?: code
    }

    internal fun trackLabel(f: androidx.media3.common.Format, fallback: String): String =
        f.label?.takeIf { it.isNotBlank() } ?: languageName(f.language) ?: fallback

    /** "5.1 · EAC3" the way the MPV sheet shows an audio track's detail. */
    internal fun audioDetail(f: androidx.media3.common.Format): String? {
        val channels = when (f.channelCount) {
            androidx.media3.common.Format.NO_VALUE, 0 -> null
            1 -> "Mono"
            2 -> "Stereo"
            6 -> "5.1"
            8 -> "7.1"
            else -> "${f.channelCount} ch"
        }
        val codec = f.sampleMimeType?.substringAfterLast('/')?.removePrefix("vnd.")
            ?.substringBefore('.')?.uppercase()?.takeIf { it.isNotBlank() }
        return listOfNotNull(channels, codec).joinToString(" · ").ifEmpty { null }
    }

    internal fun preferredLanguageLabel(): String {
        val name = when (subtitlePreference) {
            "" -> "Auto"
            "off" -> "Off"
            else -> languageName(subtitlePreference) ?: subtitlePreference.uppercase()
        }
        return "Preferred language: $name"
    }

    internal fun showTracksMenu() {
        val p = player ?: return
        handler.removeCallbacks(hideRunnable)
        val tracks = p.currentTracks
        val audioTracks = tracks.groups.filter { it.type == C.TRACK_TYPE_AUDIO }
            .flatMap { g -> (0 until g.length).map { g to it } }
        val textTracks = tracks.groups.filter { it.type == C.TRACK_TYPE_TEXT }
            .flatMap { g -> (0 until g.length).map { g to it } }
        val audioRows = mutableListOf<PhonePlayerSheet.SheetRow>()
        val subtitleRows = mutableListOf<PhonePlayerSheet.SheetRow>()

        // Sub / Dub: the same title in another version, routed back through
        // Dart's catalogue resolution (same episode, position kept).
        if (categories.size > 1) {
            for (cat in categories) {
                val name = when (cat.lowercase()) {
                    "dub" -> getString(R.string.phone_player_version_dub)
                    else -> getString(R.string.phone_player_version_sub)
                }
                audioRows += PhonePlayerSheet.SheetRow(name.uppercase(), selected = cat == currentCategory) {
                    if (cat != currentCategory) switchCategory(cat) else bumpControls()
                }
            }
        }
        val audioOverride = audioTracks.indexOfFirst { (group, index) ->
            group.isTrackSelected(index) && p.trackSelectionParameters.overrides.containsKey(group.mediaTrackGroup)
        }
        audioRows += PhonePlayerSheet.SheetRow("Auto", selected = audioOverride < 0) { selectAudioTrack(null) }
        audioTracks.forEachIndexed { i, (g, idx) ->
            val f = g.getTrackFormat(idx)
            audioRows += PhonePlayerSheet.SheetRow(
                trackLabel(f, "Audio ${i + 1}"), detail = audioDetail(f), selected = audioOverride == i,
            ) { selectAudioTrack(TrackSelectionOverride(g.mediaTrackGroup, idx)) }
        }

        val textOff = p.trackSelectionParameters.disabledTrackTypes.contains(C.TRACK_TYPE_TEXT)
        val textIndex = if (textOff) -1 else textTracks.indexOfFirst { (group, index) -> group.isTrackSelected(index) }
        subtitleRows += PhonePlayerSheet.SheetRow(
            preferredLanguageLabel(), icon = R.drawable.sheet_ic_language,
        ) { requestSubtitleLanguage() }
        subtitleRows += PhonePlayerSheet.SheetRow("Off", selected = textOff || textIndex < 0) { selectTextTrack(null) }
        if (intent.getBooleanExtra(PhonePlayerIntent.EXTRA_STREMIO_SUBTITLES, false)) {
            subtitleRows += PhonePlayerSheet.SheetRow("Addon subtitles…", icon = R.drawable.sheet_ic_addon) {
                showAddonSubtitles()
            }
        }
        textTracks.forEachIndexed { i, (g, idx) ->
            val f = g.getTrackFormat(idx)
            subtitleRows += PhonePlayerSheet.SheetRow(trackLabel(f, "Track ${i + 1}"), selected = textIndex == i) {
                selectTextTrack(TrackSelectionOverride(g.mediaTrackGroup, idx))
            }
        }

        // Always in reach: pinned under the two lists, not buried in them.
        val styled = styledSubtitles()
        val footer = listOfNotNull(
            PhonePlayerSheet.SheetRow("Search online", icon = R.drawable.sheet_ic_search) {
                if (subtitleStyleDialog?.isShowing != true) {
                    subtitleStyleDialog = PhonePlayerBridge.openFlutterSheet(this, "openOnlineSubtitles", mapOf("index" to currentIndex))
                }
            },
            PhonePlayerSheet.SheetRow("Load from file", icon = R.drawable.sheet_ic_file) { pickSubtitleFile() },
            PhonePlayerSheet.SheetRow("Translate", icon = R.drawable.sheet_ic_translate) { translateSubtitle() },
            PhonePlayerSheet.SheetRow(getString(R.string.phone_player_subtitle_delay), icon = R.drawable.sheet_ic_delay) { showSubtitleDelay() },
            PhonePlayerSheet.SheetRow(getString(R.string.phone_player_subtitle_style), icon = R.drawable.sheet_ic_captions) {
                showSubtitleStyle()
            },
            styled?.let {
                PhonePlayerSheet.SheetRow(getString(if (it) R.string.phone_player_libass_on else R.string.phone_player_libass_off), icon = R.drawable.sheet_ic_captions) {
                    setStyledSubtitles(!it)
                }
            },
        )
        PhonePlayerSheet(this)
            .setAudioSubtitleSheet(audioRows, subtitleRows, footer)
            .setOnDismissListener { bumpControls() }
            .showForPlayer()
    }

    /** On the mpv screen: whether libass draws the subtitles. Null where it isn't offered. */
    protected open fun styledSubtitles(): Boolean? = null
    protected open fun setStyledSubtitles(on: Boolean) {}

    /** The saved language pick, from the same Flutter picker the MPV sheet uses. */
    internal fun requestSubtitleLanguage() {
        if (subtitleStyleDialog?.isShowing != true) {
            subtitleStyleDialog = PhonePlayerBridge.openFlutterSheet(this, "openSubtitleLanguage")
        }
    }

    /** Dart saved a new preferred subtitle language; apply it to this stream. */
    override fun updateSubtitlePreference(value: String) {
        subtitlePreference = value
        subtitlePreferenceApplied = false
        if (value.isEmpty()) return
        player?.currentTracks?.let(::applySubtitlePreference)
    }

    /**
     * Adds [track] to what is playing and switches to it, keeping the position.
     * The source is rebuilt because Media3 only reads subtitle files when the
     * media item is prepared.
     */
    protected open fun canAttachSubtitle(): Boolean =
        player?.currentMediaItem != null && currentSourceFactory != null

    /** Makes [selected] part of what is playing. Media3 reads subtitle files only when the source is prepared. */
    protected open fun insertSubtitle(engine: VideoEngine, selected: MediaItem.SubtitleConfiguration) {
        val p = (engine as ExoEngine).exo
        val item = p.currentMediaItem ?: return
        val factory = currentSourceFactory ?: return
        // An earlier re-timed copy of the same subtitle is replaced, not stacked.
        val remaining = item.localConfiguration?.subtitleConfigurations.orEmpty()
            .filter { it.uri != selected.uri && it.uri !in shiftedUris }
            .map { it.buildUpon().setSelectionFlags(0).build() }
        val position = p.currentPosition
        val playing = p.playWhenReady
        val updated = item.buildUpon().setSubtitleConfigurations(remaining + selected).build()
        p.setMediaSource(factory.createMediaSource(updated), position)
        p.prepare()
        p.playWhenReady = playing
    }

    /** [remember] saves its language as this show's choice; only for one the user picked. */
    internal fun attachSubtitle(track: MediaItem.SubtitleConfiguration, remember: Boolean = true) {
        val p = player ?: return
        if (!canAttachSubtitle()) return
        val selected = track.buildUpon()
            .setId(track.uri.toString())
            .setSelectionFlags(C.SELECTION_FLAG_DEFAULT).build()
        p.trackSelectionParameters = p.trackSelectionParameters.buildUpon()
            .clearOverridesOfType(C.TRACK_TYPE_TEXT)
            .setTrackTypeDisabled(C.TRACK_TYPE_TEXT, false)
            .setPreferredTextLanguage(selected.language)
            .build()
        subtitlePreferenceApplied = true
        pendingAddonSubtitleId = selected.id
        val choice = selected.language
        if (remember && !choice.isNullOrEmpty()) {
            PhonePlayerBridge.channel?.invokeMethod(
                "rememberSubtitle",
                mapOf("sessionId" to sessionId, "choice" to choice),
            )
        }
        insertSubtitle(p, selected)
    }

    /**
     * The external subtitle that is playing, or the first one there is (the MPV
     * player does the same). Translate and delay both work on it; subtitles
     * built into the video aren't separate files, so they can't be moved or
     * translated.
     */
    internal fun activeExternalSubtitle(): MediaItem.SubtitleConfiguration? {
        val p = player ?: return null
        val configs = p.currentMediaItem?.localConfiguration?.subtitleConfigurations.orEmpty()
        if (configs.isEmpty()) return null
        val active = p.currentTracks.groups
            .filter { it.type == C.TRACK_TYPE_TEXT }
            .firstNotNullOfOrNull { g -> (0 until g.length).firstOrNull { g.isTrackSelected(it) }?.let { g.getTrackFormat(it) } }
        return configs.firstOrNull { active != null && it.uri.toString() == active.id }
            ?: configs.firstOrNull { active != null && it.label == active.label && it.language == active.language }
            ?: configs.first()
    }

    // Subtitle delay. The original external track is remembered so every change is
    // measured from it: the new copy replaces the last one, and Reset brings the
    // original back. All of it is dropped when the episode changes.
    internal var delaySource: MediaItem.SubtitleConfiguration? = null
    internal var delayMs = 0
    internal val shiftedUris = mutableSetOf<android.net.Uri>()

    internal fun resetSubtitleDelay() {
        delaySource = null
        delayMs = 0
        shiftedUris.clear()
    }

    /**
     * Moves the external subtitle that is playing, like the MPV sheet's delay row.
     * Dart re-times a copy of the file and it replaces the previous copy; subtitles
     * built into the video are not separate files and can't be moved this way.
     */
    protected open fun showSubtitleDelay() {
        val current = activeExternalSubtitle()
        val source = delaySource ?: current?.takeIf { it.uri !in shiftedUris }
        if (source == null) {
            toast("Delay works on external subtitles. Load one or pick an addon subtitle")
            return
        }
        delaySource = source
        PhonePlayerSheet(this)
            .setTitle(getString(R.string.phone_player_subtitle_delay))
            .setDelayControl(delayMs) { total -> applySubtitleDelay(total) }
            .setOnDismissListener { bumpControls() }
            .showForPlayer()
    }

    internal fun applySubtitleDelay(total: Int) {
        val source = delaySource ?: return
        if (total == delayMs) return
        if (total == 0) {
            delayMs = 0
            attachSubtitle(source)
            return
        }
        val ch = PhonePlayerBridge.channel ?: return
        val generation = mediaGeneration
        ch.invokeMethod("shiftSubtitle", mapOf(
            "sessionId" to sessionId, "url" to source.uri.toString(), "deltaMs" to total,
        ), object : io.flutter.plugin.common.MethodChannel.Result {
            override fun success(result: Any?) {
                val path = result as? String
                if (!uiAlive() || generation != mediaGeneration) return
                if (path.isNullOrBlank()) {
                    toast("Couldn't move that subtitle")
                    return
                }
                val uri = android.net.Uri.fromFile(java.io.File(path))
                shiftedUris += uri
                delayMs = total
                val secs = String.format(java.util.Locale.US, "%+.2f", total / 1000f)
                attachSubtitle(
                    MediaItem.SubtitleConfiguration.Builder(uri)
                        .setMimeType(source.mimeType)
                        .setLanguage(source.language)
                        .setLabel("${source.label ?: "Subtitle"} (${secs}s)")
                        .build(),
                )
            }
            override fun error(code: String, message: String?, details: Any?) {
                if (uiAlive()) toast("Couldn't move that subtitle")
            }
            override fun notImplemented() = Unit
        })
    }

    internal fun translateSubtitle() {
        val target = activeExternalSubtitle()
        if (target == null) {
            toast("No external subtitle to translate")
            return
        }
        if (subtitleStyleDialog?.isShowing != true) {
            subtitleStyleDialog = PhonePlayerBridge.openFlutterSheet(
                this, "openTranslateSubtitles",
                mapOf("url" to target.uri.toString(), "index" to currentIndex),
            )
        }
    }

    /**
     * Auto translate subtitles: once per stream, unless subtitles are off or the
     * stream already has the wanted language. Only separate subtitle files can
     * be translated, like the Translate button.
     */
    internal fun maybeAutoTranslate(tracks: Tracks) {
        val to = intent.getStringExtra(PhonePlayerIntent.EXTRA_AUTO_TRANSLATE_TO).orEmpty()
        if (autoTranslateTried || to.isEmpty() || subtitlePreference == "off") return
        val text = tracks.groups.filter { it.type == C.TRACK_TYPE_TEXT }
        if (text.isEmpty()) return
        val name = Locale.forLanguageTag(to).getDisplayLanguage(Locale.ENGLISH)
        fun wanted(language: String?, label: String?) =
            languageMatches(language, to) || label?.contains(name, ignoreCase = true) == true
        val files = player?.currentMediaItem?.localConfiguration?.subtitleConfigurations.orEmpty()
        if (files.any { wanted(it.language, it.label) } ||
            text.any { g -> (0 until g.length).any { i -> g.getTrackFormat(i).let { wanted(it.language, it.label) } } }
        ) return
        // The preferred track may only just have been asked for, so look for it by language first.
        val source = files.firstOrNull { subtitlePreference.isNotEmpty() && languageMatches(it.language) }
            ?: activeExternalSubtitle() ?: return
        autoTranslateTried = true
        PhonePlayerBridge.channel?.invokeMethod("autoTranslateSubtitle", mapOf(
            "sessionId" to sessionId, "index" to currentIndex, "url" to source.uri.toString(), "to" to to,
        ))
    }

    /** False when a finished translation is for another episode, or subtitles were turned off meanwhile. */
    internal fun acceptsSubtitleFor(index: Int, automatic: Boolean): Boolean = index == currentIndex && !switching &&
        !(automatic && player?.trackSelectionParameters?.disabledTrackTypes?.contains(C.TRACK_TYPE_TEXT) == true)

    /** A subtitle file Dart downloaded (online search): attach it and show it. */
    override fun addLocalSubtitle(path: String, label: String, language: String?, remember: Boolean) {
        val file = java.io.File(path)
        if (!file.isFile) return
        attachSubtitle(
            MediaItem.SubtitleConfiguration.Builder(android.net.Uri.fromFile(file))
                .setMimeType(subtitleMime("", file.name))
                .setLanguage(language?.takeIf { it.isNotBlank() })
                .setLabel(label)
                .build(),
            remember,
        )
    }

    /** "Load from file": the system picker, then the chosen file plays as a track. */
    internal fun pickSubtitleFile() {
        val open = android.content.Intent(android.content.Intent.ACTION_OPEN_DOCUMENT).apply {
            addCategory(android.content.Intent.CATEGORY_OPENABLE)
            type = "*/*"
        }
        try {
            @Suppress("DEPRECATION")
            startActivityForResult(open, REQUEST_SUBTITLE_FILE)
        } catch (_: android.content.ActivityNotFoundException) {
            toast("No file picker found on this phone")
        }
    }

    @Deprecated("The Activity Result API needs a ComponentActivity; this screen is a plain Activity")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: android.content.Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode != REQUEST_SUBTITLE_FILE || resultCode != RESULT_OK) return
        val uri = data?.data ?: return
        val name = contentResolver.query(uri, arrayOf(android.provider.OpenableColumns.DISPLAY_NAME), null, null, null)
            ?.use { if (it.moveToFirst()) it.getString(0) else null } ?: uri.lastPathSegment.orEmpty()
        // Copied into the app's cache: the picker's access ends with this screen,
        // and Dart needs a plain file to translate.
        val copy = try {
            val ext = name.substringAfterLast('.', "srt").take(8).filter { it.isLetterOrDigit() }.ifEmpty { "srt" }
            java.io.File(cacheDir, "loaded_subtitle_${System.currentTimeMillis()}.$ext").also { file ->
                contentResolver.openInputStream(uri)?.use { input -> file.outputStream().use { input.copyTo(it) } }
                    ?: throw java.io.IOException("no stream")
            }
        } catch (_: Exception) {
            toast("Couldn't read that file")
            return
        }
        attachSubtitle(
            MediaItem.SubtitleConfiguration.Builder(android.net.Uri.fromFile(copy))
                .setMimeType(subtitleMime("", name))
                .setLabel(name.substringBeforeLast('.').ifBlank { "Subtitle" })
                .build(),
        )
    }

    internal fun showAddonSubtitles() {
        val ch = PhonePlayerBridge.channel ?: return
        val generation = mediaGeneration
        val url = currentUrl
        val loading = PhonePlayerSheet(this)
            .setMessage("Loading addon subtitles…")
            .setNegativeButton(android.R.string.cancel, null)
            .showForPlayer()
        ch.invokeMethod("addonSubtitles", mapOf(
            "sessionId" to sessionId, "index" to currentIndex, "url" to url,
        ), object : io.flutter.plugin.common.MethodChannel.Result {
            override fun success(result: Any?) {
                val visible = loading.isShowing
                loading.dismiss()
                if (!visible || !uiAlive() || generation != mediaGeneration || currentUrl != url) return
                val data = result as? Map<*, *>
                fun strings(key: String) = (data?.get(key) as? List<*>)?.filterIsInstance<String>() ?: emptyList()
                val tracks = subtitlesFrom(strings("subUrls"), strings("subLangs"), strings("subLabels"), strings("subFormats"), emptyList())
                if (tracks.isEmpty()) {
                    toast("No addon subtitles found. Try again.")
                    return
                }
                PhonePlayerSheet(this@PhonePlayerActivity)
                    .setTitle(getString(R.string.phone_player_title_subtitles))
                    .setItems(tracks.map { it.label ?: it.language ?: "Subtitle" }.toTypedArray()) { _, which ->
                        if (!uiAlive() || generation != mediaGeneration || currentUrl != url) return@setItems
                        attachSubtitle(tracks[which])
                    }
                    .setOnDismissListener { bumpControls() }
                    .showForPlayer()
            }
            override fun error(code: String, message: String?, details: Any?) {
                loading.dismiss()
                if (uiAlive() && generation == mediaGeneration) toast("Could not load addon subtitles. Try again.")
            }
            override fun notImplemented() { loading.dismiss() }
        })
    }

    /** Switch Sub/Dub in place: Dart re-resolves the SAME episode through the
     * normal catalogue path and hands back a payload whose position is the
     * one sent up — never episode one, never zero. */
    internal fun switchCategory(category: String) {
        val ch = PhonePlayerBridge.channel ?: return
        handler.removeCallbacks(hideRunnable)
        setBuffering(true)
        val generation = ++mediaGeneration
        val position = player?.currentPosition ?: 0L
        ch.invokeMethod(
            "switchCategory",
            mapOf(
                "category" to category,
                "index" to currentIndex,
                "positionMs" to position,
            ),
            object : io.flutter.plugin.common.MethodChannel.Result {
                @Suppress("UNCHECKED_CAST")
                override fun success(result: Any?) {
                    if (!uiAlive()) return
                    setBuffering(false)
                    val m = result as? Map<String, Any?>
                    if (generation != mediaGeneration || m == null) {
                        if (m == null) toast(getString(R.string.phone_player_error_load))
                        else bumpControls()
                        return
                    }
                    currentCategory = category
                    applyResolved(currentIndex, m, generation)
                }

                override fun error(code: String, msg: String?, details: Any?) {
                    if (!uiAlive()) return
                    setBuffering(false)
                    toast(getString(R.string.phone_player_error_load))
                    bumpControls()
                }

                override fun notImplemented() {
                    if (!uiAlive()) return
                    setBuffering(false)
                    bumpControls()
                }
            },
        )
    }

    internal fun showQualityMenu() {
        val p = player ?: return
        handler.removeCallbacks(hideRunnable)
        val video = p.currentTracks.groups.filter { it.type == C.TRACK_TYPE_VIDEO }
        val videoTracks = video.flatMap { g -> (0 until g.length).map { g to it } }
        if (videoTracks.size < 2) {
            toast(getString(R.string.phone_player_toast_single_quality))
            bumpControls()
            return
        }
        val labels = mutableListOf("Auto")
        val picks = mutableListOf<TrackSelectionOverride?>(null)
        for ((g, i) in videoTracks.sortedByDescending { (g, i) -> g.getTrackFormat(i).height }) {
            val h = g.getTrackFormat(i).height
            labels += if (h > 0) "${h}p" else "Track ${labels.size}"
            picks += TrackSelectionOverride(g.mediaTrackGroup, i)
        }
        PhonePlayerSheet(this)
            .setTitle(getString(R.string.phone_player_title_quality))
            .setItems(labels.toTypedArray()) { _, which ->
                val pick = picks[which]
                selectVideoTrack(pick)
                qualityPreferenceApplied = true
                val quality = pick?.let {
                    val f = it.mediaTrackGroup.getFormat(it.trackIndices.first())
                    VideoRung(f.width, f.height, f.bitrate).quality
                } ?: QUALITY_AUTO
                // Unknown size: play it, but there is nothing to remember it by.
                if (pick == null || quality > 0) {
                    preferredQuality = quality
                    PhonePlayerBridge.channel?.invokeMethod(
                        "rememberQuality", mapOf("sessionId" to sessionId, "quality" to quality),
                    )
                }
                bumpControls()
            }
            .setOnDismissListener { bumpControls() }
            .showForPlayer()
    }

    internal fun toggleRotation() {
        if (portraitFullscreen) {
            showWatchPage()
            return
        }
        requestedOrientation = if (resources.configuration.orientation == Configuration.ORIENTATION_LANDSCAPE)
            ActivityInfo.SCREEN_ORIENTATION_PORTRAIT
        else ActivityInfo.SCREEN_ORIENTATION_SENSOR_LANDSCAPE
        bumpControls()
    }

    /** "Ambient player screen" setting, flipped live from the More menu.
     * [updateOrientationLayout] already knows how to apply/clear the glow and
     * start/stop sampling, so re-running it is the whole live-apply step. */
    internal fun toggleAmbient() {
        val items = arrayOf("Off", "Portrait", "Landscape", "Portrait and landscape")
        val current = (if (ambientEnabled) 1 else 0) + (if (ambientLandscape) 2 else 0)
        PhonePlayerSheet(this)
            .setTitle("Ambient glow")
            .setSingleChoiceItems(items, current) { d, which ->
                ambientEnabled = which and 1 != 0
                ambientLandscape = which and 2 != 0
                updateOrientationLayout()
                bumpControls()
                val ch = PhonePlayerBridge.channel
                ch?.invokeMethod("setAmbientPlayer", mapOf("value" to ambientEnabled))
                ch?.invokeMethod("setAmbientLandscape", mapOf("value" to ambientLandscape))
                d.dismiss()
            }
            .showForPlayer()
    }

    internal fun cycleDisplayMode() {
        val modes = intArrayOf(AspectRatioFrameLayout.RESIZE_MODE_FIT,
            AspectRatioFrameLayout.RESIZE_MODE_FILL, AspectRatioFrameLayout.RESIZE_MODE_ZOOM)
        resizeIndex = (resizeIndex + 1) % modes.size
        playerView.resizeMode = modes[resizeIndex]
        updateAmbientState()
        bumpControls()
    }

    internal fun showDisplayMenu() {
        handler.removeCallbacks(hideRunnable)
        val modes = intArrayOf(
            AspectRatioFrameLayout.RESIZE_MODE_FIT,
            AspectRatioFrameLayout.RESIZE_MODE_FILL,
            AspectRatioFrameLayout.RESIZE_MODE_ZOOM
        )
        val labels = arrayOf(
            getString(R.string.phone_player_mode_fit),
            getString(R.string.phone_player_mode_fill),
            getString(R.string.phone_player_mode_zoom)
        )
        PhonePlayerSheet(this)
            .setTitle(getString(R.string.phone_player_menu_display))
            .setSingleChoiceItems(labels, resizeIndex) { dialog, which ->
                dialog.dismiss()
                resizeIndex = which
                playerView.resizeMode = modes[which]
                updateAmbientState()
                bumpControls()
            }
            .setOnDismissListener { bumpControls() }
            .showForPlayer()
    }

    internal fun pickCast() {
        castManager?.pickDevice()
        bumpControls()
    }

    // Sleep timer, same choices as the MPV player: a few lengths, the end of the
    // episode, and an option to close the app instead of only pausing.
    internal var sleepRunnable: Runnable? = null
    internal var sleepActive = false
    internal var sleepEndOfEpisode = false
    internal var sleepCloseApp = false
    internal var sleepMinutes = 0

    internal fun setSleep(minutes: Int, endOfEpisode: Boolean = false) {
        sleepRunnable?.let(handler::removeCallbacks)
        sleepRunnable = null
        sleepMinutes = minutes
        sleepEndOfEpisode = endOfEpisode
        sleepActive = endOfEpisode || minutes > 0
        if (minutes > 0) {
            val run = Runnable { fireSleepTimer() }
            sleepRunnable = run
            handler.postDelayed(run, minutes * 60_000L)
        }
        val closing = if (sleepCloseApp) " · closes the app" else ""
        toast(when {
            endOfEpisode -> "Sleep timer: end of this episode$closing"
            minutes > 0 -> "Sleep timer set for $minutes min$closing"
            else -> "Sleep timer off"
        })
    }

    internal fun fireSleepTimer() {
        sleepRunnable?.let(handler::removeCallbacks)
        sleepRunnable = null
        sleepActive = false
        sleepEndOfEpisode = false
        sleepMinutes = 0
        player?.pause()
        if (sleepCloseApp) finishAndRemoveTask()
    }

    internal fun showSleepMenu() {
        handler.removeCallbacks(hideRunnable)
        val lengths = listOf(5, 15, 30, 45, 60)
        val labels = mutableListOf("Off")
        lengths.forEach { labels += "$it min" }
        labels += "End of episode"
        labels += if (sleepCloseApp) "Close the app when it ends: on" else "Close the app when it ends: off"
        val checked = when {
            !sleepActive -> 0
            sleepEndOfEpisode -> lengths.size + 1
            else -> lengths.indexOf(sleepMinutes).let { if (it >= 0) it + 1 else 0 }
        }
        PhonePlayerSheet(this)
            .setTitle("Sleep timer")
            .setSingleChoiceItems(labels.toTypedArray(), checked) { dialog, which ->
                dialog.dismiss()
                when {
                    which == 0 -> setSleep(0)
                    which <= lengths.size -> setSleep(lengths[which - 1])
                    which == lengths.size + 1 -> setSleep(0, endOfEpisode = true)
                    else -> {
                        sleepCloseApp = !sleepCloseApp
                        toast(if (sleepCloseApp) "The app will close when the timer ends" else "The app will stay open")
                        showSleepMenu()
                    }
                }
            }
            .setOnDismissListener { bumpControls() }
            .showForPlayer()
    }

    internal fun showMoreMenu() {
        handler.removeCallbacks(hideRunnable)
        val portrait = isPortraitCard()
        val portraitShortcuts = setOf("tracks", "sources", "episodes", "rotate")
        val items = mutableListOf<Triple<String, Int, () -> Unit>>()
        fun add(label: Int, icon: Int, shortcut: String? = null, action: () -> Unit) {
            if (shortcut != null) {
                val duplicate = if (portrait) {
                    shortcut in portraitShortcuts
                } else {
                    val id = controlSpec(shortcut)?.first
                    id != null && controls.findViewById<View>(id)?.visibility == View.VISIBLE
                }
                if (duplicate) return
            }
            items += Triple(getString(label), icon, action)
        }

        if (portrait) {
            add(R.string.phone_player_watch_fullscreen, R.drawable.sheet_m_fullscreen) {
                portraitFullscreen = true
                watchPage = false
                requestedOrientation = ActivityInfo.SCREEN_ORIENTATION_PORTRAIT
                updateOrientationLayout()
                inflateQuickActions()
                bumpControls()
            }
        }
        add(R.string.phone_player_title_speed, R.drawable.sheet_m_speed, "speed") { showSpeedMenu() }
        add(R.string.phone_player_title_tracks, R.drawable.sheet_m_audio, "tracks") { showTracksMenu() }
        add(R.string.phone_player_title_quality, R.drawable.sheet_m_quality, "quality") { showQualityMenu() }
        add(R.string.phone_player_menu_sources, R.drawable.sheet_m_sources, "sources") { showSourceMenu() }
        if (!isMovie) {
            add(R.string.phone_player_menu_episodes, R.drawable.sheet_m_episodes, "episodes") { showEpisodeMenu() }
        }
        add(R.string.phone_player_menu_display, R.drawable.sheet_m_display, "fit") { showDisplayMenu() }
        add(R.string.phone_player_menu_rotate, R.drawable.sheet_m_rotate, "rotate") { toggleRotation() }
        if (castSupported) {
            add(R.string.phone_player_menu_cast, R.drawable.sheet_m_cast, "cast") { pickCast() }
        }
        if (!portrait) {
            add(R.string.phone_player_arrange_controls, R.drawable.sheet_m_layout, "settings") {
                showControlArrangement()
            }
        }
        items += Triple(
            if (sleepActive) "Sleep timer: on" else "Sleep timer",
            R.drawable.sheet_ic_sleep,
        ) { showSleepMenu() }
        if (player?.currentMediaItem != null && !switching) {
            add(R.string.phone_player_menu_decoder, R.drawable.sheet_m_decoder) { showDecoderMenu() }
        }
        add(R.string.phone_player_menu_enhance, R.drawable.sheet_m_quality, "enhance") { showEnhanceMenu() }
        add(switchPlayerLabel, R.drawable.sheet_m_switch) { requestManualSwitch() }
        val ambientLabel = if (ambientEnabled || ambientLandscape) R.string.phone_player_menu_ambient_on
            else R.string.phone_player_menu_ambient_off
        add(ambientLabel, R.drawable.sheet_m_ambient) { toggleAmbient() }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            add(R.string.phone_player_menu_pip, R.drawable.sheet_m_pip) { pip.enter(null) }
        }
        if (canMinimize()) {
            add(R.string.phone_player_menu_minimize, R.drawable.sheet_m_minimize) { minimizeWithMorph() }
        }
        add(R.string.phone_player_menu_info, R.drawable.sheet_m_info, "info") { showInfo() }
        val dialog = PhonePlayerSheet(this)
            .setItemIcons(items.map { it.second })
            .setTitle(getString(R.string.phone_player_title_more))
            .setItems(items.map { it.first }.toTypedArray()) { dialog, index ->
                dialog.dismiss()
                items[index].third()
            }
            .setOnDismissListener {
                moreDialog = null
                bumpControls()
            }
            .showForPlayer()
        moreDialog = dialog
    }

    internal fun showDecoderMenu() {
        val modes = arrayOf("copy", "direct", "sw", "auto")
        val labels = arrayOf(
            getString(R.string.phone_player_decoder_hardware_plus),
            getString(R.string.phone_player_decoder_system),
            getString(R.string.phone_player_decoder_software),
            getString(R.string.phone_player_decoder_auto),
        )
        val mode = decoderOverride ?: defaultDecoderMode
        val selected = modes.indexOf(mode)
        PhonePlayerSheet(this)
            .setTitle(getString(R.string.phone_player_menu_decoder))
            .setSingleChoiceItems(labels, selected) { dialog, index ->
                dialog.dismiss()
                val choice = modes[index]
                if (choice != defaultDecoderMode || index != selected) {
                    if (index != selected && !switchDecoder(choice)) return@setSingleChoiceItems
                    defaultDecoderMode = choice
                    PhonePlayerBridge.channel?.invokeMethod(
                        "setVideoDecoder", mapOf("sessionId" to sessionId, "mode" to choice),
                    )
                }
            }
            .setOnDismissListener { bumpControls() }
            .showForPlayer()
    }

    // ---- Anime4K ----
    /** The saved switches. [shaders] is the matching shader file list, empty when nothing should run. */
    internal class Enhance(var upscale: Boolean, var sharpen: Boolean, var mode: String, val anime: Boolean, var shaders: String)

    internal val enhance by lazy {
        val o = runCatching { org.json.JSONObject(intent.getStringExtra("animeOptions") ?: "{}") }
            .getOrDefault(org.json.JSONObject())
        Enhance(o.optBoolean("upscale"), o.optBoolean("sharpen"), o.optString("mode", "quality"),
            o.optBoolean("anime"), o.optString("shaders"))
    }
    private var exoEnhanceStatus: EnhanceStatus? = null
    /** ExoPlayer is (re)starting with the shaders and hasn't said yet what they do. */
    private var enhanceStarting = false
    /** The GPU gave up on the shaders. They stay off until a switch is changed. */
    private var enhanceFailed = false
    private var enhanceSheet: PhonePlayerSheet? = null

    /** What Anime4K is really doing to this video, or null if nothing. */
    internal open fun enhanceStatus(): EnhanceStatus? = exoEnhanceStatus

    /** Puts [enhance] to work. ExoPlayer only takes effects before it starts, so it is rebuilt in place. */
    protected open fun applyEnhance() {
        enhanceFailed = false
        exoEnhanceStatus = null
        enhanceStarting = enhance.shaders.isNotEmpty()
        enhanceSheet?.setTitle(enhanceTitle())
        handler.removeCallbacks(rebuildForEnhance)
        handler.postDelayed(rebuildForEnhance, 400L)
    }

    private val rebuildForEnhance = object : Runnable {
        override fun run() {
            if (!uiAlive()) return
            // A server or episode change is under way: wait for it, then rebuild.
            if (switching || failoverInFlight) handler.postDelayed(this, 400L)
            else switchDecoder(decoderOverride ?: defaultDecoderMode)
        }
    }

    /**
     * ExoPlayer draws effects at the view's size, and only on a new frame: turn the phone while
     * paused or buffering and the old frame no longer fits. So always draw at the size the video
     * has on the full screen and let the view scale it, like video without effects. PlayerView
     * also needs the shape from us, as ExoPlayer doesn't report a video size here.
     */
    private fun fixEffectSize() {
        val engine = (player as? ExoEngine)?.takeIf { it.hasEffects } ?: return
        val size = engine.videoSize
        if (size.width <= 0 || size.height <= 0) return
        val aspect = size.width * size.pixelWidthHeightRatio / size.height
        val target = dockView ?: playerView
        target.findViewById<AspectRatioFrameLayout>(androidx.media3.ui.R.id.exo_content_frame)?.setAspectRatio(aspect)
        val texture = (target.videoSurfaceView as? android.view.TextureView)?.surfaceTexture ?: return
        val screen = screenSize()
        val long = maxOf(screen.x, screen.y)
        val short = minOf(screen.x, screen.y)
        val maxWidth = if (aspect >= 1f) long else short
        val maxHeight = if (aspect >= 1f) short else long
        val width = minOf(maxWidth.toFloat(), maxHeight * aspect).toInt().coerceAtLeast(1)
        val height = (width / aspect).toInt().coerceAtLeast(1)
        texture.setDefaultBufferSize(width, height)
        val exo = engine.exo
        for (i in 0 until exo.rendererCount) if (exo.getRendererType(i) == C.TRACK_TYPE_VIDEO) {
            exo.createMessage(exo.getRenderer(i))
                .setType(androidx.media3.exoplayer.Renderer.MSG_SET_VIDEO_OUTPUT_RESOLUTION)
                .setPayload(androidx.media3.common.util.Size(width, height))
                .send()
        }
    }

    private fun screenSize() = android.graphics.Point().also {
        @Suppress("DEPRECATION")
        windowManager.defaultDisplay.getRealSize(it)
    }

    private fun addEnhanceEffect(engine: ExoEngine) {
        exoEnhanceStatus = null
        enhanceStarting = false
        // Without shaders the player is left exactly as it was: no effects, no extra GPU work.
        if (enhance.shaders.isEmpty() || enhanceFailed) return
        val screen = screenSize()
        val effect = AnimeShaderEffect.create(enhance.shaders, maxOf(screen.x, screen.y), minOf(screen.x, screen.y)) { status ->
            handler.post {
                if (player === engine) {
                    exoEnhanceStatus = status
                    enhanceStarting = false
                    enhanceSheet?.setTitle(enhanceTitle())
                }
            }
        } ?: return
        engine.exo.setVideoEffects(listOf(effect))
        engine.hasEffects = true
        enhanceStarting = true
    }

    /** e.g. "Anime4K · 720p → 1440p · Sharpen". */
    private fun enhanceTitle(): String {
        val status = enhanceStatus()
        val parts = mutableListOf(getString(R.string.phone_player_menu_enhance))
        when {
            !enhance.upscale && !enhance.sharpen -> parts += getString(R.string.phone_player_enhance_off)
            !enhance.anime -> parts += getString(R.string.phone_player_enhance_not_anime)
            status == null && enhanceStarting -> parts += getString(R.string.phone_player_loading)
            status == null -> parts += getString(R.string.phone_player_enhance_not_active)
            else -> {
                if (status.upscaledTo > status.upscaledFrom) parts += "${status.upscaledFrom}p → ${status.upscaledTo}p"
                if (status.sharpen) parts += getString(R.string.phone_player_enhance_sharpen)
            }
        }
        return parts.joinToString(" · ")
    }

    internal fun showEnhanceMenu() {
        handler.removeCallbacks(hideRunnable)
        val sheet = PhonePlayerSheet(this).setTitle(enhanceTitle()).setLoadingRows()
        val rows = mutableListOf(
            PhonePlayerSheet.SheetRow(getString(R.string.phone_player_enhance_upscale),
                getString(R.string.phone_player_enhance_upscale_detail), enhance.upscale) {
                enhance.upscale = !enhance.upscale; enhanceChanged()
            },
            PhonePlayerSheet.SheetRow(getString(R.string.phone_player_enhance_lines),
                getString(R.string.phone_player_enhance_lines_detail), enhance.sharpen) {
                enhance.sharpen = !enhance.sharpen; enhanceChanged()
            },
        )
        if (enhance.sharpen) for ((mode, label) in listOf(
            "performance" to R.string.phone_player_enhance_performance,
            "balanced" to R.string.phone_player_enhance_balanced,
            "quality" to R.string.phone_player_enhance_quality,
        )) rows += PhonePlayerSheet.SheetRow(getString(label), selected = mode == enhance.mode) {
            enhance.mode = mode; enhanceChanged()
        }
        sheet.fillRows(rows)
        enhanceSheet = sheet
        sheet.setOnDismissListener {
            if (enhanceSheet === sheet) enhanceSheet = null
            bumpControls()
        }.showForPlayer()
    }

    /** Saves the switches; Dart answers with the shader files to run. */
    private fun enhanceChanged() {
        PhonePlayerBridge.channel?.invokeMethod("setAnimeEnhance", mapOf(
            "sessionId" to sessionId, "upscale" to enhance.upscale,
            "sharpen" to enhance.sharpen, "mode" to enhance.mode,
        ), object : io.flutter.plugin.common.MethodChannel.Result {
            override fun success(result: Any?) {
                val shaders = result as? String ?: return
                if (!uiAlive() || shaders == enhance.shaders) return
                enhance.shaders = shaders
                applyEnhance()
            }
            override fun error(code: String, message: String?, details: Any?) {}
            override fun notImplemented() {}
        })
        showEnhanceMenu()
    }

    protected open fun switchDecoder(mode: String): Boolean {
        val previous = player ?: return false
        val item = previous.currentMediaItem ?: return false
        val factory = currentSourceFactory ?: return false
        if (switching || failoverInFlight || engineFallbackRequested) return false
        val position = previous.currentPosition
        val playing = previous.playWhenReady
        val source = factory.createMediaSource(item)
        decoderOverride = mode
        val replacement = (replaceDecoderPlayer(mode) as ExoEngine).exo
        replacement.setMediaSource(source, position)
        replacement.playWhenReady = playing
        replacement.prepare()
        return true
    }

    /**
     * The FFmpeg (software) video renderer remembers its output surface by a JNI
     * handle. After the surface is swapped (mini player, PiP, restore) the new one
     * can carry the same handle, so it keeps drawing into the dead surface and the
     * picture stays black with no error. A fresh player forgets the old surface.
     * Hardware decode isn't affected. Waits a moment so the swap has settled.
     */
    internal val refreshSoftwareSurface = Runnable {
        if (isFinishing || isDestroyed) return@Runnable
        if ((decoderOverride ?: defaultDecoderMode) == "sw") switchDecoder("sw")
    }

    internal fun scheduleSoftwareSurfaceRefresh() {
        handler.removeCallbacks(refreshSoftwareSurface)
        handler.postDelayed(refreshSoftwareSurface, 400L)
    }

    protected open fun replaceDecoderPlayer(mode: String): VideoEngine {
        val previous = checkNotNull(player)
        val target = dockView ?: playerView
        val replacement = createPlayer(mode)
        replacement.trackSelectionParameters = previous.trackSelectionParameters
        replacement.playbackParameters = previous.playbackParameters
        replacement.volume = previous.volume
        target.player = null
        previous.release()
        player = replacement
        target.player = (replacement as ExoEngine).exo
        return replacement
    }

    protected open val switchPlayerLabel: Int get() = R.string.phone_player_menu_switch_player

    /** User-tapped Switch Player — bypasses the auto-fallback toggle. */
    internal fun requestManualSwitch() {
        if (failoverInFlight || engineFallbackRequested) return
        val channel = PhonePlayerBridge.channel ?: return
        channel.invokeMethod("tryOtherPlayer", mapOf(
            "sessionId" to sessionId, "index" to currentIndex, "url" to currentUrl,
            "positionMs" to (player?.currentPosition ?: 0L), "manual" to true,
        ), object : io.flutter.plugin.common.MethodChannel.Result {
            override fun success(result: Any?) {
                if (result == true) { engineFallbackRequested = true; finish() }
            }
            override fun error(code: String, message: String?, details: Any?) {}
            override fun notImplemented() {}
        })
    }

    internal fun showInfo() {
        handler.removeCallbacks(hideRunnable)
        val p = player
        val pos = p?.currentPosition ?: 0L
        val dur = p?.duration ?: 0L
        val speed = p?.playbackParameters?.speed
            ?: intent.getFloatExtra(PhonePlayerIntent.EXTRA_SPEED, 1f)
        val mirrorLabel = mirrors.firstOrNull { it["url"] == currentUrl }
            ?.get("label") as? String
        val source = if (!mirrorLabel.isNullOrBlank()) {
            mirrorLabel
        } else {
            runCatching { android.net.Uri.parse(currentUrl).host ?: currentUrl }
                .getOrDefault(currentUrl)
        }
        val message = listOf(
            titleText.text.toString(),
            episodeLine,
            "${fmt(pos)} / ${fmt(dur)}",
            source,
            "${speed}x",
        ).filter { it.isNotEmpty() }.joinToString("\n")
        PhonePlayerSheet(this)
            .setTitle(getString(R.string.phone_player_title_playback_info))
            .setMessage(message)
            .setPositiveButton(android.R.string.ok, null)
            .setOnDismissListener { bumpControls() }
            .showForPlayer()
    }

    internal fun updateKeepScreenOn() {
        val active = player?.let {
            it.isPlaying || it.playbackState == Player.STATE_BUFFERING
        } == true
        if (keepScreenOn && active) {
            window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        } else {
            window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        }
    }

    /** Activity-only event: it never writes history or changes the player. */
    internal fun sendDiscordPresence() {
        val p = player ?: return
        if (reported || !playbackStarted || p.duration <= 0) return
        PhonePlayerBridge.channel?.invokeMethod(
            "discordPresence",
            mapOf(
                "index" to loadedEpisodeIndex,
                "sessionId" to sessionId,
                "positionMs" to p.currentPosition.coerceAtLeast(0L),
                "durationMs" to p.duration,
                "playing" to (p.playWhenReady && p.playbackState != Player.STATE_ENDED),
                "actualPlaying" to p.isPlaying,
                "completed" to (p.playbackState == Player.STATE_ENDED),
            ),
        )
    }

    /** [periodic] saves are frequent, so Dart keeps them off the cloud. */
    internal fun sendProgress(periodic: Boolean = false) {
        val p = player ?: return
        // Not gated on duration: some streams never report one, and resume
        // still has to work for them.
        if (!playbackStarted || liveStream) return
        PhonePlayerBridge.channel?.invokeMethod(
            "saveProgress",
            mapOf(
                "index" to loadedEpisodeIndex,
                "positionMs" to p.currentPosition.coerceAtLeast(0L),
                "durationMs" to p.duration.coerceAtLeast(0L),
                "ended" to (p.playbackState == Player.STATE_ENDED),
                "periodic" to periodic,
            ),
        )
    }

    internal fun togglePlay() {
        val p = player ?: return
        when {
            p.playbackState == Player.STATE_ENDED -> {
                p.seekToDefaultPosition()
                p.play()
            }
            p.playWhenReady -> p.pause()
            else -> p.play()
        }
        syncPlayIcon()
        bumpControls()
    }

    internal fun seekBy(deltaMs: Long) {
        val p = player ?: return
        p.seekTo((p.currentPosition + deltaMs).coerceAtLeast(0L))
        bumpControls()
    }

    // ── Gesture overlays + handling (MPV parity, Views only) ──────────────

    /** Pill, time bubble and double-tap labels. Built in code so no layout
     * file changes; all translucent dark like the chrome scrims. */
    internal fun createGestureOverlays() {
        val root = findViewById<ViewGroup>(R.id.player_root)
        val density = resources.displayMetrics.density
        fun pill(): android.graphics.drawable.GradientDrawable =
            android.graphics.drawable.GradientDrawable().apply {
                shape = android.graphics.drawable.GradientDrawable.RECTANGLE
                cornerRadius = 20f * density
                setColor(0xCC0B0B0FL.toInt())
            }

        val pullColors = ColorStateList(
            arrayOf(intArrayOf(android.R.attr.state_selected), intArrayOf()),
            intArrayOf(
                intent.getIntExtra(PhonePlayerIntent.EXTRA_ACCENT, getColor(R.color.phone_player_accent)),
                android.graphics.Color.WHITE,
            ),
        )
        rotationPullArrow = TextView(this).apply {
            setTextColor(pullColors)
            textSize = 16f
        }
        rotationPullProgress = ProgressBar(this, null, android.R.attr.progressBarStyleHorizontal).apply {
            max = 100
            progressTintList = pullColors
            progressBackgroundTintList = ColorStateList.valueOf(0x40FFFFFF)
        }
        rotationPullHint = LinearLayout(this).apply {
            gravity = Gravity.CENTER_VERTICAL
            background = pill()
            setPadding(dp(10), dp(6), dp(10), dp(6))
            visibility = View.GONE
            addView(rotationPullArrow)
            addView(rotationPullProgress, LinearLayout.LayoutParams(dp(48), dp(3)).apply {
                marginStart = dp(6)
            })
        }
        root.addView(rotationPullHint, FrameLayout.LayoutParams(
            ViewGroup.LayoutParams.WRAP_CONTENT,
            ViewGroup.LayoutParams.WRAP_CONTENT,
            Gravity.TOP or Gravity.CENTER_HORIZONTAL,
        ).apply { topMargin = dp(16) })

        hudPill =
            LinearLayout(this).apply {
                orientation = LinearLayout.VERTICAL
                gravity = Gravity.CENTER_HORIZONTAL
                // Same breathing room around the rail as the mpv player.
                setPadding((12 * density).toInt(), (14 * density).toInt(), (12 * density).toInt(), (14 * density).toInt())
                visibility = View.GONE
            }
        hudLabel =
            TextView(this).apply {
                setTextColor(0xFFFFFFFFL.toInt())
                textSize = 12.5f
                typeface = android.graphics.Typeface.create("sans-serif-medium", android.graphics.Typeface.NORMAL)
                setShadowLayer(8f * density, 0f, 0f, 0xCC000000L.toInt())
            }
        hudBar =
            HudRailView(this, 0xFFFF4D57L.toInt()).apply {
                layoutParams =
                    LinearLayout.LayoutParams((6 * density).toInt(), (118 * density).toInt()).apply {
                        topMargin = (10 * density).toInt()
                        bottomMargin = (10 * density).toInt()
                    }
            }
        hudIcon =
            android.widget.ImageView(this).apply {
                layoutParams = LinearLayout.LayoutParams((20 * density).toInt(), (20 * density).toInt())
                setColorFilter(0xFFFFFFFFL.toInt())
            }
        hudPill.addView(hudLabel)
        hudPill.addView(hudBar)
        hudPill.addView(hudIcon)
        root.addView(
            hudPill,
            FrameLayout.LayoutParams(
                ViewGroup.LayoutParams.WRAP_CONTENT,
                ViewGroup.LayoutParams.WRAP_CONTENT,
                Gravity.CENTER_VERTICAL or Gravity.END,
            ),
        )

        seekBubble =
            TextView(this).apply {
                setTextColor(0xFFF9F4F5L.toInt())
                textSize = 14f
                typeface = android.graphics.Typeface.MONOSPACE
                background = pill()
                setPadding(
                    (14 * density).toInt(),
                    (8 * density).toInt(),
                    (14 * density).toInt(),
                    (8 * density).toInt(),
                )
                visibility = View.GONE
            }
        root.addView(
            seekBubble,
            FrameLayout.LayoutParams(
                ViewGroup.LayoutParams.WRAP_CONTENT,
                ViewGroup.LayoutParams.WRAP_CONTENT,
                Gravity.TOP or Gravity.CENTER_HORIZONTAL,
            ).apply { topMargin = (72 * density).toInt() },
        )

        holdSpeedBadge = TextView(this).apply {
            text = "2×"
            setTextColor(android.graphics.Color.WHITE)
            textSize = 13.5f
            typeface = android.graphics.Typeface.create("sans-serif-medium", 0)
            gravity = Gravity.CENTER_VERTICAL
            background = pill().apply {
                cornerRadius = dp(13).toFloat()
                setColor(0x80000000.toInt())
            }
            setPaddingRelative(dp(10), dp(6), dp(12), dp(6))
            val icon = getDrawable(R.drawable.ic_seek_forward)?.apply {
                setBounds(0, 0, dp(18), dp(18))
            }
            setCompoundDrawablesRelative(icon, null, null, null)
            compoundDrawablePadding = dp(5)
            visibility = View.GONE
        }
        root.addView(
            holdSpeedBadge,
            FrameLayout.LayoutParams(
                ViewGroup.LayoutParams.WRAP_CONTENT,
                ViewGroup.LayoutParams.WRAP_CONTENT,
                Gravity.TOP or Gravity.CENTER_HORIZONTAL,
            ).apply { topMargin = dp(12) },
        )

        fun seekLabel(): TextView =
            TextView(this).apply {
                setTextColor(0xFFFFFFFFL.toInt())
                textSize = 22f
                typeface = android.graphics.Typeface.DEFAULT_BOLD
                gravity = Gravity.CENTER
                visibility = View.GONE
            }
        dblLeft = seekLabel()
        dblRight = seekLabel()
        root.addView(
            dblLeft,
            FrameLayout.LayoutParams(
                ViewGroup.LayoutParams.WRAP_CONTENT,
                ViewGroup.LayoutParams.WRAP_CONTENT,
                Gravity.CENTER_VERTICAL or Gravity.START,
            ).apply { marginStart = (64 * density).toInt() },
        )
        root.addView(
            dblRight,
            FrameLayout.LayoutParams(
                ViewGroup.LayoutParams.WRAP_CONTENT,
                ViewGroup.LayoutParams.WRAP_CONTENT,
                Gravity.CENTER_VERTICAL or Gravity.END,
            ).apply { marginEnd = (64 * density).toInt() },
        )
    }

    /** Routes a touch to swipe/pinch handling, falling back to the tap
     * detector only while no custom gesture owns the stream. */
    internal fun handlePlayerTouch(
        v: View,
        ev: MotionEvent,
        taps: android.view.GestureDetector,
    ) {
        // The card is on its way into the app's mini player; leave it alone.
        if (pendingHostFront != null) return
        val action = ev.actionMasked
        val holding = speedBeforeHold != null
        when (action) {
            MotionEvent.ACTION_DOWN -> {
                singleFingerRotation = true
                downX = ev.x
                downY = ev.y
                rotationDownX = ev.rawX
                rotationDownY = ev.rawY
                pullLastY = ev.rawY
                pullLastTime = ev.eventTime
                pullVelocity = 0f
            }
            MotionEvent.ACTION_POINTER_DOWN -> {
                singleFingerRotation = false
                restoreSpeedAfterHold()
                if (minimizeP > 0f) settleMinimize(false) else resetRotationPull()
            }
            MotionEvent.ACTION_CANCEL -> {
                restoreSpeedAfterHold()
                if (minimizeP > 0f) settleMinimize(false) else resetRotationPull()
            }
            MotionEvent.ACTION_UP -> restoreSpeedAfterHold()
        }
        val rotationY = ev.rawY - rotationDownY
        val rotationX = kotlin.math.abs(ev.rawX - rotationDownX)
        if (action == MotionEvent.ACTION_MOVE && ev.eventTime > pullLastTime) {
            val speed = (ev.rawY - pullLastY) * 1000f / (ev.eventTime - pullLastTime)
            pullVelocity = pullVelocity * .5f + speed * .5f
            pullLastY = ev.rawY
            pullLastTime = ev.eventTime
        }
        if (isPortraitCard() || (holding && action != MotionEvent.ACTION_POINTER_DOWN)) {
            taps.onTouchEvent(ev)
            val up = -rotationY
            val pullingUp = singleFingerRotation && !holding && up > rotationX
            val pullingDown = isPortraitCard() && singleFingerRotation && !holding &&
                rotationY > rotationX && canMinimize()
            if (action == MotionEvent.ACTION_MOVE && !holding) {
                if (pullingDown && rotationY >= dp(12)) {
                    // The whole page follows the finger toward the mini player.
                    minimizeAnimator?.cancel()
                    applyMinimize((rotationY / minimizeTravel()).coerceIn(0f, 1f))
                } else {
                    if (minimizeP > 0f) resetMinimize()
                    if (pullingUp && up >= dp(12)) updateRotationPull(v, rotationY)
                    else resetRotationPull()
                }
            }
            if (action == MotionEvent.ACTION_UP && !holding) {
                val fullscreen = pullingUp && up >= dp(ROTATION_PULL_DISTANCE_DP)
                val morphing = minimizeP > 0f
                // Past a quarter of the way or flicked down finishes the move;
                // flicking back up cancels even a long pull.
                val flick = dp(800)
                val commit = pullingDown && morphing &&
                    (pullVelocity > flick || (pullVelocity > -flick && minimizeP >= .25f))
                if (morphing) settleMinimize(commit) else resetRotationPull(animate = !fullscreen)
                when {
                    fullscreen -> toggleRotation()
                    morphing -> Unit
                    else -> v.performClick()
                }
            }
            return
        }
        // Let the detector see the move or second finger that claims the gesture,
        // so it cancels the pending long press before swipe or pinch takes over.
        if (action == MotionEvent.ACTION_CANCEL ||
            (!pinchActive && gestureMode == 0 &&
                (pinchEndAt == 0L || android.os.SystemClock.uptimeMillis() - pinchEndAt > 300L))
        ) {
            taps.onTouchEvent(ev)
        }
        when (action) {
            MotionEvent.ACTION_DOWN -> {
                pointers.clear()
                pointers[ev.getPointerId(0)] = ev.x to ev.y
                gestureMode = 0
            }
            MotionEvent.ACTION_POINTER_DOWN -> {
                pointers[ev.getPointerId(ev.actionIndex)] = ev.getX(ev.actionIndex) to ev.getY(ev.actionIndex)
                if (pointers.size == 2) startPinch()
            }
            MotionEvent.ACTION_MOVE -> {
                val id = ev.getPointerId(0)
                if (pointers.containsKey(id)) pointers[id] = ev.x to ev.y
                for (i in 1 until ev.pointerCount) {
                    pointers[ev.getPointerId(i)] = ev.getX(i) to ev.getY(i)
                }
                if (pinchActive && pointers.size >= 2) {
                    updatePinch()
                } else if (gestureMode == 0 && pointers.size == 1) {
                    val dx = ev.x - downX
                    val dy = ev.y - downY
                    val slop = 24f * resources.displayMetrics.density
                    val adx = kotlin.math.abs(dx)
                    val ady = kotlin.math.abs(dy)
                    // A swipe has to be clearly along one axis (and a vertical one
                    // has to travel a little way) before it takes over, so a
                    // sloppy diagonal thumb move does neither.
                    val horizontal = adx > slop && adx > ady * PhoneGestureMath.DOMINANCE_RATIO
                    val vertical = ady > kotlin.math.max(slop, vHeight() * PhoneGestureMath.VERTICAL_START_FRACTION) &&
                        ady > adx * PhoneGestureMath.DOMINANCE_RATIO
                    if (horizontal || vertical) {
                        gestureMode = PhoneGestureMath.swipeMode(
                            horizontal = horizontal,
                            rotates = singleFingerRotation &&
                                resources.configuration.orientation == Configuration.ORIENTATION_LANDSCAPE &&
                                downX >= v.width / 3f && downX <= v.width * 2 / 3f,
                            seekOn = intent.getBooleanExtra(PhonePlayerIntent.EXTRA_SWIPE_SEEK, true),
                            slideOn = intent.getBooleanExtra(PhonePlayerIntent.EXTRA_GESTURE_CONTROLS, true),
                        )
                        if (gestureMode == 1 || gestureMode == 2) {
                            // Count from where the swipe was recognised, not from the
                            // touch-down: the slop travelled to get here would otherwise
                            // show up as an instant jump in time, brightness or volume.
                            val startX = downX
                            downX = ev.x
                            downY = ev.y
                            if (gestureMode == 1) startHSeek() else startVSlide(startX)
                        }
                    }
                } else if (gestureMode == 1) {
                    updateHSeek(ev.x)
                } else if (gestureMode == 2) {
                    updateVSlide(ev.y)
                }
                if (gestureMode == 3 && singleFingerRotation && rotationY > rotationX) {
                    updateRotationPull(v, rotationY)
                } else if (gestureMode == 3) {
                    resetRotationPull()
                }
            }
            MotionEvent.ACTION_POINTER_UP -> {
                pointers.remove(ev.getPointerId(ev.actionIndex))
                if (pinchActive && pointers.size < 2) endPinch()
                // The remaining finger starts fresh so its drift can't inherit
                // the pinch's travel as a swipe.
                if (pointers.size == 1) {
                    val (_, p) = pointers.entries.first()
                    downX = p.first
                    downY = p.second
                    gestureMode = 0
                }
            }
            MotionEvent.ACTION_UP, MotionEvent.ACTION_CANCEL -> {
                if (gestureMode == 1 && ev.actionMasked == MotionEvent.ACTION_UP) commitHSeek()
                if (gestureMode == 2) endVSlide()
                val returnToPortrait = gestureMode == 3 && singleFingerRotation &&
                    action == MotionEvent.ACTION_UP && rotationY >= dp(ROTATION_PULL_DISTANCE_DP) &&
                    rotationY > rotationX
                if (gestureMode == 3 && action == MotionEvent.ACTION_UP) {
                    resetRotationPull(animate = !returnToPortrait)
                }
                if (pinchActive) endPinch()
                pointers.clear()
                gestureMode = 0
                // Only a real release is a "click"; firing on every ACTION_MOVE
                // spams TalkBack with a click event per drag sample.
                if (returnToPortrait) showWatchPage()
                else if (action == MotionEvent.ACTION_UP) v.performClick()
            }
        }
    }

    internal fun rotationMotionEnabled() = Build.VERSION.SDK_INT < Build.VERSION_CODES.O ||
        android.animation.ValueAnimator.areAnimatorsEnabled()

    internal fun updateRotationPull(video: View, distance: Float) {
        val progress = (kotlin.math.abs(distance) * 100 / dp(ROTATION_PULL_DISTANCE_DP)).toInt().coerceAtMost(100)
        video.animate().cancel()
        video.translationY = if (rotationMotionEnabled())
            (distance * .5f).coerceIn(-dp(36).toFloat(), dp(36).toFloat()) else 0f
        rotationPullArrow.text = if (distance < 0) "↑" else "↓"
        rotationPullArrow.isSelected = progress == 100
        rotationPullProgress.isSelected = progress == 100
        rotationPullProgress.progress = progress
        rotationPullHint.visibility = View.VISIBLE
    }

    internal fun resetRotationPull(animate: Boolean = true) {
        if (!::rotationPullHint.isInitialized) return
        val video = findViewById<View>(R.id.player_root)
        if (animate && rotationPullHint.visibility != View.VISIBLE) return
        rotationPullHint.visibility = View.GONE
        video.animate().cancel()
        if (animate && rotationMotionEnabled() && video.translationY != 0f) {
            video.animate().translationY(0f).setDuration(160).start()
        } else {
            video.translationY = 0f
        }
    }

    // ── Drag the watch page into the mini player ─────────────────────────
    // Same morph as the Flutter watch page: p is 0 (full page) → 1 (video in
    // the mini player's spot). The video travels and shrinks, the info fades,
    // and the page's black dissolves so the app behind shows through.

    internal var minimizeP = 0f
    internal var minimizeAnimator: ValueAnimator? = null
    internal var morphBackdrop: android.graphics.drawable.Drawable? = null
    internal var morphRadius = 0f

    /** Corner radius the portrait card has at rest; the drag starts from it. */
    internal var cardRadiusPx = 0f
    internal var morphClipInstalled = false

    /**
     * The video's resting clip: rounded at [cardRadiusPx] on the portrait card,
     * none otherwise. Set explicitly (not left to the background drawable) and
     * put back after every drag, so the card keeps its corners at rest.
     */
    internal fun restoreCardClip(video: View) {
        morphClipInstalled = false
        val radius = cardRadiusPx
        if (radius > 0f) {
            video.outlineProvider = object : ViewOutlineProvider() {
                override fun getOutline(view: View, outline: android.graphics.Outline) {
                    outline.setRoundRect(0, 0, view.width, view.height, radius)
                }
            }
            video.clipToOutline = true
        } else {
            video.outlineProvider = ViewOutlineProvider.BACKGROUND
            video.clipToOutline = false
        }
        video.invalidateOutline()
    }

    /** Mirrors defaultDockRect() in in_app_mini_player.dart. The mini player lives
     * in the app's window, which can be shorter than the screen (it stops above
     * the navigation bar), so its area is measured from that window. */
    internal fun dockRectPx(): android.graphics.RectF {
        val decor = window.decorView
        val d = resources.displayMetrics.density
        val bars = androidx.core.view.ViewCompat.getRootWindowInsets(decor)
            ?.getInsets(androidx.core.view.WindowInsetsCompat.Type.systemBars())
        val hostView = PhonePlayerBridge.dockHost()?.findViewById<View>(android.R.id.content)
            ?.takeIf { it.width > 0 && it.height > 0 }
        val origin = IntArray(2)
        hostView?.getLocationOnScreen(origin)
        val winW = hostView?.width ?: decor.width
        val winH = hostView?.height ?: decor.height
        // Only the app window's own bars count; the player may hide the nav bar.
        val barsLeft = if (hostView != null) 0 else bars?.left ?: 0
        val barsRight = if (hostView != null) 0 else bars?.right ?: 0
        val barsBottom = if (hostView != null) 0 else bars?.bottom ?: 0
        val left = maxOf(barsLeft.toFloat(), 12 * d)
        val top = 12 * d
        val right = maxOf(barsRight.toFloat(), 12 * d)
        val bottom = maxOf(barsBottom.toFloat(), 96 * d)
        val areaW = winW - left - right
        val areaH = winH - top - bottom
        val width = minOf(216 * d, minOf(360 * d, minOf(areaW, areaH * 16 / 9)))
        val rtl = decor.layoutDirection == View.LAYOUT_DIRECTION_RTL
        val x = origin[0] + left + if (rtl) 0f else areaW - width
        val y = origin[1] + top + areaH - width * 9 / 16
        return android.graphics.RectF(x, y, x + width, y + width * 9 / 16)
    }

    /** Where the video's parent sits on screen; the dock rect is in screen coordinates. */
    internal fun parentOrigin(): IntArray {
        val origin = IntArray(2)
        (findViewById<View>(R.id.player_root).parent as? View)?.getLocationOnScreen(origin)
        return origin
    }

    internal fun minimizeTravel(): Float {
        val video = findViewById<View>(R.id.player_root)
        return maxOf(1f, dockRectPx().top - parentOrigin()[1] - video.top)
    }

    internal fun applyMinimize(p: Float) {
        if (p <= 0f) { resetMinimize(); return }
        val video = findViewById<View>(R.id.player_root)
        val page = findViewById<View>(R.id.watch_root)
        if (!minimizeAnnounced) {
            minimizeAnnounced = true
            PhonePlayerBridge.channel?.invokeMethod("minimizeStart", mapOf("sessionId" to sessionId))
        }
        if (morphBackdrop == null) {
            morphBackdrop = page.background
            // Only while moving does the app behind need to show through.
            // A plain transparent colour draws nothing, so some phones (OnePlus) keep
            // every old frame of the shrinking card as a trail. CLEAR wipes it.
            window.setBackgroundDrawable(object : android.graphics.drawable.Drawable() {
                override fun draw(canvas: android.graphics.Canvas) {
                    canvas.drawColor(android.graphics.Color.TRANSPARENT, android.graphics.PorterDuff.Mode.CLEAR)
                }
                override fun setAlpha(alpha: Int) {}
                override fun setColorFilter(cf: android.graphics.ColorFilter?) {}
                @Deprecated("Deprecated in Java")
                override fun getOpacity() = android.graphics.PixelFormat.TRANSPARENT
            })
        }
        minimizeP = p
        val dock = dockRectPx()
        val origin = parentOrigin()
        dock.offset(-origin[0].toFloat(), -origin[1].toFloat())
        val end = dock.width() / video.width
        val scale = 1f + (end - 1f) * p
        video.pivotX = 0f
        video.pivotY = 0f
        video.scaleX = scale
        video.scaleY = scale
        video.translationX = (video.left + (dock.left - video.left) * p) - video.left
        video.translationY = (video.top + (dock.top - video.top) * p) - video.top
        // Corners ease from the card's own radius to the mini player's 16dp.
        // Counted in on-screen size, then divided by the scale the view is
        // drawn at, so the first touch doesn't snap them square.
        val screenRadius = cardRadiusPx + (16 * resources.displayMetrics.density - cardRadiusPx) * p
        morphRadius = screenRadius / scale
        if (!morphClipInstalled) {
            morphClipInstalled = true
            video.outlineProvider = object : ViewOutlineProvider() {
                override fun getOutline(view: View, outline: android.graphics.Outline) {
                    outline.setRoundRect(0, 0, view.width, view.height, morphRadius)
                }
            }
            video.clipToOutline = true
        }
        video.invalidateOutline()
        page.setBackgroundColor(android.graphics.Color.argb(((1f - p) * 255).toInt(), 0, 0, 0))
        watchInfo?.let {
            it.animate().cancel()
            it.alpha = (1f - p * 3f).coerceIn(0f, 1f)
            it.translationY = p * dp(80)
        }
        // Captions don't shrink with the card, so they fade out early instead.
        playerView.subtitleView?.alpha = (1f - p * 3f).coerceIn(0f, 1f)
    }

    internal var minimizeAnnounced = false

    internal fun resetMinimize() {
        if (minimizeAnnounced) {
            minimizeAnnounced = false
            // Only a move that was given up; a finished one is announced by playerDocked.
            if (!docked) {
                PhonePlayerBridge.channel?.invokeMethod("minimizeCancel", mapOf("sessionId" to sessionId))
            }
        }
        minimizeAnimator?.cancel()
        minimizeAnimator = null
        minimizeP = 0f
        val video = findViewById<View>(R.id.player_root) ?: return
        video.translationX = 0f
        video.translationY = 0f
        video.scaleX = 1f
        video.scaleY = 1f
        restoreCardClip(video)
        morphBackdrop?.let { findViewById<View>(R.id.watch_root)?.background = it }
        if (morphBackdrop != null) {
            window.setBackgroundDrawable(android.graphics.drawable.ColorDrawable(android.graphics.Color.BLACK))
        }
        morphBackdrop = null
        dockFreeze?.let { (it.parent as? ViewGroup)?.removeView(it) }
        dockFreeze = null
        watchInfo?.let { it.alpha = 1f; it.translationY = 0f }
        playerView.subtitleView?.alpha = 1f
    }

    /** Finishes the move into the mini player ([commit]) or springs back. */
    internal fun settleMinimize(commit: Boolean) {
        minimizeAnimator?.cancel()
        val from = minimizeP
        val to = if (commit) 1f else 0f
        if (!rotationMotionEnabled()) {
            if (commit) applyMinimize(1f)
            finishMinimize(commit)
            return
        }
        var cancelled = false
        minimizeAnimator = ValueAnimator.ofFloat(from, to).apply {
            duration = (120 + 260 * kotlin.math.abs(to - from)).toLong()
            interpolator = DecelerateInterpolator(1.6f)
            addUpdateListener { applyMinimize((it.animatedValue as Float).coerceAtLeast(0.0001f)) }
            addListener(object : android.animation.AnimatorListenerAdapter() {
                override fun onAnimationCancel(animation: android.animation.Animator) { cancelled = true }
                override fun onAnimationEnd(animation: android.animation.Animator) {
                    if (!cancelled) finishMinimize(commit)
                }
            })
            start()
        }
    }

    internal fun finishMinimize(commit: Boolean) {
        // The card stays in the dock's spot until the app takes over; if the
        // hand-over is refused it returns to the full page.
        if (!commit || !minimizeToApp(morphed = true)) resetMinimize()
    }

    /** The portrait watch page can morph; fullscreen and no-animation can't. */
    internal fun canMorph() = isPortraitCard() && rotationMotionEnabled()

    /** Back chevron / back press: the same move, without a finger. */
    internal fun minimizeWithMorph(): Boolean {
        if (glassStyle) glassBackdrop.stop()
        if (!canMinimize()) return false
        if (!canMorph() || minimizeP > 0f) return minimizeToApp()
        applyMinimize(0.0001f)
        settleMinimize(true)
        return true
    }

    internal fun restoreSpeedAfterHold() {
        val previous = speedBeforeHold ?: return
        speedBeforeHold = null
        player?.playbackParameters = previous
        holdSpeedBadge.visibility = View.GONE
    }

    /** Accumulating double-tap label, Dantotsu-style: "-20s", "+30s". */
    internal fun flashSeekLabel(dir: Int) {
        if (dir < 0) {
            dblAccumL -= seekMs
            dblLeft.text = "-${dblAccumL / 1000}s"
            dblLeft.visibility = View.VISIBLE
            dblLeft.alpha = 1f
        } else {
            dblAccumR += seekMs
            dblRight.text = "+${dblAccumR / 1000}s"
            dblRight.visibility = View.VISIBLE
            dblRight.alpha = 1f
        }
        handler.removeCallbacks(resetDbl)
        handler.postDelayed(resetDbl, 800L)
    }

    // ── Horizontal scrub: full width maps to a minute or a few (PhoneGestureMath) ──
    internal fun startHSeek() {
        val p = player ?: return
        if (p.duration <= 0 || liveStream) {
            gestureMode = 0
            return
        }
        hSeekBase = p.currentPosition
        hSeekTarget = hSeekBase
        handler.removeCallbacks(hideHud)
        updateSeekBubble()
    }

    internal fun updateHSeek(x: Float) {
        val p = player ?: return
        val d = p.duration
        if (d <= 0) return
        hSeekTarget = PhoneGestureMath.scrubTargetMs(hSeekBase, x - downX, vWidth(), d)
        updateSeekBubble()
    }

    internal fun updateSeekBubble() {
        val delta = (hSeekTarget - hSeekBase) / 1000
        val sign = if (delta >= 0) "+" else "-"
        seekBubble.text = "${fmt(hSeekTarget)}  ($sign${kotlin.math.abs(delta)}s)"
        seekBubble.visibility = View.VISIBLE
    }

    internal fun commitHSeek() {
        player?.seekTo(hSeekTarget)
        seekBubble.visibility = View.GONE
        bumpControls()
    }

    // ── Vertical slide: left = brightness, right = volume (MX-style) ───────
    internal fun startVSlide(x: Float) {
        val w = vWidth()
        if (w <= 0) {
            gestureMode = 0
            return
        }
        vIsBrightness = x < w / 2f
        // The rail goes on the side away from the finger: brightness (swiped on
        // the left) shows on the right, volume (swiped on the right) on the left.
        // Placed like the mpv player's rail: 88% of the way from the centre to the
        // edge, which leaves 6% of the free width between the rail and the edge.
        val hudLp = hudPill.layoutParams as FrameLayout.LayoutParams
        hudLp.gravity = Gravity.CENTER_VERTICAL or (if (vIsBrightness) Gravity.END else Gravity.START)
        val edge = (0.06f * (w - dp(62))).toInt().coerceAtLeast(dp(16))
        hudLp.marginStart = edge
        hudLp.marginEnd = edge
        // Start/end margins only take effect once the params are set again (a
        // plain requestLayout kept the first swipe at the edge), so set the left
        // and right ones directly and hand the params back to the view.
        hudLp.leftMargin = edge
        hudLp.rightMargin = edge
        hudPill.layoutParams = hudLp
        lastHudPct = -1
        vStart =
            if (vIsBrightness) {
                val attr = window.attributes.screenBrightness
                if (attr >= 0) attr else systemBrightness()
            } else {
                val audio = getSystemService(AUDIO_SERVICE) as AudioManager
                audio.getStreamVolume(AudioManager.STREAM_MUSIC).toFloat() /
                    audio.getStreamMaxVolume(AudioManager.STREAM_MUSIC).coerceAtLeast(1)
            }
        handler.removeCallbacks(hideHud)
    }

    internal fun systemBrightness(): Float =
        runCatching {
            Settings.System.getInt(contentResolver, Settings.System.SCREEN_BRIGHTNESS) / 255f
        }.getOrDefault(0.5f)

    internal fun updateVSlide(y: Float) {
        val h = vHeight()
        if (h <= 0) return
        // Drag up raises the value; the whole height spans the full range, so
        // each step of the finger is a small, controllable change.
        val v = PhoneGestureMath.slideValue(vStart, downY - y, h)
        if (vIsBrightness) {
            val lp = window.attributes
            lp.screenBrightness = v
            window.attributes = lp
        } else {
            val audio = getSystemService(AUDIO_SERVICE) as AudioManager
            audio.setStreamVolume(
                AudioManager.STREAM_MUSIC,
                kotlin.math.max(0, Math.round(v * audio.getStreamMaxVolume(AudioManager.STREAM_MUSIC))),
                0, // no OS volume popup; the HUD below says it instead
            )
        }
        val pct = Math.round(v * 100)
        hudLabel.text = "$pct%"
        hudBar.progress = pct
        hudIcon.setImageResource(
            when {
                vIsBrightness -> R.drawable.hud_brightness
                pct == 0 -> R.drawable.hud_volume_off
                else -> R.drawable.hud_volume
            },
        )
        hudPill.visibility = View.VISIBLE
        // Haptic tick on the landmarks, like the MPV player.
        val marks = if (vIsBrightness) intArrayOf(0, 50, 100) else intArrayOf(0, 100)
        if (lastHudPct >= 0) {
            for (b in marks) {
                if ((lastHudPct - b) * (pct - b) <= 0 && lastHudPct != pct) {
                    hudPill.performHapticFeedback(HapticFeedbackConstants.CLOCK_TICK)
                    break
                }
            }
        }
        lastHudPct = pct
    }

    internal fun endVSlide() {
        handler.removeCallbacks(hideHud)
        handler.postDelayed(hideHud, 500L)
    }

    // ── Pinch-to-zoom on the TextureView ────────────────────────────────────
    internal fun resetZoom() {
        zoom = 1f
        panX = 0f
        panY = 0f
        pinchActive = false
        zoomView() ?: return
        applyZoom(null)
    }

    /** The view a pinch scales. The mpv screen returns its SurfaceView. */
    internal open fun zoomView(): View? = textureView()

    /** Applies the current [zoom]/[panX]/[panY] to the picture ([m] is that transform, null to reset). */
    internal open fun applyZoom(m: Matrix?) {
        val tex = textureView() ?: return
        tex.setTransform(m ?: Matrix())
        tex.invalidate()
    }

    /** The view ambient colours are sampled from. The mpv screen returns its SurfaceView. */
    internal open fun ambientView(): View? = textureView()

    private val pixelCopyHandler by lazy {
        android.os.Handler(android.os.HandlerThread("ambient-copy").also { it.start() }.looper)
    }

    /** A small copy of the current video frame, or null when it can't be read right now. */
    private fun grabFrame(view: View, w: Int, h: Int, reuse: android.graphics.Bitmap?): android.graphics.Bitmap? =
        when (view) {
            is TextureView -> if (reuse != null) view.getBitmap(reuse) else view.getBitmap(w, h)
            is android.view.SurfaceView -> {
                // Always a fresh bitmap: a copy that finishes late must never write into one we reuse.
                val bmp = android.graphics.Bitmap.createBitmap(w, h, android.graphics.Bitmap.Config.ARGB_8888)
                val latch = java.util.concurrent.CountDownLatch(1)
                var ok = false
                android.view.PixelCopy.request(view, bmp, { result ->
                    ok = result == android.view.PixelCopy.SUCCESS
                    latch.countDown()
                }, pixelCopyHandler)
                // Tiny copy; waits at most a moment so the UI thread is never held up.
                latch.await(50, java.util.concurrent.TimeUnit.MILLISECONDS)
                if (ok) bmp else null
            }
            else -> null
        }

    internal fun textureView(): TextureView? =
        runCatching { playerView.videoSurfaceView as? TextureView }.getOrNull()

    internal fun startPinch() {
        if (zoomView() == null) return
        // A pinch cancels any swipe in flight; the scrub never commits.
        if (gestureMode == 1) seekBubble.visibility = View.GONE
        gestureMode = 0
        val pts = pointers.values.toList()
        pinchBaseSpan = span(pts[0], pts[1])
        pinchBaseZoom = zoom
        pinchActive = pinchBaseSpan > 0f
    }

    internal fun updatePinch() {
        val tex = zoomView() ?: return
        val pts = pointers.values.toList()
        if (pts.size < 2 || pinchBaseSpan <= 0f) return
        val w = tex.width.toFloat()
        val h = tex.height.toFloat()
        if (w <= 0f || h <= 0f) return
        val newZoom = (pinchBaseZoom * span(pts[0], pts[1]) / pinchBaseSpan).coerceIn(1f, 4f)
        if (newZoom > 1f) {
            // Focal-anchored: the content point under the fingers stays put,
            // so the video grows around your grip instead of sliding away.
            // The fingers are measured from the screen's corner, the picture scales about its
            // centre: take the centre off first, or every pinch slides the picture to the right.
            val f = focal(pts[0], pts[1])
            val fx = f.first - vWidth() / 2f
            val fy = f.second - vHeight() / 2f
            val ratio = newZoom / zoom.coerceAtLeast(1f)
            panX = fx - (fx - panX) * ratio
            panY = fy - (fy - panY) * ratio
            val maxX = w * (newZoom - 1f) / 2f
            val maxY = h * (newZoom - 1f) / 2f
            panX = panX.coerceIn(-maxX, maxX)
            panY = panY.coerceIn(-maxY, maxY)
        } else {
            panX = 0f
            panY = 0f
        }
        zoom = newZoom
        val m = Matrix()
        m.postTranslate(-w / 2f, -h / 2f)
        m.postScale(zoom, zoom)
        m.postTranslate(w / 2f + panX, h / 2f + panY)
        applyZoom(m)
    }

    internal fun endPinch() {
        pinchActive = false
        pinchEndAt = android.os.SystemClock.uptimeMillis()
        if (zoom <= 1.05f) resetZoom()
        // Let a lingering finger start over instead of inheriting travel.
        if (pointers.size == 1) {
            val (_, p) = pointers.entries.first()
            downX = p.first
            downY = p.second
        }
        gestureMode = 0
    }

    internal fun span(a: Pair<Float, Float>, b: Pair<Float, Float>): Float =
        kotlin.math.hypot((a.first - b.first).toDouble(), (a.second - b.second).toDouble()).toFloat()

    internal fun focal(a: Pair<Float, Float>, b: Pair<Float, Float>): Pair<Float, Float> =
        (a.first + b.first) / 2f to (a.second + b.second) / 2f

    internal fun vWidth(): Float = findViewById<View>(R.id.player_root).width.toFloat()

    internal fun vHeight(): Float = findViewById<View>(R.id.player_root).height.toFloat()

    internal fun syncPlayIcon(animate: Boolean = true) {
        val playing = player?.let { it.playWhenReady && it.playbackState != Player.STATE_ENDED } == true
        btnPlay.contentDescription = if (playing) getString(R.string.phone_player_state_pause) else getString(R.string.phone_player_state_play)
        val resource = if (glassHudActive) {
            if (playing) R.drawable.phone_player_glass_pause else R.drawable.phone_player_glass_play
        } else {
            if (playing) R.drawable.ic_pip_pause else R.drawable.ic_pip_play
        }
        if (animate && btnPlay.tag == resource) return
        btnPlay.tag = resource
        fun applyIcon() {
            if (glassHudActive || isPortraitCard()) btnPlay.setImageResource(resource)
            else btnPlay.setImageDrawable(fullscreenIcon(if (playing) "pause" else "play") ?: getDrawable(resource))
        }
        if (!animate) {
            btnPlay.animate().cancel()
            btnPlay.alpha = 1f
            applyIcon()
            return
        }
        val interpolator = android.view.animation.AnimationUtils.loadInterpolator(
            this,
            android.R.interpolator.fast_out_slow_in
        )
        btnPlay.animate().cancel()
        btnPlay.animate()
            .alpha(0f)
            .scaleX(0.7f)
            .scaleY(0.7f)
            .setDuration(120L)
            .setInterpolator(interpolator)
            .withEndAction {
                if (btnPlay.tag != resource) return@withEndAction
                applyIcon()
                btnPlay.animate()
                    .alpha(1f)
                    .scaleX(1f)
                    .scaleY(1f)
                    .setDuration(150L)
                    .setInterpolator(interpolator)
                    .start()
            }
            .start()
    }

    internal val glassBottomLayoutListener = View.OnLayoutChangeListener { _, _, _, _, _, _, _, _, _ ->
        placeGlassSegment()
    }

    internal fun placeGlassSegment() {
        if (!glassHudActive) return
        val bar = controls.findViewById<View>(R.id.bottom_bar)
        val endsAt = glassEndsAt
        val header = endsAt?.parent as? View
        val endTimeTop = if (header == null || endsAt == null) 0 else
            header.top + (if (endsAt.visibility == View.VISIBLE) endsAt.top else header.height)
        val bottom = glassBottomInset + if (controls.visibility == View.VISIBLE) {
            (bar.height - endTimeTop).coerceAtLeast(0) + dp(10)
        } else {
            dp(12)
        }
        val params = segmentButton.layoutParams as FrameLayout.LayoutParams
        if (params.marginEnd != glassSideInset || params.bottomMargin != bottom) {
            params.marginEnd = glassSideInset
            params.bottomMargin = bottom
            segmentButton.layoutParams = params
        }
    }

    internal fun updateSegmentFill() {
        segmentFill.clipBounds = android.graphics.Rect(
            0, 0, (segmentFill.width * segmentProgress / 10_000), segmentFill.height,
        )
    }

    internal fun segmentControlsVisible() = controls.visibility == View.VISIBLE && !controlsHiding

    internal fun updateSegmentButton(segment: SkipSegment?) {
        if (activeSegment != segment) {
            activeSegment = segment
            segmentTimer.cancel()
            segmentProgress = 0
            updateSegmentFill()
            if (segment != null) {
                segmentLabel.setText(segment.label)
                segmentFill.setText(segment.label)
                segmentButton.contentDescription = getString(segment.label)
            }
        }
        if (segment == null) {
            segmentButton.visibility = View.GONE
            return
        }

        val controlsVisible = segmentControlsVisible()
        if (segmentProgress < 10_000) {
            if (segmentTimer.isPaused) segmentTimer.resume()
            else if (!segmentTimer.isStarted) segmentTimer.start()
        }
        segmentButton.visibility = if (controlsVisible || segmentProgress < 10_000) {
            View.VISIBLE
        } else View.GONE

        if (glassHudActive) {
            placeGlassSegment()
            return
        }
        val params = segmentButton.layoutParams as FrameLayout.LayoutParams
        val bottom = dp(if (isPortraitCard()) 52 else if (controlsVisible) 120 else 28)
        if (params.bottomMargin != bottom) {
            params.bottomMargin = bottom
            segmentButton.layoutParams = params
        }
    }

    /**
     * Keeps the content-warnings card clear of the top bar: while the controls
     * are up it sits just under the title block; once they hide it floats up to
     * the corner. Called wherever the controls show or hide.
     */
    internal fun applyGuideMargins() {
        val params = parentalGuide.layoutParams as FrameLayout.LayoutParams
        // Lines up with the back arrow's glyph: fullscreen = 32dp bar margin + 12dp
        // icon padding; portrait card = 6dp bar margin + 7dp padding on the mini back.
        params.marginStart = dp(if (isPortraitCard()) 13 else 44)
        params.topMargin = dp(GUIDE_TOP_DP)
        parentalGuide.layoutParams = params
    }

    internal fun syncGuidePlacement(animate: Boolean = true) {
        if (!::parentalGuide.isInitialized) return
        val bar = findViewById<View>(R.id.top_bar)
        val controlsUp = controls.visibility == View.VISIBLE && !controlsHiding
        val target = if (controlsUp && bar != null && bar.height > 0) {
            (bar.bottom + dp(8) - dp(GUIDE_TOP_DP)).coerceAtLeast(0).toFloat()
        } else 0f
        guideShift?.cancel()
        if (!animate) {
            parentalGuide.translationY = target
            return
        }
        guideShift = android.animation.ObjectAnimator
            .ofFloat(parentalGuide, View.TRANSLATION_Y, target)
            .setDuration(220)
            .apply { start() }
    }

    /** Asks Dart for the content-warnings card once per episode and plays it. */
    internal fun showParentalGuide() {
        val index = currentIndex
        if (guideShownFor == index) return
        // Never over the docked mini player.
        if (docked && dockView != null) return
        guideShownFor = index
        val generation = mediaGeneration
        PhonePlayerBridge.channel?.invokeMethod(
            "parentalGuideFor",
            mapOf("sessionId" to sessionId, "index" to index),
            object : io.flutter.plugin.common.MethodChannel.Result {
                override fun success(result: Any?) {
                    if (!uiAlive() || index != currentIndex) return
                    if (generation != mediaGeneration || isInPictureInPictureMode) {
                        // Dropped (a subtitle/source switch, or PiP): ask again on the next first frame.
                        if (guideShownFor == index) guideShownFor = -1
                        return
                    }
                    val warnings = (result as? List<*>).orEmpty().mapNotNull {
                        val row = it as? Map<*, *> ?: return@mapNotNull null
                        val label = row["label"] as? String ?: return@mapNotNull null
                        val severity = row["severity"] as? String ?: return@mapNotNull null
                        label to severity
                    }
                    syncGuidePlacement(animate = false)
                    parentalGuide.show(warnings)
                }
                override fun error(code: String, message: String?, details: Any?) {}
                override fun notImplemented() {}
            },
        )
    }

    internal fun syncSkipSegments(p: VideoEngine, position: Long, duration: Long) {
        if (!playbackStarted || switching || p.playbackState != Player.STATE_READY ||
            loadedEpisodeIndex != currentIndex || loadingOverlay.visibility == View.VISIBLE
        ) {
            updateSegmentButton(null)
            return
        }
        if (!skipsRequested) {
            skipsRequested = true
            val sourceFactory = currentSourceFactory
            val index = currentIndex
            val generation = mediaGeneration
            PhonePlayerBridge.channel?.invokeMethod(
                "skipsFor",
                mapOf("sessionId" to sessionId, "index" to index, "durationMs" to duration),
                object : io.flutter.plugin.common.MethodChannel.Result {
                    override fun success(result: Any?) {
                        if (!uiAlive() || player !== p || currentSourceFactory !== sourceFactory ||
                            index != currentIndex || generation != mediaGeneration) return
                        val response = result as? Map<*, *> ?: return
                        showSegmentButton = response["manual"] == true
                        skipSegments = (response["segments"] as? List<*>).orEmpty().mapNotNull {
                            val row = it as? Map<*, *> ?: return@mapNotNull null
                            val start = (row["start"] as? Number)?.toLong() ?: return@mapNotNull null
                            val end = (row["end"] as? Number)?.toLong() ?: return@mapNotNull null
                            if (start < 0 || end <= start || end > duration) return@mapNotNull null
                            val label = when (row["type"]) {
                                "recap" -> R.string.phone_player_skip_recap
                                "ed", "mixed-ed" -> R.string.phone_player_skip_ending
                                else -> R.string.phone_player_skip_opening
                            }
                            SkipSegment(start, end, label, row["auto"] == true)
                        }
                    }
                    override fun error(code: String, message: String?, details: Any?) {}
                    override fun notImplemented() {}
                },
            )
        }
        val auto = if (p.isPlaying && !scrubbing) skipSegments.firstOrNull {
            it.auto && it.start !in autoSkipped && position >= it.start && position < it.end - 1_000
        } else null
        if (auto != null) {
            autoSkipped.add(auto.start)
            p.seekTo(auto.end)
            updateSegmentButton(null)
            return
        }
        updateSegmentButton(if (showSegmentButton && !controlsLocked && !isInPictureInPictureMode && !scrubbing) {
            skipSegments.firstOrNull { position >= it.start && position < it.end }
        } else null)
    }

    // A live stream has no timeline: show LIVE instead of a position and hide
    // the seek bar. Also read when saving progress so a live channel never
    // leaves a resume point (which would start it mid-window next time).
    internal var liveStream = false

    internal fun syncProgress() {
        val p = player ?: return
        if (glassHudActive && controls.visibility == View.VISIBLE && !controlsHiding) updateGlassMetadata(p)
        (seek as? WavySeekBar)?.setPlayingState(p.isPlaying)
        val live = p.isCurrentMediaItemLive
        if (live != liveStream) {
            liveStream = live
            seek.visibility = if (live) View.INVISIBLE else View.VISIBLE
        }
        if (live) {
            if (!scrubbing) timeText.text = "● LIVE"
            return
        }
        val d = p.duration
        if (d > 0) {
            val pos = p.currentPosition
            syncSkipSegments(p, pos, d)
            syncNextUpTrigger(p, pos, d)
            // The lighter section of the bar: how far ahead of you is already
            // downloaded, like the mpv player's buffered line.
            seek.secondaryProgress = (p.bufferedPosition * 1000 / d).toInt().coerceIn(0, 1000)
            if (!scrubbing) {
                // Keep the drawable at the current position when rotation replaces the track.
                seek.progress = (pos * 1000 / d).toInt().coerceIn(0, 1000)
                timeText.text = timeLabel(pos, d)
                seek.contentDescription = getString(R.string.phone_player_desc_seek) + ", " + fmt(pos) + " of " + fmt(d)
            }
        }
    }

    internal fun restoreControls() {
        if (glassHudActive && controlsHiding) {
            showControls()
            return
        }
        controlsHiding = false
        controls.animate().cancel()
        controls.visibility = View.VISIBLE
        if (glassHudActive) {
            glassBackdrop.resume()
            for (host in glassHosts) {
                host.animate().cancel()
                host.scaleX = 1f
                host.scaleY = 1f
            }
        }
        (seek as? WavySeekBar)?.setHudVisible(true)
        controls.alpha = 1f
        controls.scaleX = 1f
        controls.scaleY = 1f
        // The hide animation slides the bars out; bringing the controls back
        // mid-hide must also bring the bars back, or they stay shifted past the
        // card edge (back arrow and the time row clipped).
        for (id in listOf(R.id.top_bar, R.id.bottom_bar)) {
            controls.findViewById<View>(id)?.let { it.animate().cancel(); it.translationY = 0f }
        }
        controls.findViewById<View>(R.id.transport_row)?.let {
            it.animate().cancel()
            it.scaleX = 1f
            it.scaleY = 1f
        }
    }

    /**
     * Motion for the control buttons: the top bar drops in, the bottom bar
     * rises, the play button grows a little. The shadows are not touched, so
     * they stay on the screen edges and only fade with the container.
     */
    internal fun animateControlParts(show: Boolean, durationMs: Long, fromHidden: Boolean = show) {
        if (glassHudActive) {
            for (host in glassHosts) {
                host.animate().cancel()
                if (fromHidden) {
                    host.scaleX = .97f
                    host.scaleY = .97f
                }
                val scale = if (show) 1f else .97f
                host.animate().scaleX(scale).scaleY(scale).setDuration(200L)
                    .setInterpolator(glassDecelerate).start()
            }
            return
        }
        val shift = dp(14).toFloat()
        val interpolator = android.view.animation.AnimationUtils.loadInterpolator(
            this, android.R.interpolator.fast_out_slow_in,
        )
        val parts = listOf(
            controls.findViewById<View>(R.id.top_bar) to -shift,
            controls.findViewById<View>(R.id.bottom_bar) to shift,
        )
        for ((view, offset) in parts) {
            view ?: continue
            view.animate().cancel()
            if (show) view.translationY = offset
            view.animate().translationY(if (show) 0f else offset)
                .setDuration(durationMs).setInterpolator(interpolator).start()
        }
        controls.findViewById<View>(R.id.transport_row)?.let { mid ->
            mid.animate().cancel()
            if (show) { mid.scaleX = 0.9f; mid.scaleY = 0.9f }
            mid.animate().scaleX(if (show) 1f else 0.9f).scaleY(if (show) 1f else 0.9f)
                .setDuration(durationMs).setInterpolator(interpolator).start()
        }
    }

    internal val glassDecelerate = android.view.animation.DecelerateInterpolator()

    internal fun showControls() {
        if (controlsLocked) { setUnlockHintVisible(true); return }
        val fromHidden = controls.visibility != View.VISIBLE || controls.alpha <= 0f
        controlsHiding = false
        controls.animate().cancel()
        controls.visibility = View.VISIBLE
        if (glassHudActive) glassBackdrop.resume()
        (seek as? WavySeekBar)?.setHudVisible(true)
        if (controls.width > 0 && controls.height > 0) {
            controls.pivotX = controls.width / 2f
            controls.pivotY = controls.height / 2f
        }
        // Fade only. The controls used to zoom too, which pulled the top and
        // bottom shadows away from the screen edges while they animated.
        if (!glassHudActive || fromHidden) controls.alpha = 0f
        controls.scaleX = 1f
        controls.scaleY = 1f
        syncGuidePlacement()
        updateNextUpPlacement(animate = true)
        animateControlParts(show = true, durationMs = 260L, fromHidden = fromHidden)
        controls.animate()
            .alpha(1f)
            .setDuration(if (glassHudActive) 200L else 220L)
            .setInterpolator(
                if (glassHudActive) glassDecelerate else
                    android.view.animation.AnimationUtils.loadInterpolator(this, android.R.interpolator.fast_out_slow_in),
            )
            .start()
        syncPlayIcon()
        syncProgress()
        bumpControls()
    }

    internal fun hideControls() {
        if (scrubbing) return
        controlsHiding = true
        if (glassHudActive) glassBackdrop.freeze()
        placeGlassSegment()
        (seek as? WavySeekBar)?.setHudVisible(false)
        controls.animate().cancel()
        if (controls.width > 0 && controls.height > 0) {
            controls.pivotX = controls.width / 2f
            controls.pivotY = controls.height / 2f
        }
        syncGuidePlacement()
        updateNextUpPlacement(animate = true)
        animateControlParts(show = false, durationMs = 200L)
        controls.animate()
            .alpha(0f)
            .setDuration(200L)
            .setInterpolator(
                if (glassHudActive) glassDecelerate else
                    android.view.animation.AnimationUtils.loadInterpolator(this, android.R.interpolator.linear_out_slow_in),
            )
            .withEndAction {
                if (controlsHiding && controls.alpha == 0f) {
                    controls.visibility = View.GONE
                    controlsHiding = false
                    if (glassHudActive) {
                        glassBackdrop.stop()
                        placeGlassSegment()
                    }
                }
            }
            .start()
        handler.removeCallbacks(hideRunnable)
    }

    /** Restart the auto-hide countdown; paused playback keeps the bar up. */
    internal fun bumpControls() {
        if (controlsLocked) return
        if (controlsHiding) restoreControls()
        handler.removeCallbacks(hideRunnable)
        if (player?.isPlaying == true) handler.postDelayed(hideRunnable, 4_000L)
    }

    /** Tap the time chip to flip the total into a "-remaining" countdown, like the MPV player. */
    internal var showRemaining = false

    internal fun timeLabel(pos: Long, d: Long): String {
        val total = if (showRemaining) "-" + fmt((d - pos).coerceAtLeast(0L)) else fmt(d)
        return if (isPortraitCard() || glassHudActive) fmt(pos).padStart(5, '0') + " / " + total.padStart(5, '0')
        else fmt(pos) + " / " + total
    }

    internal fun fmt(ms: Long): String {
        if (ms <= 0) return "0:00"
        val total = ms / 1000
        val s = total % 60
        val m = (total / 60) % 60
        val h = total / 3600
        return if (h > 0) String.format("%d:%02d:%02d", h, m, s)
        else String.format("%d:%02d", m, s)
    }

    internal fun subtitlesFromIntent(): List<MediaItem.SubtitleConfiguration> = subtitlesFrom(
        (intent.getStringArrayExtra(PhonePlayerIntent.EXTRA_SUB_URLS) ?: emptyArray()).toList(),
        (intent.getStringArrayExtra(PhonePlayerIntent.EXTRA_SUB_LANGS) ?: emptyArray()).toList(),
        (intent.getStringArrayExtra(PhonePlayerIntent.EXTRA_SUB_LABELS) ?: emptyArray()).toList(),
        (intent.getStringArrayExtra(PhonePlayerIntent.EXTRA_SUB_FORMATS) ?: emptyArray()).toList(),
        (intent.getBooleanArrayExtra(PhonePlayerIntent.EXTRA_SUB_DEFAULTS) ?: BooleanArray(0)).toList(),
    )

    internal fun subtitlesFrom(
        urls: List<String>,
        langs: List<String>,
        labels: List<String>,
        formats: List<String>,
        defaults: List<Boolean>,
    ): List<MediaItem.SubtitleConfiguration> {
        val defaultIndex = defaults.indexOfFirst { it }
        val fallbackIndex = if (urls.isEmpty()) -1 else 0
        val selectedDefault = if (defaultIndex >= 0) defaultIndex else fallbackIndex
        return urls.mapIndexedNotNull { i, rawUrl ->
            if (rawUrl.isEmpty()) return@mapIndexedNotNull null
            val format = formats.getOrNull(i).orEmpty()
            MediaItem.SubtitleConfiguration.Builder(android.net.Uri.parse(rawUrl))
                .setMimeType(subtitleMime(format, rawUrl))
                .setLanguage(langs.getOrNull(i))
                .setLabel(labels.getOrNull(i))
                .setSelectionFlags(if (i == selectedDefault) C.SELECTION_FLAG_DEFAULT else 0)
                .build()
        }
    }

    internal fun subtitleMime(format: String, url: String): String {
        val f = format.lowercase()
        val u = url.lowercase()
        return when {
            f == "vtt" || f == "webvtt" -> MimeTypes.TEXT_VTT
            f == "ass" || f == "ssa" -> MimeTypes.TEXT_SSA
            f == "ttml" || f == "dfxp" -> "application/ttml+xml"
            f == "srt" || f == "subrip" -> MimeTypes.APPLICATION_SUBRIP
            u.contains(".vtt") -> MimeTypes.TEXT_VTT
            u.contains(".ass") || u.contains(".ssa") -> MimeTypes.TEXT_SSA
            u.contains(".ttml") || u.contains(".dfxp") -> "application/ttml+xml"
            u.contains(".srt") -> MimeTypes.APPLICATION_SUBRIP
            else -> MimeTypes.TEXT_VTT
        }
    }

    internal var defaultDecoderMode = "auto"

    internal fun initialDecoderMode(): String =
        intent.getStringExtra(PhonePlayerIntent.EXTRA_DECODER_MODE)
            ?: if (intent.getBooleanExtra(PhonePlayerIntent.EXTRA_SW_DECODE, false)) "sw" else "auto"

    internal var decoderOverride: String? = null

    internal fun renderersFactory(mode: String): RenderersFactory {
        val factory = if (mode == "direct") {
            DefaultRenderersFactory(this)
        } else {
            NextRenderersFactory(this).setExtensionRendererMode(
                if (mode == "sw") DefaultRenderersFactory.EXTENSION_RENDERER_MODE_PREFER
                else DefaultRenderersFactory.EXTENSION_RENDERER_MODE_ON,
            )
        }
        return factory.setEnableDecoderFallback(true)
    }

    /** Tell Dart the session ended, with where it ended. Runs exactly once. */
    internal fun reportClosed(
        positionMs: Long = player?.currentPosition ?: 0L,
        durationMs: Long = (player?.duration ?: 0L).coerceAtLeast(0L),
    ) {
        if (reported) return
        reported = true
        PhonePlayerBridge.channel?.invokeMethod(
            "playerClosed",
            mapOf(
                "sessionId" to sessionId,
                PhonePlayerIntent.RESULT_POSITION to if (liveStream) 0L else positionMs,
                PhonePlayerIntent.RESULT_DURATION to durationMs,
                "engineFallback" to engineFallbackRequested,
                "ended" to (player?.playbackState == Player.STATE_ENDED),
                "url" to currentUrl,
                PhonePlayerIntent.RESULT_EP_INDEX to loadedEpisodeIndex,
                PhonePlayerIntent.RESULT_PLAYBACK_ERROR to playbackError,
            ),
        )
    }

    // A phone gets interrupted by calls and notifications; the TV player never
    // had to handle this. Pause on the way out and leave resuming to the user.
    override fun onPause() {
        if (glassStyle) {
            glassResumed = false
            glassBackdrop.stop()
        }
        isActivityResumed = false
        updateAmbientState()
        resetRotationPull(animate = false)
        if (subtitleStyleDialog?.isShowing == true) PhonePlayerBridge.setSubtitleOverlayResumed(false)
        restoreSpeedAfterHold()
        orientationObserver?.disable()
        super.onPause()
        sendProgress()
        // PiP is still "paused" as an Activity but must keep playing.
        if (!isInPictureInPictureMode && !docked) player?.pause()
        updateKeepScreenOn()
        if (!docked) handler.removeCallbacks(ticker)
        if (segmentTimer.isRunning) segmentTimer.pause()
    }

    // The ticker is stopped in onPause so it doesn't keep polling a paused
    // player and writing to invisible views while backgrounded; restart it
    // here rather than in onCreate.
    override fun onResume() {
        if (glassStyle) {
            glassResumed = true
            glassBackdrop.refresh()
        }
        super.onResume()
        pip.onResumed()
        pausedFromPip = false
        if (docked) {
            val openOut = restoringDock && minimizeP > 0f
            docked = false
            restoringDock = false
            if (openOut) window.decorView.post { settleMinimize(false) }
            PhonePlayerBridge.dockHost()?.clearPhoneDockPip()
            dockView?.let(::detachDockView)
            pip.autoEnter = autoPipEnabled
            pip.applyParams()
            PhonePlayerBridge.channel?.invokeMethod("playerUndocked", mapOf("sessionId" to sessionId))
        }
        if (subtitleStyleDialog?.isShowing == true) PhonePlayerBridge.setSubtitleOverlayResumed(true)
        orientationObserver?.enable()
        updateKeepScreenOn()
        isActivityResumed = true
        updateAmbientState()
        handler.removeCallbacks(ticker)
        handler.post(ticker)
    }

    // Android 8.0–11 have no auto-enter API, so arm PiP on Home; 12+ uses
    // setAutoEnterEnabled and would double-trigger.
    override fun onUserLeaveHint() {
        super.onUserLeaveHint()
        if (!docked && autoPipEnabled &&
            Build.VERSION.SDK_INT >= Build.VERSION_CODES.O &&
            Build.VERSION.SDK_INT < Build.VERSION_CODES.S &&
            playbackStarted &&
            !isInPictureInPictureMode
        ) {
            pip.enter(null)
        }
    }

    override fun onPictureInPictureModeChanged(
        isInPictureInPictureMode: Boolean,
        newConfig: Configuration,
    ) {
        super.onPictureInPictureModeChanged(isInPictureInPictureMode, newConfig)
        if (glassStyle) glassBackdrop.refresh()
        inPipMode = isInPictureInPictureMode
        scheduleSoftwareSurfaceRefresh()
        // The app behind a PiP window is live and visible; it must not stay frozen.
        PhonePlayerBridge.channel?.invokeMethod(
            "playerPip",
            mapOf("sessionId" to sessionId, "inPip" to isInPictureInPictureMode),
        )
        if (isInPictureInPictureMode) {
            pip.onEntered()
            pip.applyParams()
            // Only the system window chrome should be visible in PiP.
            updateSegmentButton(null)
            hideNextUpCard()
            parentalGuide.hideNow()
            controls.visibility = View.GONE
        } else {
            bumpControls()
            updateNextUpPlacement(animate = false)
        }
        updateAmbientState()
    }

    override fun onStop() {
        if (glassStyle) glassBackdrop.stop()
        super.onStop()
        // Out of sight now; the next visit starts from the full page.
        if (minimizeP > 0f) resetMinimize()
        if (pip.consumeDismissal()) {
            pausedFromPip = true
            player?.pause()
            sendProgress()
        }
    }

    override fun onDestroy() {
        if (glassStyle) glassBackdrop.stop()
        NextEpisodePrecache.cancel()
        sleepRunnable?.let(handler::removeCallbacks)
        guideShift?.cancel()
        handler.removeCallbacks(speedTick)
        handler.removeCallbacks(nextUpTick)
        if (::nextUpImages.isInitialized) nextUpImages.close()
        cancelDockHandoff()
        if (::seekPreview.isInitialized) seekPreview.close()
        segmentTimer.cancel()
        episodePanel?.setOnDismissListener(null)
        episodePanel?.dismiss()
        episodePanel = null
        subtitleStyleDialog?.dismiss()
        subtitleStyleDialog = null
        closeDialog?.dismiss()
        closeDialog = null
        pip.unregister()
        watchDownloadSheet?.dismiss()
        watchDownloadSheet = null
        orientationObserver?.disable()
        orientationObserver = null
        watchPanel?.close()
        isActivityResumed = false
        stopAmbient()
        ambientSampleBitmap?.recycle()
        ambientSampleBitmap = null
        landscapeAmbientDrawable = null
        PhonePlayerBridge.clearWatchData(sessionId)
        val finalPosition = player?.currentPosition ?: 0L
        val finalDuration = (player?.duration ?: 0L).coerceAtLeast(0L)
        if (!engineFallbackRequested) reportClosed()
        handler.removeCallbacksAndMessages(null)
        moreDialog?.setOnDismissListener(null)
        moreDialog?.dismiss()
        moreDialog = null
        if (active === this) {
            if (docked) PhonePlayerBridge.dockHost()?.clearPhoneDockPip()
            active = null
        }
        dockView?.player = null
        dockView = null
        castManager?.release()
        castManager = null
        player?.release()
        player = null
        if (engineFallbackRequested) reportClosed(finalPosition, finalDuration)
        if (playbackDiskCache != null) {
            PhonePlaybackCache.release()
            playbackDiskCache = null
        }
        super.onDestroy()
    }

    @Deprecated("Deprecated in Java")
    override fun onBackPressed() {
        if (pendingHostFront != null) return // already minimizing
        if (controlsLocked) { setControlsLocked(false); return }
        if (portraitFullscreen && showWatchPage()) return
        if (loadingActions.visibility == View.VISIBLE) { finish(); return }
        if (inAppMiniPlayerEnabled && (showWatchPage() || minimizeWithMorph())) return
        if (controls.visibility == View.VISIBLE) { hideControls(); return }
        if (showWatchPage()) return
        requestClose()
    }

    /** Leaves the player the way Settings > Close confirmation says. */
    internal fun requestClose() {
        // Nothing is playing yet, or it failed: nothing to confirm.
        if (!playbackStarted || loadingActions.visibility == View.VISIBLE) { finish(); return }
        val strings = intent.getBundleExtra(PhonePlayerIntent.EXTRA_CLOSE_STRINGS)
        fun text(key: String, fallback: String) = strings?.getString(key) ?: fallback
        when (intent.getStringExtra(PhonePlayerIntent.EXTRA_CLOSE_CONFIRMATION)) {
            "confirm" -> {
                if (closeDialog?.isShowing == true) return
                closeDialog = android.app.AlertDialog.Builder(this, R.style.PhonePlayerDialog)
                    .setTitle(text("title", "Close video?"))
                    .setMessage(text("message", "Are you sure you want to close the video?"))
                    .setPositiveButton(text("close", "Close")) { _, _ -> finish() }
                    .setNegativeButton(text("cancel", "Cancel"), null)
                    .showForPlayer()
            }
            "double_back" -> {
                val now = android.os.SystemClock.elapsedRealtime()
                if (lastCloseRequest > 0 && now - lastCloseRequest < 2_000L) { finish(); return }
                lastCloseRequest = now
                toast(text("again", "Press BACK again to exit"))
            }
            else -> finish()
        }
    }

    internal fun showWatchPage(): Boolean {
        if (watchPage) return false
        val wasPortraitFullscreen = portraitFullscreen
        portraitFullscreen = false
        watchPage = true
        requestedOrientation = ActivityInfo.SCREEN_ORIENTATION_PORTRAIT
        updateOrientationLayout()
        if (wasPortraitFullscreen) inflateQuickActions()
        return true
    }

    internal fun goImmersive() {
        val portraitPage = isPortraitCard()
        // The activity theme is Theme.Black.NoTitleBar.Fullscreen, which
        // never draws system bar backgrounds — statusBarColor below is a
        // no-op without this, so the bar stayed opaque black regardless of
        // what we set it to.
        androidx.core.view.WindowCompat.setDecorFitsSystemWindows(window, false)
        // The activity theme also hides the status bar through a window flag.
        if (portraitPage) {
            window.clearFlags(WindowManager.LayoutParams.FLAG_FULLSCREEN)
        } else {
            window.addFlags(WindowManager.LayoutParams.FLAG_FULLSCREEN)
        }
        @Suppress("DEPRECATION")
        window.statusBarColor = android.graphics.Color.TRANSPARENT
        @Suppress("DEPRECATION")
        window.navigationBarColor = android.graphics.Color.TRANSPARENT
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            // A contrast scrim would paint a flat band over the glow in
            // exactly the place mpv shows it through.
            window.isStatusBarContrastEnforced = false
            window.isNavigationBarContrastEnforced = false
        }
        val root = findViewById<View>(R.id.watch_root)
        val statusBarId = resources.getIdentifier("status_bar_height", "dimen", "android")
        val topInset = if (portraitPage && statusBarId > 0) resources.getDimensionPixelSize(statusBarId) else 0
        root?.setPadding(root.paddingLeft, topInset, root.paddingRight, root.paddingBottom)
        @Suppress("DEPRECATION")
        window.decorView.systemUiVisibility = if (portraitPage) {
            // LIGHT_STATUS_BAR/LIGHT_NAVIGATION_BAR deliberately absent:
            // white icons read over the ambient wash, like mpv.
            View.SYSTEM_UI_FLAG_LAYOUT_STABLE or View.SYSTEM_UI_FLAG_LAYOUT_FULLSCREEN or
                View.SYSTEM_UI_FLAG_LAYOUT_HIDE_NAVIGATION
        } else (
            View.SYSTEM_UI_FLAG_IMMERSIVE_STICKY
                or View.SYSTEM_UI_FLAG_FULLSCREEN
                or View.SYSTEM_UI_FLAG_HIDE_NAVIGATION
                or View.SYSTEM_UI_FLAG_LAYOUT_STABLE
                or View.SYSTEM_UI_FLAG_LAYOUT_FULLSCREEN
                or View.SYSTEM_UI_FLAG_LAYOUT_HIDE_NAVIGATION
            )
    }
}
