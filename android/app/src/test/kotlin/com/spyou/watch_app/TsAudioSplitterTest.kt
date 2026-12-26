package com.spyou.watch_app

import com.spyou.watch_app.download.TsAudioSplitter
import java.io.File
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

class TsAudioSplitterTest {
    @get:Rule val dir = TemporaryFolder()

    private fun bytes(vararg v: Int) = ByteArray(v.size) { v[it].toByte() }

    private fun packet(pid: Int, payload: ByteArray, start: Boolean = true) =
        (bytes(0x47, (if (start) 0x40 else 0) or (pid shr 8), pid and 0xFF, 0x10) + payload).copyOf(188)

    private fun section(table: Int, body: ByteArray) =
        bytes(0, table, 0xB0, body.size + 4) + body + ByteArray(4)

    private val pat = packet(0, section(0, bytes(0, 1, 0xC1, 0, 0, 0, 1, 0xE1, 0x00)))

    private fun audio(pid: Int, lang: String) =
        bytes(0x0F, 0xE0 or (pid shr 8), pid and 0xFF, 0xF0, 6, 0x0A, 4) + lang.toByteArray() + bytes(0)

    private fun pmt(vararg audio: ByteArray) = packet(
        0x100,
        section(2, bytes(0, 1, 0xC1, 0, 0, 0xE2, 0, 0xF0, 0, 0x1B, 0xE2, 0, 0xF0, 0) + audio.fold(ByteArray(0)) { a, b -> a + b }),
    )

    /** A packet that opens at [seconds], marked with [tag] so its track can be told. */
    private fun pes(pid: Int, seconds: Int, tag: Int): ByteArray {
        val t = seconds * 90000
        return packet(
            pid,
            bytes(
                0, 0, 1, 0xC0, 0, 0, 0x80, 0x80, 5,
                0x21, t shr 22 and 0xFF, (t shr 14 and 0xFE) or 1, t shr 7 and 0xFF, (t shl 1 and 0xFE) or 1, tag,
            ),
        )
    }

    private fun split(vararg packets: ByteArray): TsAudioSplitter.Split? {
        val input = dir.newFile()
        input.writeBytes(packets.fold(ByteArray(0)) { a, b -> a + b })
        return TsAudioSplitter.split(input, File(dir.root, "out").path)
    }

    @Test
    fun `every language gets its own file with its own packets`() {
        val split = split(
            pat, pmt(audio(0x201, "hin"), audio(0x202, "jpn")),
            pes(0x200, 10, 1), pes(0x202, 11, 3), pes(0x201, 12, 2), bytes(9, 9, 9), pes(0x202, 13, 3),
        )!!
        assertEquals(10_000_000L, split.videoFirstPtsUs)
        assertEquals(listOf("hin", "jpn"), split.tracks.map { it.language })
        assertEquals(listOf(12_000_000L, 11_000_000L), split.tracks.map { it.firstPtsUs })
        val files = split.tracks.map { it.file.readBytes() }
        assertEquals(listOf(3, 4), files.map { it.size / 188 }) // tables, then the audio
        for ((i, f) in files.withIndex()) {
            for (p in 376 until f.size step 188) assertEquals(i + 2, f[p + 18].toInt())
            // A section checked together with its own checksum comes to zero.
            val end = 188 + 8 + f[188 + 7]
            assertEquals(0, TsAudioSplitter.crc(f, 188 + 5, end))
        }
    }

    @Test
    fun `one language, or no TS at all, is left alone`() {
        assertNull(split(pat, pmt(audio(0x201, "hin")), pes(0x200, 1, 1), pes(0x201, 1, 2)))
        assertNull(split(ByteArray(4000) { 5 }))
        assertEquals(emptyList<String>(), dir.root.list()!!.filter { it.contains("track") })
    }
}
