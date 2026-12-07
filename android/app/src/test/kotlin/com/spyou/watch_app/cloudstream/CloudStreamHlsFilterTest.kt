package com.spyou.watch_app.cloudstream

import com.lagradost.cloudstream3.newAudioFile
import com.lagradost.cloudstream3.utils.ExtractorLink
import com.lagradost.cloudstream3.utils.ExtractorLinkType
import com.lagradost.cloudstream3.utils.Qualities
import fi.iki.elonen.NanoHTTPD
import kotlinx.coroutines.runBlocking
import okhttp3.OkHttpClient
import okhttp3.Request
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test

class CloudStreamHlsFilterTest {

    private lateinit var cache: CloudStreamHlsFilter.MasterCache

    @Before
    fun setUp() {
        cache = CloudStreamHlsFilter.MasterCache()
        CloudStreamHlsFilter.sharedCache.clear()
    }

    @After
    fun tearDown() {
        CloudStreamHlsFilter.sharedCache.clear()
    }

    @Suppress("DEPRECATION")
    private fun hlsLink(
        url: String,
        quality: Int = Qualities.Unknown.value,
        name: String = "Vidstream-1 [Sub]",
        source: String = "AniKoto",
        referer: String = "https://megaplay.buzz/",
        headers: Map<String, String> = mapOf("Origin" to "https://megaplay.buzz"),
        type: ExtractorLinkType = ExtractorLinkType.M3U8,
    ): ExtractorLink = ExtractorLink(
        source = source,
        name = name,
        url = url,
        referer = referer,
        quality = quality,
        headers = headers,
        extractorData = "ex-data",
        type = type,
    )

    @Test
    fun parseMaster_detectsDemuxedAudioAndResolvesAllRelativeUriForms() {
        val baseUrl = "https://cdn.example.com/hls/v2/master.m3u8?orig=1"
        val playlist = """
            #EXTM3U
            #EXT-X-VERSION:4
            #EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="aud",NAME="Japanese",DEFAULT=YES,URI="audio/jpn.m3u8"
            #EXT-X-MEDIA:TYPE=SUBTITLES,GROUP-ID="subs",NAME="English",URI="/subs/en.m3u8"
            #EXT-X-I-FRAME-STREAM-INF:BANDWIDTH=80000,URI="iframes/1080.m3u8"
            #EXT-X-STREAM-INF:BANDWIDTH=3000000,RESOLUTION=1920x1080,CODECS="avc1.640028,mp4a.40.2",AUDIO="aud",SUBTITLES="subs",CLOSED-CAPTIONS=NONE
            1080/index.m3u8
            #EXT-X-STREAM-INF:BANDWIDTH=1500000,RESOLUTION=1280x720,AUDIO="aud"
            /hls/720.m3u8
            #EXT-X-STREAM-INF:BANDWIDTH=800000,RESOLUTION=854x480,AUDIO="aud"
            //cdn2.example.com/480.m3u8
            #EXT-X-STREAM-INF:BANDWIDTH=400000,RESOLUTION=640x360,AUDIO="aud"
            ../v.m3u8
            #EXT-X-STREAM-INF:BANDWIDTH=250000,RESOLUTION=426x240,AUDIO="aud"
            ?token=xyz
        """.trimIndent()

        val info = CloudStreamHlsFilter.parseMaster(playlist, baseUrl)
        assertNotNull(info)
        info!!
        assertTrue(info.hasExternalAudio)
        assertTrue(info.hasExternalSubtitles)
        assertFalse(info.variantUrls.any { it.contains("iframes/1080.m3u8") })
        assertEquals(
            setOf(
                "https://cdn.example.com/hls/v2/1080/index.m3u8",
                "https://cdn.example.com/hls/720.m3u8",
                "https://cdn2.example.com/480.m3u8",
                "https://cdn.example.com/hls/v.m3u8",
                "https://cdn.example.com/hls/v2/master.m3u8?token=xyz",
            ),
            info.variantUrls,
        )
    }

    @Test
    fun parseMaster_inlineAudioWithoutUriAndSubtitlesOnlyAreNotExternalAudio() {
        val baseUrl = "https://cdn.example.com/master.m3u8"
        val inlineAudio = """
            #EXTM3U
            #EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="muxed",NAME="Main",DEFAULT=YES
            #EXT-X-MEDIA:TYPE=SUBTITLES,GROUP-ID="sub",NAME="English",URI="subs/en.m3u8"
            #EXT-X-STREAM-INF:BANDWIDTH=2000000,RESOLUTION=1920x1080,AUDIO="muxed",SUBTITLES="sub"
            1080/index.m3u8
        """.trimIndent()

        val info = CloudStreamHlsFilter.parseMaster(inlineAudio, baseUrl)!!
        assertFalse(info.hasExternalAudio)
        assertTrue(info.hasExternalSubtitles)
    }

    @Test
    fun parseMaster_detectsAudioTagDeclaredAfterStreamInf() {
        val baseUrl = "https://cdn.example.com/master.m3u8"
        val playlist = """
            #EXTM3U
            #EXT-X-STREAM-INF:BANDWIDTH=2000000,RESOLUTION=1920x1080,AUDIO="a1"
            1080/index.m3u8
            #EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="a1",NAME="Japanese",URI="aud/jp.m3u8"
        """.trimIndent()

        val info = CloudStreamHlsFilter.parseMaster(playlist, baseUrl)!!
        assertTrue(info.hasExternalAudio)
    }

    @Test
    fun collapseLinks_demuxedMasterPresent_dropsVideoOnlyChildrenAndKeepsMaster() {
        val masterUrl = "https://cdn.example.com/v/master.m3u8"
        val masterPlaylist = """
            #EXTM3U
            #EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="a",NAME="Japanese",URI="audio.m3u8"
            #EXT-X-MEDIA:TYPE=SUBTITLES,GROUP-ID="s",NAME="English",URI="sub.m3u8"
            #EXT-X-STREAM-INF:BANDWIDTH=3000000,RESOLUTION=1920x1080,AUDIO="a",SUBTITLES="s",CLOSED-CAPTIONS=NONE
            1080/index.m3u8
            #EXT-X-STREAM-INF:BANDWIDTH=1500000,RESOLUTION=1280x720,AUDIO="a",SUBTITLES="s"
            https://alt.cdn.example.com/720/index.m3u8
        """.trimIndent()
        cache.recordMaster(CloudStreamHlsFilter.parseMaster(masterPlaylist, masterUrl)!!)

        val links = listOf(
            hlsLink("https://cdn.example.com/v/1080/index.m3u8", quality = Qualities.P1080.value),
            hlsLink("https://alt.cdn.example.com/720/index.m3u8", quality = Qualities.P720.value),
            hlsLink(masterUrl, quality = Qualities.Unknown.value),
        )

        val collapsed = CloudStreamHlsFilter.collapseLinks(links, cache)
        assertEquals(1, collapsed.size)
        assertEquals(masterUrl, collapsed.single().url)
        assertEquals(Qualities.Unknown.value, collapsed.single().quality)
    }

    @Test
    fun collapseLinks_demuxedReturnThisFalse_restoresMasterPreservingMetadata() = runBlocking {
        val masterUrl = "https://cdn.example.com/v/master.m3u8"
        val playlist = """
            #EXTM3U
            #EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="a",NAME="Japanese",URI="audio.m3u8"
            #EXT-X-STREAM-INF:BANDWIDTH=3000000,RESOLUTION=1920x1080,AUDIO="a"
            1080/index.m3u8
            #EXT-X-STREAM-INF:BANDWIDTH=1500000,RESOLUTION=1280x720,AUDIO="a"
            720/index.m3u8
        """.trimIndent()
        cache.recordMaster(CloudStreamHlsFilter.parseMaster(playlist, masterUrl)!!)

        val track = newAudioFile("https://cdn.example.com/extra-audio.m3u8")
        val child1080 = hlsLink(
            url = "https://cdn.example.com/v/1080/index.m3u8",
            quality = Qualities.P1080.value,
            name = "Vidstream-1 [Sub]",
            referer = "https://player.example/",
            headers = mapOf("X-Test" to "1"),
        ).apply { audioTracks = listOf(track) }
        val child720 = hlsLink(
            url = "https://cdn.example.com/v/720/index.m3u8",
            quality = Qualities.P720.value,
            name = "Vidstream-1 [Sub]",
            referer = "https://player.example/",
            headers = mapOf("X-Test" to "1"),
        )
        val otherServer = hlsLink(
            url = "https://other.cdn/video.mp4",
            quality = Qualities.P1080.value,
            name = "MP4Upload",
            type = ExtractorLinkType.VIDEO,
        )

        val collapsed = CloudStreamHlsFilter.collapseLinks(
            listOf(child1080, child720, otherServer),
            cache,
        )
        assertEquals(2, collapsed.size)
        val restored = collapsed[0]
        assertEquals(masterUrl, restored.url)
        assertEquals("AniKoto", restored.source)
        assertEquals("Vidstream-1 [Sub]", restored.name)
        assertEquals("https://player.example/", restored.referer)
        assertEquals(mapOf("X-Test" to "1"), restored.headers)
        assertEquals("ex-data", restored.extractorData)
        assertTrue(restored.isM3u8)
        assertEquals(Qualities.Unknown.value, restored.quality)
        assertEquals(listOf(track), restored.audioTracks)
        assertEquals("https://other.cdn/video.mp4", collapsed[1].url)
    }

    @Test
    fun collapseLinks_muxedReturnThisFalse_leavesChildVariantsUntouched() {
        val masterUrl = "https://cdn.example.com/muxed/master.m3u8"
        val muxedWithSubtitlesOnly = """
            #EXTM3U
            #EXT-X-MEDIA:TYPE=SUBTITLES,GROUP-ID="s",NAME="English",URI="sub.m3u8"
            #EXT-X-STREAM-INF:BANDWIDTH=3000000,RESOLUTION=1920x1080,SUBTITLES="s"
            1080/index.m3u8
            #EXT-X-STREAM-INF:BANDWIDTH=1500000,RESOLUTION=1280x720,SUBTITLES="s"
            720/index.m3u8
        """.trimIndent()
        cache.recordMaster(CloudStreamHlsFilter.parseMaster(muxedWithSubtitlesOnly, masterUrl)!!)

        val links = listOf(
            hlsLink("https://cdn.example.com/muxed/1080/index.m3u8", quality = Qualities.P1080.value),
            hlsLink("https://cdn.example.com/muxed/720/index.m3u8", quality = Qualities.P720.value),
        )
        val collapsed = CloudStreamHlsFilter.collapseLinks(links, cache)
        assertEquals(links, collapsed)
    }

    @Test
    fun collapseLinks_muxedMasterPresent_collapsesToMaster() {
        val masterUrl = "https://cdn.example.com/muxed/master.m3u8"
        val muxed = """
            #EXTM3U
            #EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="muxed",NAME="Default"
            #EXT-X-MEDIA:TYPE=SUBTITLES,GROUP-ID="s",NAME="English",URI="sub.m3u8"
            #EXT-X-STREAM-INF:BANDWIDTH=3000000,RESOLUTION=1920x1080,AUDIO="muxed",SUBTITLES="s"
            1080/index.m3u8
        """.trimIndent()
        cache.recordMaster(CloudStreamHlsFilter.parseMaster(muxed, masterUrl)!!)

        val links = listOf(
            hlsLink("https://cdn.example.com/muxed/1080/index.m3u8", quality = Qualities.P1080.value),
            hlsLink(masterUrl, quality = Qualities.Unknown.value),
        )
        val collapsed = CloudStreamHlsFilter.collapseLinks(links, cache)
        assertEquals(listOf(masterUrl), collapsed.map { it.url })
    }

    @Test
    fun collapseLinks_signedVariantTokensAndProbeFallback_collapsesSiblingGroup() {
        val masterUrl = "https://cdn.example.com/v/master.m3u8?token=m"
        val playlist = """
            #EXTM3U
            #EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="a",NAME="Japanese",URI="audio.m3u8?token=a"
            #EXT-X-STREAM-INF:BANDWIDTH=3000000,RESOLUTION=1920x1080,AUDIO="a"
            1080/index.m3u8?token=old1
            #EXT-X-STREAM-INF:BANDWIDTH=1500000,RESOLUTION=1280x720,AUDIO="a"
            720/index.m3u8?token=old2
        """.trimIndent()

        var probes = 0
        val links = listOf(
            hlsLink("https://cdn.example.com/v/1080/index.m3u8?token=fresh1", quality = Qualities.P1080.value),
            hlsLink("https://cdn.example.com/v/720/index.m3u8?token=fresh2", quality = Qualities.P720.value),
            hlsLink(masterUrl, quality = 0),
        )

        val collapsed = CloudStreamHlsFilter.collapseLinks(links, cache) { candidate ->
            probes++
            CloudStreamHlsFilter.parseMaster(playlist, candidate.url)
        }
        assertEquals(1, probes)
        assertEquals(listOf(masterUrl), collapsed.map { it.url })

        // Subsequent poll reuses the cache instead of re-probing.
        CloudStreamHlsFilter.collapseLinks(links, cache) {
            probes++
            null
        }
        assertEquals(1, probes)
    }

    @Test
    fun collapseLinks_unrelatedSourcesWithSameName_areNeverCollapsed() {
        val links = listOf(
            hlsLink(
                "https://server-a.example/video.mp4",
                quality = Qualities.P1080.value,
                name = "Mirror",
                type = ExtractorLinkType.VIDEO,
            ),
            hlsLink(
                "https://server-b.example/video.mp4",
                quality = Qualities.Unknown.value,
                name = "Mirror",
                type = ExtractorLinkType.VIDEO,
            ),
            hlsLink(
                "https://hls-a.example/stream.m3u8",
                quality = Qualities.P720.value,
                name = "Mirror",
            ),
            hlsLink(
                "https://hls-b.example/single.m3u8",
                quality = Qualities.Unknown.value,
                name = "Mirror",
            ),
        )

        val collapsed = CloudStreamHlsFilter.collapseLinks(links, cache) { null }
        assertEquals(links.map { it.url }, collapsed.map { it.url })
    }

    @Test
    fun onlyConfirmedMediaPlaylistsCanBeWrapped() {
        val master = "https://cdn.example.com/master.m3u8"
        val child = "https://cdn.example.com/child.m3u8"
        cache.recordMaster(CloudStreamHlsFilter.parseMaster(
            "#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=1000\nchild.m3u8",
            master,
        )!!)
        assertFalse(cache.isMediaPlaylist(master))
        assertFalse(cache.isMediaPlaylist(child))

        val body = "#EXTM3U\n#EXT-X-TARGETDURATION:6\n#EXTINF:6,\nseg.ts"
        assertTrue(CloudStreamHlsFilter.isMediaPlaylist(body))
        cache.recordMedia(child)
        assertTrue(cache.isMediaPlaylist(child))
        assertFalse(CloudStreamHlsFilter.isMediaPlaylist("#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=1000\nchild.m3u8"))
    }

    @Test
    fun responseCacheInterceptor_handlesHttpRedirectAndPopulatesSharedCache() {
        val masterBody = """
            #EXTM3U
            #EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="a",NAME="Japanese",URI="audio.m3u8"
            #EXT-X-STREAM-INF:BANDWIDTH=2500000,RESOLUTION=1920x1080,AUDIO="a"
            1080/index.m3u8
        """.trimIndent()
        var redirectedMasterUrl = ""
        val server = object : NanoHTTPD("127.0.0.1", 0) {
            override fun serve(session: IHTTPSession): Response = when (session.uri) {
                "/start/play.m3u8" -> newFixedLengthResponse(
                    Response.Status.REDIRECT,
                    MIME_PLAINTEXT,
                    "",
                ).apply { addHeader("Location", redirectedMasterUrl) }
                "/edge/v1/master.m3u8" -> newFixedLengthResponse(
                    Response.Status.OK,
                    "application/vnd.apple.mpegurl",
                    masterBody,
                )
                else -> newFixedLengthResponse(Response.Status.NOT_FOUND, MIME_PLAINTEXT, "not found")
            }
        }
        server.start(NanoHTTPD.SOCKET_READ_TIMEOUT, false)
        val port = server.listeningPort
        val initialMasterUrl = "http://127.0.0.1:$port/start/play.m3u8"
        redirectedMasterUrl = "http://127.0.0.1:$port/edge/v1/master.m3u8"

        try {
            val client = OkHttpClient.Builder()
                .addInterceptor(CloudStreamHlsFilter.responseCacheInterceptor)
                .build()
            val bodyText = client.newCall(Request.Builder().url(initialMasterUrl).build())
                .execute()
                .use { it.body?.string().orEmpty() }
            assertTrue(bodyText.contains("1080/index.m3u8"))

            val info = CloudStreamHlsFilter.sharedCache.masterForUrl(initialMasterUrl)
            assertNotNull(info)
            assertEquals(redirectedMasterUrl, info!!.masterUrl)
            assertTrue(info.hasExternalAudio)

            val child = hlsLink(
                "http://127.0.0.1:$port/edge/v1/1080/index.m3u8",
                quality = Qualities.P1080.value,
            )
            val originalMasterLink = hlsLink(initialMasterUrl, quality = Qualities.Unknown.value)
            val collapsed = CloudStreamHlsFilter.collapseLinks(listOf(child, originalMasterLink))
            assertEquals(listOf(initialMasterUrl), collapsed.map { it.url })
        } finally {
            server.stop()
        }
    }
}
