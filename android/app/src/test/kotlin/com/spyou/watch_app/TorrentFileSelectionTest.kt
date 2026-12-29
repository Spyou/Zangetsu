package com.spyou.watch_app

import org.junit.Assert.assertEquals
import org.junit.Assert.assertThrows
import org.junit.Test

class TorrentFileSelectionTest {
    private val sizes = longArrayOf(100, 900, 400, 800)
    private val names = arrayOf(
        "episode1.mkv",
        "episode2.mkv",
        "episode3.mkv",
        "episode4.mkv",
    )

    private fun select(requested: Int?): Int = TorrentFileSelection.select(
        sizes.size,
        requested,
        { sizes[it] },
        { names[it] },
    )

    @Test
    fun omittedIndex_keepsLargestVideo() {
        assertEquals(1, select(null))
    }

    @Test
    fun explicitIndexZero_winsOverLargerFiles() {
        assertEquals(0, select(0))
    }

    @Test
    fun explicitIndexThree_winsOverLargerFiles() {
        assertEquals(3, select(3))
    }

    @Test
    fun explicitSmallerEpisode_wins() {
        assertEquals(2, select(2))
    }

    @Test
    fun outOfRangeIndex_isRejected() {
        assertThrows(IllegalArgumentException::class.java) { select(-1) }
        assertThrows(IllegalArgumentException::class.java) { select(8) }
    }

    @Test
    fun nonVideoIndex_isRejected() {
        val files = arrayOf("episode.mkv", "notes.txt")
        val threw = runCatching {
            TorrentFileSelection.select(
                2,
                1,
                { 10L },
                { files[it] },
            )
        }.exceptionOrNull()
        assertEquals("not_a_video_file", threw?.message)
    }

    @Test
    fun noVideoFile_isRejected() {
        val threw = runCatching {
            TorrentFileSelection.select(
                1,
                null,
                { 10L },
                { "readme.txt" },
            )
        }.exceptionOrNull()
        assertEquals("no_video_in_torrent", threw?.message)
    }

    @Test
    fun indexFromMagnet_readsTheRequestedFile() {
        val base = "magnet:?xt=urn:btih:abc&dn=abc&tr=http://t.test/announce"
        assertEquals(0, TorrentFileSelection.indexFromMagnet("$base&index=0"))
        assertEquals(12, TorrentFileSelection.indexFromMagnet("$base&index=12"))
        assertEquals(3, TorrentFileSelection.indexFromMagnet("$base&so=3"))
        assertEquals(null, TorrentFileSelection.indexFromMagnet(base))
        assertEquals(null, TorrentFileSelection.indexFromMagnet("$base&so=0-3"))
        assertEquals(null, TorrentFileSelection.indexFromMagnet("https://x.test/a.torrent?index=2"))
    }

    @Test
    fun torrentKey_isSharedByEpisodesOfOneBatch() {
        val one = TorrentFileSelection.torrentKey("magnet:?xt=urn:btih:ABC123&index=0")
        val two = TorrentFileSelection.torrentKey("magnet:?xt=urn:btih:abc123&index=1")
        assertEquals("abc123", one)
        assertEquals(one, two)
        assertEquals("https://x.test/a.torrent", TorrentFileSelection.torrentKey("https://x.test/a.torrent"))
    }
}
