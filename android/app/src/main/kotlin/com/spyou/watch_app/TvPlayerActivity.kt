package com.spyou.watch_app

import android.app.Activity
import android.content.Intent
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.util.Log
import android.view.Gravity
import android.view.KeyEvent
import android.view.MotionEvent
import android.view.SoundEffectConstants
import android.view.View
import android.view.WindowManager
import android.widget.ImageView
import android.widget.TextView
import androidx.core.content.ContextCompat
import androidx.core.view.doOnLayout
import androidx.core.view.isVisible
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
import androidx.media3.common.text.CueGroup
import androidx.media3.common.util.UnstableApi
import androidx.media3.datasource.DefaultDataSource
import androidx.media3.datasource.DefaultHttpDataSource
import androidx.media3.exoplayer.DefaultRenderersFactory
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.exoplayer.RenderersFactory
import androidx.media3.exoplayer.drm.DefaultDrmSessionManager
import androidx.media3.exoplayer.drm.FrameworkMediaDrm
import androidx.media3.exoplayer.drm.LocalMediaDrmCallback
import androidx.media3.exoplayer.source.DefaultMediaSourceFactory
import androidx.media3.ui.AspectRatioFrameLayout
import androidx.media3.ui.CaptionStyleCompat
import androidx.media3.ui.TimeBar
import androidx.media3.ui.PlayerView
import androidx.media3.ui.SubtitleView
import io.flutter.plugin.common.MethodChannel
import io.github.anilbeesetti.nextlib.media3ext.ffdecoder.NextRenderersFactory

/**
 * Fully-native TV video player. The SAME ExoPlayer + [PlayerView] as the legacy
 * [ExoPlayerView], but hosted directly in a real Activity window (SurfaceView →
 * straight to the display, no Flutter compositing layer that can black out the
 * picture). This is the CloudStream model.
 *
 * The control overlay ([R.layout.tv_player]) is fully custom and key-driven:
 *  - OK (tap)      → play / pause
 *  - OK (hold)     → 2× fast-forward while held
 *  - ◀ / ▶         → seek ∓10 s
 *  - ▼             → focus the button row (Episodes / Audio & Subs / Next);
 *                    ◀ ▶ then move along it, OK activates, ▲ / Back leaves it
 *  - Back          → leave the row, else exit (returning the position to Flutter)
 *
 * Phase 1 features (resume, Continue-Watching) are preserved; the button-row
 * actions are wired in later phases via a native→Dart resolution bridge.
 */
@UnstableApi
class TvPlayerActivity : Activity() {

    companion object {
        /** Episode names and numbers for the loading card. In-process: long lists must not fill an Intent. */
        internal var cardData: Map<String, Any?> = emptyMap()

        const val EXTRA_RESOLVE_ON_OPEN = "resolveOnOpen"
        const val EXTRA_URL = "url"
        const val EXTRA_HEADERS = "headers"        // flat String[]: k,v,k,v
        const val EXTRA_TITLE = "title"
        const val EXTRA_EP_LABEL = "episodeLabel"
        const val EXTRA_SYNOPSIS = "synopsis"      // pause sheet
        const val EXTRA_YEAR = "year"
        const val EXTRA_CAST = "cast"              // String[]
        const val EXTRA_POSITION = "positionMs"    // start (resume) position
        const val EXTRA_MIME = "mimeType"
        const val EXTRA_DRM_KID = "drmKid"          // clearkey key id (base64url)
        const val EXTRA_DRM_KEY = "drmKey"          // clearkey key (base64url)
        const val EXTRA_SUB_URLS = "subUrls"
        const val EXTRA_SUB_LANGS = "subLangs"
        const val EXTRA_SUB_LABELS = "subLabels"
        const val EXTRA_DECODER_MODE = "decoderMode"
        const val DECODER_MODE_HARDWARE_ONLY = 0
        const val DECODER_MODE_HARDWARE_FIRST = 1
        const val DECODER_MODE_SOFTWARE_FIRST = 2
        const val EXTRA_ACCENT = "accentColor"
        // Buffer presets from Settings, bounded to the device heap in loadControl().
        const val EXTRA_BUF_MIN_MS = "minBufferMs"
        const val EXTRA_BUF_MAX_MS = "maxBufferMs"
        const val EXTRA_BUF_BYTES = "targetBufferBytes"
        const val EXTRA_BUF_BACK_MS = "backBufferMs"
        const val EXTRA_BUF_START_MS = "startBufferMs"
        const val EXTRA_BUF_REBUFFER_MS = "rebufferMs"
        const val EXTRA_SPEED = "defaultSpeed"
        const val EXTRA_VOLUME = "volumeBoost"
        const val EXTRA_SUB_SCALE = "subtitleScale"
        const val EXTRA_SUB_FG = "subtitleFgColor"
        const val EXTRA_SUB_BG_COLOR = "subtitleBgColor"
        const val EXTRA_SUB_EDGE = "subtitleEdge"
        const val EXTRA_SUB_EDGE_TYPE = "subtitleEdgeType"
        const val EXTRA_SUB_COLOR_HEX = "subtitleColorHex"
        const val EXTRA_SUB_OUTLINE_TYPE = "subtitleOutlineType"
        const val EXTRA_SUB_FONT_FAMILY = "subtitleFontFamily"
        const val EXTRA_SUB_POS_PREF = "subtitlePositionPref"
        const val EXTRA_SUB_BG_OPACITY = "subtitleBgOpacity"
        const val EXTRA_SUB_FONT = "subtitleFontPath"
        const val EXTRA_SUB_HAS_KEY = "subtitleApiKeySet"
        const val EXTRA_SUB_PREFERENCE = "subtitlePreference"
        const val EXTRA_AUDIO_PREFERENCE = "audioPreference"
        const val EXTRA_PREFERRED_QUALITY = "preferredQuality"
        const val EXTRA_AUTO_TRANSLATE_TO = "autoTranslateTo"
        const val EXTRA_EP_LABELS = "episodeLabels"
        const val EXTRA_EP_THUMBS = "episodeThumbs"  // up-next card pictures ("" = none)
        const val EXTRA_EP_COUNT = "episodeCount"
        const val EXTRA_START_INDEX = "startIndex"
        const val EXTRA_CATEGORY = "category"
        const val EXTRA_AVAIL_CATS = "availableCategories"
        const val EXTRA_MEGASKIP = "megaSkip"
        const val EXTRA_MEGASKIP_SECS = "megaSkipSeconds"
        const val EXTRA_SKIP_INTRO = "skipIntro"
        const val EXTRA_AUTO_SKIP_OP = "autoSkipOp"
        const val EXTRA_AUTO_SKIP_ED = "autoSkipEd"
        const val EXTRA_AUTO_SKIP_RECAP = "autoSkipRecap"
        const val EXTRA_AUTO_SKIP_FILLER = "autoSkipFiller"
        const val EXTRA_AUTOPLAY_NEXT = "autoplayNext"
        const val EXTRA_FILLER_FLAGS = "fillerFlags"
        const val ENABLE_SEEK_BUTTONS = "enableSeekButtons"
        const val SEEK_BUTTON_DURATION = "seekButtonDuration"
        // Result extras read back in MainActivity.onActivityResult.
        const val RESULT_POSITION = "positionMs"
        const val RESULT_DURATION = "durationMs"
        const val RESULT_EP_INDEX = "episodeIndex"
        const val RESULT_PLAYBACK_ERROR = "playbackError"
        const val RESULT_SOURCE_LOOKUP_FAILED = "sourceLookupFailed"
        private const val TAG = "TvPlayer"
        private const val SEEK_MS = 10_000L
        private const val AUTO_HIDE_MS = 4_000L
        private const val HOLD_MS = 500L
        private const val PAUSE_SHEET_MS = 20_000L // paused this long → show the pause sheet; 3 s felt instant
        private const val SCRUB_HIDE_MS = 700L    // scrub preview lingers after the last press
        private const val UP_NEXT_SECS = 12L      // "Up next" card lead time
        private const val DEFAULT_ACCENT = 0xFFFF4D5E.toInt()
        private const val GLASS_FILL = 0x33FFFFFF       // idle round button
        private const val GLASS_STROKE = 0x2EFFFFFF
        private const val POPOVER_FILL = 0xE61E1E24.toInt()
        private const val ROW_FILL = 0x12FFFFFF
        private const val ROW_SELECTED = 0x2EFFFFFF   // current choice (no checkmark)
        /** CloudStream-style chunk size — matches Dart [kEpisodeRangeChunk]. */
        private const val EPISODE_RANGE_CHUNK = 50

        /** Foreground native player, so Dart can push late filler info. */
        @JvmStatic
        @Volatile
        var active: TvPlayerActivity? = null
    }

    // Aspect Ratio Stuffs
    private val aspectRatios = listOf(
        Triple("Fit", R.drawable.ic_aspect_ratio_fit, AspectRatioFrameLayout.RESIZE_MODE_FIT),
        Triple("Fill", R.drawable.ic_aspect_ratio_fill, AspectRatioFrameLayout.RESIZE_MODE_FILL),
        Triple("Zoom", R.drawable.ic_aspect_ratio_zoom, AspectRatioFrameLayout.RESIZE_MODE_ZOOM),
    )
    private var currentAspectRatio = 0
    private var lastVideoRatio: Float? = null

    private var player: ExoPlayer? = null

    /**
     * Fingerprint of the options the phone remote last saw (player instance,
     * episode, url, track list). Source/track commands carry it back so a pick
     * made from a stale list is rejected instead of selecting the wrong item.
     */
    private fun companionOptionsVersion() = "${System.identityHashCode(this)}:$currentIndex:${currentUrl?.hashCode()}:${player?.currentTracks?.hashCode()}"

    /**
     * Snapshots player capabilities, options and progress for contextual remote
     * controls. [CompanionReceiver] sends this JSON to the phone as the reply to
     * a state poll and after every command: title/episode, position/duration,
     * playing/buffering, volume, skip availability, tracks, sources and the
     * `optionsVersion` the phone must echo back. `player` and `settingsVersion`
     * tell the phone which TV settings it can offer. Each source also carries
     * optional `selected` (the one playing) and `kind` (sub/dub/raw, or null)
     * that older phones ignore. Main thread only.
     */
    fun companionState(): org.json.JSONObject {
        val p = player
        val tracks = org.json.JSONArray()
        p?.currentTracks?.groups?.forEachIndexed { groupIndex, group ->
            for (i in 0 until group.length) {
                if (!group.isTrackSupported(i)) continue
                val format = group.getTrackFormat(i)
                val label = if (group.type == C.TRACK_TYPE_VIDEO && format.height > 0) "${format.height}p"
                    else format.label ?: format.language ?: "Track ${i + 1}"
                tracks.put(org.json.JSONObject().put("group", groupIndex).put("track", i)
                    .put("type", group.type).put("label", label).put("selected", group.isTrackSelected(i)))
            }
        }
        return org.json.JSONObject().put("active", p != null)
            .put("player", "native").put("settingsVersion", 1)
            .put("appForeground", CompanionVisibility.foreground).put("playerForeground", CompanionVisibility.playerForeground)
            .put("megaSkipEnabled", intent.getBooleanExtra(EXTRA_MEGASKIP, true)).put("megaSkipSeconds", megaSkipSecs)
            .put("canSkipIntro", skipIntroEnabled && skipIntervals.any { (p?.currentPosition ?: -1) >= it.start && (p?.currentPosition ?: -1) < it.end })
            .put("skipLabel", if (::skipTitle.isInitialized) skipTitle.text.toString() else getString(R.string.tv_skip_intro))
            .put("title", intent.getStringExtra(EXTRA_TITLE) ?: "Zangetsu")
            .put("episodeLabel", episodeLabels.getOrNull(currentIndex) ?: intent.getStringExtra(EXTRA_EP_LABEL) ?: "")
            .put("episodeIndex", currentIndex).put("episodes", org.json.JSONArray(episodeLabels.toList()))
            .put("optionsVersion", companionOptionsVersion())
            .put("positionMs", p?.currentPosition ?: 0).put("durationMs", (p?.duration ?: 0).coerceAtLeast(0))
            .put("bufferedMs", (p?.bufferedPosition ?: 0).coerceAtLeast(0)) // remote draws it behind the seek bar
            .put("playing", p?.playWhenReady == true).put("buffering", switching || p?.playbackState == Player.STATE_BUFFERING)
            .put("volume", ((p?.volume ?: 1f) * 100).toInt())
            .put("playbackError", p?.playerError?.message ?: org.json.JSONObject.NULL)
            .put("tracks", tracks).put("sources", org.json.JSONArray(episodeSources.mapIndexed { index, source ->
                org.json.JSONObject().put("index", index).put("label", source["label"] ?: "Source ${index + 1}")
                    .put("selected", source["url"] == (currentSourceUrl ?: currentUrl))
                    .put("kind", (source["kind"] as? String)?.takeIf { it == "sub" || it == "dub" || it == "raw" }
                        ?: if (availableCategories.size > 1) category else org.json.JSONObject.NULL)
            }))
            // The Info popover's rows, for the phone's quick Info sheet.
            .put("info", org.json.JSONArray(infoEntries().mapNotNull { (label, value) ->
                value?.takeIf { it.isNotBlank() }?.let {
                    org.json.JSONObject().put("label", getString(label)).put("value", it)
                }
            }))
    }

    /**
     * Applies allowlisted playback commands and rejects stale source/track selections.
     * [command] is the phone's JSON with an `action` (toggle, seek, episode,
     * source, track, ...) plus its fields. Called by
     * [CompanionReceiver] on the main thread; invalid or stale requests throw,
     * and the receiver turns the exception message into the phone's error text.
     */
    fun companionCommand(command: org.json.JSONObject) {
        val p = player ?: error("Player is not ready")
        when (command.getString("action")) {
            "toggle" -> {
                userPaused = p.playWhenReady && p.playbackState != Player.STATE_ENDED
                if (userPaused) p.pause() else resumePlayback()
                reportTiming(playing = !userPaused)
            }
            "rewind", "forward" -> seekBy(if (command.getString("action") == "rewind") -10000 else 10000)
            "previous", "next" -> {
                check(!switching) { "An episode is already loading" }
                val index = currentIndex + if(command.getString("action") == "previous") -1 else 1
                require(index in 0 until episodeCount) { "No episode in that direction" }; loadEpisode(index)
            }
            "skipIntro" -> { check(skipIntroEnabled) { "Skip Intro is disabled in settings." }; performIntroSkip() }
            "megaSkip" -> { check(intent.getBooleanExtra(EXTRA_MEGASKIP, true)) { "Mega Skip is disabled in settings." }; seekBy(megaSkipSecs * 1000L) }
            "playing" -> {
                val playing = command.getBoolean("value")
                userPaused = !playing
                if (playing) resumePlayback() else p.pause()
                reportTiming(playing = playing)
            }
            "seek", "seekBy" -> {
                check(p.isCurrentMediaItemSeekable) { "This stream cannot seek" }
                val target = if (command.getString("action") == "seek") command.getLong("positionMs")
                    else p.currentPosition + command.getLong("deltaMs").coerceIn(-60000, 60000)
                p.seekTo(target.coerceIn(0, p.duration.coerceAtLeast(0)))
            }
            "volume" -> p.volume = command.getInt("value").coerceIn(0, 100) / 100f
            // The phone's Info button: show the same Info popover on the TV.
            "info" -> { showControls(); openInfoPanel() }
            // The phone's Info sheet scrolled: move the TV's Info panel to the same spot
            // (`fraction` 0 = top, 1 = bottom).
            "infoScroll" -> if (menuOpen && menuOpener === btnInfo) {
                val scroll = menuPanel as android.widget.ScrollView
                val range = (menuContent.height - scroll.height + scroll.paddingTop + scroll.paddingBottom).coerceAtLeast(0)
                scroll.smoothScrollTo(0, (command.optDouble("fraction", 0.0).coerceIn(0.0, 1.0) * range).toInt())
            }
            // The phone's Info sheet closed: close the TV's Info panel too, and leave the
            // button row so the controls fade away again like after any other phone tap.
            "infoClose" -> if (menuOpen && menuOpener === btnInfo) { closeMenu(); exitRow() }
            "episode" -> {
                val index = command.getInt("index")
                require(index in 0 until episodeCount) { "No episode in that direction" }
                check(!switching) { "An episode is already loading" }
                loadEpisode(index)
            }
            "source" -> {
                check(command.optString("optionsVersion") == companionOptionsVersion()) { "Player options changed. Open the source list again." }
                check(command.getInt("episodeIndex") == currentIndex && !switching) { "Episode changed. Refresh and try again." }
                val index = command.getInt("index")
                require(index in episodeSources.indices) { "Source unavailable" }
                loadSource(index)
            }
            "track" -> {
                check(command.optString("optionsVersion") == companionOptionsVersion()) { "Player options changed. Open the track list again." }
                check(command.getInt("episodeIndex") == currentIndex && !switching) { "Episode changed. Refresh and try again." }
                val type = command.getInt("type")
                require(type in listOf(C.TRACK_TYPE_AUDIO, C.TRACK_TYPE_VIDEO, C.TRACK_TYPE_TEXT))
                val index = command.getInt("group")
                if (index < 0) {
                    p.trackSelectionParameters = p.trackSelectionParameters.buildUpon()
                        .clearOverridesOfType(type).setTrackTypeDisabled(type, type == C.TRACK_TYPE_TEXT).build()
                    rememberTrack(type, null)
                } else {
                    val group = p.currentTracks.groups.getOrNull(index) ?: error("Track list changed")
                    val track = command.getInt("track")
                    require(group.type == type && track in 0 until group.length && group.isTrackSupported(track))
                    pickTrack(type, group, track)
                }
            }
            else -> error("Unknown playback command")
        }
    }

    /**
     * Applies TV player settings sent from the phone remote (via Dart's
     * `receiverPlayerSettings`). Only the keys present in [settings] change:
     * subtitleScale, subtitlePosition, subtitleColorHex, subtitleBgOpacity,
     * subtitleOutlineType (+ subtitleEdgeType), speed, sleepMinutes and
     * subtitleFont. Dart has already saved the prefs, so nothing is echoed back
     * except the font, which [applyCaptionFont] stages through Dart. Main thread only.
     */
    fun companionSettings(settings: org.json.JSONObject) {
        var style = false
        if (settings.has("subtitleScale")) {
            subScale = settings.getDouble("subtitleScale").toFloat(); style = true
        }
        if (settings.has("subtitlePosition")) {
            subPositionPref = settings.getInt("subtitlePosition").coerceIn(0, 100); style = true
        }
        if (settings.has("subtitleColorHex")) {
            val hex = settings.getString("subtitleColorHex")
            subColorHex = hex; subFg = parseColorHex(hex); style = true
        }
        if (settings.has("subtitleBgOpacity")) {
            subBgOpacity = settings.getDouble("subtitleBgOpacity").toFloat().coerceIn(0f, 1f)
            subBgColor = ((subBgOpacity * 255).toInt() shl 24); style = true
        }
        if (settings.has("subtitleOutlineType")) {
            subOutlineId = settings.getString("subtitleOutlineType")
            subEdgeType = settings.optInt("subtitleEdgeType", CaptionStyleCompat.EDGE_TYPE_OUTLINE); style = true
        }
        if (settings.has("speed")) {
            speed = settings.getDouble("speed").toFloat().coerceIn(0.25f, 4f)
            if (!speedEngaged) player?.playbackParameters = PlaybackParameters(speed)
            if (::btnSpeed.isInitialized) updateSpeedPillLabel()
        }
        if (settings.has("sleepMinutes")) companionSleep(settings.getInt("sleepMinutes"))
        if (style) applySubtitleStyleLive()
        if (settings.has("subtitleFont")) {
            val font = settings.getString("subtitleFont")
            if (font != subFontFamily) applyCaptionFont(font)
        }
    }

    /** Elapsed-realtime moment the remote's sleep timer pauses playback; 0 when no timed sleep is set. */
    private var sleepEndsAt = 0L

    /** True when the remote asked to pause at the end of the current episode instead of autoplaying the next. */
    private var sleepEndOfEpisode = false

    /** Pauses playback when the remote's sleep timer runs out. */
    private val sleepRunnable = Runnable {
        sleepEndsAt = 0L
        player?.pause()
        userPaused = true
        reportTiming(playing = false)
    }

    /**
     * Sets the remote's sleep timer: [minutes] 0 = off, -1 = stop at the end of
     * this episode, 1..600 = pause after that many minutes. Replaces any timer
     * already running. Main thread only.
     */
    fun companionSleep(minutes: Int) {
        handler.removeCallbacks(sleepRunnable)
        sleepEndsAt = 0L
        sleepEndOfEpisode = minutes == -1
        if (minutes > 0) {
            val delay = minutes.coerceAtMost(600) * 60_000L
            sleepEndsAt = android.os.SystemClock.elapsedRealtime() + delay
            handler.postDelayed(sleepRunnable, delay)
        }
    }

    /**
     * Live values the TV settings snapshot reads from this player: `speed` and
     * `sleepMinutes` (0 = off, -1 = end of episode, otherwise minutes left,
     * rounded up). Main thread only; read via `receiverPlayerLive`.
     */
    fun companionLive(): Map<String, Any?> = mapOf(
        "speed" to speed.toDouble(),
        "sleepMinutes" to when {
            sleepEndOfEpisode -> -1
            sleepEndsAt > 0L -> kotlin.math.ceil((sleepEndsAt - android.os.SystemClock.elapsedRealtime()).coerceAtLeast(0) / 60000.0).toInt().coerceAtLeast(1)
            else -> 0
        },
    )

    private var reported = false
    private var accent = DEFAULT_ACCENT

    private var currentIndex = 0
    private var episodeCount = 1
    private var episodeLabels: Array<String> = emptyArray()
    private var episodeThumbs: Array<String> = emptyArray()
    // Pause-sheet info: from the launch extras, topped up later by setPauseInfo.
    private var pauseSynopsis = ""
    private var pauseYear = ""
    private var pauseCast: List<String> = emptyList()
    private var pauseInfoAsked = false
    private var category = "sub"
    private var availableCategories: List<String> = emptyList()
    private var episodeSources: List<Map<String, Any?>> = emptyList() // mirrors for the Server picker
    private var currentUrl: String? = null
    /** The playing source entry's own url (a torrent's magnet, not its local
     *  stream address), set only once that source actually starts loading. */
    private var currentSourceUrl: String? = null
    /** The source map (episode payload or Server-picker mirror) now playing; read by the Info panel. */
    private var currentSourceInfo: Map<String, Any?> = emptyMap()
    /** Provider that served the current episode (Dart `providerName`); shown in the Info panel. */
    private var providerName = ""
    // Cached loadStream args so an online-searched subtitle can be added by
    // reloading the SAME stream at the current position (reuses loadStream, the
    // proven episode-switch path). Only the new search feature reads these.
    private var currentHeaders: Map<String, String>? = null
    private var currentMime: String? = null
    private var currentDrmKid: String? = null
    private var currentDrmKey: String? = null
    private val currentSubs = mutableListOf<MediaItem.SubtitleConfiguration>()
    private var subtitleApiKeySet = false

    // What this show starts with. A pick in the menus replaces it, so the next
    // episode opens the same way.
    private var subtitlePreference = "" // "" = auto, "off", or a language
    private var audioPreference = ""    // AudioName.key, "" = the stream's own
    private var preferredQuality = QUALITY_AUTO
    private var autoTranslateTo = ""
    // Each is applied once per stream (loadStream re-arms them).
    private var subtitlePreferenceApplied = false
    private var qualityPreferenceApplied = false
    private var autoTranslateTried = false
    private var subtitleLookupTried = false
    // The viewer chose a subtitle (or Off) in this episode: automatic ones keep out.
    private var subtitlePicked = false
    private var audioTried: TrackSelectionOverride? = null
    /** A subtitle just added to this stream, to be shown once its track is there. */
    private var pendingSubtitleId: String? = null
    private var seekButtonsEnabled = true
    private var seekButtonDurationMs = 10_000L
    private val failedMirrors = mutableSetOf<String>()
    // Fresh links after an HTTP 403 are asked for at most once per episode/cut;
    // forbiddenSeen remembers a 403 on any mirror of this episode.
    private var refreshedForbidden = false
    private var forbiddenSeen = false
    // Active decoder mode. Starts as the user's pick (EXTRA_DECODER_MODE) and
    // switches to software once per URL after a decoder error, like the phone.
    private var decoderMode = DECODER_MODE_HARDWARE_FIRST
    private var swRetriedUrl: String? = null
    private var switching = false // guards against overlapping episode switches

    private data class Skip(val start: Long, val end: Long, val type: String)
    private var skipIntervals: List<Skip> = emptyList()
    private var skipsFetchedFor = -1 // episode index skips were fetched for
    private var timingReportedFor = -1 // episode index Dart was told duration for
    private var userPaused = false // true only after an explicit pause press
    private var activeSkipEnd = -1L  // end of the interval currently offered

    private lateinit var root: View
    private lateinit var playerView: PlayerView
    private lateinit var loading: View
    internal lateinit var episodeCard: EpisodeCardView
    private lateinit var controls: View
    private lateinit var timeBar: RoundedTimeBar
    private lateinit var positionText: TextView
    private lateinit var durationText: TextView
    private lateinit var speedBadge: TextView
    private lateinit var skipButton: android.widget.LinearLayout
    private lateinit var skipIcon: ImageView
    private lateinit var skipTitle: TextView
    private lateinit var skipSub: TextView
    private lateinit var buttonRow: View
    private lateinit var btnEpisodes: ImageView
    private lateinit var btnQuality: ImageView
    private lateinit var btnSources: ImageView
    private lateinit var btnAudioSubs: ImageView
    private lateinit var btnNext: TextView
    private lateinit var btnAspectRatio: TextView
    private lateinit var btnMegaskip: TextView
    private lateinit var btnSpeed: ImageView
    private lateinit var btnMore: ImageView
    private lateinit var btnInfo: ImageView
    private lateinit var btnHint: TextView
    private lateinit var actionRow: View
    private lateinit var bottomBlock: View
    private lateinit var pauseSheet: View
    private lateinit var nextCard: android.widget.LinearLayout
    private lateinit var nextIcon: ImageView
    private lateinit var nextThumb: ImageView
    private lateinit var nextTitle: TextView
    private lateinit var nextSub: TextView
    private var seekPreview: TvSeekPreview? = null
    private val circleButtons by lazy { listOf(btnEpisodes, btnSources, btnQuality, btnAudioSubs, btnSpeed, btnInfo, btnMore) }
    // ±N s seek pills on the bottom row (Settings toggle + duration).
    private lateinit var btnSeekBackward: TextView
    private lateinit var btnSeekForward: TextView
    // MegaSkip jump size in seconds (read from the launch extras).
    private var megaSkipSecs = 85
    // Whether the AniSkip "Skip intro/ending" pill may show (Settings toggle).
    private var skipIntroEnabled = true
    // Jump past the OP/ED without a press (Settings toggles, both off by default).
    private var autoSkipOp = false
    private var autoSkipEd = false
    private var autoSkipRecap = false
    // Auto-skip filler episodes on binge advance (Settings toggle).
    private var autoSkipFiller = false
    private var autoplayNext = true
    // Per-index filler flags from Jikan (via Dart). Empty until launch / update.
    private var fillerFlags: BooleanArray = BooleanArray(0)
    // Interval starts already auto-skipped for the current episode, so seeking
    // back into an opening you meant to watch doesn't bounce you out again.
    private val autoSkipped = HashSet<Long>()
    // Live subtitle size multiplier (seeded from prefs; changeable in-player).
    private var subScale = 1f
    private var subFg = android.graphics.Color.WHITE
    private var subBgColor = android.graphics.Color.TRANSPARENT
    private var subEdgeType = CaptionStyleCompat.EDGE_TYPE_OUTLINE
    private var subFontPath: String? = null
    private var subTypeface = android.graphics.Typeface.DEFAULT
    private var subFontFamily = ""
    private var subBgOpacity = 0f
    private var subOutlineId = "outline"
    private var subColorHex = "#FFFFFFFF"
    private var subPositionPref = 95
    private lateinit var fillerBadge: TextView

    private lateinit var menuPanel: View
    private lateinit var menuContent: android.widget.LinearLayout

    /** Drill-in pages for the Audio & Subs Settings panel. */
    private enum class AvPage {
        ROOT, AUDIO, SUBS, CAPTION_STYLE, SIZE, COLOR, EDGE, BG, FONT, POS, VOLUME
    }
    private val avStack = ArrayDeque<AvPage>()
    private var avMenuActive = false
    /**
     * Optimistic subtitle selection for the Settings UI. ExoPlayer's
     * [Tracks.Group.isTrackSelected] often lags one interaction behind when we
     * rebuild the menu, so the checkmark would land on the *previous* pick.
     * [textUiForcedOff] = Off; [textUiLabel] non-null = that track; both clear → trust Exo.
     */
    private var textUiForcedOff = false
    private var textUiLabel: String? = null

    private var controlsVisible = false
        set(value) {
            if (field == value) return
            field = value
            // Once laid out, lift the subtitles over the controls (or let them back down).
            playerView.post { refreshCues() }
        }
    private var focusZone = 0 // 0 = none (OK=play/pause, ◀▶=seek), 1 = top actions, 2 = bottom
    private val rowFocused get() = focusZone != 0
    /** True while the user is dragging the time bar — blocks auto-hide + progress fight. */
    private var scrubbing = false
    private var speedEngaged = false
    private var menuOpen = false
    private var episodeRangeIndex = 0 // 50-ep chunk in the Episodes panel
    private var menuOpener: View? = null // the row button that opened the panel
    // Land focus on the option the user last picked (else the current selection,
    // else the first row) when a menu (re)opens — not always the first row.
    private var firstSelectedRow: View? = null
    private var focusTarget: View? = null
    private var lastFocusLabel: String? = null
    private var speed = 1f
    private var volumePercent = 100
    private var loudness: android.media.audiofx.LoudnessEnhancer? = null
    // While seeking, the accumulating target position (−1 = not seeking). Lets a
    // burst of ◀▶ presses add up (and the bar/preview jump instantly) instead of
    // each press re-reading the not-yet-updated player position.
    private var seekTarget = -1L

    private val handler = Handler(Looper.getMainLooper())
    private val startupTimeout = Runnable {
        if (!isFinishing && !isDestroyed && !switching) {
            player?.pause()
            recoverPlaybackError("ERROR_CODE_TIMEOUT", getString(R.string.phone_player_error_timeout))
        }
    }
    private val hideRunnable = Runnable { hideControls() }
    private var stalled = false // playback stopped only to buffer
    private val engage2x = Runnable { engageSpeed() }
    // The scrub preview + faded-out button row come back a moment after the last ◀▶.
    private val endScrubUi = Runnable {
        if (scrubbing) return@Runnable
        seekPreview?.hide()
        actionRow.animate().alpha(1f).setDuration(140).start()
        updateHint(currentFocus?.takeIf { it in circleButtons })
    }
    private val showPauseSheetRunnable = Runnable { showPauseSheet() }
    // Commit the accumulated seek once the user stops pressing (debounced), so a
    // fast burst becomes one seek instead of a storm.
    private val commitSeek = Runnable {
        val t = seekTarget
        seekTarget = -1L
        if (t >= 0) {
            player?.seekTo(t)
            reportTiming(positionMs = t)
        }
    }
    private var lastTrackingAt = 0L
    private val ticker = object : Runnable {
        override fun run() {
            updateProgress()
            updateSkip()
            // Slow heartbeat: keeps the live tracker's progress moving during
            // continuous playback (event reports alone only cover the start).
            val now = android.os.SystemClock.elapsedRealtime()
            if (now - lastTrackingAt >= 10_000L) {
                lastTrackingAt = now
                val p = player
                if (p != null && p.isPlaying && p.duration > 0) {
                    MainActivity.tvBridge?.invokeMethod(
                        "trackingTick",
                        mapOf(
                            "index" to currentIndex,
                            "positionMs" to p.currentPosition.coerceAtLeast(0L),
                            "durationMs" to p.duration,
                            "playing" to true,
                        ),
                    )
                }
            }
            handler.postDelayed(this, 500)
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        goImmersive()

        val url = intent.getStringExtra(EXTRA_URL)
        if (url.isNullOrEmpty() && !intent.getBooleanExtra(EXTRA_RESOLVE_ON_OPEN, false)) { finish(); return }
        accent = intent.getIntExtra(EXTRA_ACCENT, DEFAULT_ACCENT)
        episodeCount = intent.getIntExtra(EXTRA_EP_COUNT, 1)
        currentIndex = intent.getIntExtra(EXTRA_START_INDEX, 0)
        episodeLabels = intent.getStringArrayExtra(EXTRA_EP_LABELS) ?: emptyArray()
        episodeThumbs = intent.getStringArrayExtra(EXTRA_EP_THUMBS) ?: emptyArray()
        pauseSynopsis = intent.getStringExtra(EXTRA_SYNOPSIS).orEmpty()
        pauseYear = intent.getStringExtra(EXTRA_YEAR).orEmpty()
        pauseCast = intent.getStringArrayExtra(EXTRA_CAST)?.toList().orEmpty()
        category = intent.getStringExtra(EXTRA_CATEGORY) ?: "sub"
        availableCategories = intent.getStringArrayExtra(EXTRA_AVAIL_CATS)?.toList() ?: emptyList()
        skipIntroEnabled = intent.getBooleanExtra(EXTRA_SKIP_INTRO, true)
        autoSkipOp = intent.getBooleanExtra(EXTRA_AUTO_SKIP_OP, false)
        autoSkipEd = intent.getBooleanExtra(EXTRA_AUTO_SKIP_ED, false)
        autoSkipRecap = intent.getBooleanExtra(EXTRA_AUTO_SKIP_RECAP, false)
        autoSkipFiller = intent.getBooleanExtra(EXTRA_AUTO_SKIP_FILLER, false)
        autoplayNext = intent.getBooleanExtra(EXTRA_AUTOPLAY_NEXT, true)
        fillerFlags = intent.getBooleanArrayExtra(EXTRA_FILLER_FLAGS) ?: BooleanArray(0)
        seekButtonsEnabled = intent.getBooleanExtra(ENABLE_SEEK_BUTTONS, true)
        seekButtonDurationMs = intent.getLongExtra(SEEK_BUTTON_DURATION, 10L) * 1000L
            .coerceAtLeast(1_000L)
        subScale = intent.getFloatExtra(EXTRA_SUB_SCALE, 1f)
        subFg = intent.getIntExtra(EXTRA_SUB_FG, android.graphics.Color.WHITE)
        subBgColor = intent.getIntExtra(EXTRA_SUB_BG_COLOR, android.graphics.Color.TRANSPARENT)
        subEdgeType = intent.getIntExtra(
            EXTRA_SUB_EDGE_TYPE,
            if (intent.getBooleanExtra(EXTRA_SUB_EDGE, true)) {
                CaptionStyleCompat.EDGE_TYPE_OUTLINE
            } else {
                CaptionStyleCompat.EDGE_TYPE_NONE
            },
        )
        subOutlineId = intent.getStringExtra(EXTRA_SUB_OUTLINE_TYPE) ?: when (subEdgeType) {
            CaptionStyleCompat.EDGE_TYPE_NONE -> "none"
            CaptionStyleCompat.EDGE_TYPE_DROP_SHADOW -> "shadow"
            CaptionStyleCompat.EDGE_TYPE_RAISED -> "raised"
            CaptionStyleCompat.EDGE_TYPE_DEPRESSED -> "depressed"
            else -> "outline"
        }
        subPositionPref = intent.getIntExtra(EXTRA_SUB_POS_PREF, 95).coerceIn(0, 100)
        subBgOpacity = intent.getFloatExtra(EXTRA_SUB_BG_OPACITY, ((subBgColor ushr 24) and 0xFF) / 255f)
        subColorHex = intent.getStringExtra(EXTRA_SUB_COLOR_HEX) ?: "#FFFFFFFF"
        subFontPath = intent.getStringExtra(EXTRA_SUB_FONT)
        subFontFamily = intent.getStringExtra(EXTRA_SUB_FONT_FAMILY) ?: ""
        subtitleApiKeySet = intent.getBooleanExtra(EXTRA_SUB_HAS_KEY, false)
        subtitlePreference = intent.getStringExtra(EXTRA_SUB_PREFERENCE).orEmpty()
        audioPreference = intent.getStringExtra(EXTRA_AUDIO_PREFERENCE).orEmpty()
        preferredQuality = intent.getIntExtra(EXTRA_PREFERRED_QUALITY, QUALITY_AUTO)
        autoTranslateTo = intent.getStringExtra(EXTRA_AUTO_TRANSLATE_TO).orEmpty()

        setContentView(R.layout.tv_player)
        bindViews()
        installEpisodeCard()
        styleControls()
        active = this
        // Android 13+ (the tester's Bravia) routes Back through the predictive-back
        // dispatcher — the app opts in app-wide via enableOnBackInvokedCallback=true
        // — which finishes this Activity WITHOUT ever calling dispatchKeyEvent or
        // onBackPressed. Register a callback so Back runs our own hierarchy
        // (close menu → hide controls → exit) instead of blindly exiting.
        if (android.os.Build.VERSION.SDK_INT >= android.os.Build.VERSION_CODES.TIRAMISU) {
            onBackInvokedDispatcher.registerOnBackInvokedCallback(
                android.window.OnBackInvokedDispatcher.PRIORITY_DEFAULT,
                android.window.OnBackInvokedCallback { handleBack() },
            )
        }
        updateEpisodeUi()

        playerView.useController = false
        // keepScreenOn is managed by syncKeepScreenOn() — on while playing or
        // buffering, released on pause — not pinned on for the whole session.

        // Apply saved defaults: playback speed, volume boost, subtitle style
        // (createPlayer applies them to every player it builds).
        speed = intent.getFloatExtra(EXTRA_SPEED, 1f)
        volumePercent = intent.getIntExtra(EXTRA_VOLUME, 100)
        decoderMode = startDecoderMode()
        createPlayer(decoderMode)

        playerView.addOnLayoutChangeListener { _, left, top, right, bottom, oldLeft, oldTop, oldRight, oldBottom ->
            if (right - left != oldRight - oldLeft || bottom - top != oldBottom - oldTop) {
                updateAspectRatioButtonVisibility()
                refreshCues()
            }
        }

        if (url.isNullOrEmpty()) {
            loadEpisode(currentIndex, opening = true)
        } else {
            startCard(currentIndex, opening = true)
            episodeCard.status = startingStatus(intent.getLongExtra(EXTRA_POSITION, 0L))
            loadStream(
                url,
                headersFromIntent(),
                subtitleConfigs(),
                intent.getStringExtra(EXTRA_MIME),
                intent.getLongExtra(EXTRA_POSITION, 0L),
                intent.getStringExtra(EXTRA_DRM_KID),
                intent.getStringExtra(EXTRA_DRM_KEY),
            )
            fetchSources()
        }

        handler.post(ticker)
        if (!episodeCard.isActive) bumpControls()
    }

    private fun startDecoderMode(): Int =
        intent.getIntExtra(EXTRA_DECODER_MODE, DECODER_MODE_HARDWARE_FIRST)

    /**
     * Builds a player for [mode], makes it the active one and attaches it to
     * [playerView]. Every listener callback ignores events from a player that
     * has since been replaced (software-decoder retry).
     */
    private fun createPlayer(mode: Int): ExoPlayer {
        val exo = ExoPlayer.Builder(this, renderersFactory(mode))
            .setLoadControl(loadControl())
            .build()
        player = exo
        playerView.player = exo

        exo.playbackParameters = PlaybackParameters(speed)
        applyVolume(volumePercent)
        applySubtitleStyleLive()

        exo.addListener(object : Player.Listener {
            override fun onVideoSizeChanged(videoSize: VideoSize) {
                if (player !== exo) return
                lastVideoRatio = (videoSize.width * videoSize.pixelWidthHeightRatio) / videoSize.height
                updateAspectRatioButtonVisibility()
            }

            override fun onRenderedFirstFrame() {
                if (player !== exo) return
                handler.removeCallbacks(startupTimeout)
                episodeCard.leave()
                Log.i(TAG, "onRenderedFirstFrame — native surface is showing video")
            }
            override fun onPlayerError(error: PlaybackException) {
                if (player !== exo) return
                Log.e(TAG, "onPlayerError: ${error.errorCodeName} — ${error.message}", error)
                handler.removeCallbacks(startupTimeout)
                if (switching) return
                val failedUrl = currentUrl
                if (PlaybackErrors.shouldRetryInSoftware(
                        error.errorCode, decoderMode, switching, swRetriedUrl, failedUrl,
                    )
                ) {
                    swRetriedUrl = failedUrl
                    handler.post {
                        if (player !== exo || isFinishing || isDestroyed) return@post
                        if (switching || currentUrl != failedUrl) return@post
                        retryInSoftware()
                    }
                    return
                }
                recoverPlaybackError(
                    error.errorCodeName, error.message, PlaybackErrors.isForbidden(error),
                )
            }
            override fun onIsPlayingChanged(isPlaying: Boolean) {
                if (player !== exo) return
                syncKeepScreenOn()
                updatePlayPauseIcon()
                // Keep the controls (and the pause glyph) on screen while paused so
                // it's obvious playback is stopped; resume re-arms the auto-hide.
                // Buffering is not a pause: leave the controls as they are, or every
                // stall brings them back and Back can never get past them to exit.
                val wasStalled = stalled
                stalled = !isPlaying && exo.playWhenReady &&
                    exo.playbackState == Player.STATE_BUFFERING
                when {
                    stalled -> Unit
                    !isPlaying -> { showControls(); cancelAutoHide() }
                    !wasStalled || controls.visibility == View.VISIBLE -> bumpControls()
                }
            }
            override fun onTracksChanged(tracks: Tracks) {
                if (player !== exo) return
                applyQualityPreference(tracks)
                applyAudioPreference(tracks)
                if (showPendingSubtitle(tracks)) return
                applySubtitlePreference(tracks)
                maybeFindSubtitle(tracks)
                maybeAutoTranslate(tracks)
            }
            override fun onPlaybackStateChanged(state: Int) {
                if (player !== exo) return
                // Natural end: counts as watched even when the stream never
                // told us its length.
                if (state == Player.STATE_ENDED && !switching) reportEnded()
                syncKeepScreenOn()
                updatePlayPauseIcon()
                if (state == Player.STATE_READY &&
                    !exo.currentTracks.containsType(C.TRACK_TYPE_VIDEO) &&
                    exo.currentTracks.containsType(C.TRACK_TYPE_AUDIO)
                ) {
                    handler.removeCallbacks(startupTimeout)
                    episodeCard.leave()
                }
                if (!switching) {
                    loading.visibility =
                        if (state == Player.STATE_BUFFERING && !episodeCard.isActive) View.VISIBLE else View.GONE
                }
                // Duration is known once ready → fetch AniSkip for this episode.
                if (state == Player.STATE_READY && skipsFetchedFor != currentIndex) fetchSkips()
                if (state == Player.STATE_READY) reportTimingIfNeeded()
                // Autoplay the next episode when this one finishes, if the
                // setting is on; else stop with the controls up. Honour
                // auto-skip filler the same way the Flutter player does.
                // A remote "end of episode" sleep timer stops here instead of autoplaying.
                if (state == Player.STATE_ENDED && sleepEndOfEpisode) {
                    sleepEndOfEpisode = false
                } else if (state == Player.STATE_ENDED && !switching) {
                    if (autoplayNext && currentIndex < episodeCount - 1) {
                        loadEpisode(nextAutoplayIndex())
                    } else {
                        bumpControls()
                    }
                }
            }
            // PlayerView also writes cues; we register after it so this wins and
            // can force vertical position (embedded cue lines ignore bottom pad).
            override fun onCues(cueGroup: CueGroup) {
                if (player !== exo) return
                playerView.subtitleView?.setCues(repositionCues(cueGroup.cues))
            }
        })
        return exo
    }

    /**
     * Swaps the active player for a fresh one built with [mode], carrying the
     * track picks, speed and volume over. The old player and its loudness
     * effect are released first so nothing is attached twice.
     */
    private fun rebuildPlayer(mode: Int): ExoPlayer? {
        val previous = player ?: return null
        val trackParams = previous.trackSelectionParameters
        val volume = previous.volume
        playerView.player = null
        try { loudness?.release() } catch (_: Exception) {}
        loudness = null
        previous.release()
        val replacement = createPlayer(mode)
        replacement.trackSelectionParameters = trackParams
        replacement.volume = volume
        return replacement
    }

    /**
     * Phone parity (d1cdf4ea): a decoder error on a hardware mode replays the
     * SAME url at the same position with software decoders before any mirror
     * hop. If the software player fails too, the normal recovery path runs.
     */
    private fun retryInSoftware() {
        val p = player ?: return
        val url = currentUrl ?: return
        val position = p.currentPosition.coerceAtLeast(0L)
        val headers = currentHeaders
        val mime = currentMime
        val kid = currentDrmKid
        val key = currentDrmKey
        // Copy: loadStream clears currentSubs before re-adding the list.
        val subs = currentSubs.toList().ifEmpty { null }
        decoderMode = DECODER_MODE_SOFTWARE_FIRST
        rebuildPlayer(decoderMode) ?: return
        loadStream(url, headers, subs, mime, position, kid, key) // re-arms startupTimeout
        toast(getString(R.string.phone_player_decoder_fallback))
    }

    /** Loads a resolved stream into the current player and starts it. Reused for
     *  the first episode and every switch. */
    // Live download speed on the startup loader: the app's received-bytes
    // counter, sampled once a second (same approach as the phone player).
    private var lastRxBytes = -1L
    private var lastRxAt = 0L
    private var speedSeenAt = 0L
    private val speedTick = object : Runnable {
        override fun run() {
            if (!episodeCard.isActive) return
            val rx = android.net.TrafficStats.getUidRxBytes(android.os.Process.myUid())
            val now = android.os.SystemClock.elapsedRealtime()
            if (rx != android.net.TrafficStats.UNSUPPORTED.toLong() && lastRxBytes >= 0 && now > lastRxAt) {
                val perSec = (rx - lastRxBytes) * 1000.0 / (now - lastRxAt)
                if (perSec >= 1024) {
                    episodeCard.speed = if (perSec >= 1024 * 1024) "%.1f MB/s".format(perSec / (1024 * 1024))
                    else "${(perSec / 1024).toInt()} KB/s"
                    speedSeenAt = now
                } else if (now - speedSeenAt > SPEED_HOLD_MS) {
                    // A short dip keeps the last value rather than blinking.
                    episodeCard.speed = ""
                }
            }
            lastRxBytes = rx
            lastRxAt = now
            handler.postDelayed(this, 1000)
        }
    }

    private fun installEpisodeCard() {
        episodeCard = EpisodeCardView(this).apply {
            tv = true
            still = cardData["still"] == true
            behindControls = { controls.visibility == View.VISIBLE }
            // The buttons make way for the card; any key brings them back over it.
            onRevealed = {
                loading.visibility = View.GONE
                if (pauseSheet.visibility == View.VISIBLE) hidePauseSheet()
                if (!menuOpen) hideControlsNow()
            }
        }
        // Under the pause sheet and the controls, over the video.
        val stack = findViewById<android.widget.FrameLayout>(R.id.player_root)
        stack.addView(episodeCard, stack.indexOfChild(loading), android.widget.FrameLayout.LayoutParams(
            android.view.ViewGroup.LayoutParams.MATCH_PARENT, android.view.ViewGroup.LayoutParams.MATCH_PARENT,
        ))
        episodeCard.loadArtwork(
            intent.getStringExtra("loadingArtwork"),
            PhonePlayerIntent.headersFromArray(intent.getStringArrayExtra("loadingArtworkHeaders")).orEmpty(),
        )
    }

    internal fun cardInfo(index: Int) = EpisodeCardView.info(
        this, intent.getStringExtra(EXTRA_TITLE).orEmpty(), cardData["isMovie"] == true,
        cardData["episodes"], index, episodeLabels.getOrNull(index),
    )

    private fun startCard(index: Int, opening: Boolean) {
        if (!opening) {
            // Its own picture, never the last episode's. A show banner may stay.
            val thumb = episodeThumbs.getOrNull(index).orEmpty()
            if (thumb.isNotBlank() || !episodeThumbs.getOrNull(currentIndex).isNullOrBlank()) {
                episodeCard.setArtwork(null)
                episodeCard.loadArtwork(thumb, emptyMap())
            }
        }
        episodeCard.start(cardInfo(index), from = if (opening) null else cardInfo(currentIndex).number, solid = opening)
        episodeCard.status = getString(R.string.phone_player_status_finding)
        lastRxBytes = -1L
        handler.removeCallbacks(speedTick)
        handler.postDelayed(speedTick, 1000)
    }

    /** The next episode could not be opened: back to the old one with its buttons. */
    private fun dropCard() {
        if (!episodeCard.isActive) return
        episodeCard.dismiss()
        showControls()
    }

    private fun startingStatus(positionMs: Long): String =
        if (positionMs >= 10_000L) getString(R.string.phone_player_card_resuming, fmt(positionMs))
        else getString(R.string.phone_player_status_starting)

    private fun showSpinner() {
        if (!episodeCard.isActive) loading.visibility = View.VISIBLE
    }

    private fun loadStream(
        url: String,
        headers: Map<String, String>?,
        subs: List<MediaItem.SubtitleConfiguration>?,
        mime: String?,
        positionMs: Long,
        drmKid: String? = null,
        drmKey: String? = null,
        showSubtitleId: String? = null,
    ) {
        val p = player ?: return
        userPaused = false
        subtitlePreferenceApplied = false
        qualityPreferenceApplied = false
        autoTranslateTried = false
        subtitleLookupTried = false
        audioTried = null
        pendingSubtitleId = showSubtitleId
        clearTextUiOverride() // new stream → trust Exo again
        currentUrl = url
        currentHeaders = headers
        currentMime = mime
        currentDrmKid = drmKid
        currentDrmKey = drmKey
        // Scrub thumbnails: plain http(s)/local files only (not DRM, not torrents).
        seekPreview?.setSource(
            if (drmKid.isNullOrEmpty() && !isTorrentUrl(url)) url else null,
            headers,
        )
        currentSubs.clear()
        if (subs != null) currentSubs.addAll(subs)
        val httpFactory = DefaultHttpDataSource.Factory()
            .setAllowCrossProtocolRedirects(true)
        if (!headers.isNullOrEmpty()) httpFactory.setDefaultRequestProperties(headers)
        val builder = MediaItem.Builder().setUri(url)
        if (!mime.isNullOrEmpty()) builder.setMimeType(mime)
        if (subs != null) builder.setSubtitleConfigurations(subs)
        seekTarget = -1L
        // DefaultDataSource picks the reader off the URI scheme: file paths and
        // content:// (downloads, incl. a custom SAF folder) go to the local
        // readers, everything else falls through to httpFactory — so streaming
        // keeps the same headers and redirect handling it always had.
        val sourceFactory =
            DefaultMediaSourceFactory(DefaultDataSource.Factory(this, httpFactory))
        // ClearKey DRM (CENC/DASH — CNC/PlayzTV live channels). Non-DRM streams
        // pass null keys → this block is skipped and playback is unchanged.
        if (!drmKid.isNullOrEmpty() && !drmKey.isNullOrEmpty()) {
            val json =
                "{\"keys\":[{\"kty\":\"oct\",\"k\":\"$drmKey\",\"kid\":\"$drmKid\"}]," +
                        "\"type\":\"temporary\"}"
            val drmManager = DefaultDrmSessionManager.Builder()
                .setUuidAndExoMediaDrmProvider(C.CLEARKEY_UUID, FrameworkMediaDrm.DEFAULT_PROVIDER)
                .setMultiSession(false)
                .build(LocalMediaDrmCallback(json.toByteArray(Charsets.UTF_8)))
            sourceFactory.setDrmSessionManagerProvider { drmManager }
        }
        handler.removeCallbacks(startupTimeout)
        handler.postDelayed(startupTimeout, 30_000L)
        p.setMediaSource(sourceFactory.createMediaSource(builder.build()))
        if (positionMs > 0) p.seekTo(positionMs)
        p.prepare()
        p.playWhenReady = true
    }

    // ── Episode switching (via the native→Dart bridge) ───────────────────────
    private fun loadEpisode(index: Int, opening: Boolean = false) {
        if (index < 0 || index >= episodeCount || switching) return
        val bridge = MainActivity.tvBridge ?: run {
            if (opening) reportAndFinish(sourceLookupFailed = true)
            return
        }
        // Persist the outgoing episode before leaving it.
        val p = player
        if (p != null && p.duration > 0) {
            bridge.invokeMethod(
                "saveProgress",
                mapOf(
                    "index" to currentIndex,
                    "positionMs" to p.currentPosition,
                    "durationMs" to p.duration,
                ),
            )
        }
        p?.pause() // don't keep the old episode running under the spinner
        switching = true
        startCard(index, opening)

        handler.removeCallbacks(startupTimeout)
        requestEpisode(index, category, opening)
    }

    private fun requestEpisode(index: Int, requestedCategory: String, opening: Boolean = false) {
        fun fail(timedOut: Boolean) {
            switching = false
            loading.visibility = View.GONE
            if (!opening) dropCard()
            when {
                opening -> reportAndFinish(sourceLookupFailed = true)
                timedOut -> android.widget.Toast.makeText(
                    this, R.string.phone_player_error_timeout, android.widget.Toast.LENGTH_SHORT,
                ).show()
                else -> toastFail()
            }
        }

        val bridge = MainActivity.tvBridge ?: run {
            fail(false)
            return
        }
        var completed = false
        val timeout = Runnable {
            completed = true
            if (!isFinishing && !isDestroyed) fail(true)
        }

        fun complete(): Boolean {
            if (completed || isFinishing || isDestroyed) return false
            completed = true
            handler.removeCallbacks(timeout)
            return true
        }

        // Just past Dart's 60s wait for a source the viewer picked; Dart answers
        // sooner for everything else.
        handler.postDelayed(timeout, 65_000L)
        bridge.invokeMethod(
            "resolveEpisode",
            mapOf("index" to index, "category" to requestedCategory, "opening" to opening),
            object : MethodChannel.Result {
                override fun success(result: Any?) {
                    if (!complete()) return
                    @Suppress("UNCHECKED_CAST")
                    val resolved = result as? Map<String, Any?>
                    if (resolved == null || (resolved["url"] as? String).isNullOrEmpty()) {
                        fail(false)
                        return
                    }
                    applyResolved(index, resolved)
                }

                override fun error(code: String, msg: String?, details: Any?) {
                    if (complete()) fail(false)
                }

                override fun notImplemented() {
                    if (complete()) fail(false)
                }
            },
        )
    }

    private fun updateAspectRatioButtonVisibility() {
        val videoRatio = lastVideoRatio ?: run {
            btnAspectRatio.isVisible = false // no video size known yet
            return
        }

        val containerWidth = playerView.width
        val containerHeight = playerView.height
        if (containerWidth == 0 || containerHeight == 0) return // not laid out yet

        val containerRatio = containerWidth.toFloat() / containerHeight
        val ratiosMatch = kotlin.math.abs(videoRatio - containerRatio) < 0.01f

        btnAspectRatio.isVisible = !ratiosMatch
    }

    private fun changeAspectRatio() {
        currentAspectRatio = (++currentAspectRatio) % aspectRatios.size

        val currentValue = aspectRatios[currentAspectRatio]
        playerView.resizeMode = currentValue.third
        btnAspectRatio.text = currentValue.first
        val drawable = ContextCompat.getDrawable(this, currentValue.second)
        btnAspectRatio.setCompoundDrawablesWithIntrinsicBounds(drawable, null, null, null)
    }

    private fun applyResolved(index: Int, m: Map<String, Any?>) {
        val url = m["url"] as? String
        if (url.isNullOrEmpty()) { switching = false; loading.visibility = View.GONE; dropCard(); toastFail(); return }
        @Suppress("UNCHECKED_CAST")
        val headers = m["headers"] as? Map<String, String>
        val mime = m["mimeType"] as? String
        val positionMs = (m["positionMs"] as? Number)?.toLong() ?: 0L
        currentIndex = index
        episodeCard.status = startingStatus(positionMs)
        currentSourceInfo = m
        currentSourceUrl = url
        providerName = (m["providerName"] as? String).orEmpty()
        failedMirrors.clear()
        refreshedForbidden = false
        forbiddenSeen = false
        // New episode / cut: back to the user's decoder pick (phone 1934-1939).
        swRetriedUrl = null
        val startMode = startDecoderMode()
        if (decoderMode != startMode) {
            decoderMode = startMode
            rebuildPlayer(startMode)
        }
        episodeSources = emptyList()
        skipIntervals = emptyList()
        timeBar.setSegments(emptyList())
        skipsFetchedFor = -1
        timingReportedFor = -1
        subtitlePicked = false
        autoSkipped.clear() // new episode → its OP/ED may auto-skip again
        hideSkip()
        loadStream(
            url, headers, subsFromMap(m["subtitles"]), mime, positionMs,
            m["drmKid"] as? String, m["drmKey"] as? String,
        )
        updateEpisodeUi()
        fetchSources() // refresh the Server picker for the new episode/category
        if (!episodeCard.isActive) bumpControls()
        switching = false // new media's buffering now drives the spinner
        // Refresh Audio/Subs checkmarks for the newly loaded cut.
        if (avMenuActive) rebuildAvMenuDeferred()
    }

    private fun subsFromMap(raw: Any?): List<MediaItem.SubtitleConfiguration>? {
        @Suppress("UNCHECKED_CAST")
        val list = raw as? List<Map<String, Any?>> ?: return null
        if (list.isEmpty()) return null
        // The source's own default, else the first one: what "Auto" shows.
        val default = list.indexOfFirst { it["isDefault"] == true }.coerceAtLeast(0)
        return list.mapIndexedNotNull { i, s ->
            val u = s["url"] as? String ?: return@mapIndexedNotNull null
            MediaItem.SubtitleConfiguration.Builder(android.net.Uri.parse(u))
                .setMimeType(subtitleMimeType(s["format"] as? String ?: "", u))
                .setLanguage(s["lang"] as? String)
                .setLabel(s["label"] as? String)
                .setSelectionFlags(if (i == default) C.SELECTION_FLAG_DEFAULT else 0)
                .build()
        }
    }

    private fun updateEpisodeUi() {
        val label = episodeLabels.getOrNull(currentIndex) ?: ""
        findViewById<TextView>(R.id.episode_label).apply {
            text = label
            visibility = if (label.isBlank()) View.GONE else View.VISIBLE
        }
        val isFiller = currentIndex < fillerFlags.size && fillerFlags[currentIndex]
        fillerBadge.visibility = if (isFiller) View.VISIBLE else View.GONE
        val hasNext = currentIndex < episodeCount - 1
        btnNext.isEnabled = hasNext
        btnNext.isFocusable = hasNext
        btnNext.alpha = if (hasNext) 1f else 0.35f
    }

    /** Synopsis / year / cast aren't known on Home launches: ask Dart once, the first time the sheet is due. */
    private fun requestPauseInfo() {
        if (pauseInfoAsked || pauseSynopsis.isNotBlank() || pauseCast.isNotEmpty()) return
        pauseInfoAsked = true
        MainActivity.tvBridge?.invokeMethod("pauseInfo", null, object : MethodChannel.Result {
            override fun success(result: Any?) {
                val m = result as? Map<*, *> ?: return
                (m["synopsis"] as? String)?.takeIf { it.isNotBlank() }?.let { pauseSynopsis = it }
                (m["year"] as? String)?.takeIf { it.isNotBlank() }?.let { pauseYear = it }
                @Suppress("UNCHECKED_CAST")
                (m["cast"] as? List<String>)?.takeIf { it.isNotEmpty() }?.let { pauseCast = it }
                if (pauseSheet.visibility == View.VISIBLE) fillPauseSheet()
            }
            override fun error(code: String, msg: String?, details: Any?) {}
            override fun notImplemented() {}
        })
    }

    /** Late filler info from Dart (Jikan fetch finished after launch). */
    fun applyFillerInfo(flags: BooleanArray?, autoSkip: Boolean?) {
        runOnUiThread {
            if (flags != null) fillerFlags = flags
            if (autoSkip != null) autoSkipFiller = autoSkip
            updateEpisodeUi()
        }
    }

    /**
     * Next index when advancing (autoplay or Next button). When
     * [autoSkipFiller] is on, jumps past consecutive fillers — but never
     * strands the user (if everything left is filler, returns immediate next).
     * Mirrors Dart [nextAutoplayIndex].
     */
    private fun nextAutoplayIndex(): Int {
        val immediate = currentIndex + 1
        if (immediate >= episodeCount) return immediate
        if (!autoSkipFiller || fillerFlags.isEmpty()) return immediate
        var target = immediate
        while (target < episodeCount &&
            target < fillerFlags.size &&
            fillerFlags[target]
        ) {
            target++
        }
        if (target >= episodeCount) return immediate
        return target
    }

    /** Push position+duration to Dart (Discord bar + resume). */
    private fun reportTiming(
        positionMs: Long? = null,
        playing: Boolean? = null,
        onlyOncePerEpisode: Boolean = false,
    ) {
        val p = player ?: return
        if (p.duration <= 0) return
        if (onlyOncePerEpisode && timingReportedFor == currentIndex) return
        timingReportedFor = currentIndex
        MainActivity.tvBridge?.invokeMethod(
            "saveProgress",
            mapOf(
                "index" to currentIndex,
                "positionMs" to (positionMs ?: p.currentPosition).coerceAtLeast(0L),
                "durationMs" to p.duration,
                "playing" to (playing ?: !userPaused),
            ),
        )
    }

    private fun reportEnded() {
        val p = player ?: return
        MainActivity.tvBridge?.invokeMethod(
            "saveProgress",
            mapOf(
                "index" to currentIndex,
                "positionMs" to p.currentPosition.coerceAtLeast(0L),
                "durationMs" to p.duration.coerceAtLeast(0L),
                "playing" to false,
                "completed" to true,
            ),
        )
    }

    /** First time this episode is ready — Discord needs an end timestamp. */
    private fun reportTimingIfNeeded() = reportTiming(onlyOncePerEpisode = true)

    private fun toastFail() = android.widget.Toast.makeText(
        this, "Couldn't load that episode", android.widget.Toast.LENGTH_SHORT,
    ).show()

    /** Cache the current episode's mirror list for the Server picker. */
    /** [refresh] asks Dart for a full fresh resolve (expired links after a 403). */
    private fun fetchSources(refresh: Boolean = false, onReady: (() -> Unit)? = null) {
        val bridge = MainActivity.tvBridge ?: run { onReady?.invoke(); return }
        val index = currentIndex
        val requestedCategory = category
        bridge.invokeMethod(
            "sourcesFor",
            mapOf("index" to index, "category" to requestedCategory, "refresh" to refresh),
            object : MethodChannel.Result {
                override fun success(result: Any?) {
                    if (isFinishing || isDestroyed) return
                    // Stale reply (episode or cut changed): keep the current
                    // list but still release the waiter instead of letting it
                    // sit out its 30 s timeout.
                    if (currentIndex == index && category == requestedCategory) {
                        @Suppress("UNCHECKED_CAST")
                        episodeSources = (result as? List<Map<String, Any?>>) ?: emptyList()
                    }
                    onReady?.invoke()
                }
                override fun error(code: String, msg: String?, details: Any?) { onReady?.invoke() }
                override fun notImplemented() { onReady?.invoke() }
            },
        )
    }

    /** Fetch skip intervals for the current episode. */
    private fun fetchSkips() {
        val bridge = MainActivity.tvBridge ?: return
        val p = player ?: return
        val index = currentIndex
        skipsFetchedFor = index
        bridge.invokeMethod(
            "skipsFor",
            mapOf("index" to index, "durationMs" to p.duration.coerceAtLeast(0)),
            object : MethodChannel.Result {
                override fun success(result: Any?) {
                    if (currentIndex != index || player !== p) return
                    @Suppress("UNCHECKED_CAST")
                    val list = result as? List<Map<String, Any?>> ?: emptyList()
                    skipIntervals = list.mapNotNull {
                        val s = (it["start"] as? Number)?.toLong() ?: return@mapNotNull null
                        val e = (it["end"] as? Number)?.toLong() ?: return@mapNotNull null
                        Skip(s, e, (it["type"] as? String) ?: "op")
                    }
                    timeBar.setSegments(skipIntervals.map { it.start to it.end })
                }
                override fun error(code: String, msg: String?, details: Any?) {}
                override fun notImplemented() {}
            },
        )
    }

    /** Show/hide the Skip pill based on the current position (called each tick). */
    /**
     * Jump past the opening / ending without a press, when the user opted in.
     * Returns true when a skip fired, so the caller stops before flashing the
     * pill for the interval we just left.
     */
    private fun maybeAutoSkip(p: ExoPlayer): Boolean {
        if (skipIntervals.isEmpty() || switching) return false
        if (!autoSkipOp && !autoSkipEd && !autoSkipRecap) return false
        val pos = p.currentPosition
        val iv = skipIntervals.firstOrNull {
            // "recap" is checked first: it doesn't end in "ed", so without its
            // own branch it would ride on the opening toggle.
            val on = when {
                it.type == "recap" -> autoSkipRecap
                it.type.endsWith("ed") -> autoSkipEd
                else -> autoSkipOp
            }
            // Leave the last second alone — skipping there saves nothing.
            on && it.start !in autoSkipped && pos >= it.start && pos < it.end - 1000L
        } ?: return false
        autoSkipped.add(iv.start)
        hideSkip()
        p.seekTo(iv.end)
        reportTiming(positionMs = iv.end)
        return true
    }

    private fun updateSkip() {
        val p = player ?: return
        // Auto-skip is its own feature — it runs even with the pill toggled off.
        if (maybeAutoSkip(p)) return
        // Respect the Settings "Skip intro button" toggle.
        if (!skipIntroEnabled) {
            if (skipButton.visibility == View.VISIBLE) hideSkip()
            return
        }
        if (menuOpen || switching) {
            if (skipButton.visibility == View.VISIBLE) skipButton.visibility = View.GONE
            return
        }
        val pos = p.currentPosition
        val iv = skipIntervals.firstOrNull { pos >= it.start && pos < it.end }
        if (iv == null) {
            if (skipButton.visibility == View.VISIBLE) hideSkip()
            return
        }
        activeSkipEnd = iv.end
        skipTitle.text = getString(
            when {
                iv.type == "recap" -> R.string.tv_skip_recap
                iv.type.endsWith("ed") -> R.string.tv_skip_ending
                else -> R.string.tv_skip_intro
            },
        )
        skipSub.text = getString(R.string.tv_ends_at, fmt(iv.end))
        if (skipButton.visibility != View.VISIBLE) {
            skipButton.visibility = View.VISIBLE
            // Auto-focus once so OK skips immediately. The D-pad can then move off it
            // and back — ▼ from the video reaches it, ▲ from the button row too.
            if (!rowFocused && !menuOpen) skipButton.requestFocus()
        }
    }

    /**
     * Applies the shared skip settings so player and remote buttons have one configuration.
     * [settings] holds `skipIntro`, `megaSkip` and `megaSkipSeconds` (clamped
     * to 5..180); pushed from Dart via [RemoteCompanionBridge] (`receiverSkipPrefs`).
     */
    fun companionSkipPrefs(settings: org.json.JSONObject) {
        skipIntroEnabled = settings.optBoolean("skipIntro", true)
        megaSkipSecs = settings.optInt("megaSkipSeconds", 85).coerceIn(5, 180)
        intent.putExtra(EXTRA_MEGASKIP, settings.optBoolean("megaSkip", true))
        if (::btnMegaskip.isInitialized) {
            btnMegaskip.text = "+${megaSkipSecs}s"
            btnMegaskip.visibility = if (intent.getBooleanExtra(EXTRA_MEGASKIP, true)) View.VISIBLE else View.GONE
        }
        if (::skipButton.isInitialized) updateSkip()
    }

    /** Seeks past the skip interval under the playhead; used by the phone remote's Skip Intro. */
    private fun performIntroSkip() {
        val p = player ?: return
        val interval = skipIntervals.firstOrNull { p.currentPosition >= it.start && p.currentPosition < it.end } ?: return
        p.seekTo(interval.end); seekTarget = -1L; reportTiming(positionMs = interval.end); hideSkip()
    }

    private fun hideSkip() {
        val wasFocused = skipButton.isFocused
        skipButton.visibility = View.GONE
        activeSkipEnd = -1L
        if (wasFocused) root.requestFocus()
    }

    private fun isTorrentUrl(url: String): Boolean {
        val u = url.lowercase()
        return u.startsWith("magnet:") || u.endsWith(".torrent") || u.contains(".torrent?")
    }

    /**
     * Phone parity: walk EVERY untried mirror of this episode (no cap). When
     * none is left and a mirror answered HTTP 403, ask Dart once for fresh
     * links (`sourcesFor` with refresh:true) and try again. Ends only when no
     * untried mirror remains or a 30 s wait for the list runs out.
     */
    private fun recoverPlaybackError(code: String, message: String?, forbidden: Boolean = false) {
        val failedUrl = currentUrl ?: return finishPlaybackError(code, message)
        failedMirrors.add(failedUrl)
        if (forbidden) forbiddenSeen = true
        val index = currentIndex
        switching = true
        episodeCard.status = getString(R.string.phone_player_status_retrying)
        showSpinner()
        var completed = false
        val timeout = Runnable {
            completed = true
            if (!isFinishing && !isDestroyed) finishPlaybackError(code, message)
        }
        handler.postDelayed(timeout, 30_000L)

        fun nextUntried(): Int = episodeSources.indexOfFirst { source ->
            val url = source["url"] as? String
            url != null && url.isNotBlank() && url !in failedMirrors && !isTorrentUrl(url)
        }

        /** Returns false when the wait is over or no longer ours. */
        fun stillWaiting(): Boolean {
            if (completed || isFinishing || isDestroyed) return false
            if (currentIndex != index) {
                // The episode moved on underneath us: just let go.
                completed = true
                handler.removeCallbacks(timeout)
                switching = false
                return false
            }
            return true
        }

        fun settle(next: Int) {
            completed = true
            handler.removeCallbacks(timeout)
            switching = false
            if (next >= 0) loadSource(next) else finishPlaybackError(code, message)
        }

        fetchSources {
            if (!stillWaiting()) return@fetchSources
            val next = nextUntried()
            if (next < 0 && forbiddenSeen && !refreshedForbidden) {
                refreshedForbidden = true
                // Re-arm the 30 s wait for the slower full resolve.
                handler.removeCallbacks(timeout)
                handler.postDelayed(timeout, 30_000L)
                fetchSources(refresh = true) {
                    if (!stillWaiting()) return@fetchSources
                    settle(nextUntried())
                }
                return@fetchSources
            }
            settle(next)
        }
    }

    private fun finishPlaybackError(code: String, message: String?) {
        MainActivity.tvBridge?.invokeMethod(
            "playbackError",
            mapOf("errorCode" to code, "message" to message, "index" to currentIndex),
        )
        reportAndFinish(playbackError = true)
    }

    /** Switch to a different mirror for the current episode, keeping position. A
     *  magnet/.torrent is streamed via Dart (TorrentService → local URL) first. */
    private fun loadSource(i: Int) {
        val s = episodeSources.getOrNull(i) ?: return
        val url = s["url"] as? String ?: return
        @Suppress("UNCHECKED_CAST")
        val headers = s["headers"] as? Map<String, String>
        val subs = subsFromMap(s["subtitles"])
        val mime = s["mimeType"] as? String
        val pos = player?.currentPosition ?: 0L
        val kid = s["drmKid"] as? String
        val key = s["drmKey"] as? String
        if (!isTorrentUrl(url)) {
            currentSourceInfo = s
            currentSourceUrl = url
            loadStream(url, headers, subs, mime, pos, kid, key)
            return
        }
        showSpinner()
        MainActivity.tvBridge?.invokeMethod(
            "resolveTorrent",
            mapOf("url" to url),
            object : MethodChannel.Result {
                override fun success(result: Any?) {
                    val local = result as? String
                    if (local == null) { loading.visibility = View.GONE; toastFail() }
                    else {
                        // Only now is this the source playing (a failed torrent
                        // keeps the previous one on screen and in Info).
                        currentSourceInfo = s
                        currentSourceUrl = url
                        loadStream(local, headers, subs, mime, pos)
                    }
                }
                override fun error(code: String, msg: String?, details: Any?) {
                    loading.visibility = View.GONE; toastFail()
                }
                override fun notImplemented() {
                    loading.visibility = View.GONE; toastFail()
                }
            },
        )
    }

    /** Sub ⇄ Dub: re-resolve the current episode in the other category. */
    private fun switchCategory(cat: String) {
        if (cat == category || switching) return
        val bridge = MainActivity.tvBridge ?: return
        val p = player
        if (p != null && p.duration > 0) {
            bridge.invokeMethod(
                "saveProgress",
                mapOf("index" to currentIndex, "positionMs" to p.currentPosition, "durationMs" to p.duration),
            )
        }
        p?.pause()
        handler.removeCallbacks(startupTimeout)
        switching = true
        loading.visibility = View.VISIBLE
        category = cat
        // Optimistic checkmark — menu used to stay on the previous pick until
        // a full rebuild happened for another reason (looked like Sub never
        // selected / Dub kept the tick).
        lastFocusLabel = if (cat == "dub") "Dub" else "Sub"
        if (avMenuActive) rebuildAvMenuDeferred()
        // Persist cut, then resolve. Chaining avoids racing setCategory's
        // episode-list refresh against resolveEpisode (opaque Sub/Dub urls).
        bridge.invokeMethod(
            "setCategory",
            mapOf("category" to cat),
            object : MethodChannel.Result {
                override fun success(result: Any?) = resolveAfterCategory(cat)
                override fun error(code: String, msg: String?, details: Any?) =
                    resolveAfterCategory(cat)
                override fun notImplemented() = resolveAfterCategory(cat)
            },
        )
    }

    private fun resolveAfterCategory(cat: String) {
        if (!isFinishing && !isDestroyed) requestEpisode(currentIndex, cat)
    }

    // ── Options menu (Quality / Audio / Subtitles / Speed / Volume) ───────────
    private fun resetMenuPanelLayout() {
        val scroll = menuPanel as? LockedScrollView ?: return
        scroll.scrollLocked = false
        scroll.isFillViewport = false
        menuContent.layoutParams = menuContent.layoutParams.apply {
            height = android.view.ViewGroup.LayoutParams.WRAP_CONTENT
        }
    }

    /** Header + range rail stay fixed; only the inner episode list scrolls. */
    private fun prepareEpisodesPanelLayout() {
        val scroll = menuPanel as? LockedScrollView ?: return
        scroll.scrollLocked = true
        scroll.isFillViewport = true
        scroll.scrollTo(0, 0)
        menuContent.layoutParams = menuContent.layoutParams.apply {
            height = android.view.ViewGroup.LayoutParams.MATCH_PARENT
        }
    }

    private fun episodeListScroll(): android.widget.ScrollView =
        android.widget.ScrollView(this).apply {
            tag = "episode-list-scroll"
            layoutParams = android.widget.LinearLayout.LayoutParams(
                android.view.ViewGroup.LayoutParams.MATCH_PARENT,
                0,
                1f,
            )
            isVerticalScrollBarEnabled = false
            overScrollMode = View.OVER_SCROLL_NEVER
        }

    /** Opens the menu as a small popover right above the button that opened it. */
    private fun showPanel() {
        // Controls stay up under the popover (the opener lights up); no blur, just
        // flat translucent fills.
        showControls()
        cancelAutoHide()
        val scroll = menuPanel as LockedScrollView
        val dm = resources.displayMetrics
        val episodes = menuOpener === btnEpisodes
        val info = menuOpener === btnInfo
        val width = dp(
            when {
                episodes && episodeRangeCount() > 1 -> 520
                episodes -> 340
                info -> 360
                else -> 300
            },
        )
        val lp = scroll.layoutParams as android.widget.FrameLayout.LayoutParams
        lp.width = width
        lp.height = if (episodes) dp(260) else android.view.ViewGroup.LayoutParams.WRAP_CONTENT
        lp.gravity = Gravity.BOTTOM or Gravity.END
        scroll.maxHeightPx = dp(if (info) 330 else 280)
        // Right edge lines up with the opener's right edge; bottom sits above the row.
        val opener = menuOpener
        var endMargin = dp(44)
        var bottomMargin = dp(130)
        var openerCenterX = dm.widthPixels - dp(44) - width / 2f
        if (opener != null && opener.isShown && opener.width > 0) {
            val loc = IntArray(2)
            opener.getLocationInWindow(loc)
            openerCenterX = loc[0] + opener.width / 2f
            endMargin = (dm.widthPixels - (loc[0] + opener.width))
                .coerceIn(dp(24), (dm.widthPixels - width - dp(24)).coerceAtLeast(dp(24)))
            val rowLoc = IntArray(2)
            buttonRow.getLocationInWindow(rowLoc)
            bottomMargin = (dm.heightPixels - rowLoc[1] + dp(10)).coerceAtLeast(dp(60))
        }
        lp.marginEnd = endMargin
        lp.bottomMargin = bottomMargin
        scroll.layoutParams = lp
        scroll.background = android.graphics.drawable.GradientDrawable().apply {
            cornerRadius = dp(24).toFloat()
            setColor(POPOVER_FILL)
            setStroke(dp(1), GLASS_STROKE)
        }
        // Row buttons must not steal focus from the open menu.
        (buttonRow as android.view.ViewGroup).descendantFocusability =
            android.view.ViewGroup.FOCUS_BLOCK_DESCENDANTS
        menuOpen = true
        menuPanel.visibility = View.VISIBLE
        menuPanel.scrollTo(0, 0)
        // Springs open out of the button that opened it, so it is obvious where it came from.
        menuPanel.animate().cancel()
        menuPanel.alpha = 0f
        menuPanel.scaleX = 0.3f
        menuPanel.scaleY = 0.3f
        menuPanel.doOnLayout { v ->
            v.pivotX = (openerCenterX - v.left).coerceIn(0f, v.width.toFloat())
            v.pivotY = v.height.toFloat()
            v.animate().alpha(1f).scaleX(1f).scaleY(1f).setDuration(260)
                .setInterpolator(android.view.animation.OvershootInterpolator(0.7f)).start()
        }
        circleButtons.forEach { applyCircleFocus(it, false) }
        btnHint.visibility = View.INVISIBLE
    }

    /** Builds the menu content and shows the panel, landing focus on the last
     *  chosen / currently-selected option instead of always the first row. */
    private fun showMenu(opener: View, build: () -> Unit) {
        menuOpener = opener
        firstSelectedRow = null
        focusTarget = null
        // Quality / Sources / Episodes are flat menus — not the AV stack.
        if (opener !== btnAudioSubs) {
            avMenuActive = false
            avStack.clear()
        }
        resetMenuPanelLayout()
        menuContent.removeAllViews()
        build()
        showPanel()
        menuContent.post {
            (focusTarget ?: firstSelectedRow ?: firstFocusable(menuContent))?.requestFocus()
        }
    }

    /** Quality — HLS variants or the distinct per-source resolutions. */
    private fun openQualityMenu() = showMenu(btnQuality) { buildQualityMenu() }

    /** Sources — the full resolved stream/mirror list. */
    private fun openSourcesMenu() = fetchSources {
        if (!isFinishing && !isDestroyed) showMenu(btnSources) { buildSourcesMenu() }
    }

    /** The "Episodes" list — jump to any episode via the same bridge switch. */
    private fun openEpisodes() {
        menuOpener = btnEpisodes
        firstSelectedRow = null
        focusTarget = null
        avMenuActive = false
        avStack.clear()
        episodeRangeIndex = if (episodeCount > 0) currentIndex / EPISODE_RANGE_CHUNK else 0
        buildEpisodesPanel()
        showPanel()
        menuContent.post { focusEpisodeMenuTarget() }
    }

    private fun episodeRangeCount(): Int =
        if (episodeCount <= 0) 0
        else (episodeCount + EPISODE_RANGE_CHUNK - 1) / EPISODE_RANGE_CHUNK

    private fun episodeDisplayNumber(index: Int): Int {
        val label = episodeLabels.getOrNull(index) ?: return index + 1
        val m = Regex("""Episode\s+(\d+)""", RegexOption.IGNORE_CASE).find(label)
        return m?.groupValues?.get(1)?.toIntOrNull() ?: (index + 1)
    }

    private fun episodeRangeLabel(rangeIndex: Int): String {
        if (episodeCount == 0) return ""
        val startIdx = (rangeIndex * EPISODE_RANGE_CHUNK).coerceIn(0, episodeCount - 1)
        val endIdx = ((rangeIndex + 1) * EPISODE_RANGE_CHUNK - 1).coerceIn(0, episodeCount - 1)
        return "${episodeDisplayNumber(startIdx)}–${episodeDisplayNumber(endIdx)}"
    }

    private fun buildEpisodesPanel() {
        menuContent.removeAllViews()
        resetMenuPanelLayout()
        prepareEpisodesPanelLayout()
        sectionHeader("Episodes")
        val rangeCount = episodeRangeCount()
        if (rangeCount <= 1) {
            val listScroll = episodeListScroll()
            val list = android.widget.LinearLayout(this).apply {
                orientation = android.widget.LinearLayout.VERTICAL
                layoutParams = android.widget.FrameLayout.LayoutParams(
                    android.view.ViewGroup.LayoutParams.MATCH_PARENT,
                    android.view.ViewGroup.LayoutParams.WRAP_CONTENT,
                )
            }
            addEpisodeRows(0, episodeCount, list)
            listScroll.addView(list)
            menuContent.addView(listScroll)
            return
        }
        episodeRangeIndex = episodeRangeIndex.coerceIn(0, rangeCount - 1)
        val start = episodeRangeIndex * EPISODE_RANGE_CHUNK
        val end = minOf(start + EPISODE_RANGE_CHUNK, episodeCount)

        // Pin the range rail on the left; only the episode list scrolls.
        val body = android.widget.LinearLayout(this).apply {
            orientation = android.widget.LinearLayout.HORIZONTAL
            gravity = Gravity.TOP
            layoutParams = android.widget.LinearLayout.LayoutParams(
                android.view.ViewGroup.LayoutParams.MATCH_PARENT,
                0,
                1f,
            )
        }

        val rail = android.widget.LinearLayout(this).apply {
            orientation = android.widget.LinearLayout.VERTICAL
            layoutParams = android.widget.LinearLayout.LayoutParams(
                dp(96),
                android.view.ViewGroup.LayoutParams.WRAP_CONTENT,
            ).apply {
                marginEnd = dp(12)
                gravity = Gravity.TOP
            }
        }
        for (r in 0 until rangeCount) {
            rail.addView(
                rangeChip(
                    rangeIndex = r,
                    label = episodeRangeLabel(r),
                    selected = r == episodeRangeIndex,
                ) {
                    if (r != episodeRangeIndex) {
                        episodeRangeIndex = r
                        firstSelectedRow = null
                        focusTarget = null
                        buildEpisodesPanel()
                        menuContent.post { focusEpisodeMenuTarget(preferRange = true) }
                    }
                },
            )
            if (r < rangeCount - 1) {
                rail.addView(
                    View(this).apply {
                        layoutParams = android.widget.LinearLayout.LayoutParams(
                            android.view.ViewGroup.LayoutParams.MATCH_PARENT,
                            dp(8),
                        )
                    },
                )
            }
        }

        // Many ranges (>~700 eps): rail gets its own locked scroll — stays put
        // while browsing episodes; unlock only when a chip holds focus.
        val railContainer: View = if (rangeCount > 14) {
            LockedScrollView(this).apply {
                tag = "range-rail-scroll"
                scrollLocked = true
                layoutParams = android.widget.LinearLayout.LayoutParams(
                    dp(96),
                    android.view.ViewGroup.LayoutParams.MATCH_PARENT,
                ).apply { marginEnd = dp(12) }
                isVerticalScrollBarEnabled = false
                overScrollMode = View.OVER_SCROLL_NEVER
                isFocusable = false
                addView(
                    rail.apply {
                        layoutParams = android.widget.FrameLayout.LayoutParams(
                            android.view.ViewGroup.LayoutParams.MATCH_PARENT,
                            android.view.ViewGroup.LayoutParams.WRAP_CONTENT,
                        )
                    },
                )
            }
        } else {
            rail
        }
        body.addView(railContainer)

        val listScroll = episodeListScroll().apply {
            layoutParams = android.widget.LinearLayout.LayoutParams(
                0,
                android.view.ViewGroup.LayoutParams.MATCH_PARENT,
                1f,
            )
        }
        val list = android.widget.LinearLayout(this).apply {
            orientation = android.widget.LinearLayout.VERTICAL
            layoutParams = android.widget.FrameLayout.LayoutParams(
                android.view.ViewGroup.LayoutParams.MATCH_PARENT,
                android.view.ViewGroup.LayoutParams.WRAP_CONTENT,
            )
        }
        addEpisodeRows(start, end, list)
        listScroll.addView(list)
        body.addView(listScroll)
        menuContent.addView(body)
        scrollRangeRailToSelected()
    }

    private fun rangeRailScroll(): LockedScrollView? =
        menuContent.findViewWithTag("range-rail-scroll") as? LockedScrollView

    private fun setRangeRailLocked(locked: Boolean) {
        rangeRailScroll()?.scrollLocked = locked
    }

    private fun scrollRangeRailToSelected() {
        val scroll = rangeRailScroll() ?: return
        val chip = menuContent.findViewWithTag<View>("range-$episodeRangeIndex") ?: return
        scroll.post { scroll.scrollToIgnoringLock(0, chip.top.coerceAtLeast(0)) }
    }

    private fun addEpisodeRows(
        from: Int,
        until: Int,
        parent: android.widget.LinearLayout,
    ) {
        for (i in from until until) {
            val label = episodeLabels.getOrNull(i) ?: "Episode ${i + 1}"
            val isFiller = i < fillerFlags.size && fillerFlags[i]
            val rowLabel = if (isFiller) "$label  · FILLER" else label
            episodeOption(parent, i, rowLabel, selected = i == currentIndex) {
                if (i != currentIndex) loadEpisode(i)
            }
        }
    }

    private fun rangeChip(
        rangeIndex: Int,
        label: String,
        selected: Boolean,
        onSelect: () -> Unit,
    ): TextView {
        return TextView(this).apply {
            tag = "range-$rangeIndex"
            text = label
            textSize = 13f
            gravity = Gravity.CENTER
            isFocusable = true
            isFocusableInTouchMode = true
            minHeight = dp(32)
            setPadding(dp(10), dp(8), dp(10), dp(8))
            setTextColor(if (selected) android.graphics.Color.WHITE else 0xFFE8E8EC.toInt())
            if (selected) setTypeface(typeface, android.graphics.Typeface.BOLD)
            background = rangeChipBg(selected, focused = false)
            onFocusChangeListener = View.OnFocusChangeListener { v, has ->
                if (has) setRangeRailLocked(false)
                v.background = rangeChipBg(selected, has)
                (v as TextView).setTextColor(
                    if (has) android.graphics.Color.BLACK
                    else if (selected) android.graphics.Color.WHITE else 0xFFE8E8EC.toInt(),
                )
            }
            bindSingleTapActivate { onSelect() }
            setOnKeyListener { _, keyCode, event ->
                if (event.action != KeyEvent.ACTION_DOWN) return@setOnKeyListener false
                if (keyCode == KeyEvent.KEYCODE_DPAD_RIGHT) {
                    focusEpisodeFromRangeChip()
                    true
                } else false
            }
        }
    }

    private fun focusSelectedRangeChip() {
        menuContent.findViewWithTag<View>("range-$episodeRangeIndex")?.requestFocus()
    }

    private fun focusEpisodeFromRangeChip() {
        val rangeStart = episodeRangeIndex * EPISODE_RANGE_CHUNK
        val rangeEnd = minOf(rangeStart + EPISODE_RANGE_CHUNK, episodeCount)
        val target = if (currentIndex in rangeStart until rangeEnd) {
            currentIndex
        } else {
            rangeStart
        }
        val row = menuContent.findViewWithTag<View>("ep-$target")
        row?.requestFocus()
        row?.let { scrollEpisodeIntoView(it) }
    }

    private fun rangeChipBg(selected: Boolean, focused: Boolean): android.graphics.drawable.GradientDrawable {
        return android.graphics.drawable.GradientDrawable().apply {
            cornerRadius = dp(20).toFloat()
            setColor(if (focused) android.graphics.Color.WHITE else if (selected) 0x57FFFFFF else ROW_FILL)
        }
    }

    private fun episodeOption(
        parent: android.widget.LinearLayout,
        index: Int,
        label: String,
        selected: Boolean,
        onSelect: () -> Unit,
    ) {
        val row = TextView(this).apply {
            tag = "ep-$index"
            text = label
            setTextColor(if (selected) android.graphics.Color.WHITE else 0xFFB6B6C0.toInt())
            textSize = 14f
            maxLines = 1
            ellipsize = android.text.TextUtils.TruncateAt.END
            if (selected) setTypeface(typeface, android.graphics.Typeface.BOLD)
            isFocusable = true
            setPadding(dp(16), dp(8), dp(16), dp(8))
            background = pillBg(if (selected) ROW_SELECTED else ROW_FILL)
            onFocusChangeListener = View.OnFocusChangeListener { v, has ->
                if (has) setRangeRailLocked(true)
                v.background = pillBg(if (has) android.graphics.Color.WHITE else if (selected) ROW_SELECTED else ROW_FILL)
                (v as TextView).setTextColor(
                    if (has) android.graphics.Color.BLACK
                    else if (selected) android.graphics.Color.WHITE else 0xFFB6B6C0.toInt(),
                )
            }
            bindSingleTapActivate {
                lastFocusLabel = label
                onSelect()
                closeMenu()
            }
            setOnKeyListener { _, keyCode, event ->
                if (event.action != KeyEvent.ACTION_DOWN) return@setOnKeyListener false
                if (keyCode == KeyEvent.KEYCODE_DPAD_LEFT &&
                    episodeRangeCount() > 1
                ) {
                    focusSelectedRangeChip()
                    true
                } else false
            }
        }
        if (selected && firstSelectedRow == null) firstSelectedRow = row
        if (label == lastFocusLabel) focusTarget = row
        parent.addView(
            row,
            android.widget.LinearLayout.LayoutParams(
                android.view.ViewGroup.LayoutParams.MATCH_PARENT,
                android.view.ViewGroup.LayoutParams.WRAP_CONTENT,
            ).apply { bottomMargin = dp(3) },
        )
    }

    private fun focusEpisodeMenuTarget(preferRange: Boolean = false) {
        if (preferRange) {
            menuContent.findViewWithTag<TextView>("range-$episodeRangeIndex")?.requestFocus()
            return
        }
        val target = menuContent.findViewWithTag<View>("ep-$currentIndex")
        target?.requestFocus()
        target?.let { scrollEpisodeIntoView(it) }
            ?: firstSelectedRow?.requestFocus()
            ?: firstFocusable(menuContent)?.requestFocus()
    }

    private fun scrollEpisodeIntoView(row: View) {
        var parent = row.parent
        while (parent != null) {
            if (parent is android.widget.ScrollView && parent.tag == "episode-list-scroll") {
                val scroll = parent
                scroll.post { scroll.smoothScrollTo(0, row.top) }
                return
            }
            parent = (parent as? View)?.parent
        }
    }

    private fun closeMenu() {
        menuOpen = false
        avMenuActive = false
        avStack.clear()
        menuPanel.visibility = View.GONE
        menuContent.removeAllViews()
        resetMenuPanelLayout()
        (buttonRow as android.view.ViewGroup).descendantFocusability =
            android.view.ViewGroup.FOCUS_AFTER_DESCENDANTS
        circleButtons.forEach { applyCircleFocus(it, false) }
        bumpControls()
        (menuOpener ?: root).requestFocus()
    }

    private fun firstFocusable(group: android.view.ViewGroup): View? {
        for (i in 0 until group.childCount) {
            val c = group.getChildAt(i)
            if (c.isFocusable) return c
        }
        return null
    }

    /** Quality menu — mirrors the phone: the renditions of the stream that is
     *  playing (an adaptive HLS/DASH master's video tracks), else the single
     *  resolution it decodes at. Never other sources' labels. */
    private fun buildQualityMenu() {
        val p = player ?: return
        val groups = p.currentTracks.groups
        val video = groups.filter { it.type == C.TRACK_TYPE_VIDEO && it.isSupported }
        val videoTracks = video.flatMap { g -> (0 until g.length).map { g to it } }
            .filter { (g, i) -> g.isTrackSupported(i) }

        if (videoTracks.size > 1) {
            val overridden = p.trackSelectionParameters.overrides.keys.any {
                video.any { g -> g.mediaTrackGroup == it }
            }
            sectionHeader("Quality")
            option("Auto", selected = !overridden) {
                p.trackSelectionParameters = p.trackSelectionParameters.buildUpon()
                    .clearOverridesOfType(C.TRACK_TYPE_VIDEO).build()
                rememberTrack(C.TRACK_TYPE_VIDEO, null)
            }
            for ((g, i) in videoTracks.sortedByDescending { (g, i) -> g.getTrackFormat(i).height }) {
                val h = g.getTrackFormat(i).height
                option(if (h > 0) "${h}p" else "Track ${i + 1}",
                    selected = overridden && g.isTrackSelected(i)) {
                    pickTrack(C.TRACK_TYPE_VIDEO, g, i)
                }
            }
        } else {
            // One video track: nothing to switch inside this stream. Show what
            // is actually playing, measured from the decoded format rather than
            // whatever the provider claimed. The other resolved sources are
            // separate files on separate servers and live under Sources — this
            // menu used to list them by quality label, which meant picking
            // "720p" jumped to some other mirror's file, audio and subtitles.
            val h = p.videoFormat?.height ?: 0
            sectionHeader("Quality")
            option(if (h > 0) "${h}p" else "Auto", selected = true) {}
        }
    }

    /** Sources menu — the full resolved stream/mirror list (mobile's Sources). */
    private fun buildSourcesMenu() {
        if (episodeSources.size > 1) {
            sectionHeader("Sources")
            episodeSources.forEachIndexed { i, s ->
                val label = (s["label"] as? String) ?: "Source ${i + 1}"
                option(label, selected = (s["url"] as? String) == (currentSourceUrl ?: currentUrl)) { loadSource(i) }
            }
        } else {
            sectionHeader("Sources")
            option(episodeSources.firstOrNull()?.get("label") as? String ?: "Default", selected = true) {}
        }
    }

    /** Audio / Subtitles / Captions Styling / Volume — Crunchyroll-style Settings. */
    private fun openAvMenu() {
        avMenuActive = true
        avStack.clear()
        showMenu(btnAudioSubs) { buildAvPage(AvPage.ROOT) }
    }

    private fun pushAv(page: AvPage) {
        avStack.addLast(page)
        rebuildAvMenuDeferred()
    }

    private fun popAvOrClose() {
        if (avStack.isNotEmpty()) {
            avStack.removeLast()
            rebuildAvMenuDeferred()
        } else {
            closeMenu()
        }
    }

    private fun rebuildAvMenu() {
        firstSelectedRow = null
        focusTarget = null
        menuContent.removeAllViews()
        val page = avStack.lastOrNull() ?: AvPage.ROOT
        buildAvPage(page)
        menuContent.post {
            (focusTarget ?: firstSelectedRow ?: firstFocusable(menuContent))?.requestFocus()
        }
    }

    /** Rebuild after the current click/key event finishes. Rebuilding the menu
     *  hierarchy mid-click lets the event fall through to the row below — which
     *  showed up as "I selected English but Spanish got the checkmark". */
    private fun rebuildAvMenuDeferred() {
        menuContent.post { rebuildAvMenu() }
    }

    private fun buildAvPage(page: AvPage) {
        when (page) {
            AvPage.ROOT -> buildAvRoot()
            AvPage.AUDIO -> buildAvAudio()
            AvPage.SUBS -> buildAvSubs()
            AvPage.CAPTION_STYLE -> buildCaptionStyleRoot()
            AvPage.SIZE -> buildCaptionSize()
            AvPage.COLOR -> buildCaptionColor()
            AvPage.EDGE -> buildCaptionEdge()
            AvPage.BG -> buildCaptionBg()
            AvPage.FONT -> buildCaptionFont()
            AvPage.POS -> buildCaptionPos()
            AvPage.VOLUME -> buildAvVolume()
        }
    }

    private fun menuTitle(title: String) {
        menuContent.addView(TextView(this).apply {
            text = title.uppercase()
            setTextColor(0x80FFFFFF.toInt())
            textSize = 12.5f
            letterSpacing = 0.12f
            setTypeface(typeface, android.graphics.Typeface.BOLD)
            setPadding(dp(10), dp(2), 0, dp(6))
        })
    }

    private fun buildAvRoot() {
        val p = player ?: return
        menuTitle(getString(R.string.tv_menu_audio_subs))
        val groups = p.currentTracks.groups

        val audioLabel = selectedTrackLabel(groups, C.TRACK_TYPE_AUDIO)
            ?: if (category == "dub") "Dub" else "Sub"
        navRow("Audio", audioLabel) { pushAv(AvPage.AUDIO) }

        val textDisabled = p.trackSelectionParameters.disabledTrackTypes.contains(C.TRACK_TYPE_TEXT)
        navRow("Subtitles/CC", subtitleTrailingLabel(groups, textDisabled)) { pushAv(AvPage.SUBS) }

        navRow("Captions Styling", null) { pushAv(AvPage.CAPTION_STYLE) }

        val volLabel = if (volumePercent == 100) "100%" else "$volumePercent%"
        navRow("Volume", volLabel) { pushAv(AvPage.VOLUME) }
    }

    private fun selectedTrackLabel(groups: List<Tracks.Group>, type: Int): String? {
        val gs = groups.filter { it.type == type && it.isSupported }
        for (g in gs) {
            for (i in 0 until g.length) {
                if (!g.isTrackSelected(i)) continue
                val f = g.getTrackFormat(i)
                // Ignore embedded CEA CC in the trailing label — same filter as the picker.
                if (type == C.TRACK_TYPE_TEXT && isEmbeddedCea(f)) continue
                return f.label ?: langName(f.language) ?: "Track ${i + 1}"
            }
        }
        return null
    }

    /** In-band CEA-608/708 often has no label/language (shows as "Subtitle 1") and
     *  selecting it does nothing useful for anime softsubs — hide from the picker. */
    private fun isEmbeddedCea(f: androidx.media3.common.Format): Boolean {
        val mime = f.sampleMimeType ?: return false
        return mime == MimeTypes.APPLICATION_CEA608 || mime == MimeTypes.APPLICATION_CEA708
    }

    private fun textTrackChoices(groups: List<Tracks.Group>): List<Pair<Tracks.Group, Int>> {
        return groups
            .filter { it.type == C.TRACK_TYPE_TEXT }
            .flatMap { g -> (0 until g.length).map { g to it } }
            .filter { (g, i) ->
                g.isTrackSupported(i) && !isEmbeddedCea(g.getTrackFormat(i))
            }
    }

    private fun subtitleTrackLabel(f: androidx.media3.common.Format, index: Int): String {
        f.label?.takeIf { it.isNotBlank() }?.let { return it }
        langName(f.language)?.let { return it }
        return "Subtitle ${index + 1}"
    }

    private fun buildAvAudio() {
        menuTitle("Audio")
        val p = player ?: return
        val groups = p.currentTracks.groups
        if (availableCategories.size > 1) {
            for (c in availableCategories) {
                option(if (c == "dub") "Dub" else "Sub", selected = c == category, closeOnSelect = false) {
                    switchCategory(c)
                }
            }
        }
        // Always list audio tracks — even a single track — so the submenu is never
        // blank when Version isn't available (addTrackSection used to skip size<=1).
        val gs = groups.filter { it.type == C.TRACK_TYPE_AUDIO && it.isSupported }
        val tracks = gs.flatMap { g -> (0 until g.length).map { g to it } }
        if (tracks.isEmpty()) {
            option("Default", selected = true, closeOnSelect = false) {}
        } else {
            for ((g, i) in tracks) {
                val f = g.getTrackFormat(i)
                val label = f.label ?: langName(f.language) ?: "Audio ${i + 1}"
                val group = g
                val trackIndex = i
                option(label, selected = g.isTrackSelected(i), closeOnSelect = false) {
                    pickTrack(C.TRACK_TYPE_AUDIO, group, trackIndex)
                    rebuildAvMenuDeferred()
                }
            }
        }
    }

    private fun subtitleTrailingLabel(groups: List<Tracks.Group>, textDisabled: Boolean): String {
        if (textUiForcedOff) return "Off"
        textUiLabel?.let { return it }
        val selectedSub = selectedTrackLabel(groups, C.TRACK_TYPE_TEXT)
        // Exo often leaves TEXT enabled with nothing selected — that's Off, not "On".
        return if (textDisabled || selectedSub == null) "Off" else selectedSub
    }

    private fun clearTextUiOverride() {
        textUiForcedOff = false
        textUiLabel = null
    }

    private fun buildAvSubs() {
        menuTitle("Subtitles/CC")
        val p = player ?: return
        val groups = p.currentTracks.groups
        val textTracks = textTrackChoices(groups)
        val textDisabled = p.trackSelectionParameters.disabledTrackTypes.contains(C.TRACK_TYPE_TEXT)
        val exoSelected = textTracks.any { (g, i) -> g.isTrackSelected(i) }
        // Prefer optimistic UI state — Exo's isTrackSelected lags the menu rebuild.
        val subsOff = when {
            textUiForcedOff -> true
            textUiLabel != null -> false
            else -> textDisabled || !exoSelected
        }
        option("Off", selected = subsOff, closeOnSelect = false) {
            textUiForcedOff = true
            textUiLabel = "Off"
            lastFocusLabel = "Off"
            p.trackSelectionParameters = p.trackSelectionParameters.buildUpon()
                .clearOverridesOfType(C.TRACK_TYPE_TEXT)
                .setTrackTypeDisabled(C.TRACK_TYPE_TEXT, true).build()
            rememberTrack(C.TRACK_TYPE_TEXT, null)
            rebuildAvMenuDeferred()
        }
        textTracks.forEachIndexed { index, (g, i) ->
            val f = g.getTrackFormat(i)
            val label = subtitleTrackLabel(f, index)
            val group = g
            val trackIndex = i
            // Match by label — TrackGroup identity can churn after applyOverride.
            val isSelected = when {
                textUiForcedOff -> false
                textUiLabel != null -> textUiLabel == label
                else -> !subsOff && g.isTrackSelected(i)
            }
            option(label, selected = isSelected, closeOnSelect = false) {
                textUiForcedOff = false
                textUiLabel = label
                lastFocusLabel = label
                pickTrack(C.TRACK_TYPE_TEXT, group, trackIndex)
                rebuildAvMenuDeferred()
            }
        }
        if (subtitleApiKeySet) {
            navRow("Search online…", null) { searchSubtitlesOnline() }
        }
    }

    private fun buildCaptionStyleRoot() {
        menuTitle("Captions Styling")
        navRow("Font Size", captionSizeLabel(subScale)) { pushAv(AvPage.SIZE) }
        navRow("Text Color", captionColorLabel(subColorHex)) { pushAv(AvPage.COLOR) }
        navRow("Edge Style", captionEdgeLabel(subOutlineId)) { pushAv(AvPage.EDGE) }
        navRow("Background", captionBgLabel(subBgOpacity)) { pushAv(AvPage.BG) }
        navRow("Font", if (subFontFamily.isEmpty()) "Default" else subFontFamily) { pushAv(AvPage.FONT) }
        navRow("Position", captionPosLabel(subPositionPref)) { pushAv(AvPage.POS) }
    }

    private fun buildCaptionSize() {
        menuTitle("Font Size")
        val sizes = listOf("Small" to 0.8f, "Medium" to 1.0f, "Large" to 1.3f)
        val nearest = sizes.minByOrNull { kotlin.math.abs(it.second - subScale) }?.second
        for ((label, s) in sizes) {
            option(label, selected = s == nearest, closeOnSelect = false) {
                subScale = s
                applySubtitleStyleLive()
                MainActivity.tvBridge?.invokeMethod("setSubtitleScale", mapOf("scale" to s.toDouble()))
                rebuildAvMenuDeferred()
            }
        }
    }

    private fun buildCaptionColor() {
        menuTitle("Text Color")
        val colors = listOf(
            "#FFFFFFFF" to "White",
            "#FFFF00FF" to "Yellow",
            "#00E5FFFF" to "Cyan",
            "#7CFC00FF" to "Green",
            "#FF6B6BFF" to "Red",
            "#000000FF" to "Black",
        )
        for ((hex, label) in colors) {
            option(label, selected = subColorHex.equals(hex, ignoreCase = true), closeOnSelect = false) {
                subColorHex = hex
                subFg = parseColorHex(hex)
                applySubtitleStyleLive()
                MainActivity.tvBridge?.invokeMethod("setSubtitleColorHex", mapOf("hex" to hex))
                rebuildAvMenuDeferred()
            }
        }
    }

    private fun buildCaptionEdge() {
        menuTitle("Edge Style")
        val edges = listOf(
            "none" to ("None" to CaptionStyleCompat.EDGE_TYPE_NONE),
            "outline" to ("Outline" to CaptionStyleCompat.EDGE_TYPE_OUTLINE),
            "shadow" to ("Drop Shadow" to CaptionStyleCompat.EDGE_TYPE_DROP_SHADOW),
            "raised" to ("Raised" to CaptionStyleCompat.EDGE_TYPE_RAISED),
            "depressed" to ("Depressed" to CaptionStyleCompat.EDGE_TYPE_DEPRESSED),
        )
        for ((id, pair) in edges) {
            val (label, type) = pair
            option(label, selected = subEdgeType == type, closeOnSelect = false) {
                subOutlineId = id
                subEdgeType = type
                applySubtitleStyleLive()
                MainActivity.tvBridge?.invokeMethod("setSubtitleOutlineType", mapOf("type" to id))
                rebuildAvMenuDeferred()
            }
        }
    }

    private fun buildCaptionBg() {
        menuTitle("Background")
        val bgs = listOf("Off" to 0f, "Light" to 0.25f, "Medium" to 0.5f, "Strong" to 0.75f)
        val nearest = bgs.minByOrNull { kotlin.math.abs(it.second - subBgOpacity) }?.second
        for ((label, o) in bgs) {
            option(label, selected = o == nearest, closeOnSelect = false) {
                subBgOpacity = o
                subBgColor = ((o * 255).toInt() shl 24)
                applySubtitleStyleLive()
                MainActivity.tvBridge?.invokeMethod("setSubtitleBgOpacity", mapOf("opacity" to o.toDouble()))
                rebuildAvMenuDeferred()
            }
        }
    }

    private fun buildCaptionFont() {
        menuTitle("Font")
        val fonts = listOf(
            "" to "Default",
            "Inter" to "Inter",
            "Poppins" to "Poppins",
            "Roboto" to "Roboto",
            "Open Sans" to "Open Sans",
            "Lato" to "Lato",
            "Montserrat" to "Montserrat",
            "Nunito" to "Nunito",
            "Rubik" to "Rubik",
            "Noto Sans" to "Noto Sans",
            "Source Sans 3" to "Source Sans 3",
        )
        for ((family, label) in fonts) {
            option(label, selected = subFontFamily == family, closeOnSelect = false) {
                applyCaptionFont(family)
            }
        }
    }

    /** Persist + stage the bundled font, then re-apply CaptionStyleCompat. */
    private fun applyCaptionFont(family: String) {
        subFontFamily = family
        MainActivity.tvBridge?.invokeMethod("setSubtitleFont", mapOf("font" to family))
        if (family.isEmpty()) {
            subFontPath = null
            applySubtitleStyleLive()
            rebuildAvMenuDeferred()
            return
        }
        val bridge = MainActivity.tvBridge
        if (bridge == null) {
            applySubtitleStyleLive()
            rebuildAvMenuDeferred()
            return
        }
        bridge.invokeMethod(
            "stageSubtitleFont",
            mapOf("font" to family),
            object : MethodChannel.Result {
                override fun success(result: Any?) {
                    val path = result as? String
                    runOnUiThread {
                        subFontPath = path
                        applySubtitleStyleLive()
                        rebuildAvMenuDeferred()
                        if (path == null) toast("Could not load font")
                    }
                }
                override fun error(code: String, msg: String?, details: Any?) {
                    runOnUiThread {
                        toast(msg ?: "Could not load font")
                        rebuildAvMenuDeferred()
                    }
                }
                override fun notImplemented() {
                    runOnUiThread { rebuildAvMenuDeferred() }
                }
            },
        )
    }

    private fun applySubtitleStyleLive() {
        // Custom font first, system behind it — otherwise a font without
        // Arabic glyphs renders boxes (see subtitleTypeface).
        val tf = subtitleTypeface(subFontPath.takeUnless { it.isNullOrBlank() })
        subTypeface = tf
        playerView.subtitleView?.apply {
            setApplyEmbeddedStyles(false)
            setApplyEmbeddedFontSizes(false)
            setStyle(
                CaptionStyleCompat(
                    subFg,
                    subBgColor,
                    android.graphics.Color.TRANSPARENT,
                    subEdgeType,
                    android.graphics.Color.BLACK,
                    tf,
                ),
            )
            setFractionalTextSize(SubtitleView.DEFAULT_TEXT_SIZE_FRACTION * subScale)
            // Position is applied by remapping cue lines (see repositionCues) —
            // bottom padding alone is ignored when cues already set a line.
            setBottomPaddingFraction(0.02f)
            invalidate()
        }
        // Re-apply current cues so a Position change takes effect immediately.
        refreshCues()
    }

    private fun refreshCues() {
        player?.currentCues?.let { playerView.subtitleView?.setCues(repositionCues(it.cues)) }
    }

    /** The user's position, or just above the controls when they would cover it. */
    private fun subtitlePosition(view: View): Int {
        if (!controlsVisible || view.height <= 0 || bottomBlock.height <= 0) return subPositionPref
        val viewLoc = IntArray(2)
        val blockLoc = IntArray(2)
        view.getLocationInWindow(viewLoc)
        bottomBlock.getLocationInWindow(blockLoc)
        val clear = (blockLoc[1] - viewLoc[1]) * 100 / view.height
        return minOf(subPositionPref, clear.coerceIn(0, 100))
    }

    /**
     * Force each cue onto the user's vertical preference (0=top … 100=bottom),
     * keeping simultaneous cues on separate rows. Media3's
     * [SubtitleView.setBottomPaddingFraction] only shifts cues that leave line
     * unset — most VTT/SRT/ASS cues set their own line, so without this remapping
     * Low/Middle/High look identical. See [TvSubtitleCuePositioning].
     */
    private fun repositionCues(cues: List<Cue>): List<Cue> {
        val view = playerView.subtitleView ?: return cues
        return TvSubtitleCuePositioning.position(
            cues,
            positionPercent = subtitlePosition(view),
            textSizeFraction = SubtitleView.DEFAULT_TEXT_SIZE_FRACTION * subScale,
            width = view.width - view.paddingLeft - view.paddingRight,
            height = view.height - view.paddingTop - view.paddingBottom,
            typeface = subTypeface,
        )
    }

    private fun buildCaptionPos() {
        menuTitle("Position")
        val positions = listOf("Low" to 95, "Middle" to 70, "High" to 40)
        val nearest = positions.minByOrNull { kotlin.math.abs(it.second - subPositionPref) }?.second
        for ((label, pos) in positions) {
            option(label, selected = pos == nearest, closeOnSelect = false) {
                subPositionPref = pos
                applySubtitleStyleLive()
                MainActivity.tvBridge?.invokeMethod("setSubtitlePosition", mapOf("position" to pos))
                rebuildAvMenuDeferred()
            }
        }
    }

    private fun buildAvVolume() {
        menuTitle("Volume")
        for (v in listOf(100, 125, 150, 175, 200)) {
            option(if (v == 100) "100% (normal)" else "$v%", selected = volumePercent == v, closeOnSelect = false) {
                applyVolume(v)
                rebuildAvMenuDeferred()
            }
        }
    }

    private fun captionSizeLabel(scale: Float): String {
        val sizes = listOf("Small" to 0.8f, "Medium" to 1.0f, "Large" to 1.3f)
        return sizes.minByOrNull { kotlin.math.abs(it.second - scale) }?.first ?: "Medium"
    }

    private fun captionColorLabel(hex: String): String {
        val colors = listOf(
            "#FFFFFFFF" to "White", "#FFFF00FF" to "Yellow", "#00E5FFFF" to "Cyan",
            "#7CFC00FF" to "Green", "#FF6B6BFF" to "Red", "#000000FF" to "Black",
        )
        return colors.firstOrNull { it.first.equals(hex, ignoreCase = true) }?.second ?: "Custom"
    }

    private fun captionEdgeLabel(id: String): String = when (id) {
        "none" -> "None"
        "shadow" -> "Drop Shadow"
        "raised" -> "Raised"
        "depressed" -> "Depressed"
        else -> "Outline"
    }

    private fun captionBgLabel(opacity: Float): String {
        val bgs = listOf("Off" to 0f, "Light" to 0.25f, "Medium" to 0.5f, "Strong" to 0.75f)
        return bgs.minByOrNull { kotlin.math.abs(it.second - opacity) }?.first ?: "Off"
    }

    private fun captionPosLabel(pos: Int): String {
        val positions = listOf("Low" to 95, "Middle" to 70, "High" to 40)
        return positions.minByOrNull { kotlin.math.abs(it.second - pos) }?.first ?: "Low"
    }

    private fun parseColorHex(hex: String): Int {
        var h = hex.removePrefix("#").trim()
        if (h.length == 6) h = h + "FF"
        if (h.length != 8) return android.graphics.Color.WHITE
        return try {
            val rgb = h.substring(0, 6)
            val a = h.substring(6, 8)
            android.graphics.Color.parseColor("#$a$rgb")
        } catch (_: Exception) {
            android.graphics.Color.WHITE
        }
    }

    private fun addTrackSection(
        title: String,
        groups: List<Tracks.Group>,
        type: Int,
        closeOnSelect: Boolean = true,
        label: (androidx.media3.common.Format, Int) -> String,
    ) {
        val gs = groups.filter { it.type == type && it.isSupported }
        val tracks = gs.flatMap { g -> (0 until g.length).map { g to it } }
        if (tracks.size <= 1) return
        // When already under a page title (Audio), skip the redundant section header.
        if (closeOnSelect) sectionHeader(title)
        for ((g, i) in tracks) {
            val group = g
            val trackIndex = i
            option(label(g.getTrackFormat(i), i), selected = g.isTrackSelected(i), closeOnSelect = closeOnSelect) {
                pickTrack(type, group, trackIndex)
                if (!closeOnSelect) rebuildAvMenuDeferred()
            }
        }
    }

    private fun applyOverride(type: Int, g: Tracks.Group, trackIndex: Int) {
        val p = player ?: return
        p.trackSelectionParameters = p.trackSelectionParameters.buildUpon()
            .setTrackTypeDisabled(type, false)
            .setOverrideForType(TrackSelectionOverride(g.mediaTrackGroup, trackIndex))
            .build()
    }

    // ── Saved track choices (same rules as the phone player) ─────────────────
    /** A track the viewer picked: play it and remember it for this show. */
    private fun pickTrack(type: Int, g: Tracks.Group, trackIndex: Int) {
        applyOverride(type, g, trackIndex)
        rememberTrack(type, g.getTrackFormat(trackIndex))
    }

    /** [format] null = the viewer turned it off (subtitles) or back to automatic. */
    private fun rememberTrack(type: Int, format: androidx.media3.common.Format?) {
        val bridge = MainActivity.tvBridge
        when (type) {
            C.TRACK_TYPE_TEXT -> {
                subtitlePicked = true
                pendingSubtitleId = null
                subtitlePreferenceApplied = true
                // A track that names no language has nothing to be remembered by.
                val choice = if (format == null) "off"
                    else format.language?.takeIf { it.isNotBlank() && it != "und" } ?: return
                subtitlePreference = choice
                bridge?.invokeMethod("rememberSubtitle", mapOf("choice" to choice))
            }
            C.TRACK_TYPE_AUDIO -> {
                audioPreference = format?.let { AudioName(it.language, it.label).key }.orEmpty()
                if (format == null || audioPreference.isNotEmpty()) {
                    bridge?.invokeMethod("rememberAudio", mapOf("choice" to audioPreference))
                }
            }
            C.TRACK_TYPE_VIDEO -> {
                qualityPreferenceApplied = true
                preferredQuality = format?.let { VideoRung(it.width, it.height, it.bitrate).quality } ?: QUALITY_AUTO
                bridge?.invokeMethod("rememberQuality", mapOf("quality" to preferredQuality))
            }
        }
    }

    private fun supportedTracks(tracks: Tracks, type: Int): List<Pair<Tracks.Group, Int>> =
        tracks.groups.filter { it.type == type }
            .flatMap { g -> (0 until g.length).filter { g.isTrackSupported(it) }.map { g to it } }

    /** Starts the stream on the saved quality, once. Never changes the server. */
    private fun applyQualityPreference(tracks: Tracks) {
        if (qualityPreferenceApplied || tracks.groups.none { it.type == C.TRACK_TYPE_VIDEO }) return
        qualityPreferenceApplied = true
        val choices = supportedTracks(tracks, C.TRACK_TYPE_VIDEO)
        val rungs = choices.map { (g, i) -> g.getTrackFormat(i).let { VideoRung(it.width, it.height, it.bitrate) } }
        val (group, index) = choices[pickVideoRung(rungs, preferredQuality) ?: return]
        applyOverride(C.TRACK_TYPE_VIDEO, group, index)
    }

    /** Keeps the show's saved audio track. Each track is asked for once, so one that can't play isn't retried. */
    private fun applyAudioPreference(tracks: Tracks) {
        if (audioPreference.isEmpty()) return
        val choices = supportedTracks(tracks, C.TRACK_TYPE_AUDIO)
        val names = choices.map { (g, i) -> g.getTrackFormat(i).let { AudioName(it.language, it.label) } }
        val playing = choices.indexOfFirst { (g, i) -> g.isTrackSelected(i) }
        val (group, index) = choices[pickAudio(names, playing, audioPreference) ?: return]
        val pick = TrackSelectionOverride(group.mediaTrackGroup, index)
        if (pick == audioTried) return
        audioTried = pick
        applyOverride(C.TRACK_TYPE_AUDIO, group, index)
    }

    private fun applySubtitlePreference(tracks: Tracks) {
        if (subtitlePreferenceApplied) return
        val p = player ?: return
        when (subtitlePreference) {
            "" -> subtitlePreferenceApplied = true
            "off" -> {
                p.trackSelectionParameters = p.trackSelectionParameters.buildUpon()
                    .clearOverridesOfType(C.TRACK_TYPE_TEXT)
                    .setTrackTypeDisabled(C.TRACK_TYPE_TEXT, true).build()
                subtitlePreferenceApplied = true
            }
            else -> {
                val (group, index) = textTrackChoices(tracks.groups).firstOrNull { (g, i) ->
                    trackLanguageMatches(g.getTrackFormat(i).language, subtitlePreference)
                } ?: return
                subtitlePreferenceApplied = true
                applyOverride(C.TRACK_TYPE_TEXT, group, index)
            }
        }
    }

    /** True while a subtitle that was just added still has to be shown, or was shown now. */
    private fun showPendingSubtitle(tracks: Tracks): Boolean {
        val id = pendingSubtitleId ?: return false
        val (group, index) = textTrackChoices(tracks.groups).firstOrNull { (g, i) ->
            // Merged sources put their own number in front of the id ("1:file://…").
            g.getTrackFormat(i).id?.let { it == id || it.endsWith(":$id") } == true
        } ?: return true
        pendingSubtitleId = null
        subtitlePreferenceApplied = true
        applyOverride(C.TRACK_TYPE_TEXT, group, index)
        return true
    }

    /**
     * Translates the subtitle file on its own when Settings asks for it and the
     * stream doesn't already have that language. Subtitles built into the video
     * aren't separate files, so they can't be translated.
     */
    private fun maybeAutoTranslate(tracks: Tracks) {
        val to = autoTranslateTo
        if (autoTranslateTried || subtitlePicked || to.isEmpty() || subtitlePreference == "off") return
        val text = textTrackChoices(tracks.groups).map { (g, i) -> g to g.getTrackFormat(i) }
        if (text.isEmpty()) return
        val name = java.util.Locale.forLanguageTag(to).getDisplayLanguage(java.util.Locale.ENGLISH)
        fun wanted(language: String?, label: String?) =
            trackLanguageMatches(language, to) || label?.contains(name, ignoreCase = true) == true
        if (currentSubs.any { wanted(it.language, it.label) } || text.any { (_, f) -> wanted(f.language, f.label) }) return
        val source = currentSubs.firstOrNull {
            subtitlePreference.isNotEmpty() && trackLanguageMatches(it.language, subtitlePreference)
        } ?: currentSubs.firstOrNull() ?: return
        autoTranslateTried = true
        val index = currentIndex
        val url = currentUrl
        toast("Translating subtitles…")
        MainActivity.tvBridge?.invokeMethod(
            "translateSubtitle",
            mapOf("index" to index, "url" to source.uri.toString(), "to" to to),
            object : MethodChannel.Result {
                override fun success(result: Any?) {
                    if (isFinishing || isDestroyed || index != currentIndex || url != currentUrl || switching) return
                    val path = (result as? Map<*, *>)?.get("path") as? String
                        ?: return toast("Couldn't translate subtitles")
                    // Another subtitle, or Off, was picked while it was working.
                    if (subtitlePicked) return
                    attachSubtitle(fileUri(path), to, result["label"] as? String, "srt")
                    toast("Subtitles translated")
                }
                override fun error(code: String, msg: String?, details: Any?) {}
                override fun notImplemented() {}
            },
        )
    }

    /**
     * A stream with no subtitles of its own: ask Dart for the one it looks up.
     * Dart gives the lookup a moment before an episode starts; a slower answer,
     * or a server switched to later, gets its subtitle here while playing.
     */
    private fun maybeFindSubtitle(tracks: Tracks) {
        if (subtitleLookupTried || subtitlePicked || tracks.groups.isEmpty()) return
        subtitleLookupTried = true
        if (currentSubs.isNotEmpty() || textTrackChoices(tracks.groups).isNotEmpty()) return
        if (currentSourceUrl?.startsWith("http") != true || player?.isCurrentMediaItemLive == true) return
        val index = currentIndex
        val url = currentUrl
        MainActivity.tvBridge?.invokeMethod(
            "findSubtitle",
            mapOf("index" to index),
            object : MethodChannel.Result {
                override fun success(result: Any?) {
                    if (isFinishing || isDestroyed || index != currentIndex || url != currentUrl || switching) return
                    if (subtitlePicked || currentSubs.isNotEmpty()) return
                    val found = result as? Map<*, *> ?: return
                    val uri = android.net.Uri.parse(found["url"] as? String ?: return)
                    attachSubtitle(uri, found["lang"] as? String, found["label"] as? String, found["format"] as? String)
                }
                override fun error(code: String, msg: String?, details: Any?) {}
                override fun notImplemented() {}
            },
        )
    }

    private fun fileUri(path: String) = android.net.Uri.fromFile(java.io.File(path))

    /** Adds a subtitle file to the playing stream and shows it, at the same spot. */
    private fun attachSubtitle(uri: android.net.Uri, lang: String?, label: String?, format: String?) {
        val p = player ?: return
        val url = currentUrl ?: return
        val subtitle = MediaItem.SubtitleConfiguration.Builder(uri)
            .setId(uri.toString())
            .setMimeType(subtitleMimeType(format.orEmpty(), uri.toString()))
            .setLanguage(lang)
            .setLabel(label)
            .build()
        p.trackSelectionParameters = p.trackSelectionParameters.buildUpon()
            .clearOverridesOfType(C.TRACK_TYPE_TEXT)
            .setTrackTypeDisabled(C.TRACK_TYPE_TEXT, false).build()
        val playing = p.playWhenReady
        val paused = userPaused
        loadStream(
            url, currentHeaders, currentSubs.filter { it.uri != uri } + subtitle, currentMime,
            p.currentPosition, currentDrmKid, currentDrmKey, showSubtitleId = uri.toString(),
        )
        p.playWhenReady = playing
        userPaused = paused
    }

    // ── Online subtitle search (OpenSubtitles, via the native→Dart bridge) ────
    private fun searchSubtitlesOnline() {
        val bridge = MainActivity.tvBridge ?: return
        toast("Searching subtitles…")
        bridge.invokeMethod(
            "searchSubtitles",
            emptyMap<String, Any?>(),
            object : MethodChannel.Result {
                override fun success(result: Any?) {
                    @Suppress("UNCHECKED_CAST")
                    val list = result as? List<Map<String, Any?>> ?: emptyList()
                    runOnUiThread { showSubtitleResults(list) }
                }
                override fun error(code: String, msg: String?, details: Any?) {
                    runOnUiThread { toast(msg ?: "Subtitle search failed") }
                }
                override fun notImplemented() {}
            },
        )
    }

    private fun showSubtitleResults(results: List<Map<String, Any?>>) {
        if (results.isEmpty()) { toast("No subtitles found"); return }
        showMenu(btnAudioSubs) {
            sectionHeader("Search results")
            results.forEachIndexed { i, r ->
                val name = r["name"] as? String ?: "Subtitle ${i + 1}"
                val lang = r["language"] as? String
                val label = if (lang.isNullOrBlank()) name else "$name  ·  ${langName(lang) ?: lang}"
                option(label, selected = false) { downloadSubtitle(i) }
            }
        }
    }

    private fun downloadSubtitle(index: Int) {
        val bridge = MainActivity.tvBridge ?: return
        toast("Downloading subtitle…")
        bridge.invokeMethod(
            "downloadSubtitle",
            mapOf("index" to index),
            object : MethodChannel.Result {
                override fun success(result: Any?) {
                    @Suppress("UNCHECKED_CAST")
                    val m = result as? Map<String, Any?>
                    val path = m?.get("path") as? String
                    if (path == null) { runOnUiThread { toast("Couldn't download subtitle") }; return }
                    runOnUiThread {
                        addDownloadedSubtitle(
                            path,
                            m["language"] as? String,
                            m["name"] as? String,
                            m["format"] as? String,
                        )
                    }
                }
                override fun error(code: String, msg: String?, details: Any?) {
                    runOnUiThread { toast(msg ?: "Couldn't download subtitle") }
                }
                override fun notImplemented() {}
            },
        )
    }

    /** A subtitle the viewer picked from the online search. */
    private fun addDownloadedSubtitle(path: String, lang: String?, label: String?, format: String?) {
        subtitlePicked = true
        attachSubtitle(fileUri(path), lang, label ?: "OpenSubtitles", format)
        if (!lang.isNullOrBlank()) {
            subtitlePreference = lang
            MainActivity.tvBridge?.invokeMethod("rememberSubtitle", mapOf("choice" to lang))
        }
        toast("Subtitle added")
    }

    private fun toast(msg: String) {
        android.widget.Toast.makeText(this, msg, android.widget.Toast.LENGTH_SHORT).show()
    }

    private fun applyVolume(percent: Int) {
        volumePercent = percent.coerceIn(100, 200)
        val gainMb = (((volumePercent - 100) / 100f) * 600f).toInt()
        try {
            if (loudness == null) loudness = android.media.audiofx.LoudnessEnhancer(player!!.audioSessionId)
            loudness?.setTargetGain(gainMb)
            loudness?.enabled = gainMb > 0
        } catch (_: Exception) { /* effect unavailable on this device */ }
    }

    private fun langName(code: String?): String? {
        if (code.isNullOrBlank() || code == "und") return null
        return try {
            java.util.Locale(code).displayLanguage.ifBlank { code }
        } catch (_: Exception) { code }
    }

    private fun sectionHeader(title: String) {
        menuContent.addView(TextView(this).apply {
            text = title.uppercase()
            setTextColor(0x80FFFFFF.toInt())
            textSize = 12.5f
            setTypeface(typeface, android.graphics.Typeface.BOLD)
            letterSpacing = 0.09f
            val t = if (menuContent.childCount == 0) dp(2) else dp(22)
            setPadding(dp(4), t, 0, dp(8))
        })
    }

    /** Summary / nav row: label left, optional trailing value right, no check. */
    private fun navRow(label: String, trailing: String?, onSelect: () -> Unit) {
        val row = android.widget.LinearLayout(this).apply {
            orientation = android.widget.LinearLayout.HORIZONTAL
            isFocusable = true
            isFocusableInTouchMode = true
            setPadding(dp(16), dp(9), dp(16), dp(9))
            background = pillBg(ROW_FILL)
            addView(TextView(this@TvPlayerActivity).apply {
                text = label
                tag = "label"
                setTextColor(android.graphics.Color.WHITE)
                textSize = 14f
                layoutParams = android.widget.LinearLayout.LayoutParams(
                    0, android.widget.LinearLayout.LayoutParams.WRAP_CONTENT, 1f,
                )
            })
            if (trailing != null) {
                addView(TextView(this@TvPlayerActivity).apply {
                    text = trailing
                    setTextColor(0x8CFFFFFF.toInt())
                    textSize = 13f
                    tag = "trailing"
                })
            }
            onFocusChangeListener = View.OnFocusChangeListener { v, has ->
                v.background = pillBg(if (has) android.graphics.Color.WHITE else ROW_FILL)
                val lbl = (v as android.widget.LinearLayout).findViewWithTag<TextView>("label")
                lbl?.setTextColor(if (has) android.graphics.Color.BLACK else android.graphics.Color.WHITE)
                val trail = v.findViewWithTag<TextView>("trailing")
                trail?.setTextColor(if (has) 0x99000000.toInt() else 0x8CFFFFFF.toInt())
            }
            bindSingleTapActivate {
                lastFocusLabel = label
                onSelect()
            }
        }
        if (label == lastFocusLabel) focusTarget = row
        menuContent.addView(
            row,
            android.widget.LinearLayout.LayoutParams(
                android.view.ViewGroup.LayoutParams.MATCH_PARENT,
                android.view.ViewGroup.LayoutParams.WRAP_CONTENT,
            ).apply { bottomMargin = dp(3) },
        )
    }

    private fun option(
        label: String,
        selected: Boolean,
        closeOnSelect: Boolean = true,
        onSelect: () -> Unit,
    ) {
        val row = TextView(this).apply {
            text = label
            setTextColor(if (selected) android.graphics.Color.WHITE else 0xFFB6B6C0.toInt())
            textSize = 14f
            if (selected) setTypeface(typeface, android.graphics.Typeface.BOLD)
            isFocusable = true
            setPadding(dp(16), dp(8), dp(16), dp(8))
            background = pillBg(if (selected) ROW_SELECTED else ROW_FILL)
            onFocusChangeListener = View.OnFocusChangeListener { v, has ->
                v.background = pillBg(if (has) android.graphics.Color.WHITE else if (selected) ROW_SELECTED else ROW_FILL)
                (v as TextView).setTextColor(
                    if (has) android.graphics.Color.BLACK
                    else if (selected) android.graphics.Color.WHITE else 0xFFB6B6C0.toInt()
                )
            }
            bindSingleTapActivate {
                lastFocusLabel = label
                onSelect()
                if (closeOnSelect) closeMenu()
            }
        }
        if (selected && firstSelectedRow == null) firstSelectedRow = row
        if (label == lastFocusLabel) focusTarget = row
        menuContent.addView(
            row,
            android.widget.LinearLayout.LayoutParams(
                android.view.ViewGroup.LayoutParams.MATCH_PARENT,
                android.view.ViewGroup.LayoutParams.WRAP_CONTENT,
            ).apply { bottomMargin = dp(3) },
        )
    }

    private fun pillBg(color: Int) = android.graphics.drawable.GradientDrawable().apply {
        cornerRadius = dp(18).toFloat() // rows are full pills inside the rounded popover
        setColor(color)
    }

    private fun dp(v: Int) = (v * resources.displayMetrics.density).toInt()

    private fun bindViews() {
        root = findViewById(R.id.player_root)
        playerView = findViewById(R.id.player_view)
        playerView.keepSubtitlesInViewport()
        loading = findViewById(R.id.loading)
        skipButton = findViewById(R.id.skip_button)
        skipIcon = findViewById(R.id.skip_icon)
        skipTitle = findViewById(R.id.skip_title)
        skipSub = findViewById(R.id.skip_sub)
        menuPanel = findViewById(R.id.menu_panel)
        menuContent = findViewById(R.id.menu_content)
        controls = findViewById(R.id.controls)
        timeBar = findViewById(R.id.time_bar)
        positionText = findViewById(R.id.position)
        durationText = findViewById(R.id.duration)
        speedBadge = findViewById(R.id.speed_badge)
        buttonRow = findViewById(R.id.button_row)
        btnEpisodes = findViewById(R.id.btn_episodes)
        btnQuality = findViewById(R.id.btn_quality)
        btnSources = findViewById(R.id.btn_sources)
        btnAudioSubs = findViewById(R.id.btn_audio_subs)
        btnNext = findViewById(R.id.btn_next)
        btnAspectRatio = findViewById(R.id.btn_ratio)
        btnMegaskip = findViewById(R.id.btn_megaskip)
        btnSpeed = findViewById(R.id.btn_speed)
        btnMore = findViewById(R.id.btn_more)
        btnInfo = findViewById(R.id.btn_info)
        btnHint = findViewById(R.id.btn_hint)
        actionRow = findViewById(R.id.action_row)
        bottomBlock = findViewById(R.id.bottom_block)
        pauseSheet = findViewById(R.id.pause_sheet)
        nextCard = findViewById(R.id.next_card)
        nextIcon = findViewById(R.id.next_icon)
        nextThumb = findViewById(R.id.next_thumb)
        nextThumb.background = android.graphics.drawable.GradientDrawable().apply {
            setColor(0x14FFFFFF)
            cornerRadius = dp(8).toFloat()
        }
        nextThumb.clipToOutline = true
        nextTitle = findViewById(R.id.next_title)
        nextSub = findViewById(R.id.next_sub)
        seekPreview = TvSeekPreview(controls as android.widget.FrameLayout)
        btnSeekBackward = findViewById(R.id.btn_seek_backward)
        btnSeekForward = findViewById(R.id.btn_seek_forward)
        fillerBadge = findViewById(R.id.filler_badge)
        // MegaSkip pill: label + visibility from the megaSkip prefs (launch extras).
        megaSkipSecs = intent.getIntExtra(EXTRA_MEGASKIP_SECS, 85)
        btnMegaskip.text = "+${megaSkipSecs}s"
        btnMegaskip.visibility =
            if (intent.getBooleanExtra(EXTRA_MEGASKIP, true)) View.VISIBLE else View.GONE

        // Seek ±N s pills — wired for D-pad focus highlight + OK (layout alone
        // leaves them focusable but visually inert and with no click handler).
        val seekSecs = (seekButtonDurationMs / 1000L).coerceAtLeast(1L)
        val seekLabel = "${seekSecs}s"
        btnSeekBackward.text = seekLabel
        btnSeekForward.text = seekLabel
        btnSeekBackward.contentDescription = "Seek back $seekLabel"
        btnSeekForward.contentDescription = "Seek forward $seekLabel"
        val seekVis = if (seekButtonsEnabled) View.VISIBLE else View.GONE
        btnSeekBackward.visibility = seekVis
        btnSeekForward.visibility = seekVis

        findViewById<TextView>(R.id.title).text = intent.getStringExtra(EXTRA_TITLE) ?: ""
        // episode_label / filler badge are set by updateEpisodeUi.
    }

    private fun styleControls() {
        timeBar.setPlayedColor(android.graphics.Color.WHITE)
        timeBar.setScrubberColor(android.graphics.Color.WHITE)
        // Not D-pad focusable (◀▶ keys still seek) but touch-scrubbable below.
        timeBar.isFocusable = false
        timeBar.addListener(object : TimeBar.OnScrubListener {
            override fun onScrubStart(bar: TimeBar, position: Long) {
                scrubbing = true
                seekTarget = -1L
                handler.removeCallbacks(commitSeek)
                cancelAutoHide()
                showControls()
                handler.removeCallbacks(endScrubUi)
                actionRow.alpha = 0f
                positionText.text = fmt(position)
                placeElapsed(position, player?.duration ?: 0L)
                showScrubPreview(position)
            }

            override fun onScrubMove(bar: TimeBar, position: Long) {
                positionText.text = fmt(position)
                placeElapsed(position, player?.duration ?: 0L)
                showScrubPreview(position)
            }

            override fun onScrubStop(bar: TimeBar, position: Long, canceled: Boolean) {
                scrubbing = false
                handler.postDelayed(endScrubUi, 250)
                if (!canceled) {
                    seekTarget = -1L
                    player?.seekTo(position)
                    reportTiming(positionMs = position)
                }
                bumpControls()
            }
        })

        for (b in circleButtons) {
            // Focusable even in touch mode so requestFocus() works on emulators
            // (real TVs are always in D-pad/non-touch mode anyway).
            applyCircleFocus(b, false)
            b.onFocusChangeListener = View.OnFocusChangeListener { v, hasFocus ->
                applyCircleFocus(v as ImageView, hasFocus)
                if (hasFocus) {
                    focusZone = 2
                    cancelAutoHide()
                    updateHint(v)
                } else if (currentFocus == null || currentFocus !in circleButtons) {
                    updateHint(null)
                }
            }
        }
        // Single-tap on touchscreens: highlight + fire (focusableInTouchMode alone
        // would eat the first tap for focus only). Next uses nextAutoplayIndex so
        // autoSkipFiller applies to the button as well as binge autoplay.
        btnEpisodes.bindSingleTapActivate { openEpisodes() }
        btnQuality.bindSingleTapActivate { openQualityMenu() }
        btnSources.bindSingleTapActivate { openSourcesMenu() }
        btnAudioSubs.bindSingleTapActivate { openAvMenu() }
        btnNext.bindSingleTapActivate { loadEpisode(nextAutoplayIndex()) }
        btnAspectRatio.bindSingleTapActivate { changeAspectRatio() }
        btnSeekBackward.bindSingleTapActivate { seekBy(-seekButtonDurationMs) }
        btnSeekForward.bindSingleTapActivate { seekBy(seekButtonDurationMs) }
        btnMegaskip.bindSingleTapActivate { seekBy(megaSkipSecs * 1000L) }
        btnSpeed.bindSingleTapActivate { openSpeedMenu() }
        btnMore.bindSingleTapActivate { openMoreMenu() }
        btnInfo.bindSingleTapActivate { openInfoPanel() }
        updateSpeedPillLabel()

        applyCardFocus(skipButton, skipIcon, false)
        skipButton.onFocusChangeListener =
            View.OnFocusChangeListener { _, has -> applyCardFocus(skipButton, skipIcon, has) }
        applyCardFocus(nextCard, nextIcon, false)
        nextCard.onFocusChangeListener =
            View.OnFocusChangeListener { _, has -> applyCardFocus(nextCard, nextIcon, has) }
        nextCard.bindSingleTapActivate { loadEpisode(nextAutoplayIndex()) }
        skipButton.bindSingleTapActivate {
            if (activeSkipEnd > 0) {
                val end = activeSkipEnd
                player?.seekTo(end)
                seekTarget = -1L
                reportTiming(positionMs = end)
            }
            hideSkip()
        }

        // Touchscreen TVs: tap empty video / chrome to show or hide controls.
        // Wired on playerView (controls GONE) and controls (controls VISIBLE) so
        // we never attach a click listener to the focusable root — that would
        // collide with D-pad OK play/pause.
        playerView.setOnClickListener { toggleControlsFromTouch() }
        controls.isFocusable = false
        controls.setOnClickListener { toggleControlsFromTouch() }
    }

    /**
     * focusableInTouchMode + OnClickListener normally needs two taps on a
     * touchscreen (1st focuses, 2nd clicks). Consume the touch and on UP both
     * request focus (pill highlight) and performClick so one tap does both.
     * D-pad OK still goes through the normal click / key path.
     */
    private fun View.bindSingleTapActivate(onActivate: () -> Unit) {
        isClickable = true
        isFocusable = true
        isFocusableInTouchMode = true
        setOnClickListener { onActivate() }
        setOnTouchListener { v, event ->
            when (event.actionMasked) {
                MotionEvent.ACTION_DOWN -> true
                MotionEvent.ACTION_CANCEL -> true
                MotionEvent.ACTION_UP -> {
                    if (event.x >= 0f && event.x < v.width &&
                        event.y >= 0f && event.y < v.height
                    ) {
                        v.requestFocus()
                        v.playSoundEffect(SoundEffectConstants.CLICK)
                        v.performClick()
                    }
                    true
                }
                else -> false
            }
        }
    }

    /** Skip / Up-next card: flat dark fill, thin border; focused = white outline and a solid white icon circle. */
    private fun applyCardFocus(card: View, icon: ImageView, focused: Boolean) {
        card.background = android.graphics.drawable.GradientDrawable().apply {
            cornerRadius = dp(16).toFloat()
            setColor(POPOVER_FILL)
            setStroke(if (focused) dp(2) else dp(1), if (focused) android.graphics.Color.WHITE else GLASS_STROKE)
        }
        icon.background = android.graphics.drawable.GradientDrawable().apply {
            shape = android.graphics.drawable.GradientDrawable.OVAL
            setColor(if (focused) android.graphics.Color.WHITE else 0x24FFFFFF)
        }
        androidx.core.widget.ImageViewCompat.setImageTintList(
            icon,
            android.content.res.ColorStateList.valueOf(
                if (focused) android.graphics.Color.BLACK else android.graphics.Color.WHITE,
            ),
        )
        val scale = if (focused) 1.03f else 1f
        card.animate().scaleX(scale).scaleY(scale).setDuration(140).start()
    }

    /** Round control-row button: translucent idle, solid white + black icon when
     *  focused, brighter idle fill while its popover is open. */
    private fun applyCircleFocus(b: ImageView, focused: Boolean) {
        val open = menuOpen && b === menuOpener
        b.background = android.graphics.drawable.GradientDrawable().apply {
            shape = android.graphics.drawable.GradientDrawable.OVAL
            setColor(if (focused || open) android.graphics.Color.WHITE else GLASS_FILL)
            if (!focused && !open) setStroke(dp(1), GLASS_STROKE)
        }
        androidx.core.widget.ImageViewCompat.setImageTintList(
            b,
            android.content.res.ColorStateList.valueOf(
                if (focused || open) android.graphics.Color.BLACK else android.graphics.Color.WHITE,
            ),
        )
        val scale = if (focused || open) 1.06f else 1f
        b.animate().scaleX(scale).scaleY(scale).setDuration(120).start()
    }

    /** Elapsed time rides under the playhead; clamps so it never runs into -remaining. */
    private fun placeElapsed(pos: Long, dur: Long) {
        val w = timeBar.width
        if (w <= 0 || dur <= 0) { positionText.translationX = 0f; return }
        positionText.measure(0, 0)
        val half = positionText.measuredWidth / 2f
        val maxX = (w - positionText.measuredWidth - durationText.measuredWidth - dp(8)).coerceAtLeast(0).toFloat()
        positionText.translationX = (w * (pos.toFloat() / dur) - half).coerceIn(0f, maxX)
    }

    /** Label of the focused round button, centred over it (null = hidden). */
    private fun updateHint(v: View?) {
        if (v == null || actionRow.alpha < 0.5f) {
            btnHint.visibility = View.INVISIBLE
            return
        }
        btnHint.text = v.contentDescription
        btnHint.visibility = View.VISIBLE
        bottomBlock.post {
            val center = actionRow.left + buttonRow.left + v.left + v.width / 2f
            val max = (bottomBlock.width - btnHint.width).coerceAtLeast(0).toFloat()
            btnHint.translationX = (center - btnHint.width / 2f).coerceIn(0f, max)
            // A filler badge makes the title side taller than the buttons.
            btnHint.translationY = buttonRow.top.toFloat()
        }
    }

    /** Frame + time bubble above the playhead while scrubbing (◀▶ or touch). */
    private fun showScrubPreview(positionMs: Long) {
        val p = player ?: return
        val dur = p.duration
        if (dur <= 0) return
        val host = controls as android.widget.FrameLayout
        val hostLoc = IntArray(2)
        val barLoc = IntArray(2)
        host.getLocationInWindow(hostLoc)
        timeBar.getLocationInWindow(barLoc)
        val frac = (positionMs.toFloat() / dur).coerceIn(0f, 1f)
        val cx = (barLoc[0] - hostLoc[0]) + timeBar.width * frac
        val top = (barLoc[1] - hostLoc[1]).toFloat()
        seekPreview?.show(positionMs, fmt(positionMs), cx, top)
        handler.removeCallbacks(endScrubUi)
        if (!scrubbing) handler.postDelayed(endScrubUi, SCRUB_HIDE_MS)
    }

    // ── Controls visibility ──────────────────────────────────────────────────
    private fun showControls() {
        if (pauseSheet.visibility == View.VISIBLE) hidePauseSheet()
        val wasHidden = controls.visibility != View.VISIBLE
        controls.visibility = View.VISIBLE
        controlsVisible = true
        // First show after being hidden: pre-decode the frames around the playhead.
        if (wasHidden) player?.let { seekPreview?.warm(it.currentPosition, it.duration) }
    }

    private fun hideControls() {
        if (rowFocused || scrubbing || menuOpen) return // never yank chrome mid-row / mid-scrub / mid-menu
        controls.visibility = View.GONE
        controlsVisible = false
    }

    private fun hideControlsNow() {
        cancelAutoHide()
        focusZone = 0
        root.requestFocus()
        controls.visibility = View.GONE
        controlsVisible = false
    }

    /** Show controls and (re)arm the auto-hide — but only while actually playing
     *  and not navigating the button row, so a paused player keeps its controls
     *  (and the pause glyph) on screen. */
    private fun bumpControls() {
        if (menuOpen) return
        showControls()
        handler.removeCallbacks(hideRunnable)
        if (!rowFocused && !scrubbing && player?.isPlaying == true) {
            handler.postDelayed(hideRunnable, AUTO_HIDE_MS)
        }
    }

    /** Touch on empty video/chrome:
     *  - side menu open → dismiss the menu
     *  - controls visible → play/pause (same as remote OK; shows center glyph)
     *  - controls hidden → show controls
     *  Menu rows / control pills still consume their own taps. */
    private fun toggleControlsFromTouch() {
        if (menuOpen) {
            closeMenu()
            return
        }
        if (controls.visibility == View.VISIBLE) {
            togglePlayPause()
        } else {
            bumpControls()
        }
    }

    private fun cancelAutoHide() = handler.removeCallbacks(hideRunnable)

    // Some TV remotes/HDMI-CEC send Back as ESCAPE (or another code) instead of
    // KEYCODE_BACK — the OLD Flutter player handled goBack AND escape for exactly
    // this reason. Treat all back-like keycodes as Back.
    private fun isBack(kc: Int) =
        kc == KeyEvent.KEYCODE_BACK || kc == KeyEvent.KEYCODE_ESCAPE

    private fun updateProgress() {
        val p = player ?: return
        val dur = if (p.duration > 0) p.duration else 0L
        // While a seek is pending, show the target so the bar/time don't snap back
        // to the old position between presses and the commit.
        val pos = if (seekTarget >= 0) seekTarget else p.currentPosition.coerceAtLeast(0)
        timeBar.setDuration(dur)
        // Don't fight the finger — DefaultTimeBar owns position while scrubbing.
        if (!scrubbing) {
            timeBar.setPosition(pos)
            positionText.text = fmt(pos)
        }
        timeBar.setBufferedPosition(p.bufferedPosition.coerceAtLeast(0))
        durationText.text = "-" + fmt((dur - pos).coerceAtLeast(0))
        placeElapsed(pos, dur)
        updateNextCard(pos, dur)
    }

    // Keep the screen on only while actively playing or buffering, released on
    // pause — matching CloudStream — instead of pinning it on for the whole
    // session. On a TV this lets the screensaver return when you pause and walk
    // away, while never letting it kick in mid-episode.
    private fun syncKeepScreenOn() {
        val p = player
        playerView.keepScreenOn = p != null && p.playWhenReady &&
                (p.playbackState == Player.STATE_READY ||
                        p.playbackState == Player.STATE_BUFFERING)
    }

    /** Paused (and ready) for a few seconds → show the pause sheet; playing → drop it. */
    private fun updatePlayPauseIcon() {
        val p = player
        handler.removeCallbacks(showPauseSheetRunnable)
        if (p != null && !p.playWhenReady && p.playbackState == Player.STATE_READY) {
            handler.postDelayed(showPauseSheetRunnable, PAUSE_SHEET_MS)
        } else if (pauseSheet.visibility == View.VISIBLE) {
            pauseSheet.visibility = View.GONE
        }
    }

    /** Writes the current title / episode / synopsis / cast into the pause sheet. */
    private fun fillPauseSheet() {
        val title = intent.getStringExtra(EXTRA_TITLE).orEmpty()
        val epLabel = episodeLabels.getOrNull(currentIndex).orEmpty()
        findViewById<TextView>(R.id.pause_title).text = title
        findViewById<TextView>(R.id.pause_meta).apply {
            text = pauseYear
            visibility = if (text.isBlank()) View.GONE else View.VISIBLE
        }
        findViewById<TextView>(R.id.pause_episode).apply {
            text = epLabel
            visibility = if (epLabel.isBlank()) View.GONE else View.VISIBLE
        }
        findViewById<TextView>(R.id.pause_synopsis).apply {
            text = pauseSynopsis.trim()
            visibility = if (text.isBlank()) View.GONE else View.VISIBLE
        }
        val cast = pauseCast.filter { it.isNotBlank() }.take(5)
        val chips = findViewById<android.widget.LinearLayout>(R.id.pause_cast)
        chips.removeAllViews()
        for (name in cast) {
            chips.addView(TextView(this).apply {
                text = name
                setTextColor(android.graphics.Color.WHITE)
                textSize = 13f
                setPadding(dp(12), dp(6), dp(12), dp(6))
                background = pillBg(0x1FFFFFFF).apply { cornerRadius = dp(10).toFloat() }
            }, android.widget.LinearLayout.LayoutParams(-2, -2).apply { marginEnd = dp(8) })
        }
        val hasCast = cast.isNotEmpty()
        chips.visibility = if (hasCast) View.VISIBLE else View.GONE
        findViewById<View>(R.id.pause_cast_label).visibility = if (hasCast) View.VISIBLE else View.GONE
    }

    private fun showPauseSheet() {
        val p = player ?: return
        if (p.playWhenReady || switching || isFinishing) return
        // Mid-navigation (row focused, menu open, scrubbing): try again later.
        if (menuOpen || rowFocused || scrubbing || seekTarget >= 0) {
            handler.postDelayed(showPauseSheetRunnable, PAUSE_SHEET_MS)
            return
        }
        requestPauseInfo()
        fillPauseSheet()

        cancelAutoHide()
        controls.visibility = View.GONE
        controlsVisible = false
        pauseSheet.alpha = 0f
        pauseSheet.visibility = View.VISIBLE
        pauseSheet.animate().alpha(1f).setDuration(220).start()
    }

    /** Drop the sheet; if still paused it returns after the next quiet spell. */
    private fun hidePauseSheet() {
        handler.removeCallbacks(showPauseSheetRunnable)
        pauseSheet.animate().cancel()
        pauseSheet.visibility = View.GONE
        val p = player
        if (p != null && !p.playWhenReady) handler.postDelayed(showPauseSheetRunnable, PAUSE_SHEET_MS * 2)
    }

    /** "Up next" info card for the last few seconds of an episode. */
    private fun updateNextCard(pos: Long, dur: Long) {
        val remaining = dur - pos
        val show = autoplayNext && !sleepEndOfEpisode &&
            dur > 0 && currentIndex < episodeCount - 1 && remaining in 1..(UP_NEXT_SECS * 1000) &&
            !menuOpen && pauseSheet.visibility != View.VISIBLE && skipButton.visibility != View.VISIBLE
        if (!show) {
            if (nextCard.visibility == View.VISIBLE) {
                val wasFocused = nextCard.isFocused
                nextCard.visibility = View.GONE
                if (wasFocused) root.requestFocus()
            }
            return
        }
        val nextIdx = nextAutoplayIndex()
        nextTitle.text = episodeLabels.getOrNull(nextIdx).orEmpty().ifBlank { getString(R.string.tv_next_episode) }
        nextSub.text = getString(R.string.tv_up_next, ((remaining / 1000) + 1).toInt())
        val thumb = episodeThumbs.getOrNull(nextIdx).orEmpty()
        if (thumb.isBlank()) {
            nextThumb.visibility = View.GONE
        } else {
            nextThumb.visibility = View.VISIBLE
            if (nextThumb.tag != thumb) { nextThumb.setImageDrawable(null); nextThumb.loadPlaybackArtwork(thumb) }
        }
        if (nextCard.visibility != View.VISIBLE) nextCard.visibility = View.VISIBLE
    }

    // ── Playback actions ─────────────────────────────────────────────────────
    /** Plays; an episode that finished and stopped here starts again. */
    private fun resumePlayback() {
        val p = player ?: return
        if (p.playbackState == Player.STATE_ENDED) p.seekTo(0L)
        p.play()
    }

    private fun togglePlayPause() {
        val p = player ?: return
        if (p.playWhenReady && p.playbackState != Player.STATE_ENDED) {
            p.pause()
            userPaused = true
            reportTiming(playing = false)
        } else {
            resumePlayback()
            userPaused = false
            reportTiming(playing = true)
        }
        bumpControls()
    }

    /** Accelerating step: single taps jump 10s; holding ◀▶ ramps to 30s then 60s
     *  so you can scrub across a long video quickly (repeatCount rises while held). */
    private fun seekStep(repeat: Int): Long = when {
        repeat < 3 -> seekButtonDurationMs
        repeat < 10 -> seekButtonDurationMs * 3
        else -> seekButtonDurationMs * 6
    }

    private fun seekBy(deltaMs: Long) {
        if (!seekButtonsEnabled) return
        val p = player ?: return
        val dur = if (p.duration > 0) p.duration else Long.MAX_VALUE
        val base = if (seekTarget >= 0) seekTarget else p.currentPosition
        seekTarget = (base + deltaMs).coerceIn(0, dur)
        // Jump the bar + times to the target immediately (updateProgress keeps
        // showing seekTarget until the debounced seek commits), so it feels live.
        updateProgress()
        // Buttons + title fade out; the preview card rides the playhead.
        actionRow.animate().cancel()
        actionRow.alpha = 0f
        btnHint.visibility = View.INVISIBLE
        showScrubPreview(seekTarget)
        handler.removeCallbacks(commitSeek)
        handler.postDelayed(commitSeek, 260)
        bumpControls()
    }

    private fun engageSpeed() {
        val p = player ?: return
        speedEngaged = true
        p.playbackParameters = PlaybackParameters(2f)
        speedBadge.visibility = View.VISIBLE
        cancelAutoHide()
        showControls()
    }

    private fun disengageSpeed() {
        speedEngaged = false
        player?.playbackParameters = PlaybackParameters(speed) // back to the chosen speed
        speedBadge.visibility = View.GONE
        bumpControls()
    }

    private fun updateSpeedPillLabel() {
        val label = if (kotlin.math.abs(speed - 1f) < 0.001f) "1×" else "${speed}×"
        btnSpeed.contentDescription = getString(R.string.tv_btn_speed_fmt, label)
        if (btnSpeed.isFocused) updateHint(btnSpeed)
    }

    /**
     * Info (ⓘ): a read-only popover with what is playing right now — provider,
     * server, Sub/Dub, quality and the decoded stream details. Built once when
     * opened (no refresh timer); Back closes it like any other popover.
     */
    private fun openInfoPanel() = showMenu(btnInfo) { buildInfoPanel() }

    /** Fills the Info popover from [infoEntries]. */
    private fun buildInfoPanel() {
        menuTitle(getString(R.string.tv_menu_info))
        for ((label, value) in infoEntries()) infoRow(label, value)
    }

    /**
     * What the Info popover shows, as (label string, value) pairs in order,
     * from the current source map and ExoPlayer's selected formats. Blank
     * values are dropped by the readers. Shared with the phone remote's Info
     * sheet (see [companionState]).
     */
    private fun infoEntries(): List<Pair<Int, String?>> {
        val rows = mutableListOf<Pair<Int, String?>>()
        val src = currentSourceInfo
        val p = player
        rows += R.string.tv_info_source to providerName
        rows += R.string.tv_info_server to currentServerName()
        val audioTag = (src["audioTag"] as? String).orEmpty()
        rows += R.string.tv_info_audio to audioTag.ifBlank { category.replaceFirstChar { it.uppercaseChar() } }
        val quality = (src["quality"] as? String).orEmpty()
        if (!quality.equals("auto", ignoreCase = true)) rows += R.string.tv_info_quality to quality
        val video = p?.videoFormat
        if (video != null) {
            if (video.width > 0 && video.height > 0) {
                rows += R.string.tv_info_resolution to "${video.width}×${video.height}"
            }
            rows += R.string.tv_info_video_codec to codecName(video)
            if (video.frameRate > 0f) {
                rows += R.string.tv_info_frame_rate to String.format(java.util.Locale.US, "%.2f fps", video.frameRate)
            }
            val bitrate = if (video.bitrate > 0) video.bitrate else video.averageBitrate
            if (bitrate > 0) rows += R.string.tv_info_bitrate to bitrateLabel(bitrate)
        }
        val audio = p?.audioFormat
        if (audio != null) {
            val channels = if (audio.channelCount > 0) " · ${audio.channelCount} ch" else ""
            rows += R.string.tv_info_audio_codec to codecName(audio) + channels
        }
        val groups = p?.currentTracks?.groups.orEmpty()
        rows += R.string.tv_info_audio_track to selectedTrackLabel(groups, C.TRACK_TYPE_AUDIO)
        rows += R.string.tv_info_subtitle_track to
            (selectedTrackLabel(groups, C.TRACK_TYPE_TEXT) ?: getString(R.string.tv_info_off))
        rows += R.string.tv_info_decoder to when (decoderMode) {
            DECODER_MODE_HARDWARE_ONLY -> "Hardware"
            DECODER_MODE_SOFTWARE_FIRST -> "Software first"
            else -> "Hardware first"
        }
        rows += R.string.tv_info_speed to if (kotlin.math.abs(speed - 1f) < 0.001f) "1×" else "${speed}×"
        return rows
    }

    /** The playing server's own name, else its label in the Server picker, else null. */
    private fun currentServerName(): String? {
        (currentSourceInfo["serverName"] as? String)?.takeIf { it.isNotBlank() }?.let { return it }
        val url = currentSourceInfo["url"] as? String ?: return null
        return episodeSources.firstOrNull { it["url"] == url }?.get("label") as? String
    }

    /** Short codec name ("H.264", "HEVC", "AAC") for [f], else its raw codecs / MIME string. */
    private fun codecName(f: androidx.media3.common.Format): String = when (f.sampleMimeType) {
        MimeTypes.VIDEO_H264 -> "H.264"
        MimeTypes.VIDEO_H265 -> "HEVC"
        MimeTypes.VIDEO_AV1 -> "AV1"
        MimeTypes.VIDEO_VP9 -> "VP9"
        MimeTypes.VIDEO_MPEG2 -> "MPEG-2"
        MimeTypes.AUDIO_AAC -> "AAC"
        MimeTypes.AUDIO_AC3 -> "AC-3"
        MimeTypes.AUDIO_E_AC3, MimeTypes.AUDIO_E_AC3_JOC -> "E-AC-3"
        MimeTypes.AUDIO_OPUS -> "Opus"
        MimeTypes.AUDIO_MPEG -> "MP3"
        MimeTypes.AUDIO_FLAC -> "FLAC"
        MimeTypes.AUDIO_DTS -> "DTS"
        else -> f.codecs ?: f.sampleMimeType?.substringAfter('/') ?: "—"
    }

    /** Bits per second as "4.2 Mbps" / "640 kbps". */
    private fun bitrateLabel(bps: Int): String =
        if (bps >= 1_000_000) String.format(java.util.Locale.US, "%.1f Mbps", bps / 1_000_000f)
        else "${bps / 1000} kbps"

    /**
     * One read-only Info row: name on the left, value on the right (wraps to two
     * lines when long). Skipped when [value] is blank. Focusable so the D-pad can
     * scroll a long panel; focus is the same white pill as the menu rows.
     */
    private fun infoRow(labelRes: Int, value: String?) {
        if (value.isNullOrBlank()) return
        val row = android.widget.LinearLayout(this).apply {
            orientation = android.widget.LinearLayout.HORIZONTAL
            isFocusable = true
            isFocusableInTouchMode = true
            setPadding(dp(14), dp(6), dp(14), dp(6))
            background = pillBg(ROW_FILL)
            addView(TextView(this@TvPlayerActivity).apply {
                text = getString(labelRes)
                tag = "label"
                setTextColor(0x99FFFFFF.toInt())
                textSize = 12.5f
                maxLines = 1
            })
            addView(TextView(this@TvPlayerActivity).apply {
                text = value
                tag = "value"
                setTextColor(android.graphics.Color.WHITE)
                textSize = 13f
                gravity = Gravity.END
                maxLines = 2
                ellipsize = android.text.TextUtils.TruncateAt.END
                layoutParams = android.widget.LinearLayout.LayoutParams(
                    0, android.widget.LinearLayout.LayoutParams.WRAP_CONTENT, 1f,
                ).apply { marginStart = dp(12) }
            })
            onFocusChangeListener = View.OnFocusChangeListener { v, has ->
                v.background = pillBg(if (has) android.graphics.Color.WHITE else ROW_FILL)
                v.findViewWithTag<TextView>("label")
                    ?.setTextColor(if (has) 0x99000000.toInt() else 0x99FFFFFF.toInt())
                v.findViewWithTag<TextView>("value")
                    ?.setTextColor(if (has) android.graphics.Color.BLACK else android.graphics.Color.WHITE)
            }
        }
        menuContent.addView(
            row,
            android.widget.LinearLayout.LayoutParams(
                android.view.ViewGroup.LayoutParams.MATCH_PARENT,
                android.view.ViewGroup.LayoutParams.WRAP_CONTENT,
            ).apply { bottomMargin = dp(3) },
        )
    }

    /** Settings (⋯): aspect ratio, next episode, MegaSkip and the ± seek jumps. */
    private fun openMoreMenu() = showMenu(btnMore) { buildMoreMenu() }

    private fun rebuildMoreMenu() {
        focusTarget = null
        menuContent.removeAllViews()
        buildMoreMenu()
        menuContent.post { (focusTarget ?: firstFocusable(menuContent))?.requestFocus() }
    }

    private fun buildMoreMenu() {
        menuTitle(getString(R.string.tv_menu_settings))
        // Only when the video doesn't already fill the screen (else the toggle is a no-op).
        if (btnAspectRatio.isVisible) {
            navRow(getString(R.string.tv_aspect_ratio), aspectRatios[currentAspectRatio].first) {
                changeAspectRatio()
                rebuildMoreMenu()
            }
        }
        if (currentIndex < episodeCount - 1) {
            navRow(getString(R.string.tv_next_episode), episodeLabels.getOrNull(nextAutoplayIndex())) {
                closeMenu()
                loadEpisode(nextAutoplayIndex())
            }
        }
        if (btnMegaskip.visibility == View.VISIBLE) {
            navRow(getString(R.string.tv_skip_ahead), "+${megaSkipSecs}s") {
                closeMenu()
                seekBy(megaSkipSecs * 1000L)
            }
        }
        if (seekButtonsEnabled) {
            val secs = (seekButtonDurationMs / 1000L).coerceAtLeast(1L)
            navRow(getString(R.string.tv_back_secs, secs.toInt()), null) { closeMenu(); seekBy(-seekButtonDurationMs) }
            navRow(getString(R.string.tv_forward_secs, secs.toInt()), null) { closeMenu(); seekBy(seekButtonDurationMs) }
        }
    }

    /** Playback speed — same popover as Quality / Audio & Subs. */
    private fun openSpeedMenu() = showMenu(btnSpeed) { buildSpeedMenu() }

    private fun buildSpeedMenu() {
        menuTitle("Speed")
        val speeds = listOf(0.5f, 0.75f, 1.0f, 1.25f, 1.5f, 2.0f)
        for (s in speeds) {
            option(
                if (s == 1.0f) "Normal" else "${s}×",
                selected = kotlin.math.abs(speed - s) < 0.001f,
            ) {
                speed = s
                player?.playbackParameters = PlaybackParameters(s)
                updateSpeedPillLabel()
                MainActivity.tvBridge?.invokeMethod(
                    "setDefaultSpeed", mapOf("speed" to s.toDouble()),
                )
            }
        }
    }

    // ── Button-row focus (zone 1 = top-right actions, zone 2 = bottom) ────────
    private fun enterZone(zone: Int) {
        showControls()
        focusZone = zone
        cancelAutoHide()
        btnEpisodes.requestFocus()
    }

    private fun exitRow() {
        focusZone = 0
        root.requestFocus()
        bumpControls()
    }

    // ── Key handling ─────────────────────────────────────────────────────────
    override fun dispatchKeyEvent(event: KeyEvent): Boolean {
        // Pause sheet up: Back dismisses it; any other key drops it and acts normally.
        if (pauseSheet.visibility == View.VISIBLE) {
            if (isBack(event.keyCode)) {
                if (event.action == KeyEvent.ACTION_UP) handleBack()
                return true
            }
            if (event.action == KeyEvent.ACTION_DOWN) {
                hidePauseSheet()
                showControls()
            }
        }
        // Options menu open → native focus drives the D-pad. Back closes the menu
        // RIGHT HERE (consuming it).
        if (menuOpen) {
            if (isBack(event.keyCode)) {
                if (event.action == KeyEvent.ACTION_UP) handleBack()
                return true
            }
            return super.dispatchKeyEvent(event)
        }
        // Skip pill focused: OK jumps past the interval; anything else leaves it
        // and is handled normally (so seeking/controls still work).
        if (skipButton.isFocused || nextCard.isFocused) {
            val a = event.action
            when (event.keyCode) {
                KeyEvent.KEYCODE_DPAD_CENTER, KeyEvent.KEYCODE_ENTER,
                KeyEvent.KEYCODE_NUMPAD_ENTER, KeyEvent.KEYCODE_BUTTON_A ->
                    return super.dispatchKeyEvent(event) // OK performs the skip
                KeyEvent.KEYCODE_BACK, KeyEvent.KEYCODE_ESCAPE -> {
                    if (a == KeyEvent.ACTION_UP) root.requestFocus()
                    return true
                }
                // Navigate OFF the pill (no focus-stealing): ▼ → button row,
                // ▲ → video, ◀ ▶ → seek. The pill stays reachable via ▼/▲ below.
                KeyEvent.KEYCODE_DPAD_DOWN -> { if (a == KeyEvent.ACTION_DOWN) enterZone(2); return true }
                KeyEvent.KEYCODE_DPAD_UP -> { if (a == KeyEvent.ACTION_DOWN) { focusZone = 0; root.requestFocus(); bumpControls() }; return true }
                KeyEvent.KEYCODE_DPAD_LEFT -> { if (a == KeyEvent.ACTION_DOWN) { focusZone = 0; root.requestFocus(); seekBy(-seekStep(event.repeatCount)) }; return true }
                KeyEvent.KEYCODE_DPAD_RIGHT -> { if (a == KeyEvent.ACTION_DOWN) { focusZone = 0; root.requestFocus(); seekBy(seekStep(event.repeatCount)) }; return true }
                else -> if (a == KeyEvent.ACTION_DOWN) root.requestFocus()
            }
        }
        val down = event.action == KeyEvent.ACTION_DOWN
        when (event.keyCode) {
            KeyEvent.KEYCODE_DPAD_CENTER,
            KeyEvent.KEYCODE_ENTER,
            KeyEvent.KEYCODE_NUMPAD_ENTER,
            KeyEvent.KEYCODE_BUTTON_A -> {
                if (rowFocused) return super.dispatchKeyEvent(event) // let the button fire
                if (down) {
                    if (event.repeatCount == 0) {
                        bumpControls()
                        handler.postDelayed(engage2x, HOLD_MS) // hold → 2×
                    }
                    return true
                }
                // ACTION_UP
                handler.removeCallbacks(engage2x)
                if (speedEngaged) disengageSpeed() else togglePlayPause()
                return true
            }

            KeyEvent.KEYCODE_DPAD_LEFT ->
                if (!rowFocused) { if (down) seekBy(-seekStep(event.repeatCount)); return true }

            KeyEvent.KEYCODE_DPAD_RIGHT ->
                if (!rowFocused) { if (down) seekBy(seekStep(event.repeatCount)); return true }

            // ▼ : video → Skip pill (if up) else bottom row · top row → video.
            KeyEvent.KEYCODE_DPAD_DOWN -> {
                if (down && focusZone == 0) {
                    if (skipButton.visibility == View.VISIBLE) skipButton.requestFocus()
                    else if (nextCard.visibility == View.VISIBLE) nextCard.requestFocus()
                    else enterZone(2)
                }
                return true
            }
            // ▲ : video → top row · bottom row → Skip pill (if up) else video.
            KeyEvent.KEYCODE_DPAD_UP -> {
                if (down) {
                    if (focusZone == 0) bumpControls()
                    else if (skipButton.visibility == View.VISIBLE) { focusZone = 0; skipButton.requestFocus() }
                    else if (nextCard.visibility == View.VISIBLE) { focusZone = 0; nextCard.requestFocus() }
                    else exitRow()
                }
                return true
            }

            KeyEvent.KEYCODE_MEDIA_PLAY_PAUSE ->
            { if (down) togglePlayPause(); return true }
            KeyEvent.KEYCODE_MEDIA_PLAY -> { if (down) { resumePlayback(); bumpControls() }; return true }
            KeyEvent.KEYCODE_MEDIA_PAUSE -> { if (down) { player?.pause(); bumpControls() }; return true }
            KeyEvent.KEYCODE_MEDIA_FAST_FORWARD -> { if (down) seekBy(SEEK_MS); return true }
            KeyEvent.KEYCODE_MEDIA_REWIND -> { if (down) seekBy(-SEEK_MS); return true }

            // Back: handled HERE (the path proven on the tester's TV), consumed so
            // the framework never exits on its own. One press hides the controls —
            // whatever button is focused — by reading the ACTUAL view visibility;
            // with nothing on screen it exits.
            KeyEvent.KEYCODE_BACK, KeyEvent.KEYCODE_ESCAPE -> {
                if (event.action == KeyEvent.ACTION_UP) handleBack()
                return true
            }
        }
        return super.dispatchKeyEvent(event)
    }

    /** Flat k,v,k,v String[] → header map (same encoding MainActivity uses). */
    private fun headersFromIntent(): Map<String, String>? {
        val flat = intent.getStringArrayExtra(EXTRA_HEADERS) ?: return null
        if (flat.size < 2) return null
        val map = HashMap<String, String>()
        var i = 0
        while (i + 1 < flat.size) { map[flat[i]] = flat[i + 1]; i += 2 }
        return map.ifEmpty { null }
    }

    private fun subtitleConfigs(): List<MediaItem.SubtitleConfiguration>? {
        val urls = intent.getStringArrayExtra(EXTRA_SUB_URLS) ?: return null
        val langs = intent.getStringArrayExtra(EXTRA_SUB_LANGS)
        val labels = intent.getStringArrayExtra(EXTRA_SUB_LABELS)
        if (urls.isEmpty()) return null
        return urls.mapIndexed { i, u ->
            MediaItem.SubtitleConfiguration.Builder(android.net.Uri.parse(u))
                .setMimeType(subtitleMimeType("", u))
                .setLanguage(langs?.getOrNull(i))
                .setLabel(labels?.getOrNull(i))
                .build()
        }
    }

    private fun loadControl() = BufferPresets.loadControl(
        intent.getIntExtra(EXTRA_BUF_MIN_MS, 0),
        intent.getIntExtra(EXTRA_BUF_MAX_MS, 0),
        intent.getIntExtra(EXTRA_BUF_BYTES, 0),
        intent.getIntExtra(EXTRA_BUF_BACK_MS, 0),
        maxHeapBytes = Runtime.getRuntime().maxMemory(),
        startBufferMs = intent.getIntExtra(EXTRA_BUF_START_MS, 0),
        rebufferMs = intent.getIntExtra(EXTRA_BUF_REBUFFER_MS, 0),
    )

    /** Hardware-first by default; explicit TV decoder choices keep their priority. */
    // No-arg form kept for TvPlayerDecoderTest (reads the user's start mode).
    @Suppress("unused")
    private fun renderersFactory(): RenderersFactory = renderersFactory(startDecoderMode())

    private fun renderersFactory(mode: Int): RenderersFactory =
        when (mode) {
            DECODER_MODE_HARDWARE_FIRST -> NextRenderersFactory(this)
                .setExtensionRendererMode(DefaultRenderersFactory.EXTENSION_RENDERER_MODE_ON)
                .setEnableDecoderFallback(true)

            DECODER_MODE_SOFTWARE_FIRST -> NextRenderersFactory(this)
                .setExtensionRendererMode(DefaultRenderersFactory.EXTENSION_RENDERER_MODE_PREFER)
                .setEnableDecoderFallback(true)

            else -> DefaultRenderersFactory(this)
                .setEnableDecoderFallback(true)
        }

    private fun fmt(ms: Long): String {
        if (ms <= 0) return "0:00"
        val total = ms / 1000
        val s = total % 60
        val m = (total / 60) % 60
        val h = total / 3600
        return if (h > 0) String.format("%d:%02d:%02d", h, m, s)
        else String.format("%d:%02d", m, s)
    }

    private fun goImmersive() {
        @Suppress("DEPRECATION")
        window.decorView.systemUiVisibility = (
                View.SYSTEM_UI_FLAG_IMMERSIVE_STICKY
                        or View.SYSTEM_UI_FLAG_FULLSCREEN
                        or View.SYSTEM_UI_FLAG_HIDE_NAVIGATION
                        or View.SYSTEM_UI_FLAG_LAYOUT_STABLE
                        or View.SYSTEM_UI_FLAG_LAYOUT_FULLSCREEN
                        or View.SYSTEM_UI_FLAG_LAYOUT_HIDE_NAVIGATION
                )
    }

    /** Hand the final position back so Flutter saves resume + Continue Watching. */
    private fun reportAndFinish(playbackError: Boolean = false, sourceLookupFailed: Boolean = false) {
        if (!reported) {
            reported = true
            val p = player
            val data = Intent()
                .putExtra(RESULT_POSITION, p?.currentPosition ?: 0L)
                .putExtra(RESULT_DURATION, (p?.duration ?: 0L).coerceAtLeast(0L))
                .putExtra(RESULT_EP_INDEX, currentIndex)
                .putExtra(RESULT_PLAYBACK_ERROR, playbackError)
                .putExtra(RESULT_SOURCE_LOOKUP_FAILED, sourceLookupFailed)
            setResult(RESULT_OK, data)
        }
        finish()
    }

    // Single source of truth for Back. The framework routes every Back press
    // here, so ALL of it is handled here — dispatchKeyEvent no longer intercepts
    // Back (its ACTION_UP gate lost the race to this callback on the tester's TV,
    // so Back exited even with a menu/controls open). Dismiss in priority order;
    // only the bare player (nothing on screen) actually exits.
    @Deprecated("Deprecated in Java")
    override fun onBackPressed() {
        // Legacy (< API 33) path; on Android 13+ the predictive-back callback runs
        // instead. Both funnel into handleBack().
        handleBack()
    }

    // Single Back hierarchy — shared by the predictive-back callback (API 33+),
    // onBackPressed (legacy), and the Back-key path. One invocation = one step:
    // close an open menu, else hide the controls, else exit the player.
    private fun handleBack() {
        when {
            pauseSheet.visibility == View.VISIBLE -> { hidePauseSheet(); bumpControls() }
            switching && currentUrl == null -> reportAndFinish()
            menuPanel.visibility == View.VISIBLE && avMenuActive && avStack.isNotEmpty() -> popAvOrClose()
            menuPanel.visibility == View.VISIBLE -> closeMenu()
            controls.visibility == View.VISIBLE -> hideControlsNow()
            else -> reportAndFinish()
        }
    }

    override fun onStop() {
        super.onStop()
        if (!isChangingConfigurations && !isFinishing) reportAndFinish()
        player?.pause()
    }

    override fun onDestroy() {
        if (active === this) active = null
        super.onDestroy()
        handler.removeCallbacksAndMessages(null)
        seekPreview?.close()
        seekPreview = null
        try { loudness?.release() } catch (_: Exception) {}
        loudness = null
        player?.release()
        player = null
    }
}
