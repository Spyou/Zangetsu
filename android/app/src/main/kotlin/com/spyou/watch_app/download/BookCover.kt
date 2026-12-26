package com.spyou.watch_app.download

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.net.Uri
import java.io.File
import java.io.InputStream
import java.util.UUID
import java.util.zip.ZipInputStream

/** Small cover pictures for the user's own CBZ, ZIP and EPUB files. */
object BookCover {
    private const val WIDTH = 240
    private const val MAX_BYTES = 40 * 1024 * 1024
    private val image = Regex("\\.(jpe?g|png|webp|gif|bmp|avif)$", RegexOption.IGNORE_CASE)

    /** Path of a JPEG for [uri] (an archive or one picture), or null. */
    fun of(context: Context, uri: Uri, isArchive: Boolean, modified: Long): String? = try {
        val dir = File(context.cacheDir, "local_covers").apply { mkdirs() }
        val name = UUID.nameUUIDFromBytes("$uri|$modified".toByteArray()).toString()
        val file = File(dir, "$name.jpg")
        if (!file.exists()) {
            val bytes = context.contentResolver.openInputStream(uri)!!.use {
                if (isArchive) fromArchive(it) else read(it)
            }
            val part = File(dir, "$name.part")
            part.outputStream().use { shrink(bytes!!)!!.compress(Bitmap.CompressFormat.JPEG, 82, it) }
            part.renameTo(file)
        }
        file.path
    } catch (e: Exception) {
        null
    } catch (e: OutOfMemoryError) {
        null
    }

    /** A picture called "cover" if there is one near the start, else the first.
     * Read as a stream, so a large archive isn't copied just for its cover. */
    // ponytail: "first" is the order inside the file, not page order.
    private fun fromArchive(input: InputStream): ByteArray? {
        var first: ByteArray? = null
        ZipInputStream(input.buffered()).use { zip ->
            var pictures = 0
            while (pictures < 6) {
                val entry = zip.nextEntry ?: break
                val name = entry.name
                if (entry.isDirectory || !image.containsMatchIn(name) || name.startsWith("__MACOSX")) continue
                pictures++
                if (name.contains("cover", ignoreCase = true)) return read(zip)
                if (first == null) first = read(zip)
            }
        }
        return first
    }

    private fun read(input: InputStream): ByteArray? {
        val out = java.io.ByteArrayOutputStream()
        val buffer = ByteArray(64 * 1024)
        while (true) {
            val n = input.read(buffer)
            if (n < 0) return out.toByteArray()
            out.write(buffer, 0, n)
            if (out.size() > MAX_BYTES) return null
        }
    }

    private fun shrink(bytes: ByteArray): Bitmap? {
        val options = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeByteArray(bytes, 0, bytes.size, options)
        var sample = 1
        while (options.outWidth / (sample * 2) >= WIDTH) sample *= 2
        return BitmapFactory.decodeByteArray(
            bytes, 0, bytes.size, BitmapFactory.Options().apply { inSampleSize = sample },
        )
    }
}
