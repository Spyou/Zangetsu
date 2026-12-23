package com.spyou.watch_app

import android.animation.ObjectAnimator
import android.animation.PropertyValuesHolder
import android.animation.ValueAnimator
import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.util.AttributeSet
import android.widget.FrameLayout
import android.widget.ImageView
import java.io.ByteArrayOutputStream
import java.net.HttpURLConnection
import java.net.URL

internal fun ImageView.loadPlaybackArtwork(
    url: String?,
    headers: Map<String, String> = emptyMap(),
    onFailed: () -> Unit = {},
    onLoaded: () -> Unit = {},
) {
    if (url.isNullOrBlank()) return
    tag = url
    Thread {
        val bitmap = readPlaybackArtwork(url, headers)
        post {
            if (isAttachedToWindow && tag == url) {
                if (bitmap == null) {
                    onFailed()
                } else {
                    setImageBitmap(bitmap)
                    onLoaded()
                }
            }
        }
    }.start()
}

internal fun EpisodeCardView.loadArtwork(url: String?, headers: Map<String, String>) {
    tag = url // a slow picture for an earlier episode is dropped
    if (url.isNullOrBlank()) return
    Thread {
        val bitmap = readPlaybackArtwork(url, headers) ?: return@Thread
        post { if (tag == url) setArtwork(android.graphics.drawable.BitmapDrawable(resources, bitmap)) }
    }.start()
}

private fun readPlaybackArtwork(url: String, headers: Map<String, String>): Bitmap? = runCatching {
    val connection = URL(url).openConnection() as HttpURLConnection
    try {
        if (headers.isNotEmpty()) connection.instanceFollowRedirects = false
        connection.connectTimeout = 5_000
        connection.readTimeout = 5_000
        for ((key, value) in headers) connection.setRequestProperty(key, value)
        val bytes = connection.inputStream.use { input ->
            val output = ByteArrayOutputStream()
            val buffer = ByteArray(8192)
            while (true) {
                val count = input.read(buffer)
                if (count < 0) break
                if (output.size() + count > 4 * 1024 * 1024) return@runCatching null
                output.write(buffer, 0, count)
            }
            output.toByteArray()
        }
        decodePlaybackArtwork(bytes)
    } finally {
        connection.disconnect()
    }
}.getOrNull()

/** The picture the app already has on disk, so there is nothing to wait for. */
internal fun readPlaybackArtworkFile(path: String): Bitmap? =
    runCatching { decodePlaybackArtwork(java.io.File(path).readBytes()) }.getOrNull()

private fun decodePlaybackArtwork(bytes: ByteArray): Bitmap? {
    val options = BitmapFactory.Options().apply { inJustDecodeBounds = true }
    BitmapFactory.decodeByteArray(bytes, 0, bytes.size, options)
    if (options.outWidth <= 0 || options.outHeight <= 0) return null
    options.inJustDecodeBounds = false
    options.inSampleSize = 1
    while (maxOf(options.outWidth, options.outHeight) / options.inSampleSize > 1080) {
        options.inSampleSize *= 2
    }
    return BitmapFactory.decodeByteArray(bytes, 0, bytes.size, options)
}

class PlaybackTitlePulse @JvmOverloads constructor(
    context: Context,
    attrs: AttributeSet? = null,
) : FrameLayout(context, attrs) {
    private var pulse: ObjectAnimator? = null

    /** The mark fades in after a short beat, then breathes slowly (1.0 -> 1.04
     *  over two seconds). It is drawn once and only scaled by the GPU. */
    fun startPulse() {
        stopPulse()
        if (android.os.Build.VERSION.SDK_INT >= 26 && !ValueAnimator.areAnimatorsEnabled()) return
        alpha = 0f
        animate().alpha(1f).setStartDelay(400).setDuration(700).start()
        pulse = ObjectAnimator.ofPropertyValuesHolder(
            this,
            PropertyValuesHolder.ofFloat(SCALE_X, 1f, 1.04f),
            PropertyValuesHolder.ofFloat(SCALE_Y, 1f, 1.04f),
        ).apply {
            duration = 2_000
            interpolator = android.view.animation.LinearInterpolator()
            repeatMode = ValueAnimator.REVERSE
            repeatCount = ValueAnimator.INFINITE
            start()
        }
    }

    fun stopPulse() {
        pulse?.cancel()
        pulse = null
        animate().cancel()
        alpha = 1f
        scaleX = 1f
        scaleY = 1f
    }

    override fun onDetachedFromWindow() {
        stopPulse()
        super.onDetachedFromWindow()
    }
}

/** A dip in download speed shorter than this keeps the last value on the loader. */
internal const val SPEED_HOLD_MS = 2_500L
