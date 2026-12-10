package com.spyou.watch_app

import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.RectF
import android.graphics.RenderEffect
import android.graphics.Shader
import android.os.Build
import android.os.Handler
import android.os.SystemClock
import android.view.TextureView
import android.view.View
import kotlin.math.roundToInt

/** Samples only the existing playback texture. Each effect view shows the
 * portion aligned behind its dock, with controls drawn above the effect. */
internal class GlassVideoBackdrop(
    private val handler: Handler,
    private val texture: () -> TextureView?,
    private val eligible: () -> Boolean,
    private val surfaces: () -> List<GlassHostLayout>,
) {
    private var bitmap: Bitmap? = null
    private var frozen = false
    private val staleHosts = mutableListOf<GlassHostLayout>()
    private var effect: RenderEffect? = null
    private var effectRadius = 0f
    private var lastCapture = -250L
    private val layers = mutableMapOf<GlassHostLayout, Layer>()
    private val videoLocation = IntArray(2)
    private val capture = Runnable { captureFrame() }

    fun refresh() {
        handler.removeCallbacks(capture)
        if (Build.VERSION.SDK_INT < 31 || !eligible()) {
            stop()
            return
        }
        if (frozen) return
        handler.postDelayed(capture, (250L - (SystemClock.uptimeMillis() - lastCapture)).coerceAtLeast(0L))
    }

    fun freeze() {
        frozen = true
        handler.removeCallbacks(capture)
    }

    fun resume() {
        frozen = false
        refresh()
    }

    fun stop() {
        frozen = false
        handler.removeCallbacks(capture)
        for (host in layers.keys) host.setBackdrop(null)
        layers.clear()
        bitmap?.recycle()
        bitmap = null
    }

    private fun captureFrame() {
        if (Build.VERSION.SDK_INT < 31 || !eligible()) {
            stop()
            return
        }
        if (frozen) return
        val view = texture()?.takeIf { it.isAvailable && it.width > 0 && it.height > 0 }
        if (view == null) {
            stop()
            return
        }
        lastCapture = SystemClock.uptimeMillis()
        val scale = minOf(1f, 320f / maxOf(view.width, view.height))
        val width = (view.width * scale).roundToInt().coerceAtLeast(1)
        val height = (view.height * scale).roundToInt().coerceAtLeast(1)
        if (bitmap?.width != width || bitmap?.height != height) {
            stop()
            bitmap = Bitmap.createBitmap(width, height, Bitmap.Config.ARGB_8888)
        }
        val buffer = checkNotNull(bitmap)
        if (runCatching { view.getBitmap(buffer) }.getOrNull() == null) {
            stop()
            return
        }
        val radius = 18f * view.resources.displayMetrics.density
        if (effectRadius != radius || effect == null) {
            effectRadius = radius
            effect = RenderEffect.createBlurEffect(radius, radius, Shader.TileMode.CLAMP)
            for (layer in layers.values) layer.setRenderEffect(effect)
        }
        view.getLocationOnScreen(videoLocation)
        staleHosts.clear()
        for (host in layers.keys) {
            if (!host.isShown) staleHosts.add(host)
        }
        for (host in staleHosts) {
            layers.remove(host)
            host.setBackdrop(null)
        }
        staleHosts.clear()
        for (host in surfaces()) {
            if (!host.isShown) continue
            val layer = layers.getOrPut(host) {
                Layer(host) { bitmap }.also {
                    it.setRenderEffect(effect)
                    host.setBackdrop(it)
                }
            }
            layer.update(view, videoLocation)
        }
        refresh()
    }

    internal class Layer(host: GlassHostLayout, private val bitmap: () -> Bitmap?) : View(host.context) {
        private val paint = Paint(Paint.FILTER_BITMAP_FLAG)
        private val destination = RectF()
        private val location = IntArray(2)
        private val origin = IntArray(2)
        private var videoWidth = 0
        private var videoHeight = 0

        init {
            importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO
            outlineProvider = object : android.view.ViewOutlineProvider() {
                override fun getOutline(view: View, outline: android.graphics.Outline) {
                    outline.setRoundRect(0, 0, view.width, view.height, view.height / 2f)
                }
            }
            clipToOutline = true
            alpha = 1f
        }

        fun update(texture: TextureView, videoLocation: IntArray) {
            origin[0] = videoLocation[0]
            origin[1] = videoLocation[1]
            videoWidth = texture.width
            videoHeight = texture.height
            invalidate()
        }

        override fun onDraw(canvas: Canvas) {
            getLocationOnScreen(location)
            val x = (origin[0] - location[0]).toFloat()
            val y = (origin[1] - location[1]).toFloat()
            destination.set(x, y, x + videoWidth, y + videoHeight)
            val frame = bitmap() ?: return
            canvas.drawBitmap(frame, null, destination, paint)
        }
    }
}
