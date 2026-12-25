package com.spyou.watch_app

import androidx.media3.common.MediaItem
import androidx.media3.common.PlaybackParameters
import androidx.media3.common.TrackSelectionParameters
import androidx.media3.common.Tracks
import androidx.media3.common.VideoSize
import androidx.media3.common.text.CueGroup
import androidx.media3.exoplayer.ExoPlayer

/**
 * What the phone player screen needs from a video engine. ExoPlayer and libmpv both fit
 * behind it, so the screen's UI is written once.
 */
interface VideoEngine {
    val currentPosition: Long
    val duration: Long
    val bufferedPosition: Long
    val isPlaying: Boolean
    val playbackState: Int
    var playWhenReady: Boolean
    val videoSize: VideoSize
    var playbackParameters: PlaybackParameters
    var volume: Float
    val currentTracks: Tracks
    var trackSelectionParameters: TrackSelectionParameters
    val currentCues: CueGroup
    val currentMediaItem: MediaItem?
    val isCurrentMediaItemLive: Boolean

    fun pause()
    fun play()
    fun seekTo(positionMs: Long)
    fun seekToDefaultPosition()
    fun release()
}

/** ExoPlayer as a [VideoEngine]. The Exo-only parts of the screen reach it through [exo]. */
class ExoEngine(val exo: ExoPlayer) : VideoEngine {
    /** Whether the picture goes through video effects (Anime4K). */
    var hasEffects = false

    override val currentPosition get() = exo.currentPosition
    override val duration get() = exo.duration
    override val bufferedPosition get() = exo.bufferedPosition
    override val isPlaying get() = exo.isPlaying
    override val playbackState get() = exo.playbackState
    override var playWhenReady: Boolean
        get() = exo.playWhenReady
        set(v) { exo.playWhenReady = v }
    /** ExoPlayer doesn't report a size while effects run, so take it from the video's format. */
    override val videoSize: VideoSize
        get() {
            val format = exo.videoFormat
            if (!hasEffects || format == null || format.width <= 0 || format.height <= 0) return exo.videoSize
            return VideoSize(format.width, format.height, format.pixelWidthHeightRatio)
        }
    override var playbackParameters: PlaybackParameters
        get() = exo.playbackParameters
        set(v) { exo.playbackParameters = v }
    override var volume: Float
        get() = exo.volume
        set(v) { exo.volume = v }
    override val currentTracks get() = exo.currentTracks
    override var trackSelectionParameters: TrackSelectionParameters
        get() = exo.trackSelectionParameters
        set(v) { exo.trackSelectionParameters = v }
    override val currentCues get() = exo.currentCues
    override val currentMediaItem get() = exo.currentMediaItem
    override val isCurrentMediaItemLive get() = exo.isCurrentMediaItemLive
    override fun pause() = exo.pause()
    override fun play() = exo.play()
    override fun seekTo(positionMs: Long) = exo.seekTo(positionMs)
    override fun seekToDefaultPosition() = exo.seekToDefaultPosition()
    override fun release() = exo.release()
}
