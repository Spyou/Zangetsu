package com.spyou.watch_app

import android.app.ActivityManager
import android.content.Context
import android.net.Uri
import android.os.Build
import androidx.media3.common.C
import androidx.media3.common.util.UnstableApi
import androidx.media3.common.util.Util
import androidx.media3.database.StandaloneDatabaseProvider
import androidx.media3.datasource.DataSource
import androidx.media3.datasource.DataSpec
import androidx.media3.datasource.DefaultHttpDataSource
import androidx.media3.datasource.TransferListener
import androidx.media3.datasource.cache.Cache
import androidx.media3.datasource.cache.CacheDataSource
import androidx.media3.datasource.cache.LeastRecentlyUsedCacheEvictor
import androidx.media3.datasource.cache.SimpleCache
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.IOException
import java.net.URI
import java.security.MessageDigest
import java.util.Locale
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicLong

@UnstableApi
internal object PhonePlaybackCache {
    private const val MB = 1024L * 1024L
    private const val PRECACHE_TITLE_MAX_BYTES = 4 * 1024 * 1024
    private const val PRECACHE_NEXT_MAX_BYTES = 8 * 1024 * 1024
    private const val PRECACHE_TOTAL_MAX_BYTES = 12 * 1024 * 1024
    private const val PRECACHE_TITLE_TTL_MS = 120_000L
    private const val PRECACHE_NEXT_TTL_MS = 45 * 60_000L

    private fun ttlMsForSlot(slot: String): Long =
        if (slot == "next") PRECACHE_NEXT_TTL_MS else PRECACHE_TITLE_TTL_MS

    private var cache: SimpleCache? = null
    private var database: StandaloneDatabaseProvider? = null
    private var limit = 0L
    private var users = 0

    private data class PrecachedChunk(
        val key: String,
        val slot: String,
        val requestUrl: String,
        val uri: Uri,
        val bytes: ByteArray,
        val complete: Boolean,
        val totalLength: Long,
        val acceptsRanges: Boolean,
        val responseHeaders: Map<String, List<String>>,
        val createdAtMs: Long,
    )

    private class PrecacheTask(
        val id: Long,
        val slot: String,
        val cancelled: AtomicBoolean = AtomicBoolean(false),
    ) {
        @Volatile var activeSource: DataSource? = null
        @Volatile var thread: Thread? = null
    }

    private val precacheEntries = ConcurrentHashMap<String, PrecachedChunk>()
    private val precacheTasks = ConcurrentHashMap<String, PrecacheTask>()
    private val precacheTaskIds = AtomicLong(0L)
    @Volatile private var yieldNextSlot = false

    /** Pauses background `"next"` slot HTTP pre-caching while active playback buffers. */
    fun setYieldNextSlot(yield: Boolean) {
        yieldNextSlot = yield
    }

    fun nativeLimitMb(context: Context): Int {
        if (Build.VERSION.SDK_INT < 27) return 0
        val memory = ActivityManager.MemoryInfo()
        (context.getSystemService(Context.ACTIVITY_SERVICE) as ActivityManager).getMemoryInfo(memory)
        // A fifth of the phone's RAM (so a 12 GB phone offers ~2 GB), held back
        // by what is free right now, and never above 2000 MB so the byte count
        // still fits the Int the data source takes.
        return (minOf(memory.totalMem / 5, memory.availMem / 3, 2000 * MB) / MB)
            .toInt().let { it / 32 * 32 }.coerceAtLeast(0)
    }

    fun supports(url: String, mime: String?): Boolean {
        val uri = Uri.parse(url)
        return (uri.scheme == "http" || uri.scheme == "https") &&
            Util.inferContentTypeForUriAndMimeType(uri, mime) == C.CONTENT_TYPE_OTHER
    }

    fun keyFor(url: String, headers: Map<String, String>): String {
        val digest = MessageDigest.getInstance("SHA-256")
        fun add(value: String) {
            val bytes = value.toByteArray(Charsets.UTF_8)
            digest.update(java.nio.ByteBuffer.allocate(4).putInt(bytes.size).array())
            digest.update(bytes)
        }
        add(url)
        headers.entries.sortedBy { it.key.lowercase(Locale.ROOT) }.forEach {
            add(it.key.lowercase(Locale.ROOT)); add(it.value)
        }
        return digest.digest().joinToString("") { "%02x".format(it) }
    }

    @Synchronized
    fun acquire(context: Context, requestedBytes: Long, reserveFreeSpace: Boolean = true): Cache {
        val directory = File(context.cacheDir, "phone_playback_cache")
        val available = context.cacheDir.usableSpace + (cache?.cacheSpace ?: 0L)
        val bytes = if (reserveFreeSpace) minOf(requestedBytes, (available - 512 * MB).coerceAtLeast(0))
            else requestedBytes
        if (bytes <= 0) throw IOException("Not enough space for playback cache")
        if (cache != null && bytes != limit && users == 0) {
            cache?.release()
            cache = null
            database?.close()
            database = null
        }
        if (cache == null) {
            val provider = StandaloneDatabaseProvider(context.applicationContext)
            try {
                cache = SimpleCache(directory, LeastRecentlyUsedCacheEvictor(bytes), provider)
                cache!!.checkInitialization()
                database = provider
                limit = bytes
            } catch (error: Exception) {
                cache?.release()
                cache = null
                provider.close()
                throw error
            }
        }
        users++
        return cache!!
    }

    @Synchronized
    fun prepare(context: Context, requestedBytes: Long) {
        if (cache == null && File(context.cacheDir, "phone_playback_cache").exists()) {
            acquire(context, requestedBytes, reserveFreeSpace = false)
            release()
        }
    }

    @Synchronized fun release() { if (users > 0) users-- }
    @Synchronized fun sizeBytes(): Long = cache?.cacheSpace ?: 0L

    @Synchronized
    fun clear(): Boolean {
        cancelAllPrecaches()
        if (users > 0) return false
        val current = cache ?: return true
        current.keys.toList().forEach { current.removeResource(it) }
        return true
    }

    fun precache(
        slot: String,
        url: String,
        headers: Map<String, String>,
        mime: String?,
        maxBytes: Int,
    ) {
        val uri = Uri.parse(url)
        if (uri.scheme != "http" && uri.scheme != "https") return
        cancelPrecache(slot)
        val cap = maxBytes.coerceIn(
            256 * 1024,
            if (slot == "next") PRECACHE_NEXT_MAX_BYTES else PRECACHE_TITLE_MAX_BYTES,
        )
        val taskId = precacheTaskIds.incrementAndGet()
        val task = PrecacheTask(id = taskId, slot = slot)
        precacheTasks[slot] = task
        val worker = Thread({
            try {
                runPrecache(task, uri, url, headers, mime, cap)
            } catch (_: Exception) {
                // Pre-caching is best-effort and silent.
            } finally {
                precacheTasks.remove(slot, task)
            }
        }, "ZangetsuPrecache-$slot").apply { isDaemon = true }
        task.thread = worker
        worker.start()
    }

    fun applyHttpHeaders(
        httpFactory: DefaultHttpDataSource.Factory,
        headers: Map<String, String>,
    ) {
        if (headers.isEmpty()) return
        val remaining = LinkedHashMap<String, String>(headers.size)
        var userAgent: String? = null
        for ((k, v) in headers) {
            if (k.equals("user-agent", ignoreCase = true)) {
                userAgent = v
            } else {
                remaining[k] = v
            }
        }
        if (!userAgent.isNullOrBlank()) {
            httpFactory.setUserAgent(userAgent)
        }
        if (remaining.isNotEmpty()) {
            httpFactory.setDefaultRequestProperties(remaining)
        }
    }

    fun stopActiveTask(slot: String) {
        val task = precacheTasks.remove(slot) ?: return
        task.cancelled.set(true)
        runCatching { task.activeSource?.close() }
        task.thread?.interrupt()
    }

    fun evictUrl(url: String) {
        if (url.isEmpty()) return
        val it = precacheEntries.entries.iterator()
        while (it.hasNext()) {
            val v = it.next().value
            if (v.requestUrl == url || v.uri.toString() == url) {
                it.remove()
            }
        }
    }

    fun cancelPrecache(slot: String) {
        stopActiveTask(slot)
        val it = precacheEntries.entries.iterator()
        while (it.hasNext()) {
            if (it.next().value.slot == slot) it.remove()
        }
    }

    fun cancelAllPrecaches() {
        for (slot in precacheTasks.keys.toList()) {
            cancelPrecache(slot)
        }
        precacheEntries.clear()
    }

    private fun runPrecache(
        task: PrecacheTask,
        uri: Uri,
        url: String,
        headers: Map<String, String>,
        mime: String?,
        capBytes: Int,
    ) {
        if (task.cancelled.get()) return
        val httpFactory = DefaultHttpDataSource.Factory()
            .setAllowCrossProtocolRedirects(true)
            .setConnectTimeoutMs(10_000)
            .setReadTimeoutMs(10_000)
        applyHttpHeaders(httpFactory, headers)

        val contentType = Util.inferContentTypeForUriAndMimeType(uri, mime)
        if (contentType == C.CONTENT_TYPE_HLS) {
            precacheHls(task, httpFactory, uri, url, headers, capBytes)
            return
        }
        if (contentType == C.CONTENT_TYPE_OTHER) {
            precacheProgressive(task, httpFactory, uri, url, headers, capBytes)
        }
    }

    private fun readBounded(
        task: PrecacheTask,
        httpFactory: DefaultHttpDataSource.Factory,
        uri: Uri,
        headers: Map<String, String>,
        maxBytes: Int,
        requestRange: Boolean,
    ): PrecachedChunk? {
        if (task.cancelled.get()) return null
        val ds = httpFactory.createDataSource()
        task.activeSource = ds
        try {
            val specBuilder = DataSpec.Builder().setUri(uri)
            if (requestRange) {
                specBuilder.setPosition(0L).setLength(maxBytes.toLong())
            }
            val length = ds.open(specBuilder.build())
            val resolvedUri = ds.uri ?: uri
            val respHeaders = ds.responseHeaders
            val acceptRanges = respHeaders.entries
                .firstOrNull { it.key.equals("Accept-Ranges", ignoreCase = true) }
                ?.value?.any { it.contains("bytes", ignoreCase = true) } == true
            val contentRangeHeader = respHeaders.entries
                .firstOrNull { it.key.equals("Content-Range", ignoreCase = true) }
                ?.value?.firstOrNull()
            val totalLength = parseTotalLengthFromContentRange(contentRangeHeader)
                ?: if (length != C.LENGTH_UNSET.toLong() && !requestRange) length else C.LENGTH_UNSET.toLong()
            val out = ByteArrayOutputStream(minOf(maxBytes, 256 * 1024))
            val buf = ByteArray(32 * 1024)
            var hitEof = false
            while (!task.cancelled.get() && out.size() < maxBytes) {
                while (!task.cancelled.get() && task.slot == "next" && yieldNextSlot) {
                    try {
                        Thread.sleep(100L)
                    } catch (_: InterruptedException) {
                        return null
                    }
                }
                if (task.cancelled.get()) return null
                val want = minOf(buf.size, maxBytes - out.size())
                val read = ds.read(buf, 0, want)
                if (read == C.RESULT_END_OF_INPUT) {
                    hitEof = true
                    break
                }
                if (read > 0) out.write(buf, 0, read)
            }
            if (task.cancelled.get() || out.size() == 0) return null
            val bytes = out.toByteArray()
            val complete = hitEof && (totalLength <= 0L || bytes.size.toLong() >= totalLength)
            val supportsRange = acceptRanges || contentRangeHeader != null
            return PrecachedChunk(
                key = keyFor(uri.toString(), headers),
                slot = task.slot,
                requestUrl = uri.toString(),
                uri = resolvedUri,
                bytes = bytes,
                complete = complete,
                totalLength = totalLength,
                acceptsRanges = supportsRange,
                responseHeaders = respHeaders,
                createdAtMs = System.currentTimeMillis(),
            )
        } finally {
            task.activeSource = null
            runCatching { ds.close() }
        }
    }

    private fun parseTotalLengthFromContentRange(header: String?): Long? {
        if (header.isNullOrBlank()) return null
        val slash = header.lastIndexOf('/')
        if (slash < 0 || slash + 1 >= header.length) return null
        return header.substring(slash + 1).trim().toLongOrNull()
    }

    private fun precacheProgressive(
        task: PrecacheTask,
        httpFactory: DefaultHttpDataSource.Factory,
        uri: Uri,
        url: String,
        headers: Map<String, String>,
        capBytes: Int,
    ) {
        val chunk = readBounded(task, httpFactory, uri, headers, capBytes, requestRange = true) ?: return
        if (!chunk.complete && !chunk.acceptsRanges) return
        if (task.cancelled.get()) return
        storePrecacheChunk(chunk)
    }

    private fun precacheHls(
        task: PrecacheTask,
        httpFactory: DefaultHttpDataSource.Factory,
        uri: Uri,
        url: String,
        headers: Map<String, String>,
        capBytes: Int,
    ) {
        val playlistChunk = readBounded(task, httpFactory, uri, headers, 512 * 1024, requestRange = false) ?: return
        if (!playlistChunk.complete || task.cancelled.get()) return
        storePrecacheChunk(playlistChunk)
        val body = playlistChunk.bytes.toString(Charsets.UTF_8)
        var remaining = capBytes - playlistChunk.bytes.size
        if (remaining <= 0) return

        var mediaUrl = playlistChunk.uri.toString()
        var mediaBody = body
        val firstVariant = extractFirstHlsVariant(body, mediaUrl)
        if (firstVariant != null) {
            val varChunk = readBounded(
                task,
                httpFactory,
                Uri.parse(firstVariant),
                headers,
                minOf(512 * 1024, remaining),
                requestRange = false,
            ) ?: return
            if (!varChunk.complete || task.cancelled.get()) return
            storePrecacheChunk(varChunk)
            mediaUrl = varChunk.uri.toString()
            mediaBody = varChunk.bytes.toString(Charsets.UTF_8)
            remaining -= varChunk.bytes.size
            if (remaining <= 0) return
        }

        val segmentUrls = extractHlsInitialSegments(mediaBody, mediaUrl, maxSegments = 2)
        for (segUrl in segmentUrls) {
            if (task.cancelled.get() || remaining <= 0) break
            val segChunk = readBounded(
                task,
                httpFactory,
                Uri.parse(segUrl),
                headers,
                remaining,
                requestRange = false,
            ) ?: break
            if (!segChunk.complete || task.cancelled.get()) break
            storePrecacheChunk(segChunk)
            remaining -= segChunk.bytes.size
        }
    }

    private fun extractFirstHlsVariant(playlist: String, baseUrl: String): String? {
        val lines = playlist.lines()
        var expectUri = false
        for (raw in lines) {
            val line = raw.trim()
            if (line.startsWith("#EXT-X-STREAM-INF")) {
                expectUri = true
                continue
            }
            if (expectUri && line.isNotEmpty() && !line.startsWith("#")) {
                return resolveRelativeUrl(baseUrl, line)
            }
        }
        return null
    }

    private fun extractHlsInitialSegments(playlist: String, baseUrl: String, maxSegments: Int): List<String> {
        val out = ArrayList<String>(maxSegments + 1)
        val mapRegex = Regex("""URI="([^"]+)"""")
        var segmentsSeen = 0
        for (raw in playlist.lines()) {
            val line = raw.trim()
            if (line.isEmpty()) continue
            if (line.startsWith("#EXT-X-MAP")) {
                val m = mapRegex.find(line)?.groupValues?.getOrNull(1)
                if (!m.isNullOrBlank()) out.add(resolveRelativeUrl(baseUrl, m))
                continue
            }
            if (line.startsWith("#")) continue
            out.add(resolveRelativeUrl(baseUrl, line))
            segmentsSeen++
            if (segmentsSeen >= maxSegments) break
        }
        return out
    }

    private fun resolveRelativeUrl(baseUrl: String, ref: String): String {
        if (ref.startsWith("http://", ignoreCase = true) || ref.startsWith("https://", ignoreCase = true)) {
            return ref
        }
        return try {
            URI(baseUrl).resolve(ref).toString()
        } catch (_: Exception) {
            ref
        }
    }

    @Synchronized
    private fun storePrecacheChunk(chunk: PrecachedChunk) {
        if (precacheTasks[chunk.slot]?.cancelled?.get() == true) return
        val now = System.currentTimeMillis()
        val it = precacheEntries.entries.iterator()
        while (it.hasNext()) {
            val entry = it.next().value
            if (now - entry.createdAtMs > ttlMsForSlot(entry.slot)) it.remove()
        }
        while (totalPrecacheBytes() + chunk.bytes.size > PRECACHE_TOTAL_MAX_BYTES && precacheEntries.isNotEmpty()) {
            val oldest = precacheEntries.entries.minByOrNull { it.value.createdAtMs }?.key ?: break
            precacheEntries.remove(oldest)
        }
        precacheEntries[chunk.key] = chunk
    }

    private fun totalPrecacheBytes(): Long = precacheEntries.values.sumOf { it.bytes.size.toLong() }

    /**
     * Wraps [inner] so matching pre-cached prefix/segment bytes are served
     * straight from bounded RAM and fall back seamlessly to [inner].
     */
    fun precacheWrap(
        inner: DataSource.Factory,
        headers: Map<String, String>,
    ): DataSource.Factory {
        return DataSource.Factory {
            val delegate = inner.createDataSource()
            object : DataSource {
                private var activeChunk: PrecachedChunk? = null
                private var chunkOffset = 0
                private var currentSpec: DataSpec? = null
                private var tailOpened = false
                private var currentUri: Uri? = null
                private var chunkRemaining = C.LENGTH_UNSET.toLong()

                override fun open(spec: DataSpec): Long {
                    currentSpec = spec
                    currentUri = spec.uri
                    tailOpened = false
                    activeChunk = null
                    chunkOffset = 0
                    chunkRemaining = C.LENGTH_UNSET.toLong()

                    val key = keyFor(spec.uri.toString(), headers)
                    val chunk = precacheEntries[key]
                    val fresh = chunk != null &&
                        (System.currentTimeMillis() - chunk.createdAtMs) <= ttlMsForSlot(chunk.slot)
                    val pos = spec.position
                    val canServeFromChunk = fresh &&
                        chunk != null &&
                        pos >= 0L &&
                        pos < chunk.bytes.size.toLong() &&
                        (chunk.complete || chunk.acceptsRanges)

                    if (canServeFromChunk && chunk != null) {
                        activeChunk = chunk
                        chunkOffset = pos.toInt()
                        if (spec.length != C.LENGTH_UNSET.toLong()) {
                            chunkRemaining = spec.length
                            return spec.length
                        }
                        if (chunk.complete) {
                            val avail = (chunk.bytes.size - chunkOffset).toLong()
                            chunkRemaining = avail
                            return avail
                        }
                        if (chunk.totalLength > 0L) {
                            val avail = (chunk.totalLength - pos).coerceAtLeast(0L)
                            chunkRemaining = avail
                            return avail
                        }
                    }

                    tailOpened = true
                    return delegate.open(spec)
                }

                override fun read(buffer: ByteArray, offset: Int, length: Int): Int {
                    if (length == 0) return 0
                    val chunk = activeChunk
                    if (chunk != null && !tailOpened) {
                        val availInChunk = chunk.bytes.size - chunkOffset
                        if (availInChunk > 0) {
                            val limitBySpec = if (chunkRemaining != C.LENGTH_UNSET.toLong()) {
                                minOf(length.toLong(), chunkRemaining).toInt()
                            } else length
                            val toCopy = minOf(availInChunk, limitBySpec)
                            if (toCopy <= 0) return C.RESULT_END_OF_INPUT
                            System.arraycopy(chunk.bytes, chunkOffset, buffer, offset, toCopy)
                            chunkOffset += toCopy
                            if (chunkRemaining != C.LENGTH_UNSET.toLong()) {
                                chunkRemaining -= toCopy
                                if (chunkRemaining <= 0L) return toCopy
                            }
                            return toCopy
                        }
                        if (chunk.complete) return C.RESULT_END_OF_INPUT
                        // Reached end of pre-cached prefix: splice seamlessly to upstream.
                        val spec = currentSpec ?: return C.RESULT_END_OF_INPUT
                        val nextPos = chunk.bytes.size.toLong()
                        val remainingLen = if (spec.length != C.LENGTH_UNSET.toLong()) {
                            (spec.position + spec.length - nextPos).coerceAtLeast(0L)
                        } else C.LENGTH_UNSET.toLong()
                        if (remainingLen == 0L) return C.RESULT_END_OF_INPUT
                        val tailSpec = spec.buildUpon()
                            .setPosition(nextPos)
                            .setLength(remainingLen)
                            .build()
                        tailOpened = true
                        try {
                            delegate.open(tailSpec)
                        } catch (e: Exception) {
                            precacheEntries.remove(chunk.key)
                            throw e
                        }
                    }
                    return delegate.read(buffer, offset, length)
                }

                override fun close() {
                    activeChunk = null
                    currentSpec = null
                    if (tailOpened) {
                        tailOpened = false
                        delegate.close()
                    }
                }

                override fun getUri(): Uri? =
                    if (tailOpened) delegate.uri else (activeChunk?.uri ?: currentUri)

                override fun getResponseHeaders(): Map<String, List<String>> =
                    if (tailOpened) delegate.responseHeaders
                    else activeChunk?.responseHeaders ?: emptyMap()

                override fun addTransferListener(listener: TransferListener) {
                    delegate.addTransferListener(listener)
                }
            }
        }
    }

    /**
     * Pauses standby [DataSource] reads in short interruptible slices while
     * [shouldYield] is true so a standby pre-buffer never starves active
     * playback without relying on custom [LoadControl] delegation.
     */
    fun yieldWrap(
        inner: DataSource.Factory,
        shouldYield: () -> Boolean,
    ): DataSource.Factory {
        return DataSource.Factory {
            val delegate = inner.createDataSource()
            object : DataSource {
                @Volatile private var closed = false

                override fun open(spec: DataSpec): Long {
                    closed = false
                    return delegate.open(spec)
                }

                override fun read(buffer: ByteArray, offset: Int, length: Int): Int {
                    if (length == 0) return 0
                    var waitedMs = 0L
                    while (!closed && shouldYield() && waitedMs < 4_000L) {
                        try {
                            Thread.sleep(50L)
                        } catch (_: InterruptedException) {
                            break
                        }
                        waitedMs += 50L
                    }
                    return delegate.read(buffer, offset, length)
                }

                override fun close() {
                    closed = true
                    delegate.close()
                }

                override fun getUri(): Uri? = delegate.uri
                override fun getResponseHeaders(): Map<String, List<String>> = delegate.responseHeaders
                override fun addTransferListener(listener: TransferListener) {
                    delegate.addTransferListener(listener)
                }
            }
        }
    }

    fun factory(
        upstream: DataSource.Factory,
        url: String,
        headers: Map<String, String>,
        diskCache: Cache?,
        nativeBytes: Int,
    ): DataSource.Factory {
        if (diskCache == null && nativeBytes <= 0) return upstream
        val buffered: DataSource.Factory = if (diskCache == null) upstream else CacheDataSource.Factory()
            .setCache(diskCache)
            .setUpstreamDataSourceFactory(upstream)
            .setCacheKeyFactory { keyFor(it.uri.toString(), headers) }
            .setFlags(CacheDataSource.FLAG_IGNORE_CACHE_ON_ERROR)
        return DataSource.Factory {
            val plain = upstream.createDataSource()
            val cached = if (nativeBytes > 0) NativeReadAheadDataSource(buffered, nativeBytes)
                else buffered.createDataSource()
            object : DataSource {
                private var active: DataSource = plain
                override fun open(spec: DataSpec): Long {
                    active = if (spec.uri.toString() == url) cached else plain
                    val request = if (active === cached) spec.buildUpon()
                        .setFlags(spec.flags or DataSpec.FLAG_DONT_CACHE_IF_LENGTH_UNKNOWN).build() else spec
                    return active.open(request)
                }
                override fun read(buffer: ByteArray, offset: Int, length: Int): Int = active.read(buffer, offset, length)
                override fun close() = active.close()
                override fun getUri(): Uri? = active.uri
                override fun getResponseHeaders(): Map<String, List<String>> = active.responseHeaders
                override fun addTransferListener(listener: TransferListener) {
                    plain.addTransferListener(listener); cached.addTransferListener(listener)
                }
            }
        }
    }
}
