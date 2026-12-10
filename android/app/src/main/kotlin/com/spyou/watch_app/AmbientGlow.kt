package com.spyou.watch_app

import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.ColorFilter
import android.graphics.Matrix
import android.graphics.Paint
import android.graphics.PixelFormat
import android.graphics.RadialGradient
import android.graphics.Rect
import android.graphics.Shader
import android.graphics.drawable.Drawable
import kotlin.math.abs
import kotlin.math.roundToInt

const val LANDSCAPE_AMBIENT_INTERVAL_MS = 300L
const val LANDSCAPE_AMBIENT_LOW_RAM_INTERVAL_MS = 1_200L
const val LANDSCAPE_AMBIENT_FADE_MS = 750L
const val LANDSCAPE_AMBIENT_SCENE_CUT_FADE_MS = 480L
const val LANDSCAPE_SAMPLE_WIDTH = 16
const val LANDSCAPE_SAMPLE_HEIGHT = 10
const val LANDSCAPE_DEADBAND_DELTA = 10
const val LANDSCAPE_SCENE_CUT_DELTA = 36
const val LANDSCAPE_EMA_FACTOR = 0.35f

/** Edge-matched mood colors (including upper/lower side contour halves) for landscape ambient. */
data class AmbientEdgeColors(
    val left: Int = Color.BLACK,
    val right: Int = Color.BLACK,
    val top: Int = Color.BLACK,
    val bottom: Int = Color.BLACK,
    val leftTop: Int = left,
    val leftBottom: Int = left,
    val rightTop: Int = right,
    val rightBottom: Int = right,
)

/** Resolved ambient target colors and cross-fade duration after deadband/scene-cut filtering. */
data class AmbientEdgeTransition(
    val colors: AmbientEdgeColors,
    val durationMs: Long,
)

/** Sampling interval in landscape: 300ms on normal devices, 1200ms on low-RAM. */
fun landscapeAmbientIntervalMs(isLowRamDevice: Boolean): Long =
    if (isLowRamDevice) LANDSCAPE_AMBIENT_LOW_RAM_INTERVAL_MS else LANDSCAPE_AMBIENT_INTERVAL_MS

private fun boostMoodColor(avgR: Int, avgG: Int, avgB: Int): Int {
    val l = (avgR + avgG + avgB) / 3
    fun boost(v: Int) = (l + (v - l) * 1.5).roundToInt() + 22
    val tr = boost(avgR).coerceIn(0, 255)
    val tg = boost(avgG).coerceIn(0, 255)
    val tb = boost(avgB).coerceIn(0, 255)
    return (0xFF shl 24) or (tr shl 16) or (tg shl 8) or tb
}

/**
 * Natural-to-slightly-muted cinema tone for landscape ambient bars: preserves hue
 * with 0.96x saturation and softly compresses bright/neon peaks so bars never
 * glow brighter than the video itself.
 */
fun cinemaMoodColor(avgR: Int, avgG: Int, avgB: Int): Int {
    val l = (avgR + avgG + avgB) / 3f
    var r = (l + (avgR - l) * 0.96f).coerceIn(0f, 255f) + 6f
    var g = (l + (avgG - l) * 0.96f).coerceIn(0f, 255f) + 6f
    var b = (l + (avgB - l) * 0.96f).coerceIn(0f, 255f) + 6f
    val peak = maxOf(r, g, b)
    if (peak > 195f) {
        val scale = (195f + (peak - 195f) * 0.25f) / peak
        r *= scale
        g *= scale
        b *= scale
    }
    val mean = (r + g + b) / 3f
    if (mean > 150f) {
        val scale = (150f + (mean - 150f) * 0.35f) / mean
        r *= scale
        g *= scale
        b *= scale
    }
    return (0xFF shl 24) or
        (r.roundToInt().coerceIn(0, 255) shl 16) or
        (g.roundToInt().coerceIn(0, 255) shl 8) or
        b.roundToInt().coerceIn(0, 255)
}

private fun sampleRegionAverage(
    pixels: IntArray,
    stride: Int,
    xStart: Int,
    xEnd: Int,
    yStart: Int,
    yEnd: Int,
    cinemaTone: Boolean,
): Int {
    var r = 0L
    var g = 0L
    var b = 0L
    var n = 0L
    for (y in yStart until yEnd) {
        val rowOffset = y * stride
        for (x in xStart until xEnd) {
            val px = pixels[rowOffset + x]
            if (((px ushr 24) and 0xFF) < 128) continue
            r += (px shr 16) and 0xFF
            g += (px shr 8) and 0xFF
            b += px and 0xFF
            n++
        }
    }
    if (n == 0L) return Color.BLACK
    val ar = (r / n).toInt()
    val ag = (g / n).toInt()
    val ab = (b / n).toInt()
    return if (cinemaTone) cinemaMoodColor(ar, ag, ab) else boostMoodColor(ar, ag, ab)
}

/**
 * The frame's average color, pushed warm and lifted — same formula as the
 * Flutter player's ambientGlowColor (watch_page_info.dart): this is a mood
 * glow, not a blurred photo of the frame. [top] is the boosted color;
 * [bottom] is its darker twin (0.55x) — same pairing mpv's radial glow uses.
 */
fun ambientGlowColor(bmp: Bitmap): Pair<Int, Int> {
    if (bmp.width <= 0 || bmp.height <= 0) return Color.BLACK to Color.BLACK
    val pixels = IntArray(bmp.width * bmp.height)
    bmp.getPixels(pixels, 0, bmp.width, 0, 0, bmp.width, bmp.height)
    return ambientGlowColors(pixels)
}

/** Pure part of [ambientGlowColor], unit-testable without a Bitmap. */
fun ambientGlowColors(pixels: IntArray): Pair<Int, Int> {
    var r = 0L
    var g = 0L
    var b = 0L
    var n = 0L
    for (px in pixels) {
        if (((px ushr 24) and 0xFF) < 128) continue
        r += (px shr 16) and 0xFF
        g += (px shr 8) and 0xFF
        b += px and 0xFF
        n++
    }
    if (n == 0L) return 0xFF000000.toInt() to 0xFF000000.toInt()
    val top = boostMoodColor((r / n).toInt(), (g / n).toInt(), (b / n).toInt())
    val tr = (top shr 16) and 0xFF
    val tg = (top shr 8) and 0xFF
    val tb = top and 0xFF
    fun rgb(r0: Int, g0: Int, b0: Int) = (0xFF shl 24) or (r0 shl 16) or (g0 shl 8) or b0
    return top to rgb(
        (tr * 0.55).roundToInt(),
        (tg * 0.55).roundToInt(),
        (tb * 0.55).roundToInt(),
    )
}

/**
 * Samples the outermost ~20% left, right, top, and bottom border strips (plus
 * upper/lower vertical halves on left and right) from a tiny bitmap, reusing
 * [pixelBuffer] and reading only [cropRect] with zero per-tick allocations.
 */
fun ambientEdgeGlowColor(
    bmp: Bitmap,
    pixelBuffer: IntArray? = null,
    cropRect: IntArray? = null,
): AmbientEdgeColors {
    if (bmp.width <= 0 || bmp.height <= 0) return AmbientEdgeColors()
    val needed = bmp.width * bmp.height
    val pixels = if (pixelBuffer != null && pixelBuffer.size >= needed) {
        pixelBuffer
    } else {
        IntArray(needed)
    }
    bmp.getPixels(pixels, 0, bmp.width, 0, 0, bmp.width, bmp.height)
    val cx = cropRect?.getOrNull(0) ?: 0
    val cy = cropRect?.getOrNull(1) ?: 0
    val cw = cropRect?.getOrNull(2) ?: bmp.width
    val ch = cropRect?.getOrNull(3) ?: bmp.height
    return ambientEdgeGlowColors(pixels, bmp.width, bmp.height, cx, cy, cw, ch)
}

/** Pure part of [ambientEdgeGlowColor], unit-testable without a Bitmap. */
fun ambientEdgeGlowColors(
    pixels: IntArray,
    width: Int,
    height: Int,
    cropX: Int = 0,
    cropY: Int = 0,
    cropW: Int = width,
    cropH: Int = height,
): AmbientEdgeColors {
    if (width <= 0 || height <= 0 || pixels.size < width * height) {
        return AmbientEdgeColors()
    }
    val x0 = cropX.coerceIn(0, width - 1)
    val y0 = cropY.coerceIn(0, height - 1)
    val x1 = (cropX + cropW).coerceIn(x0 + 1, width)
    val y1 = (cropY + cropH).coerceIn(y0 + 1, height)
    val rw = x1 - x0
    val rh = y1 - y0
    val stripW = (rw * 0.20).roundToInt().coerceIn(1, rw)
    val stripH = (rh * 0.20).roundToInt().coerceIn(1, rh)
    val topEndY = if (rh > 1) y0 + rh / 2 else y1
    val bottomStartY = if (rh > 1) y0 + rh / 2 else y0
    val leftTop = sampleRegionAverage(pixels, width, x0, x0 + stripW, y0, topEndY, cinemaTone = true)
    val leftBottom = sampleRegionAverage(pixels, width, x0, x0 + stripW, bottomStartY, y1, cinemaTone = true)
    val rightTop = sampleRegionAverage(pixels, width, x1 - stripW, x1, y0, topEndY, cinemaTone = true)
    val rightBottom = sampleRegionAverage(pixels, width, x1 - stripW, x1, bottomStartY, y1, cinemaTone = true)
    return AmbientEdgeColors(
        left = sampleRegionAverage(pixels, width, x0, x0 + stripW, y0, y1, cinemaTone = true),
        right = sampleRegionAverage(pixels, width, x1 - stripW, x1, y0, y1, cinemaTone = true),
        top = sampleRegionAverage(pixels, width, x0, x1, y0, y0 + stripH, cinemaTone = true),
        bottom = sampleRegionAverage(pixels, width, x0, x1, y1 - stripH, y1, cinemaTone = true),
        leftTop = leftTop,
        leftBottom = leftBottom,
        rightTop = rightTop,
        rightBottom = rightBottom,
    )
}

/** Gently smooths rapid micro-flicker across edge color updates. */
fun smoothAmbientEdgeColors(
    previous: AmbientEdgeColors,
    target: AmbientEdgeColors,
    factor: Float = LANDSCAPE_EMA_FACTOR,
): AmbientEdgeColors {
    val t = factor.coerceIn(0f, 1f)
    fun lerpChannel(from: Int, to: Int): Int {
        val r0 = (from shr 16) and 0xFF
        val g0 = (from shr 8) and 0xFF
        val b0 = from and 0xFF
        val r1 = (to shr 16) and 0xFF
        val g1 = (to shr 8) and 0xFF
        val b1 = to and 0xFF
        val r = (r0 + (r1 - r0) * t).roundToInt().coerceIn(0, 255)
        val g = (g0 + (g1 - g0) * t).roundToInt().coerceIn(0, 255)
        val b = (b0 + (b1 - b0) * t).roundToInt().coerceIn(0, 255)
        return (0xFF shl 24) or (r shl 16) or (g shl 8) or b
    }
    return AmbientEdgeColors(
        left = lerpChannel(previous.left, target.left),
        right = lerpChannel(previous.right, target.right),
        top = lerpChannel(previous.top, target.top),
        bottom = lerpChannel(previous.bottom, target.bottom),
        leftTop = lerpChannel(previous.leftTop, target.leftTop),
        leftBottom = lerpChannel(previous.leftBottom, target.leftBottom),
        rightTop = lerpChannel(previous.rightTop, target.rightTop),
        rightBottom = lerpChannel(previous.rightBottom, target.rightBottom),
    )
}

/** Maximum per-channel RGB difference across all edge zones. */
fun maxAmbientEdgeDelta(a: AmbientEdgeColors, b: AmbientEdgeColors): Int {
    fun colorDelta(c1: Int, c2: Int): Int {
        val dr = abs(((c1 shr 16) and 0xFF) - ((c2 shr 16) and 0xFF))
        val dg = abs(((c1 shr 8) and 0xFF) - ((c2 shr 8) and 0xFF))
        val db = abs((c1 and 0xFF) - (c2 and 0xFF))
        return maxOf(dr, dg, db)
    }
    return maxOf(
        colorDelta(a.left, b.left),
        colorDelta(a.right, b.right),
        colorDelta(a.top, b.top),
        colorDelta(a.bottom, b.bottom),
        colorDelta(a.leftTop, b.leftTop),
        colorDelta(a.leftBottom, b.leftBottom),
        colorDelta(a.rightTop, b.rightTop),
        colorDelta(a.rightBottom, b.rightBottom),
    )
}

/**
 * Applies deadband (<10 ignored), EMA smoothing (10..35 over 750ms), or fast
 * scene-cut snap (>=36 over 480ms) relative to [currentTarget].
 */
fun resolveAmbientEdgeTransition(
    currentTarget: AmbientEdgeColors,
    sampled: AmbientEdgeColors,
    ready: Boolean,
    forced: Boolean = false,
): AmbientEdgeTransition? {
    if (!ready || forced) {
        return AmbientEdgeTransition(sampled, LANDSCAPE_AMBIENT_SCENE_CUT_FADE_MS)
    }
    val delta = maxAmbientEdgeDelta(currentTarget, sampled)
    if (delta < LANDSCAPE_DEADBAND_DELTA) return null
    if (delta >= LANDSCAPE_SCENE_CUT_DELTA) {
        return AmbientEdgeTransition(sampled, LANDSCAPE_AMBIENT_SCENE_CUT_FADE_MS)
    }
    return AmbientEdgeTransition(
        colors = smoothAmbientEdgeColors(currentTarget, sampled, LANDSCAPE_EMA_FACTOR),
        durationMs = LANDSCAPE_AMBIENT_FADE_MS,
    )
}

/** Average RGB channel luminance (0..255) across all four sampled edges. */
fun ambientEdgeLuminance(colors: AmbientEdgeColors): Int {
    fun lum(c: Int) = (((c shr 16) and 0xFF) + ((c shr 8) and 0xFF) + (c and 0xFF)) / 3
    return (lum(colors.left) + lum(colors.right) + lum(colors.top) + lum(colors.bottom)) / 4
}

/** Centered crop of a full-view sample that excludes letterbox/pillarbox
 * bars, so the glow averages the picture and not the black around it. */
fun videoSampleRect(viewW: Int, viewH: Int, videoW: Int, videoH: Int): IntArray {
    if (viewW <= 0 || viewH <= 0 || videoW <= 0 || videoH <= 0) {
        return intArrayOf(0, 0, viewW, viewH)
    }
    val scale = minOf(viewW.toDouble() / videoW, viewH.toDouble() / videoH)
    val w = (videoW * scale).roundToInt().coerceIn(1, viewW)
    val h = (videoH * scale).roundToInt().coerceIn(1, viewH)
    return intArrayOf((viewW - w) / 2, (viewH - h) / 2, w, h)
}

/** [color] with its own RGB kept, alpha replaced by [alpha] (0-255). */
fun withAlpha(color: Int, alpha: Int): Int =
    Color.argb(alpha, Color.red(color), Color.green(color), Color.blue(color))

/** Pure guard controlling whether landscape fullscreen ambient glow is active. */
fun shouldRunLandscapeAmbient(
    ambientEnabled: Boolean,
    isLandscape: Boolean,
    watchPage: Boolean,
    inPip: Boolean,
    docked: Boolean,
    resizeModeFit: Boolean,
    resumed: Boolean = true,
): Boolean =
    ambientEnabled &&
        isLandscape &&
        !watchPage &&
        !inPip &&
        !docked &&
        resizeModeFit &&
        resumed

/**
 * Cinema-toned multi-zone ambient glow for landscape fullscreen.
 * Anchors wide, smoothly overlapping soft elliptical radial glows along
 * left-top, left-bottom, right-top, right-bottom, top, and bottom video
 * borders, feathering with a soft 6-stop Gaussian falloff into `#000000`
 * toward the outer bezel and corners, with zero GPU blur passes.
 */
class LandscapeAmbientDrawable : Drawable() {
    private val bgPaint = Paint().apply { color = Color.BLACK }
    private val leftTopPaint = Paint(Paint.ANTI_ALIAS_FLAG or Paint.DITHER_FLAG)
    private val leftBottomPaint = Paint(Paint.ANTI_ALIAS_FLAG or Paint.DITHER_FLAG)
    private val rightTopPaint = Paint(Paint.ANTI_ALIAS_FLAG or Paint.DITHER_FLAG)
    private val rightBottomPaint = Paint(Paint.ANTI_ALIAS_FLAG or Paint.DITHER_FLAG)
    private val topPaint = Paint(Paint.ANTI_ALIAS_FLAG or Paint.DITHER_FLAG)
    private val bottomPaint = Paint(Paint.ANTI_ALIAS_FLAG or Paint.DITHER_FLAG)

    private val shaderMatrix = Matrix()
    private var leftTopShader: RadialGradient? = null
    private var leftBottomShader: RadialGradient? = null
    private var rightTopShader: RadialGradient? = null
    private var rightBottomShader: RadialGradient? = null
    private var topShader: RadialGradient? = null
    private var bottomShader: RadialGradient? = null

    var currentColors: AmbientEdgeColors = AmbientEdgeColors()
        private set

    val currentTopColor: Int
        get() = currentColors.top

    val currentBottomColor: Int
        get() = currentColors.bottom

    fun setEdgeColors(colors: AmbientEdgeColors) {
        currentColors = colors
        updateShaders()
        invalidateSelf()
    }

    fun setColors(top: Int, bottom: Int) {
        setEdgeColors(AmbientEdgeColors(left = top, right = top, top = top, bottom = bottom))
    }

    private fun edgeGradient(color: Int): RadialGradient = RadialGradient(
        0f,
        0f,
        1f,
        intArrayOf(
            withAlpha(color, 87),
            withAlpha(color, 66),
            withAlpha(color, 43),
            withAlpha(color, 23),
            withAlpha(color, 8),
            withAlpha(color, 0),
        ),
        floatArrayOf(0f, 0.18f, 0.38f, 0.60f, 0.82f, 1f),
        Shader.TileMode.CLAMP,
    )

    private fun updateShaders() {
        leftTopShader = edgeGradient(currentColors.leftTop).also { leftTopPaint.shader = it }
        leftBottomShader = edgeGradient(currentColors.leftBottom).also { leftBottomPaint.shader = it }
        rightTopShader = edgeGradient(currentColors.rightTop).also { rightTopPaint.shader = it }
        rightBottomShader = edgeGradient(currentColors.rightBottom).also { rightBottomPaint.shader = it }
        topShader = edgeGradient(currentColors.top).also { topPaint.shader = it }
        bottomShader = edgeGradient(currentColors.bottom).also { bottomPaint.shader = it }
        updateGeometry()
    }

    private fun placeRadial(
        target: RadialGradient?,
        cxFraction: Float,
        cyFraction: Float,
        rxFraction: Float,
        ryFraction: Float,
    ) {
        val g = target ?: return
        val w = bounds.width().toFloat()
        val h = bounds.height().toFloat()
        if (w <= 0f || h <= 0f) return
        shaderMatrix.reset()
        shaderMatrix.setScale(w * rxFraction, h * ryFraction)
        shaderMatrix.postTranslate(bounds.left + w * cxFraction, bounds.top + h * cyFraction)
        g.setLocalMatrix(shaderMatrix)
    }

    private fun updateGeometry() {
        if (bounds.width() <= 0 || bounds.height() <= 0) return
        placeRadial(leftTopShader, 0.14f, 0.30f, 0.44f, 0.72f)
        placeRadial(leftBottomShader, 0.14f, 0.70f, 0.44f, 0.72f)
        placeRadial(rightTopShader, 0.86f, 0.30f, 0.44f, 0.72f)
        placeRadial(rightBottomShader, 0.86f, 0.70f, 0.44f, 0.72f)
        placeRadial(topShader, 0.50f, 0.14f, 0.85f, 0.40f)
        placeRadial(bottomShader, 0.50f, 0.86f, 0.85f, 0.40f)
    }

    override fun onBoundsChange(bounds: Rect) {
        super.onBoundsChange(bounds)
        updateGeometry()
        invalidateSelf()
    }

    override fun draw(canvas: Canvas) {
        if (bounds.isEmpty) return
        if (leftTopShader == null) updateShaders()
        canvas.drawRect(bounds, bgPaint)
        canvas.drawRect(bounds, leftTopPaint)
        canvas.drawRect(bounds, leftBottomPaint)
        canvas.drawRect(bounds, rightTopPaint)
        canvas.drawRect(bounds, rightBottomPaint)
        canvas.drawRect(bounds, topPaint)
        canvas.drawRect(bounds, bottomPaint)
    }

    override fun setAlpha(alpha: Int) {
        leftTopPaint.alpha = alpha
        leftBottomPaint.alpha = alpha
        rightTopPaint.alpha = alpha
        rightBottomPaint.alpha = alpha
        topPaint.alpha = alpha
        bottomPaint.alpha = alpha
        invalidateSelf()
    }

    override fun setColorFilter(colorFilter: ColorFilter?) {
        leftTopPaint.colorFilter = colorFilter
        leftBottomPaint.colorFilter = colorFilter
        rightTopPaint.colorFilter = colorFilter
        rightBottomPaint.colorFilter = colorFilter
        topPaint.colorFilter = colorFilter
        bottomPaint.colorFilter = colorFilter
        invalidateSelf()
    }

    @Deprecated("Deprecated in Java")
    override fun getOpacity(): Int = PixelFormat.OPAQUE
}
