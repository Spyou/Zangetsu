package com.spyou.watch_app

import android.content.Context
import android.net.Uri
import android.util.Log
import androidx.media3.common.util.UnstableApi
import androidx.media3.database.StandaloneDatabaseProvider
import androidx.media3.datasource.DataSource
import androidx.media3.datasource.DataSpec
import androidx.media3.datasource.DefaultHttpDataSource
import androidx.media3.datasource.cache.CacheDataSource
import androidx.media3.datasource.cache.CacheWriter
import androidx.media3.datasource.cache.LeastRecentlyUsedCacheEvictor
import androidx.media3.datasource.cache.SimpleCache
import java.io.ByteArrayOutputStream
import java.io.File
import java.net.URI

/**
 * Early start for the next episode: downloads its first bytes into a small
 * disk cache while the current episode is ending, using media3's own
 * [CacheWriter]. The player reads them back through a read-only
 * [CacheDataSource] and only for the exact link that was warmed, so anything
 * else plays through the untouched data path. A miss, an error or an expired
 * link just falls through to the network.
 *
 * Everything here is best effort and silent: it never throws into playback,
 * waits while the player is buffering, skips live
 * streams, and is capped in size.
 */
@UnstableApi
internal object NextEpisodePrecache {
    private const val TAG = "NextPrecache"
    private const val CACHE_BYTES = 32L * 1024 * 1024
    private const val PROGRESSIVE_BYTES = 2L * 1024 * 1024
    private const val PLAYLIST_MAX_BYTES = 512 * 1024
    private const val HLS_SEGMENTS = 2
    private const val HLS_TOTAL_CAP = 6L * 1024 * 1024
    private const val YIELD_POLL_MS = 200L
    private const val YIELD_MAX_MS = 15_000L

    private var cache: SimpleCache? = null

    /** True while the player is buffering, so the early download stays out of its way. */
    @Volatile private var yieldToPlayer = false
    @Volatile private var generation = 0
    @Volatile private var warmedUrl: String? = null
    @Volatile private var activeWriter: CacheWriter? = null
    @Volatile private var worker: Thread? = null

    fun setYield(buffering: Boolean) {
        yieldToPlayer = buffering
    }

    @Synchronized
    private fun cache(context: Context): SimpleCache =
        cache ?: SimpleCache(
            File(context.cacheDir, "next_episode_precache"),
            LeastRecentlyUsedCacheEvictor(CACHE_BYTES),
            StandaloneDatabaseProvider(context.applicationContext),
        ).also { cache = it }

    /** Stops the download. Bytes already stored stay until the next [start]. */
    fun cancel() {
        generation++
        activeWriter?.cancel()
        worker?.interrupt()
    }

    fun start(context: Context, url: String, headers: Map<String, String>, mime: String?) {
        val app = context.applicationContext
        val uri = Uri.parse(url)
        Log.i(TAG, "requested for ${uri.host}")
        if (uri.scheme != "http" && uri.scheme != "https") return
        cancel()
        val mine = generation
        warmedUrl = url
        val thread = Thread({
            try {
                val store = cache(app)
                store.keys.toList().forEach { store.removeResource(it) }
                run(store, mine, url, headers, mime)
            } catch (error: Exception) {
                Log.i(TAG, "stopped: ${error.javaClass.simpleName}")
            }
        }, "ZangetsuNextPrecache").apply { isDaemon = true }
        worker = thread
        thread.start()
    }

    /** Puts the early bytes in front of [inner], but only for the warmed [url]. */
    fun wrap(context: Context, url: String, inner: DataSource.Factory): DataSource.Factory {
        if (warmedUrl != url) return inner
        val store = runCatching { cache(context.applicationContext) }.getOrNull() ?: return inner
        val served = java.util.concurrent.atomic.AtomicLong(0)
        return CacheDataSource.Factory()
            .setCache(store)
            .setUpstreamDataSourceFactory(inner)
            .setCacheWriteDataSinkFactory(null)
            .setFlags(CacheDataSource.FLAG_IGNORE_CACHE_ON_ERROR)
            .setEventListener(object : CacheDataSource.EventListener {
                override fun onCachedBytesRead(cacheSizeBytes: Long, cachedBytesRead: Long) {
                    Log.i(TAG, "served $cachedBytesRead early bytes, ${served.addAndGet(cachedBytesRead)} in total")
                }
                override fun onCacheIgnored(reason: Int) {}
            })
    }

    private fun alive(mine: Int) = mine == generation && !Thread.currentThread().isInterrupted

    private fun run(store: SimpleCache, mine: Int, url: String, headers: Map<String, String>, mime: String?) {
        val started = System.currentTimeMillis()
        // A DASH manifest can be live; never keep a frozen copy of one.
        if (mime?.contains("dash", ignoreCase = true) == true || url.lowercase().contains(".mpd")) return
        val http = DefaultHttpDataSource.Factory()
            .setAllowCrossProtocolRedirects(true)
            .setConnectTimeoutMs(10_000)
            .setReadTimeoutMs(10_000)
        headers.entries.firstOrNull { it.key.equals("user-agent", ignoreCase = true) }
            ?.let { http.setUserAgent(it.value) }
        val rest = headers.filterKeys { !it.equals("user-agent", ignoreCase = true) }
        if (rest.isNotEmpty()) http.setDefaultRequestProperties(rest)
        val writer = CacheDataSource.Factory().setCache(store).setUpstreamDataSourceFactory(http)

        fun waitForPlayer(): Boolean {
            var waited = 0L
            while (alive(mine) && yieldToPlayer && waited < YIELD_MAX_MS) {
                Thread.sleep(YIELD_POLL_MS)
                waited += YIELD_POLL_MS
            }
            return alive(mine) && !yieldToPlayer
        }

        fun readText(target: String): String? {
            if (!waitForPlayer()) return null
            val source = writer.createDataSource()
            return try {
                source.open(DataSpec.Builder().setUri(Uri.parse(target)).build())
                val out = ByteArrayOutputStream()
                val buffer = ByteArray(16 * 1024)
                while (alive(mine) && out.size() < PLAYLIST_MAX_BYTES) {
                    val read = source.read(buffer, 0, buffer.size)
                    if (read < 0) break
                    out.write(buffer, 0, read)
                }
                if (alive(mine)) out.toString("UTF-8") else null
            } catch (error: Exception) {
                Log.i(TAG, "playlist failed on ${Uri.parse(target).host}: ${error.javaClass.simpleName} ${error.message}")
                null
            } finally {
                runCatching { source.close() }
            }
        }

        var stored = 0L
        fun grab(target: String, limit: Long, budget: Long): Boolean {
            if (!waitForPlayer() || stored >= budget) return false
            val spec = DataSpec.Builder().setUri(Uri.parse(target)).setPosition(0)
                .apply { if (limit > 0) setLength(limit) }.build()
            val job = CacheWriter(writer.createDataSource(), spec, null) { _, _, added ->
                stored += added
                if (stored >= budget) activeWriter?.cancel()
            }
            activeWriter = job
            return try {
                job.cache()
                true
            } catch (error: Exception) {
                Log.i(TAG, "download failed on ${Uri.parse(target).host}: ${error.javaClass.simpleName} ${error.message}")
                false
            } finally {
                activeWriter = null
            }
        }

        fun resolve(base: String, ref: String): String =
            if (ref.startsWith("http", ignoreCase = true)) ref else URI(base).resolve(ref).toString()

        // Many sources serve a playlist from a URL with no ".m3u8" in it, so the
        // type comes from the hint Dart passes, and failing that from the first
        // bytes themselves (a playlist starts with #EXTM3U).
        val hinted = mime?.contains("mpegurl", ignoreCase = true) == true || url.lowercase().contains(".m3u8")
        val sniffed = if (hinted) null else readText(url)
        if (sniffed?.trimStart()?.startsWith("<") == true) {
            // XML (a manifest), not media: drop what the sniff stored.
            store.removeResource(url)
            return
        }
        val isPlaylist = hinted || sniffed?.trimStart()?.startsWith("#EXTM3U") == true
        if (!isPlaylist) {
            Log.i(TAG, "progressive on ${Uri.parse(url).host}")
            grab(url, PROGRESSIVE_BYTES, PROGRESSIVE_BYTES)
        } else {
            val master = sniffed ?: readText(url) ?: return
            val variants = ArrayList<Pair<Long, String>>()
            var bandwidth = -1L
            for (line in master.lines().map { it.trim() }) {
                if (line.startsWith("#EXT-X-STREAM-INF")) {
                    bandwidth = Regex("BANDWIDTH=(\\d+)").find(line)?.groupValues?.get(1)?.toLongOrNull() ?: 0L
                } else if (bandwidth >= 0 && line.isNotEmpty() && !line.startsWith("#")) {
                    variants.add(bandwidth to resolve(url, line))
                    bandwidth = -1L
                }
            }
            // The player picks its own rendition, so warm the first and the
            // highest listed; the other is only a few KB of playlist.
            Log.i(TAG, "master: ${variants.size} renditions, ${master.length} chars, vod=${master.contains("#EXT-X-ENDLIST")}")
            val playlists = if (variants.isEmpty()) listOf(url)
                else listOf(variants.first().second, variants.maxByOrNull { it.first }!!.second).distinct()
            for (playlist in playlists) {
                val body = (if (playlist == url) master else readText(playlist)) ?: continue
                if (!body.contains("#EXT-X-ENDLIST")) {
                    // Live stream: never serve a frozen copy of a moving playlist.
                    store.removeResource(url)
                    store.removeResource(playlist)
                    Log.i(TAG, "live playlist, skipped")
                    return
                }
                var segments = 0
                Log.i(TAG, "media playlist: ${body.lines().count { it.isNotBlank() && !it.startsWith("#") }} segments")
                for (line in body.lines().map { it.trim() }) {
                    if (!alive(mine)) return
                    if (line.startsWith("#EXT-X-MAP")) {
                        Regex("URI=\"([^\"]+)\"").find(line)?.groupValues?.get(1)
                            ?.let { grab(resolve(playlist, it), 0, HLS_TOTAL_CAP) }
                    } else if (line.isNotEmpty() && !line.startsWith("#")) {
                        grab(resolve(playlist, line), 0, HLS_TOTAL_CAP)
                        if (++segments >= HLS_SEGMENTS) break
                    }
                }
            }
        }
        Log.i(TAG, "done in ${System.currentTimeMillis() - started} ms, cached=${store.cacheSpace} bytes")
    }
}
