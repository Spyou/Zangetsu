package eu.kanade.tachiyomi.torrentutils

import android.app.Application
import eu.kanade.tachiyomi.network.GET
import eu.kanade.tachiyomi.network.NetworkHelper
import eu.kanade.tachiyomi.torrentutils.model.DeadTorrentException
import eu.kanade.tachiyomi.torrentutils.model.TorrentFile
import eu.kanade.tachiyomi.torrentutils.model.TorrentInfo
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withContext
import org.libtorrent4j.SessionManager
import uy.kohesive.injekt.Injekt
import uy.kohesive.injekt.api.get
import java.io.IOException
import org.libtorrent4j.TorrentInfo as NativeTorrentInfo

/**
 * Torrent extensions link against this by name to list a torrent's files, so the
 * package, class and method signatures can't change.
 */
object TorrentUtils {

    suspend fun getTorrentInfo(url: String, title: String): TorrentInfo =
        withContext(Dispatchers.IO) {
            describe(NativeTorrentInfo(torrentBytes(url)), title)
        }

    // Extensions are built against either a suspend or a plain getTorrentInfo. The
    // two have different JVM signatures, so both have to exist.
    @Deprecated("Binary compatibility only", level = DeprecationLevel.HIDDEN)
    @JvmName("getTorrentInfo")
    fun getTorrentInfoBlocking(url: String, title: String): TorrentInfo =
        runBlocking { getTorrentInfo(url, title) }

    private fun torrentBytes(url: String): ByteArray {
        if (url.startsWith("magnet:", ignoreCase = true)) return magnetMetadata(url)
        return Injekt.get<NetworkHelper>().client.newCall(GET(url)).execute().use { res ->
            if (!res.isSuccessful) throw IOException("Torrent file: HTTP ${res.code}")
            res.body.bytes()
        }
    }

    // A magnet has no file list of its own; peers have to supply it.
    private fun magnetMetadata(url: String): ByteArray {
        val session = SessionManager()
        session.start()
        try {
            return session.fetchMagnet(url, 45, Injekt.get<Application>().cacheDir)
                ?: throw DeadTorrentException()
        } finally {
            session.stop()
        }
    }

    private fun describe(ti: NativeTorrentInfo, title: String): TorrentInfo {
        val hash = ti.infoHash().toString()
        val trackers = ti.swig().internal_trackers().map { it.url }
        val files = ti.files()
        // libtorrent puts the torrent's own folder in front of every file. Extensions
        // expect the path inside it, and show that as the episode name.
        val root = ti.name() + "/"
        return TorrentInfo(
            title = title,
            // Padding files are dropped; the rest keep their real position.
            files = (0 until files.numFiles()).filterNot(files::padFileAt).map { i ->
                TorrentFile(
                    path = files.filePath(i).removePrefix(root),
                    indexFile = i,
                    size = files.fileSize(i),
                    torrentHash = hash,
                    trackers = trackers,
                )
            },
            hash = hash,
            size = ti.totalSize(),
            trackers = trackers,
        )
    }
}
