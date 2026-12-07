package com.spyou.watch_app.cloudstream

import com.lagradost.cloudstream3.utils.ExtractorLink
import com.lagradost.cloudstream3.utils.ExtractorLinkType
import com.lagradost.cloudstream3.utils.Qualities
import okhttp3.HttpUrl.Companion.toHttpUrlOrNull
import okhttp3.Interceptor
import java.net.URI
import java.util.Collections

/**
 * Normalizes CloudStream HLS links so demuxed master manifests
 * (`#EXT-X-MEDIA:TYPE=AUDIO` with `URI=`) never lose their audio track when an
 * extractor or `M3u8Helper` splits variants into separate video-only links.
 */
object CloudStreamHlsFilter {

    private const val MAX_PEEK_BYTES = 512L * 1024L
    private const val MAX_MASTER_CACHE = 256
    private const val MAX_VARIANT_CACHE = 1024

    data class MasterInfo(
        val masterUrl: String,
        val variantUrls: Set<String>,
        val variantPathKeys: Set<String>,
        val hasExternalAudio: Boolean,
        val hasExternalSubtitles: Boolean,
    )

    private sealed class CacheEntry {
        data class Master(val info: MasterInfo) : CacheEntry()
        object Media : CacheEntry()
        object NotMaster : CacheEntry()
    }

    /**
     * Thread-safe bounded cache of parsed HLS master manifests and reverse lookup
     * from child variant URL to parent master manifest.
     */
    class MasterCache {
        private val byMaster: MutableMap<String, CacheEntry> = boundedMap(MAX_MASTER_CACHE)
        private val byVariant: MutableMap<String, MasterInfo> = boundedMap(MAX_VARIANT_CACHE)

        fun recordMaster(info: MasterInfo, extraMasterUrl: String? = null) {
            val normMaster = normalizeUrl(info.masterUrl)
            val normalizedInfo = if (normMaster == info.masterUrl) info else info.copy(masterUrl = normMaster)
            byMaster[normMaster] = CacheEntry.Master(normalizedInfo)
            extraMasterUrl?.takeIf { it.isNotBlank() }?.let { raw ->
                val normExtra = normalizeUrl(raw)
                if (normExtra != normMaster) {
                    byMaster[normExtra] = CacheEntry.Master(normalizedInfo)
                }
            }
            for (v in normalizedInfo.variantUrls) {
                byVariant[normalizeUrl(v)] = normalizedInfo
            }
        }

        fun recordMedia(url: String) {
            byMaster[normalizeUrl(url)] = CacheEntry.Media
        }

        fun isMediaPlaylist(url: String): Boolean =
            byMaster[normalizeUrl(url)] == CacheEntry.Media

        fun recordNegative(url: String) {
            if (url.isBlank()) return
            val norm = normalizeUrl(url)
            byMaster.putIfAbsent(norm, CacheEntry.NotMaster)
        }

        fun hasDecision(url: String): Boolean = byMaster.containsKey(normalizeUrl(url))

        fun masterForUrl(url: String): MasterInfo? =
            (byMaster[normalizeUrl(url)] as? CacheEntry.Master)?.info

        fun masterForVariant(url: String): MasterInfo? = byVariant[normalizeUrl(url)]

        fun clear() {
            byMaster.clear()
            byVariant.clear()
        }

        private fun <V> boundedMap(maxSize: Int): MutableMap<String, V> =
            Collections.synchronizedMap(
                object : LinkedHashMap<String, V>(maxSize, 0.75f, true) {
                    override fun removeEldestEntry(eldest: MutableMap.MutableEntry<String, V>): Boolean =
                        size > maxSize
                },
            )
    }

    val sharedCache = MasterCache()

    private val attrRegex = Regex("""([A-Z0-9-]+)=("([^"]*)"|([^,\s]*))""", RegexOption.IGNORE_CASE)

    /**
     * Application-level OkHttp interceptor that peeks decoded HLS manifests fetched
     * by plugins / `M3u8Helper` via `app.baseClient` with zero extra network calls.
     */
    val responseCacheInterceptor = Interceptor { chain ->
        val req = chain.request()
        val response = chain.proceed(req)
        if (!req.method.equals("GET", ignoreCase = true) || !response.isSuccessful) {
            return@Interceptor response
        }
        val reqUrl = req.url.toString()
        val finalUrl = response.request.url.toString()
        val ct = response.header("Content-Type").orEmpty()
        val looksLikeHls = looksLikePlaylistUrl(reqUrl) ||
            looksLikePlaylistUrl(finalUrl) ||
            ct.contains("mpegurl", ignoreCase = true)
        if (!looksLikeHls) {
            return@Interceptor response
        }
        val peeked = runCatching { response.peekBody(MAX_PEEK_BYTES).string() }.getOrNull()
            ?: return@Interceptor response
        val info = parseMaster(peeked, finalUrl)
        if (info != null) {
            sharedCache.recordMaster(info, extraMasterUrl = reqUrl)
        } else if (isMediaPlaylist(peeked)) {
            sharedCache.recordMedia(finalUrl)
            sharedCache.recordMedia(reqUrl)
        } else if (startsWithExtM3u(peeked)) {
            sharedCache.recordNegative(finalUrl)
            sharedCache.recordNegative(reqUrl)
        }
        response
    }

    /**
     * Parses an HLS master playlist string resolved against [baseUrl].
     * Returns `null` when [body] is not an `#EXTM3U` master playlist containing at
     * least one `#EXT-X-STREAM-INF:` variant.
     */
    fun parseMaster(body: String, baseUrl: String): MasterInfo? {
        val lines = body.removePrefix("\uFEFF").split(Regex("\r?\n")).map { it.trim() }
        val firstNonBlank = lines.firstOrNull { it.isNotEmpty() } ?: return null
        if (!firstNonBlank.startsWith("#EXTM3U")) return null

        val externalAudioGroups = HashSet<String>()
        var anyExternalAudioTag = false
        var hasExternalSubtitles = false

        for (line in lines) {
            if (!line.startsWith("#EXT-X-MEDIA:")) continue
            val attrs = parseAttributes(line.substringAfter("#EXT-X-MEDIA:"))
            val type = attrs["TYPE"]?.uppercase()
            val uri = attrs["URI"]?.trim()
            if (type == "AUDIO" && !uri.isNullOrEmpty()) {
                // RFC 8216: only TYPE=AUDIO with URI carries separate demuxed audio;
                // omitted URI describes inline muxed audio.
                anyExternalAudioTag = true
                attrs["GROUP-ID"]?.takeIf { it.isNotEmpty() }?.let { externalAudioGroups.add(it) }
            } else if (type == "SUBTITLES" && !uri.isNullOrEmpty()) {
                hasExternalSubtitles = true
            }
        }

        val variantUrls = LinkedHashSet<String>()
        val variantPathKeys = LinkedHashSet<String>()
        var hasExternalAudio = false

        var i = 0
        while (i < lines.size) {
            val line = lines[i]
            if (line.startsWith("#EXT-X-STREAM-INF:")) {
                val attrs = parseAttributes(line.substringAfter("#EXT-X-STREAM-INF:"))
                var j = i + 1
                while (j < lines.size && lines[j].isEmpty()) j++
                if (j < lines.size && !lines[j].startsWith("#")) {
                    val resolved = normalizeUrl(resolveUrl(baseUrl, lines[j]))
                    variantUrls.add(resolved)
                    pathKey(resolved)?.let { variantPathKeys.add(it) }
                    val audioGroup = attrs["AUDIO"]
                    if (anyExternalAudioTag && (audioGroup == null || audioGroup in externalAudioGroups)) {
                        hasExternalAudio = true
                    }
                    i = j
                }
            }
            i++
        }

        if (variantUrls.isEmpty()) return null
        return MasterInfo(
            masterUrl = normalizeUrl(baseUrl),
            variantUrls = variantUrls,
            variantPathKeys = variantPathKeys,
            hasExternalAudio = hasExternalAudio,
            hasExternalSubtitles = hasExternalSubtitles,
        )
    }

    /**
     * Collapses child video-only HLS variant links when their master manifest is
     * present (either directly in [links] or cached with external demuxed audio).
     *
     * Leaves unrelated sources, DASH/MP4 streams, and muxed child-only streams
     * (`returnThis = false` without external audio) untouched.
     */
    fun collapseLinks(
        links: List<ExtractorLink>,
        cache: MasterCache = sharedCache,
        probeMaster: ((ExtractorLink) -> MasterInfo?)? = null,
    ): List<ExtractorLink> {
        if (links.isEmpty()) return links
        val hlsIndices = links.indices.filter { links[it].isM3u8 }
        if (hlsIndices.isEmpty()) return links

        val presentMasters = LinkedHashMap<Int, MasterInfo>()
        for (i in hlsIndices) {
            cache.masterForUrl(links[i].url)?.let { presentMasters[i] = it }
        }

        // One-shot probe fallback only when a (source, name) group contains both an
        // uncached auto/unknown HLS link and explicit-quality HLS sibling links.
        if (probeMaster != null) {
            val byGroup = hlsIndices.groupBy { links[it].source to links[it].name }
            for (groupIndices in byGroup.values) {
                if (groupIndices.size < 2) continue
                val hasExplicit = groupIndices.any { idx ->
                    val q = links[idx].quality
                    q != 0 && q != Qualities.Unknown.value
                }
                if (!hasExplicit) continue
                for (idx in groupIndices) {
                    val candidate = links[idx]
                    val q = candidate.quality
                    if ((q == 0 || q == Qualities.Unknown.value) &&
                        !presentMasters.containsKey(idx) &&
                        !cache.hasDecision(candidate.url)
                    ) {
                        val probed = runCatching { probeMaster(candidate) }.getOrNull()
                        if (probed != null) {
                            cache.recordMaster(probed, extraMasterUrl = candidate.url)
                            presentMasters[idx] = probed
                        } else {
                            cache.recordNegative(candidate.url)
                        }
                    }
                }
            }
        }

        val droppedIndices = HashSet<Int>()
        for (i in hlsIndices) {
            if (presentMasters.containsKey(i)) continue
            val child = links[i]
            val matchesAnyMaster = presentMasters.entries.any { (masterIdx, info) ->
                matchesPresentMaster(child, links[masterIdx], info)
            }
            if (matchesAnyMaster) {
                droppedIndices.add(i)
            }
        }

        // Handle `m3u8Generation(..., returnThis = false)`: master URL wasn't emitted,
        // so promote the cached master when the stream uses external demuxed audio.
        val presentMasterUrls = presentMasters.values.mapTo(HashSet()) { it.masterUrl }
        val replacements = HashMap<Int, ExtractorLink>()
        val restoredKeys = HashSet<String>()

        for (i in hlsIndices) {
            if (i in droppedIndices || presentMasters.containsKey(i)) continue
            val child = links[i]
            val info = cache.masterForVariant(child.url) ?: continue
            if (info.masterUrl in presentMasterUrls) {
                droppedIndices.add(i)
                continue
            }
            if (!info.hasExternalAudio) continue
            val restoreKey = "${info.masterUrl}\u0000${child.source}\u0000${child.name}"
            if (restoredKeys.add(restoreKey)) {
                replacements[i] = restoreMasterLink(child, info.masterUrl)
            } else {
                droppedIndices.add(i)
            }
        }

        if (droppedIndices.isEmpty() && replacements.isEmpty()) return links
        return buildList(links.size - droppedIndices.size) {
            for (i in links.indices) {
                if (i in droppedIndices) continue
                add(replacements[i] ?: links[i])
            }
        }
    }

    internal fun resolveUrl(baseUrl: String, ref: String): String {
        val trimmed = ref.trim()
        if (trimmed.isEmpty()) return baseUrl
        baseUrl.toHttpUrlOrNull()?.resolve(trimmed)?.toString()?.let { return it }
        return runCatching { URI(baseUrl).resolve(trimmed).toString() }.getOrDefault(trimmed)
    }

    internal fun normalizeUrl(url: String): String {
        val trimmed = url.trim()
        return trimmed.toHttpUrlOrNull()?.toString() ?: trimmed
    }

    internal fun pathKey(url: String): String? {
        val parsed = url.trim().toHttpUrlOrNull() ?: return null
        return "${parsed.scheme}://${parsed.host}:${parsed.port}${parsed.encodedPath}"
    }

    private fun matchesPresentMaster(
        child: ExtractorLink,
        master: ExtractorLink,
        info: MasterInfo,
    ): Boolean {
        if (child.source != master.source) return false
        val normChild = normalizeUrl(child.url)
        if (normChild in info.variantUrls) return true
        // Signed/re-tokenized variant fallback scoped strictly to exact (source, name)
        // siblings where scheme+host+path matches a known variant path of the master.
        if (child.name == master.name && normChild != normalizeUrl(master.url)) {
            val childPath = pathKey(normChild) ?: return false
            val masterPath = pathKey(master.url)
            if (childPath in info.variantPathKeys && childPath != masterPath) {
                return true
            }
        }
        return false
    }

    @Suppress("DEPRECATION")
    private fun restoreMasterLink(child: ExtractorLink, masterUrl: String): ExtractorLink =
        ExtractorLink(
            source = child.source,
            name = child.name,
            url = masterUrl,
            referer = child.referer,
            quality = Qualities.Unknown.value,
            headers = child.headers,
            extractorData = child.extractorData,
            type = ExtractorLinkType.M3U8,
            audioTracks = child.audioTracks,
        )

    private fun parseAttributes(attrList: String): Map<String, String> = buildMap {
        for (match in attrRegex.findAll(attrList)) {
            val key = match.groupValues[1].uppercase()
            val value = match.groups[3]?.value ?: match.groups[4]?.value.orEmpty()
            put(key, value)
        }
    }

    private fun looksLikePlaylistUrl(url: String): Boolean {
        val path = url.substringBefore("?").substringBefore("#")
        return path.endsWith(".m3u8", ignoreCase = true) ||
            path.endsWith(".m3u", ignoreCase = true) ||
            path.contains(".m3u8", ignoreCase = true)
    }

    internal fun isMediaPlaylist(body: String): Boolean =
        startsWithExtM3u(body) && body.lineSequence().any { it.trimStart().startsWith("#EXT-X-TARGETDURATION:") }

    private fun startsWithExtM3u(text: String): Boolean {
        val trimmed = text.removePrefix("\uFEFF").trimStart()
        return trimmed.startsWith("#EXTM3U")
    }
}
