package eu.kanade.tachiyomi.torrentutils.model

import java.net.URLEncoder

/** [indexFile] is the file's zero-based position in the torrent. */
data class TorrentFile(
    val path: String,
    val indexFile: Int,
    val size: Long,
    private val torrentHash: String,
    private val trackers: List<String> = emptyList(),
) {
    fun toMagnetURI(): String {
        val tr = trackers.joinToString("") { "&tr=" + URLEncoder.encode(it, "UTF-8") }
        return "magnet:?xt=urn:btih:$torrentHash$tr&index=$indexFile"
    }
}
