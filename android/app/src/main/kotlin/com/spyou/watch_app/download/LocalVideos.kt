package com.spyou.watch_app.download

import android.content.ContentUris
import android.content.Context
import android.graphics.Bitmap
import android.net.Uri
import android.os.Build
import android.provider.MediaStore
import android.util.Size
import java.io.File
import java.util.concurrent.Executors

/** The videos already on the phone, from the system's media index. */
object LocalVideos {
    /** Thumbnails decode a frame each, so only a few run at once. */
    val pool = Executors.newFixedThreadPool(3)

    fun list(context: Context): List<Map<String, Any?>> {
        val out = ArrayList<Map<String, Any?>>()
        val videos = MediaStore.Video.Media.EXTERNAL_CONTENT_URI
        context.contentResolver.query(
            videos,
            arrayOf(
                MediaStore.Video.Media._ID,
                MediaStore.Video.Media.DATA,
                MediaStore.Video.Media.SIZE,
                MediaStore.Video.Media.DURATION,
                MediaStore.Video.Media.DATE_MODIFIED,
            ),
            null,
            null,
            "${MediaStore.Video.Media.DATE_MODIFIED} DESC",
        )?.use { c ->
            while (c.moveToNext()) {
                val path = c.getString(1) ?: continue
                out.add(
                    mapOf(
                        "uri" to ContentUris.withAppendedId(videos, c.getLong(0)).toString(),
                        "path" to path,
                        "size" to c.getLong(2),
                        "durationMs" to c.getLong(3),
                        "modified" to c.getLong(4),
                    ),
                )
            }
        }
        return out
    }

    /** Path of a small JPEG for [uri], or null when the video has no frame. */
    fun thumbnail(context: Context, uri: Uri, modified: Long): String? = try {
        val id = ContentUris.parseId(uri)
        val dir = File(context.cacheDir, "local_thumbs").apply { mkdirs() }
        val file = File(dir, "${id}_$modified.jpg")
        if (!file.exists()) {
            val frame = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                context.contentResolver.loadThumbnail(uri, Size(384, 216), null)
            } else {
                @Suppress("DEPRECATION")
                MediaStore.Video.Thumbnails.getThumbnail(
                    context.contentResolver, id, MediaStore.Video.Thumbnails.MINI_KIND, null,
                )
            }
            val part = File(dir, "${file.name}.part")
            part.outputStream().use { frame!!.compress(Bitmap.CompressFormat.JPEG, 80, it) }
            part.renameTo(file)
        }
        file.path
    } catch (e: Exception) {
        null
    }
}
