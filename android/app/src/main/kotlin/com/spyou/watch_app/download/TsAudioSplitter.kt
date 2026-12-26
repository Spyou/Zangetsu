package com.spyou.watch_app.download

import java.io.BufferedOutputStream
import java.io.File
import java.io.OutputStream

/**
 * Some streams carry every language inside the video's own MPEG-TS. Android's
 * MediaExtractor only ever shows one of them, so each is copied out into a small
 * TS of its own that it can read.
 */
internal object TsAudioSplitter {
    private const val PACKET = 188

    /** AAC, AAC-LATM, MP3, AC-3 and E-AC-3. */
    private val audioTypes = setOf(0x03, 0x04, 0x0F, 0x11, 0x81, 0x87)
    private val videoTypes = setOf(0x01, 0x02, 0x10, 0x1B, 0x24)

    /** [firstPtsUs] is the track's first timestamp as written in the stream. */
    class Track(val file: File, val language: String, val firstPtsUs: Long)

    class Split(val tracks: List<Track>, val videoFirstPtsUs: Long)

    private class Stream(val type: Int, val pid: Int, val language: String, val entry: ByteArray)

    /** Null when [input] is no TS, or holds fewer than two audio tracks. */
    fun split(input: File, outputPrefix: String): Split? {
        var pmtPid = -1
        var video = -1
        val audio = LinkedHashMap<Int, Stream>()
        val outputs = HashMap<Int, OutputStream>()
        val firstPts = HashMap<Int, Long>()
        var pat: ByteArray? = null
        var done = false
        fun file(pid: Int) = File("$outputPrefix.track$pid")
        try {
            val complete = packets(input) { b, p ->
                val start = b[p + 1].toInt() and 0x40 != 0
                val pid = u16(b, p + 1) and 0x1FFF
                val payload = payload(b, p)
                val end = p + PACKET
                if (outputs.isEmpty()) {
                    if (start && payload < end) {
                        if (pid == 0 && pmtPid < 0) {
                            pmtPid = pmtPid(b, payload, end)
                            pat = b.copyOfRange(p, end)
                        } else if (pid == pmtPid) {
                            val streams = streams(b, payload, end)
                            video = streams.firstOrNull { it.type in videoTypes }?.pid ?: -1
                            streams.filter { it.type in audioTypes }.forEach { audio[it.pid] = it }
                            if (video < 0 || audio.size < 2) return@packets false
                            for (stream in audio.values) {
                                val out = BufferedOutputStream(file(stream.pid).outputStream(), 1 shl 16)
                                outputs[stream.pid] = out
                                out.write(pat!!)
                                out.write(pmt(b, p, payload, stream.entry))
                            }
                        }
                    }
                } else {
                    if (start && (pid == video || pid in outputs) && pid !in firstPts) {
                        ptsUs(b, payload, end)?.let { firstPts[pid] = it }
                    }
                    outputs[pid]?.write(b, p, PACKET)
                }
                true
            }
            outputs.values.forEach { it.flush() }
            val videoPts = firstPts[video]
            val tracks = audio.values.mapNotNull { s -> firstPts[s.pid]?.let { Track(file(s.pid), s.language, it) } }
            if (!complete || videoPts == null || tracks.size < 2) return null
            done = true
            return Split(tracks, videoPts)
        } finally {
            outputs.values.forEach { runCatching { it.close() } }
            if (!done) outputs.keys.forEach { file(it).delete() }
        }
    }

    /** Calls [onPacket] with every packet until it answers false; true when it never did. */
    private inline fun packets(input: File, onPacket: (ByteArray, Int) -> Boolean): Boolean {
        val b = ByteArray(PACKET * 4096)
        var length = 0
        var found = 0
        input.inputStream().use { stream ->
            while (true) {
                val read = stream.read(b, length, b.size - length)
                if (read < 0) return found > 0
                length += read
                var p = 0
                while (p + PACKET <= length) {
                    // Segments are joined end to end; step over a stray byte between them.
                    if (b[p] != 0x47.toByte()) {
                        p++
                        if (found == 0 && p > PACKET * 5) return false
                        continue
                    }
                    if (!onPacket(b, p)) return false
                    found++
                    p += PACKET
                }
                b.copyInto(b, 0, p, length)
                length -= p
            }
        }
    }

    private fun u8(b: ByteArray, i: Int) = b[i].toInt() and 0xFF
    private fun u16(b: ByteArray, i: Int) = (u8(b, i) shl 8) or u8(b, i + 1)

    private fun payload(b: ByteArray, p: Int): Int = when ((u8(b, p + 3) shr 4) and 3) {
        1 -> p + 4
        3 -> p + 5 + u8(b, p + 4)
        else -> p + PACKET
    }

    private fun pmtPid(b: ByteArray, payload: Int, end: Int): Int {
        val s = payload + 1 + u8(b, payload)
        if (s + 12 > end || u8(b, s) != 0) return -1
        val stop = minOf(s + 3 + (u16(b, s + 1) and 0xFFF) - 4, end)
        for (i in s + 8..stop - 4 step 4) if (u16(b, i) != 0) return u16(b, i + 2) and 0x1FFF
        return -1
    }

    // ponytail: a PMT longer than one packet (a dozen or so tracks) isn't pieced
    // together, only the tracks in its first packet are seen.
    private fun streams(b: ByteArray, payload: Int, end: Int): List<Stream> {
        val s = payload + 1 + u8(b, payload)
        if (s + 12 > end || u8(b, s) != 2) return emptyList()
        val stop = minOf(s + 3 + (u16(b, s + 1) and 0xFFF) - 4, end)
        var i = s + 12 + (u16(b, s + 10) and 0xFFF)
        val out = ArrayList<Stream>()
        while (i + 5 <= stop) {
            val next = i + 5 + (u16(b, i + 3) and 0xFFF)
            if (next > stop) break
            var language = ""
            var d = i + 5
            while (d + 2 <= next) {
                // ISO 639 language descriptor
                if (u8(b, d) == 0x0A && u8(b, d + 1) >= 3 && d + 5 <= next) {
                    language = String(b, d + 2, 3, Charsets.ISO_8859_1)
                }
                d += 2 + u8(b, d + 1)
            }
            out.add(Stream(u8(b, i), u16(b, i + 1) and 0x1FFF, language, b.copyOfRange(i, next)))
            i = next
        }
        return out
    }

    /** The PMT packet at [p], listing only the stream described by [entry]. */
    private fun pmt(b: ByteArray, p: Int, payload: Int, entry: ByteArray): ByteArray {
        val out = ByteArray(PACKET) { -1 }
        b.copyInto(out, 0, p, p + 4)
        out[3] = ((u8(b, p + 3) and 0x0F) or 0x10).toByte()
        out[4] = 0
        val from = payload + 1 + u8(b, payload)
        b.copyInto(out, 5, from, from + 12)
        val length = 9 + entry.size + 4
        out[6] = (0xB0 or (length shr 8)).toByte()
        out[7] = length.toByte()
        // Clocked by the audio itself, and no program descriptors.
        out[13] = (0xE0 or (entry[1].toInt() and 0x1F)).toByte()
        out[14] = entry[2]
        out[15] = 0xF0.toByte()
        out[16] = 0
        entry.copyInto(out, 17)
        val end = 17 + entry.size
        val crc = crc(out, 5, end)
        for (i in 0..3) out[end + i] = (crc ushr (24 - i * 8)).toByte()
        return out
    }

    internal fun crc(b: ByteArray, from: Int, to: Int): Int {
        var crc = -1
        for (i in from until to) {
            crc = crc xor (u8(b, i) shl 24)
            repeat(8) { crc = if (crc < 0) (crc shl 1) xor 0x04C11DB7 else crc shl 1 }
        }
        return crc
    }

    private fun ptsUs(b: ByteArray, i: Int, end: Int): Long? {
        if (i + 14 > end || u8(b, i) != 0 || u8(b, i + 1) != 0 || u8(b, i + 2) != 1) return null
        if (u8(b, i + 7) and 0x80 == 0) return null
        val pts = ((u8(b, i + 9) shr 1 and 7).toLong() shl 30) or
            ((u16(b, i + 10) shr 1).toLong() shl 15) or (u16(b, i + 12) shr 1).toLong()
        return pts * 100 / 9
    }
}
