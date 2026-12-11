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
        val options = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeByteArray(bytes, 0, bytes.size, options)
        if (options.outWidth <= 0 || options.outHeight <= 0) return@runCatching null
        options.inJustDecodeBounds = false
        options.inSampleSize = 1
        while (maxOf(options.outWidth, options.outHeight) / options.inSampleSize > 1080) {
            options.inSampleSize *= 2
        }
        BitmapFactory.decodeByteArray(bytes, 0, bytes.size, options)
    } finally {
        connection.disconnect()
    }
}.getOrNull()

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

/**
 * Sizes the loader's mark from the space it sits in: a third of the short side,
 * 56-140dp (up to 200dp on a big screen such as a TV). The Flutter loader uses
 * the same rule, so the mark is the same size in the mpv and Android players.
 */
internal fun fitLoadingMark(overlay: android.view.View) {
    val density = overlay.resources.displayMetrics.density
    overlay.addOnLayoutChangeListener { v, l, t, r, b, _, _, _, _ ->
        val shortSide = minOf(r - l, b - t)
        val maxDp = if (shortSide / density >= 500f) 200f else 140f
        val side = (shortSide * 0.34f).coerceIn(56f * density, maxDp * density).toInt()
        val mark = v.findViewById<android.view.View>(R.id.loading_mark) ?: return@addOnLayoutChangeListener
        val lp = mark.layoutParams
        if (lp.width != side || lp.height != side) {
            lp.width = side
            lp.height = side
            mark.layoutParams = lp
        }
    }
}
