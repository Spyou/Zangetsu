package com.spyou.watch_app.download

import android.media.MediaCodec
import android.media.MediaExtractor
import android.media.MediaFormat
import android.media.MediaMuxer
import android.os.Build
import android.util.Log
import java.io.File
import java.nio.ByteBuffer
import java.util.Locale

/**
 * Stream-copy remux of a raw / concatenated MPEG-TS file into a real MP4
 * container, via the platform's [MediaExtractor] → [MediaMuxer]. No re-encode,
 * no quality loss.
 *
 * HLS downloads arrive as `.ts` segments concatenated back-to-back; saved with
 * a `.mp4` name they have no `moov` index and carry each segment's own
 * timestamps, so players stumble at segment boundaries (frame-skipping) and seek
 * inaccurately. Rewrapping the elementary streams into MP4 rebuilds the index
 * and a single continuous timeline, producing a genuine, seekable `.mp4`.
 *
 * Concatenated segments frequently restart their PTS mid-stream (a source that
 * resets timestamps per segment, an ad-break discontinuity), which makes the
 * raw timeline jump backwards. [MediaMuxer.writeSampleData] rejects a backwards
 * timestamp, so we re-base each track's PTS to stay monotonic across those
 * seams (what ffmpeg does) instead of aborting — that's what lets a source like
 * Vidstream produce a real MP4 rather than falling back to `.ts`.
 *
 * Returns true on success. On ANY failure — a codec MP4 can't hold (e.g.
 * AC3/MP2 audio), an unparseable stream — it deletes the partial output and
 * returns false, so the caller falls back to keeping the honestly-labelled
 * `.ts`.
 */
object TsRemuxer {

    private const val TAG = "TsRemuxer"

    /** One input file being read: its extractor and extractor-track → muxer-track map. */
    private class Src(val id: Int, val extractor: MediaExtractor) {
        val indexMap = HashMap<Int, Int>()
        var shiftUs = 0L
        val timeUs get() = extractor.sampleTime + shiftUs
    }

    /**
     * [audioPaths] are separate audio-only files (an HLS stream whose master keeps
     * audio in its own renditions), named `<video>.audio<number>.<language>`. Each
     * one's first audio track is muxed in beside the video, all the inputs
     * interleaved by timestamp. If the first can't be read the whole call fails;
     * another language that can't is left out.
     */
    fun remux(inputPath: String, outputPath: String, audioPaths: List<String> = emptyList()): Boolean {
        // Before Android 8 an MP4 could only hold one audio track.
        val split = if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) null else try {
            TsAudioSplitter.split(File(inputPath), outputPath)
        } catch (e: Exception) {
            Log.w(TAG, "splitting the audio failed: ${e.javaClass.simpleName}")
            null
        }
        try {
            // One odd language shouldn't cost the whole episode, so a failure is
            // tried again with less.
            return mux(inputPath, outputPath, audioPaths, split) ||
                (split != null && mux(inputPath, outputPath, audioPaths, null)) ||
                (audioPaths.size > 1 && mux(inputPath, outputPath, audioPaths.take(1), null))
        } finally {
            split?.tracks?.forEach { it.file.delete() }
        }
    }

    private fun mux(
        inputPath: String,
        outputPath: String,
        audioPaths: List<String>,
        split: TsAudioSplitter.Split?,
    ): Boolean {
        val sources = ArrayList<Src>()
        var muxer: MediaMuxer? = null
        var started = false
        var ok = false
        var samples = 0
        var seams = 0
        try {
            Log.i(TAG, "remux ${File(inputPath).length()} B audio=${audioPaths.size} inside=${split?.tracks?.size ?: 1}")
            val main = Src(0, MediaExtractor().apply { setDataSource(inputPath) })
            sources.add(main)
            if (main.extractor.trackCount == 0) return false

            muxer = MediaMuxer(outputPath, MediaMuxer.OutputFormat.MUXER_OUTPUT_MPEG_4)

            // extractor track index -> muxer track index. Skip a track whose codec
            // MP4 can't hold rather than failing the whole file; but if nothing
            // could be added, bail so we keep the .ts.
            var maxInputSize = 512 * 1024
            for (i in 0 until main.extractor.trackCount) {
                val format = main.extractor.getTrackFormat(i)
                val mime = format.getString(MediaFormat.KEY_MIME)
                if (split != null && mime?.startsWith("audio/") == true) continue
                if (format.containsKey(MediaFormat.KEY_MAX_INPUT_SIZE)) {
                    maxInputSize = maxOf(maxInputSize, format.getInteger(MediaFormat.KEY_MAX_INPUT_SIZE))
                }
                if (audioPaths.isNotEmpty() && mime?.startsWith("audio/") == true) nameLanguage(format, null)
                try {
                    main.indexMap[i] = muxer.addTrack(format)
                    main.extractor.selectTrack(i)
                } catch (e: Exception) {
                    Log.w(TAG, "addTrack[$i] mime=$mime unsupported")
                    if (mime?.startsWith("audio/") == true || mime?.startsWith("video/") == true) {
                        return false
                    }
                }
            }
            if (main.indexMap.isEmpty()) { Log.w(TAG, "no addable tracks -> keep .ts"); return false }

            // The video file can carry sound as well (a master that lists it as an
            // alternate rendition anyway). That is the default track, so a second
            // copy of it isn't added, only the other languages.
            val mainHasAudio = split != null || main.indexMap.keys.any {
                main.extractor.getTrackFormat(it).getString(MediaFormat.KEY_MIME)?.startsWith("audio/") == true
            }
            // Each file's times count from its own first timestamp, so a track split
            // from the video is moved to where it was beside the picture.
            split?.tracks?.forEachIndexed { i, track ->
                val audio = Src(sources.size, MediaExtractor())
                sources.add(audio)
                try {
                    audio.extractor.setDataSource(track.file.path)
                    maxInputSize = maxOf(maxInputSize, addAudio(muxer, audio, track.language))
                    audio.shiftUs = (track.firstPtsUs - audio.extractor.sampleTime) -
                        (split.videoFirstPtsUs - main.extractor.sampleTime)
                    while (audio.timeUs < 0 && audio.extractor.advance()) Unit
                } catch (e: Exception) {
                    if (i == 0) { Log.w(TAG, "main audio not usable"); return false }
                    Log.w(TAG, "skipping audio inside $i: ${e.javaClass.simpleName}")
                    sources.remove(audio)
                    audio.extractor.release()
                }
            }
            var needed = !mainHasAudio
            for (path in audioPaths) {
                val name = path.substringAfterLast(".audio")
                val isDefault = name.substringBefore('.').let { it.isEmpty() || it == "0" }
                if (mainHasAudio && isDefault) continue
                // Before Android 8 an MP4 could only hold one audio track.
                if (!needed && Build.VERSION.SDK_INT < Build.VERSION_CODES.O) break
                val audio = Src(sources.size, MediaExtractor())
                sources.add(audio)
                try {
                    audio.extractor.setDataSource(path)
                    maxInputSize = maxOf(maxInputSize, addAudio(muxer, audio, name.substringAfter('.', "")))
                    needed = false
                } catch (e: Exception) {
                    if (needed) { Log.w(TAG, "audio file has no usable audio track"); return false }
                    Log.w(TAG, "skipping audio $name: ${e.javaClass.simpleName}")
                    sources.remove(audio)
                    audio.extractor.release()
                }
            }

            muxer.start()
            started = true

            // One-sample buffer. TS usually omits KEY_MAX_INPUT_SIZE, so start
            // generous (a 1080p keyframe easily tops 512 KB) and grow-and-retry if
            // a single sample is still bigger — the previous fix aborted the whole
            // remux on the first oversized I-frame.
            var bufCap = maxOf(maxInputSize, 4 * 1024 * 1024).coerceAtMost(32 * 1024 * 1024)
            var buffer = ByteBuffer.allocate(bufCap)
            val info = MediaCodec.BufferInfo()
            // Per extractor-track PTS bookkeeping. H.264 B-frame reordering makes
            // the presentation timestamp dip a few frames (<0.2s) between adjacent
            // samples — that's normal and MediaMuxer stores it as a composition
            // offset, so we pass it straight through. Only a REAL discontinuity (a
            // source that resets PTS mid-stream) jumps backwards by seconds; there
            // we re-base so the track continues just past what we've emitted.
            val discontinuityUs = 1_000_000L // 1s — far above any B-frame dip
            val seamGapUs = 33_000L
            val segMaxRaw = HashMap<Int, Long>() // max raw PTS since last (re)base
            val offset = HashMap<Int, Long>()    // added to raw PTS
            val maxOut = HashMap<Int, Long>()    // max output PTS emitted
            val tracksWithSamples = HashSet<Int>()
            while (true) {
                if (Thread.currentThread().isInterrupted) return false
                // Interleave the inputs by timestamp: MediaMuxer buffers whatever
                // the other track hasn't caught up to, so writing all the video and
                // then all the audio would hold the whole episode in memory.
                var src: Src? = null
                var nextUs = Long.MAX_VALUE
                for (c in sources) {
                    if (c.extractor.sampleTrackIndex < 0) continue
                    val t = c.timeUs.coerceAtLeast(0L)
                    if (src == null || t < nextUs) { src = c; nextUs = t }
                }
                if (src == null) break
                val extractor = src.extractor
                val sampleTrack = src.id * 1000 + extractor.sampleTrackIndex
                val muxTrack = src.indexMap[extractor.sampleTrackIndex]
                if (muxTrack == null) { extractor.advance(); continue }
                // Read the sample; if this one doesn't fit, grow the buffer and
                // retry rather than aborting the file.
                var size: Int
                while (true) {
                    try { size = extractor.readSampleData(buffer, 0); break }
                    catch (e: IllegalArgumentException) {
                        if (bufCap >= 32 * 1024 * 1024) throw e
                        bufCap = (bufCap * 2).coerceAtMost(32 * 1024 * 1024)
                        buffer = ByteBuffer.allocate(bufCap)
                        Log.w(TAG, "grew sample buffer to $bufCap")
                    }
                }
                if (size < 0) break
                val raw = src.timeUs
                val pts: Long
                if (raw < 0) {
                    // Unknown timestamp — keep the timeline moving forward.
                    pts = (maxOut[sampleTrack] ?: 0L) + seamGapUs
                } else {
                    val segMax = segMaxRaw[sampleTrack]
                    if (segMax != null && raw < segMax - discontinuityUs) {
                        // Real backwards jump: re-base past the last emitted PTS.
                        offset[sampleTrack] = (maxOut[sampleTrack] ?: 0L) + seamGapUs - raw
                        segMaxRaw[sampleTrack] = raw
                        seams++
                    } else {
                        segMaxRaw[sampleTrack] = maxOf(segMax ?: raw, raw)
                    }
                    pts = raw + (offset[sampleTrack] ?: 0L)
                }
                maxOut[sampleTrack] = maxOf(maxOut[sampleTrack] ?: pts, pts)
                info.offset = 0
                info.size = size
                info.presentationTimeUs = pts
                info.flags =
                    if (extractor.sampleFlags and MediaExtractor.SAMPLE_FLAG_SYNC != 0) {
                        MediaCodec.BUFFER_FLAG_KEY_FRAME
                    } else {
                        0
                    }
                muxer.writeSampleData(muxTrack, buffer, info)
                tracksWithSamples.add(muxTrack)
                extractor.advance()
                samples++
            }
            ok = tracksWithSamples.isNotEmpty() && sources.all { tracksWithSamples.containsAll(it.indexMap.values) }
        } catch (e: Throwable) {
            Log.w(TAG, "remux threw after samples=$samples seams=$seams: ${e.javaClass.simpleName}")
            ok = false
        } finally {
            if (started) { try { muxer?.stop() } catch (e: Throwable) { Log.w(TAG, "muxer.stop threw: ${e.message}"); ok = false } }
            try { muxer?.release() } catch (_: Throwable) {}
            for (c in sources) { try { c.extractor.release() } catch (_: Throwable) {} }
            if (!ok) { try { File(outputPath).delete() } catch (_: Throwable) {} }
        }
        Log.i(TAG, "remux ok=$ok samples=$samples seams=$seams out=${File(outputPath).length()} B")
        return ok
    }

    /** Adds the first audio track of [src] to [muxer] and returns its largest sample size. */
    private fun addAudio(muxer: MediaMuxer, src: Src, language: String): Int {
        val index = (0 until src.extractor.trackCount).first {
            src.extractor.getTrackFormat(it).getString(MediaFormat.KEY_MIME)?.startsWith("audio/") == true
        }
        src.extractor.selectTrack(index)
        // A track without a single sample would make the whole MP4 fail at the end.
        check(src.extractor.sampleTrackIndex == index)
        val format = src.extractor.getTrackFormat(index)
        nameLanguage(format, iso3(language))
        src.indexMap[index] = muxer.addTrack(format)
        return if (format.containsKey(MediaFormat.KEY_MAX_INPUT_SIZE)) {
            format.getInteger(MediaFormat.KEY_MAX_INPUT_SIZE)
        } else {
            0
        }
    }

    /** Left blank, Android would write "English", which is wrong beside other tracks. */
    private fun nameLanguage(format: MediaFormat, language: String?) {
        if (language != null || !format.containsKey(MediaFormat.KEY_LANGUAGE)) {
            format.setString(MediaFormat.KEY_LANGUAGE, language ?: "und")
        }
    }

    /** "hi", "hin" or "Hindi" as the three letters an MP4 stores, or null. */
    internal fun iso3(language: String): String? {
        if (language.isEmpty()) return null
        val code = Locale.getISOLanguages().firstOrNull {
            val locale = Locale(it)
            it.equals(language, true) || locale.isO3Language.equals(language, true) ||
                locale.getDisplayLanguage(Locale.ENGLISH).equals(language, true)
        } ?: return null
        return Locale(code).isO3Language
    }
}
