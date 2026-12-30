package com.spyou.watch_app

import android.content.Context
import android.hardware.display.DisplayManager
import android.os.Handler
import android.os.Looper
import android.view.Display
import android.view.SurfaceView
import androidx.media3.common.C
import androidx.media3.common.Format
import androidx.media3.common.TrackGroup
import androidx.media3.common.text.Cue
import org.json.JSONArray
import androidx.media3.common.MediaItem
import androidx.media3.common.PlaybackParameters
import androidx.media3.common.Player
import androidx.media3.common.Tracks
import androidx.media3.common.VideoSize
import androidx.media3.common.text.CueGroup
import androidx.media3.common.TrackSelectionParameters
import online.zangetsu.spyou_mpv.MpvPlayer

/**
 * libmpv behind the same member names the phone player screen uses on ExoPlayer, so the
 * screen can swap engines without rewriting every call. Only what the screen needs.
 * All callbacks arrive on the main thread.
 */
/**
 * [styled]: mpv draws the subtitles itself with libass (signs, karaoke, the fansub's own
 * fonts and positions) and the screen's own text overlay stays empty. Off: mpv only supplies
 * the text and the screen draws it with the user's size / outline / colour.
 */
class MpvEngine(
    private val context: Context,
    options: Map<String, String> = emptyMap(),
    styledAtStart: Boolean = false,
) : VideoEngine {
    @Volatile var styled: Boolean = styledAtStart
        private set
    interface Listener {
        fun onFirstFrame() {}
        fun onStateChanged(state: Int) {}
        fun onPlayWhenReadyChanged(playWhenReady: Boolean) {}
        fun onVideoSize(width: Int, height: Int) {}
        fun onSeekDone() {}
        fun onError(message: String) {}
        fun onTracksChanged(tracks: Tracks) {}
        fun onCues(cues: List<Cue>) {}
    }

    private val mpv = MpvPlayer(context, 0x4D50, options, ::onEvent)
    private val main = Handler(Looper.getMainLooper())
    private var listener: Listener? = null

    private var positionSec = 0.0
    private var durationSec = -1.0
    private var cacheEndSec = 0.0
    private var paused = true
    private var buffering = false
    private var ended = false
    private var loaded = false
    private var firstFrameSent = false
    private var videoW = 0
    private var videoH = 0
    private var lastState = -1
    private var pendingSubs: List<Triple<String, String?, String?>> = emptyList()

    init {
        // No picture until the surface is there; attaching it turns the real output on. A stored
        // file can open first, and mpv drops the video track when it has nowhere to draw.
        mpv.setOption("vo", "null")
        // Plain mode: the screen draws subtitles itself (so its size/outline settings apply); mpv only supplies the text.
        mpv.setOption("sub-visibility", if (styled) "yes" else "no")
        // Lighter software (libavcodec) decoding: spread over cores, skip the loop filter on
        // non-key frames, allow fast shortcuts. Does nothing while a hardware decoder is used.
        mpv.setOption("vd-lavc-threads", "4")
        mpv.setOption("vd-lavc-skiploopfilter", "nonkey")
        mpv.setOption("vd-lavc-fast", "yes")
    }

    // Smooth motion only: phones move between 60 / 90 / 120 Hz while playing, and mpv
    // needs the current rate to time its frames. Null (nothing registered) when it's off.
    private val displays = if (options["interpolation"] == "yes")
        context.getSystemService(DisplayManager::class.java) else null
    private val refreshListener = object : DisplayManager.DisplayListener {
        private var last = 0f
        override fun onDisplayAdded(id: Int) {}
        override fun onDisplayRemoved(id: Int) {}
        override fun onDisplayChanged(id: Int) {
            if (id != Display.DEFAULT_DISPLAY) return
            val hz = displays?.getDisplay(id)?.refreshRate ?: return
            if (hz <= 0f || hz == last) return
            last = hz
            mpv.setOption("override-display-fps", "%.3f".format(java.util.Locale.US, hz))
        }
    }.also {
        displays?.registerDisplayListener(it, main)
        // The rate Dart sent may already be stale: the screen can switch as this player opens.
        it.onDisplayChanged(Display.DEFAULT_DISPLAY)
    }

    /** Switch libass drawing on or off while playing. */
    fun setStyled(on: Boolean) {
        styled = on
        syncSubVisibility()
        if (on) { cues = emptyList(); listener?.onCues(cues) }
    }

    // Picture subtitles (PGS, VobSub) have no text for the screen to draw, so mpv must
    // draw them itself even when the screen draws the text ones.
    private val bitmapSubCodecs = setOf(
        "hdmv_pgs_subtitle", "pgssub", "dvd_subtitle", "dvdsub", "dvb_subtitle", "dvbsub", "xsub",
    )
    private var subCodecs: Map<String, String> = emptyMap()
    private var bitmapSubSelected = false

    private fun syncSubVisibility() {
        mpv.setProperty("sub-visibility", if (styled || bitmapSubSelected) "yes" else "no")
    }

    private fun noteSelectedSub(id: String?) {
        val now = id != null && subCodecs["s$id"]?.lowercase() in bitmapSubCodecs
        if (now != bitmapSubSelected) { bitmapSubSelected = now; syncSubVisibility() }
    }

    fun setListener(l: Listener?) { listener = l }

    /** The surface mpv draws into. Add it to the layout once. */
    fun createSurface(): SurfaceView = mpv.createHostView()

    // ---- the ExoPlayer-shaped part ----------------------------------------------------

    override val currentPosition: Long get() = (positionSec * 1000).toLong()
    override val duration: Long get() = if (durationSec > 0) (durationSec * 1000).toLong() else C.TIME_UNSET
    override val bufferedPosition: Long get() = (cacheEndSec * 1000).toLong()
    override val isPlaying: Boolean get() = loaded && !paused && !buffering && !ended
    override val playbackState: Int
        get() = when {
            ended -> Player.STATE_ENDED
            !loaded || buffering -> Player.STATE_BUFFERING
            else -> Player.STATE_READY
        }
    override var playWhenReady: Boolean
        get() = !paused
        set(v) { play(v) }
    override val videoSize: VideoSize get() = VideoSize(videoW, videoH)
    override var playbackParameters: PlaybackParameters = PlaybackParameters.DEFAULT
        set(v) { field = v; mpv.setProperty("speed", "%.3f".format(java.util.Locale.US, v.speed)) }
    override var volume: Float = 1f
        set(v) { field = v; mpv.setProperty("volume", "%.1f".format(java.util.Locale.US, v * 100f)) }

    // Tracks come from mpv's track-list; group ids are "a<id>", "s<id>", "v<id>".
    override var currentTracks: Tracks = Tracks.EMPTY
        private set
    // Picks made through the usual ExoPlayer-style parameters are forwarded to mpv.
    override var trackSelectionParameters: TrackSelectionParameters = TrackSelectionParameters.DEFAULT
        set(v) { field = v; applySelection(v) }
    private var cues: List<Cue> = emptyList()
    override val currentCues: CueGroup get() = CueGroup(cues, 0L)
    override var currentMediaItem: MediaItem? = null
    override val isCurrentMediaItemLive: Boolean get() = false

    override fun pause() = play(false)
    override fun play() = play(true)
    private fun play(on: Boolean) {
        paused = !on
        mpv.setPause(!on)
        listener?.onPlayWhenReadyChanged(on)
        emitState()
    }

    private fun applySelection(p: TrackSelectionParameters) {
        for ((type, prop, prefix) in listOf(
            Triple(C.TRACK_TYPE_TEXT, "sid", 's'),
            Triple(C.TRACK_TYPE_AUDIO, "aid", 'a'),
        )) {
            // Another quality brings its own tracks: skip a pick that belonged to the last one.
            val pick = p.overrides.keys.firstOrNull { g ->
                g.id.startsWith(prefix) && p.overrides[g]!!.type == type &&
                    currentTracks.groups.any { it.mediaTrackGroup.id == g.id }
            }
            when {
                type in p.disabledTrackTypes -> mpv.setProperty(prop, "no")
                pick != null -> {
                    mpv.setProperty(prop, pick.id.substring(1))
                    if (prop == "sid") noteSelectedSub(pick.id.substring(1)) else audioPicked = true
                }
                // Back to Auto: mpv would otherwise stay on the last pick.
                type == C.TRACK_TYPE_AUDIO && audioPicked && p.overrides.values.none { it.type == type } -> {
                    audioPicked = false
                    mpv.setProperty(prop, "auto")
                }
            }
            if (prop == "sid" && type in p.disabledTrackTypes) noteSelectedSub(null)
        }
        applyVideo(p)
    }

    // mpv lists only the playing quality of an HLS link as a track; the full set is its
    // "editions". They are shown to the screen as video tracks "e<id>".
    private var ladder: List<Pair<String, VideoRung>> = emptyList()
    private var lastTracks = "[]"

    /** False until we know every quality in the link, a moment after it opens. */
    var qualitiesKnown = false
        private set

    // The quality we asked for ("e1", or "v2" in a file with several videos); null = mpv chooses.
    private var pickedVideo: String? = null

    private fun applyVideo(p: TrackSelectionParameters) {
        // Only one the playing file has: a leftover id could leave mpv with no picture.
        val pick = p.overrides.keys.firstOrNull { g ->
            p.overrides[g]!!.type == C.TRACK_TYPE_VIDEO && currentTracks.groups.any { it.mediaTrackGroup == g }
        }?.id
        if (pick == pickedVideo) return
        // Auto on an HLS link means the top quality, by name: telling mpv "auto" restarts the file.
        val target = pick ?: topQuality()
        pickedVideo = pick
        when {
            target == null -> mpv.setProperty("vid", "auto")
            target.startsWith('e') -> { editionSet = true; audioRescued = false; mpv.setProperty("edition", target.substring(1)) }
            else -> mpv.setProperty("vid", target.substring(1))
        }
    }

    private var editionSet = false
    private var audioPicked = false
    private var audioRescued = false

    /** What mpv plays by itself. */
    private fun topQuality(): String? = ladder.maxByOrNull { it.second.bitrate }?.first

    /** mpv keeps both between files, and the next one may not have that track. */
    private fun resetVideo() {
        if (pickedVideo?.startsWith('v') == true) mpv.setProperty("vid", "auto")
        if (editionSet) mpv.setProperty("edition", "auto")
        pickedVideo = null
        editionSet = false
    }

    /** Reads the qualities off the main thread, then reports the tracks again with them. */
    private fun readQualities() {
        val file = currentMediaItem
        Thread {
            val found = runCatching { hlsLadder(mpv.getProperty("edition-list") ?: "[]") }.getOrDefault(emptyList())
            main.post {
                if (listener == null || currentMediaItem?.localConfiguration?.uri != file?.localConfiguration?.uri) return@post
                ladder = found
                qualitiesKnown = true
                runCatching { parseTracks(lastTracks) }
            }
        }.start()
    }

    fun setSubtitleDelay(ms: Int) = mpv.setProperty("sub-delay", "%.3f".format(java.util.Locale.US, ms / 1000.0))

    /** Load a subtitle file/URL into the playing video and show it. */
    fun addSubtitle(url: String, title: String?, language: String?) {
        subSource(url) { mpv.command(listOf("sub-add", it, "select", title ?: "", language ?: "")) }
        rememberSubs(listOf(Triple(url, title, language)))
    }

    private var streamHeaders: Map<String, String> = emptyMap()

    /**
     * Hands [use] where to read the subtitle from. A remote file is saved first, with
     * the stream's headers: some hosts only answer with the Cloudflare cookie, which mpv's own
     * fetch doesn't have. Any failure falls back to the original link.
     */
    private fun subSource(url: String, use: (String) -> Unit) {
        if (!url.startsWith("http", ignoreCase = true)) { use(url); return }
        Thread {
            val local = runCatching {
                val ext = url.substringBefore('?').substringAfterLast('.', "").lowercase()
                    .takeIf { it in setOf("ass", "ssa", "srt", "vtt") } ?: "ass"
                val file = java.io.File(context.cacheDir, "softsub_${url.hashCode().toUInt()}.$ext")
                if (!file.exists()) {
                    val c = java.net.URL(url).openConnection() as java.net.HttpURLConnection
                    c.connectTimeout = 10_000; c.readTimeout = 15_000
                    streamHeaders.forEach { (k, v) -> c.setRequestProperty(k, v) }
                    check(c.responseCode in 200..299)
                    c.inputStream.use { i -> file.outputStream().use { i.copyTo(it) } }
                }
                file.path
            }.getOrDefault(url)
            use(local)
        }.start()
    }

    /** Subtitles added from outside the file, shown to the screen as the media item's configs. */
    private fun rememberSubs(subs: List<Triple<String, String?, String?>>) {
        val base = currentMediaItem ?: return
        val added = (base.localConfiguration?.subtitleConfigurations.orEmpty()) + subs.map { (u, t, l) ->
            MediaItem.SubtitleConfiguration.Builder(android.net.Uri.parse(u)).setLabel(t).setLanguage(l).build()
        }
        currentMediaItem = base.buildUpon().setSubtitleConfigurations(added).build()
    }

    /** [value] is mpv's glsl-shaders list; empty turns Anime4K off. Works while playing. */
    fun setShaders(value: String) = mpv.setProperty("glsl-shaders", value)

    /** Switch the decoder live: hwdec is a normal mpv property and re-inits the decoder in place. */
    fun setDecoder(mode: String) = mpv.setProperty("hwdec", when (mode) {
        "sw" -> "no"
        "auto" -> "auto-safe"
        "direct" -> "mediacodec"
        else -> "mediacodec-copy"
    })

    private fun parseTracks(json: String) {
        lastTracks = json
        val groups = ArrayList<Tracks.Group>()
        val playing = pickedVideo ?: topQuality()
        for ((id, rung) in ladder) groups += Tracks.Group(
            TrackGroup(id, Format.Builder().setId(id).setSampleMimeType("video/x-mpv")
                .setWidth(rung.width).setHeight(rung.height).setAverageBitrate(rung.bitrate).build()),
            false, intArrayOf(C.FORMAT_HANDLED), booleanArrayOf(id == playing),
        )
        val codecs = HashMap<String, String>()
        var selectedSub: String? = null
        val arr = JSONArray(json)
        for (i in 0 until arr.length()) {
            val t = arr.getJSONObject(i)
            if (t.optBoolean("albumart") || t.optBoolean("image")) continue // a cover, not a quality
            val codec = t.optString("codec").ifEmpty { "x-mpv" }
            val (prefix, mime) = when (t.optString("type")) {
                "audio" -> 'a' to "audio/$codec"
                "sub" -> 's' to "text/x-mpv"
                "video" -> 'v' to "video/$codec"
                else -> continue
            }
            if (prefix == 'v' && ladder.isNotEmpty()) continue // already listed above
            val id = prefix + t.optInt("id").toString()
            if (prefix == 's') {
                codecs[id] = t.optString("codec")
                if (t.optBoolean("selected")) selectedSub = t.optInt("id").toString()
            }
            val format = Format.Builder().setId(id).setSampleMimeType(mime)
                .setLanguage(t.optString("lang").ifEmpty { null })
                .setLabel(t.optString("title").ifEmpty { null })
                .setWidth(t.optInt("demux-w", Format.NO_VALUE))
                .setHeight(t.optInt("demux-h", Format.NO_VALUE))
                .setChannelCount(t.optInt("demux-channel-count", Format.NO_VALUE))
                .build()
            groups += Tracks.Group(
                TrackGroup(id, format), false,
                intArrayOf(C.FORMAT_HANDLED), booleanArrayOf(t.optBoolean("selected")),
            )
        }
        currentTracks = Tracks(groups)
        subCodecs = codecs
        noteSelectedSub(selectedSub)
        // mpv keeps the audio id across a quality switch and into the next file, which may
        // not have it: no sound. Once each, so audio that cannot play is not retried forever.
        val audio = groups.filter { it.type == C.TRACK_TYPE_AUDIO }
        if ((editionSet || (loaded && audioPicked)) && !audioRescued && audio.isNotEmpty() && audio.none { it.isSelected } &&
            C.TRACK_TYPE_AUDIO !in trackSelectionParameters.disabledTrackTypes
        ) { audioRescued = true; mpv.setProperty("aid", "auto") }
        listener?.onTracksChanged(currentTracks)
    }

    override fun seekToDefaultPosition() = seekTo(0)

    override fun seekTo(positionMs: Long) {
        positionSec = positionMs / 1000.0
        if (ended) {
            // mpv unloads the file at the end, so a seek does nothing: load it again from here.
            val url = currentMediaItem?.localConfiguration?.uri?.toString()
            if (url != null) {
                ended = false; loaded = false; paused = false
                mpv.open(url, if (positionMs > 0) positionSec else null, true)
                emitState()
                return
            }
        }
        mpv.seek(positionSec)
    }

    /** Load [url] (with HTTP [headers]) and start at [startMs]. */
    fun open(url: String, headers: Map<String, String>, startMs: Long, play: Boolean = true,
             subs: List<Triple<String, String?, String?>> = emptyList()) {
        pendingSubs = subs
        streamHeaders = headers
        currentMediaItem = MediaItem.fromUri(url)
        currentTracks = Tracks.EMPTY
        loaded = false; ended = false; buffering = false; firstFrameSent = false
        positionSec = startMs / 1000.0; durationSec = -1.0
        ladder = emptyList(); qualitiesKnown = false; lastTracks = "[]"
        audioRescued = false
        resetVideo()
        paused = !play
        // Always set, so a source with no headers doesn't inherit the last one's Referer/Cookie.
        mpv.setOption("http-header-fields", headers.entries.joinToString(",") { "${it.key}: ${it.value}".replace(",", "\\,") })
        mpv.open(url, if (startMs > 0) startMs / 1000.0 else null, play)
        emitState()
    }

    override fun release() {
        listener = null
        displays?.unregisterDisplayListener(refreshListener)
        mpv.release()
    }

    // ---- mpv events ----------------------------------------------------------------------

    private fun emitState() {
        val s = playbackState
        if (s != lastState) { lastState = s; listener?.onStateChanged(s) }
    }

    @Suppress("UNUSED_PARAMETER")
    private fun onEvent(e: Map<String, Any?>) {
        when (e["event"]) {
            "file-loaded" -> {
                loaded = true; emitState()
                readQualities()
                // Subtitles that came with the stream; the first becomes active unless mpv already picked one.
                pendingSubs.forEach { (u, t, l) -> subSource(u) { mpv.command(listOf("sub-add", it, "auto", t ?: "", l ?: "")) } }
                rememberSubs(pendingSubs)
                pendingSubs = emptyList()
            }
            "end-file" -> {
                val m = e["value"] as? Map<*, *>
                when (m?.get("reason")) {
                    "eof" -> { ended = true; emitState() }
                    "error" -> listener?.onError((m["error"] as? String) ?: "playback failed")
                }
            }
            "property" -> onProperty(e["name"] as? String ?: return, e["value"])
        }
    }

    private fun onProperty(name: String, value: Any?) {
        when (name) {
            "time-pos" -> (value as? Number)?.let { positionSec = it.toDouble() }
            "duration" -> (value as? Number)?.let { durationSec = it.toDouble() }
            "demuxer-cache-time" -> (value as? Number)?.let { cacheEndSec = it.toDouble() }
            "pause" -> (value as? Boolean)?.let {
                if (paused != it) { paused = it; listener?.onPlayWhenReadyChanged(!it) }
                emitState()
            }
            "paused-for-cache" -> (value as? Boolean)?.let { buffering = it; emitState() }
            "eof-reached" -> (value as? Boolean)?.let { ended = it; emitState() }
            "track-list" -> (value as? String)?.let { runCatching { parseTracks(it) } }
            "sub-text" -> {
                val t = (value as? String).orEmpty()
                // Styled: libass already drew it into the picture.
                cues = if (styled || t.isBlank()) emptyList() else listOf(Cue.Builder().setText(t).build())
                listener?.onCues(cues)
            }
            "seeking" -> if (value == false) listener?.onSeekDone()
            "video-params/w" -> (value as? Number)?.let { videoW = it.toInt(); sizeChanged() }
            "video-params/h" -> (value as? Number)?.let { videoH = it.toInt(); sizeChanged() }
            "core-idle" -> if (value == false && loaded && !firstFrameSent) {
                firstFrameSent = true
                listener?.onFirstFrame()
            }
        }
    }

    private fun sizeChanged() {
        if (videoW <= 0 || videoH <= 0) return
        listener?.onVideoSize(videoW, videoH)
    }

    companion object {
        /** The same test as the bundled upscaler's //!WHEN line: does it run for this video? */
        internal fun upscales(width: Int, height: Int, outWidth: Int, outHeight: Int): Boolean {
            if (width <= 0 || height <= 0) return false
            // 2,560,000 pixels = 1.2x below 2560x1440, so 1080p upscales on any screen.
            return (outWidth > width * 1.2 && outHeight > height * 1.2) || width * height < 2_560_000
        }
    }
}
