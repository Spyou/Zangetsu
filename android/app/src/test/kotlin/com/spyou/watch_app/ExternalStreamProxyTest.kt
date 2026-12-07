package com.spyou.watch_app

import com.lagradost.cloudstream3.newAudioFile
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import java.net.HttpURLConnection
import java.net.URL

class ExternalStreamProxyTest {

    @Test
    fun staticPlaylistUrl_servesHlsAudioMasterAcrossMultipleRequests() = runBlocking {
        val audio = newAudioFile("https://cdn.example/audio/jp.m3u8") {
            headers = mapOf("Referer" to "https://site.test/")
        }
        val videoUrl = "https://cdn.example/video/1080.m3u8"
        val playlistBody = HlsAudioMaster.build(
            videoUrl,
            listOf(audio.url to "Audio 1"),
        )!!

        val url = ExternalStreamProxy.staticPlaylistUrl(playlistBody, onDevice = true)
        assertTrue(url.startsWith("http://127.0.0.1:"))
        assertTrue(url.endsWith(".m3u8"))

        // Verify both the player and Dart quality probe can read the manifest repeatedly.
        repeat(2) {
            val conn = (URL(url).openConnection() as HttpURLConnection).apply {
                connectTimeout = 5000
                readTimeout = 5000
            }
            try {
                assertEquals(200, conn.responseCode)
                assertTrue(
                    conn.contentType?.contains("mpegurl", ignoreCase = true) == true,
                )
                assertEquals("*", conn.getHeaderField("Access-Control-Allow-Origin"))
                val served = conn.inputStream.bufferedReader().readText()
                assertTrue(served.contains("#EXTM3U"))
                assertTrue(served.contains("#EXT-X-MEDIA:TYPE=AUDIO"))
                assertTrue(served.contains(audio.url))
                assertTrue(served.contains(videoUrl))
            } finally {
                conn.disconnect()
            }
        }
    }
}
