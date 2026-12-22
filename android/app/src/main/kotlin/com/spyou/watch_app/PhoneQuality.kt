package com.spyou.watch_app

import org.json.JSONArray
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.min

/** "Default quality" as Dart sends it: a height like 1080, or one of these two. */
internal const val QUALITY_AUTO = 0
internal const val QUALITY_HIGHEST = -1

/** One quality inside a stream. Unknown sizes are zero or negative. */
internal data class VideoRung(val width: Int, val height: Int, val bitrate: Int) {
    /** What people call it: a 1920x800 film is 1080p, not 800p. */
    val quality: Int get() = max(min(width, height).takeIf { it > 0 } ?: height, max(width, height) * 9 / 16)
}

/**
 * Index of the rung closest to [want] (the higher one on a tie), or null to leave the
 * player's own choice alone: auto, or nothing to choose between.
 */
internal fun pickVideoRung(rungs: List<VideoRung>, want: Int): Int? {
    if (want == QUALITY_AUTO) return null
    val known = rungs.indices.filter { rungs[it].quality > 0 }
    if (known.size < 2) return null
    val best = compareBy<Int>({ rungs[it].quality }, { rungs[it].bitrate })
    if (want == QUALITY_HIGHEST) return known.maxWithOrNull(best)
    return known.maxWithOrNull(compareBy<Int> { -abs(rungs[it].quality - want) }.then(best))
}

private val sizeInTitle = Regex("""(\d{2,5})x(\d{2,5})""")

/**
 * The qualities of an HLS link from mpv's edition-list, as "e<id>" with their size. mpv only
 * writes the size in the title ("Bitrate: 1.8 Mbps (h264 1280x720 ...)"). Editions of an mkv
 * carry no variant_bitrate and are left out.
 */
internal fun hlsLadder(json: String): List<Pair<String, VideoRung>> {
    val list = JSONArray(json)
    return (0 until list.length()).mapNotNull { i ->
        val e = list.getJSONObject(i)
        val bitrate = e.optJSONObject("metadata")?.optString("variant_bitrate")?.toIntOrNull() ?: return@mapNotNull null
        val size = sizeInTitle.find(e.optString("title"))?.destructured ?: return@mapNotNull null
        val (w, h) = size
        "e${e.getInt("id")}" to VideoRung(w.toInt(), h.toInt(), bitrate)
    }.takeIf { it.size > 1 }.orEmpty()
}
