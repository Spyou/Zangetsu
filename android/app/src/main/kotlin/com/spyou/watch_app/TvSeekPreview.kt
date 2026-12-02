package com.spyou.watch_app

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Color
import android.graphics.drawable.GradientDrawable
import android.media.MediaMetadataRetriever
import android.net.Uri
import android.os.Build
import android.util.Log
import android.view.Gravity
import android.view.View
import android.widget.FrameLayout
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.TextView
import java.util.concurrent.Executors

/**
 * Scrub preview for the TV player: a frame + time bubble that rides the
 * playhead while the viewer seeks with ◀ ▶. Same engine as the phone player
 * (keyframe_thumbs for http(s), MediaMetadataRetriever for local files,
 * 2 s sample buckets, latest-request-wins); no spinner animation, a plain time
 * bubble is shown until the first frame lands.
 */
internal class TvSeekPreview(private val host: FrameLayout) {
    private data class Source(val url: String, val headers: Map<String, String>, val online: Boolean)

    private val worker = Executors.newSingleThreadExecutor()
    private val cache = LinkedHashMap<Long, Bitmap>(48, .75f, true)
    private var source: Source? = null
    private var busy = false
    private var closed = false
    private var pending: Long? = null
    private var wanted: Long? = null
    private var lastSample: Long? = null
    private var lastWarm: Long? = null
    private val warmQueue = ArrayDeque<Long>()

    private val image = ImageView(host.context).apply {
        scaleType = ImageView.ScaleType.CENTER_CROP
        visibility = View.GONE
    }
    private val imageBox = FrameLayout(host.context).apply {
        background = rounded(Color.BLACK, 12)
        clipToOutline = true
        addView(image, FrameLayout.LayoutParams(-1, -1))
    }
    private val time = TextView(host.context).apply {
        background = rounded(0xCC000000.toInt(), 8)
        setTextColor(Color.WHITE)
        textSize = 15f
        setPadding(dp(10), dp(3), dp(10), dp(3))
    }
    private val card = LinearLayout(host.context).apply {
        orientation = LinearLayout.VERTICAL
        gravity = Gravity.CENTER_HORIZONTAL
        visibility = View.GONE
        addView(imageBox, LinearLayout.LayoutParams(dp(CARD_W), dp(CARD_H)).apply { bottomMargin = dp(6) })
        addView(time, LinearLayout.LayoutParams(-2, -2))
    }

    init {
        host.addView(card, FrameLayout.LayoutParams(dp(CARD_W), -2))
    }

    fun setSource(url: String?, headers: Map<String, String>?) {
        val uri = url?.let { Uri.parse(it) }
        // Loopback http (torrent / cast proxy) is skipped: range-probing it would disturb the stream.
        val loopback = uri?.host.let { it == "127.0.0.1" || it == "localhost" || it == "::1" }
        val online = !loopback && (uri?.scheme.equals("http", true) || uri?.scheme.equals("https", true))
        val next = when {
            url == null || uri == null -> null
            loopback -> null
            online -> Source(url, headers.orEmpty(), true)
            uri.scheme == "file" || uri.scheme == "content" -> Source(url, emptyMap(), false)
            url.startsWith("/") -> Source(url, emptyMap(), false)
            else -> null
        }
        if (next == source) return
        cache.clear(); warmQueue.clear(); lastSample = null; lastWarm = null
        if (source?.online == true) releaseOnline()
        source = next
        hide()
    }

    /** Decode the frame at the playhead and its neighbours ahead of the first scrub. */
    fun warm(position: Long, duration: Long) {
        val s = source ?: return
        if (!s.online || duration <= 0) return
        val center = position / SAMPLE_MS * SAMPLE_MS
        if (center == lastWarm) return
        lastWarm = center
        warmQueue.clear()
        for (t in longArrayOf(center, center + SAMPLE_MS, center - SAMPLE_MS)) {
            if (t in 0 until duration && !cache.containsKey(t)) warmQueue.addLast(t)
        }
        next()
    }

    /** [centerX] is the playhead x inside [host]; [bottomY] the top of the timeline row. */
    fun show(position: Long, label: String, centerX: Float, bottomY: Float) {
        if (closed) return
        time.text = label
        card.visibility = View.VISIBLE
        card.bringToFront()
        val w = dp(CARD_W).toFloat()
        card.x = (centerX - w / 2f).coerceIn(dp(24).toFloat(), (host.width - w - dp(24)).coerceAtLeast(0f))
        card.measure(
            View.MeasureSpec.makeMeasureSpec(dp(CARD_W), View.MeasureSpec.EXACTLY),
            View.MeasureSpec.makeMeasureSpec(0, View.MeasureSpec.UNSPECIFIED),
        )
        card.y = (bottomY - card.measuredHeight - dp(6)).coerceAtLeast(0f)
        if (source == null) { imageBox.visibility = View.GONE; return }
        imageBox.visibility = View.VISIBLE
        val sample = position / SAMPLE_MS * SAMPLE_MS
        if (sample == lastSample) return
        lastSample = sample
        wanted = sample
        val closest = cache.keys.minByOrNull { kotlin.math.abs(it - sample) }
        showBitmap(closest?.let { cache[it] })
        pending = if (closest == sample) null else sample
        next()
    }

    fun hide() {
        wanted = null; pending = null; lastSample = null
        card.visibility = View.GONE
        image.setImageBitmap(null)
        image.visibility = View.GONE
    }

    fun close() {
        closed = true
        hide()
        cache.clear(); warmQueue.clear()
        if (source?.online == true) releaseOnline()
        worker.shutdown()
    }

    private fun releaseOnline() {
        if (worker.isShutdown) return
        worker.execute { runCatching { keyframethumbs.Native.releaseThumbnailSession() } }
    }

    private fun next() {
        if (busy || closed) return
        val cur = source ?: return
        val position = pending ?: warmQueue.removeFirstOrNull() ?: return
        pending = null
        busy = true
        worker.execute {
            val bmp = runCatching { decode(cur, position) }
                .onFailure { Log.e("TvSeekPreview", "thumbnail failed at $position", it) }
                .getOrNull()
            host.post {
                busy = false
                if (closed) return@post
                if (source === cur && bmp != null) {
                    cache[position] = bmp
                    if (cache.size > 48) cache.remove(cache.keys.first())
                    if (pending == position) pending = null
                    wanted?.let { w ->
                        val closest = cache.keys.minByOrNull { kotlin.math.abs(it - w) }
                        showBitmap(closest?.let { cache[it] })
                    }
                }
                next()
            }
        }
    }

    private fun decode(s: Source, position: Long): Bitmap? {
        if (s.online) {
            val flat = s.headers.flatMap { (k, v) -> listOf(k, v) }.toTypedArray()
            val jpeg = keyframethumbs.Native.requestThumbnail(s.url, position, flat)
            return BitmapFactory.decodeByteArray(jpeg, 0, jpeg.size)
        }
        val r = MediaMetadataRetriever()
        return try {
            if (s.url.startsWith("/")) r.setDataSource(s.url) else r.setDataSource(host.context, Uri.parse(s.url))
            val mode = MediaMetadataRetriever.OPTION_CLOSEST_SYNC
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O_MR1) {
                r.getScaledFrameAtTime(position * 1000, mode, 320, 180)
            } else {
                r.getFrameAtTime(position * 1000, mode)
            }
        } finally {
            r.release()
        }
    }

    private fun showBitmap(b: Bitmap?) {
        image.setImageBitmap(b)
        image.visibility = if (b == null) View.GONE else View.VISIBLE
    }

    private fun dp(v: Int) = (v * host.resources.displayMetrics.density + .5f).toInt()

    private fun rounded(color: Int, radius: Int) = GradientDrawable().apply {
        setColor(color)
        cornerRadius = dp(radius).toFloat()
    }

    private companion object {
        const val CARD_W = 220
        const val CARD_H = 124
        const val SAMPLE_MS = 2000L
    }
}
