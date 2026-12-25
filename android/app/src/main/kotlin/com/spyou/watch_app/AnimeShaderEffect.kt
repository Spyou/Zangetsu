package com.spyou.watch_app

import android.content.Context
import android.opengl.GLES20
import android.util.Log
import androidx.media3.common.VideoFrameProcessingException
import androidx.media3.common.util.GlUtil
import androidx.media3.common.util.Size
import androidx.media3.common.util.UnstableApi
import androidx.media3.effect.BaseGlShaderProgram
import androidx.media3.effect.GlEffect
import androidx.media3.effect.GlShaderProgram
import java.io.File
import java.nio.ByteBuffer
import java.nio.ByteOrder
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

// Runs the bundled Anime4K shaders (mpv's user-shader format) inside ExoPlayer, so both
// players draw the same picture from the same files. Adapted from a GPL-3.0 project.

/** One `hook()` pass of an mpv user shader. */
internal data class ShaderPass(
    val binds: List<String>,
    val save: String?,
    val width: String?,
    val height: String?,
    val condition: String?,
    val body: String,
)

internal data class TexSize(val width: Int, val height: Int)

internal data class PlannedPass(val pass: ShaderPass, val binds: List<String>, val target: String, val size: TexSize)

internal data class ShaderPlan(val passes: List<PlannedPass>, val output: TexSize)

internal object UserShader {
    const val MAIN = "MAIN"
    private const val HOOKED = "HOOKED"

    fun parse(source: String): List<ShaderPass> {
        val passes = mutableListOf<ShaderPass>()
        val directives = mutableListOf<Pair<String, String>>()
        val body = StringBuilder()
        fun flush() {
            if (directives.isNotEmpty() && body.isNotBlank()) passes += build(directives, body.toString())
            directives.clear()
            body.setLength(0)
        }
        for (line in source.lineSequence()) {
            val text = line.trim()
            if (text.startsWith("//!")) {
                if (body.isNotBlank()) flush()
                directives += text.drop(3).substringBefore(' ') to text.substringAfter(' ', "").trim()
            } else if (directives.isNotEmpty()) {
                body.append(line).append('\n')
            }
        }
        flush()
        return passes
    }

    private fun build(directives: List<Pair<String, String>>, body: String): ShaderPass {
        fun last(name: String) = directives.lastOrNull { it.first == name }?.second
        require(last("HOOK") == MAIN) { "Only MAIN hooks are supported" }
        return ShaderPass(
            binds = directives.filter { it.first == "BIND" }.map { it.second },
            save = last("SAVE"), width = last("WIDTH"), height = last("HEIGHT"),
            condition = last("WHEN"), body = body,
        )
    }

    /** Which passes run for this video, and how big each result is. */
    fun plan(passes: List<ShaderPass>, input: TexSize, output: TexSize): ShaderPlan {
        val textures = mutableMapOf(MAIN to input)
        val planned = mutableListOf<PlannedPass>()
        for (pass in passes) {
            val lookup = { name: String, dim: Char ->
                val size = when (name) {
                    HOOKED -> textures[MAIN]
                    "OUTPUT" -> output
                    else -> textures[name]
                }
                size?.let { (if (dim == 'w') it.width else it.height).toFloat() }
            }
            if (pass.condition != null && (evaluate(pass.condition, lookup) ?: 0f) == 0f) continue
            val binds = pass.binds.map { if (it == HOOKED) MAIN else it }.distinct()
            if (binds.any { it !in textures }) continue
            val width = evaluate(pass.width ?: "HOOKED.w", lookup)?.roundToInt() ?: continue
            val height = evaluate(pass.height ?: "HOOKED.h", lookup)?.roundToInt() ?: continue
            if (width <= 0 || height <= 0) continue
            val target = pass.save?.takeUnless { it == HOOKED } ?: MAIN
            val size = TexSize(width, height)
            textures[target] = size
            planned += PlannedPass(pass, binds, target, size)
        }
        return ShaderPlan(planned, textures.getValue(MAIN))
    }

    /** mpv writes its sizes and conditions in reverse Polish notation. Null if it doesn't parse. */
    fun evaluate(expression: String, lookup: (String, Char) -> Float?): Float? {
        val stack = ArrayDeque<Float>()
        for (token in expression.trim().split(Regex("\\s+"))) {
            if (token in OPERATORS) {
                val b = stack.removeLastOrNull() ?: return null
                val a = stack.removeLastOrNull() ?: return null
                stack.addLast(when (token) {
                    "+" -> a + b
                    "-" -> a - b
                    "*" -> a * b
                    "/" -> if (b == 0f) return null else a / b
                    ">" -> if (a > b) 1f else 0f
                    else -> if (a < b) 1f else 0f
                })
            } else {
                stack.addLast(token.toFloatOrNull()
                    ?: lookup(token.substringBeforeLast('.'), token.last()) ?: return null)
            }
        }
        return stack.singleOrNull()
    }

    private val OPERATORS = setOf("+", "-", "*", "/", ">", "<")

    /** The GLSL for one pass. mpv's origin is the top left and GL's the bottom left, so y is flipped. */
    fun fragmentShader(planned: PlannedPass): String = buildString {
        append("#version 300 es\nprecision highp float;\nprecision highp int;\n")
        append("in vec2 vTexCoord;\nout vec4 fragColor;\nvec2 hookPos;\n")
        for (name in planned.binds) {
            append("uniform sampler2D ${name}_raw;\nuniform vec2 ${name}_size;\nuniform vec2 ${name}_pt;\n")
            append("#define ${name}_pos hookPos\n")
            append("#define ${name}_tex(pos) texture(${name}_raw, vec2((pos).x, 1.0 - (pos).y))\n")
            append("#define ${name}_texOff(off) ${name}_tex(${name}_pos + ${name}_pt * vec2(off))\n")
        }
        // The files read the picture with MAIN_raw because Adreno rejects mpv's own alias
        // (see anime_enhance_test.dart). Here it has to go through the flipped lookup.
        append(planned.pass.body
            .replace(Regex("\\bHOOKED_"), "MAIN_")
            .replace("MAIN_mul * texture(MAIN_raw, ", "MAIN_tex("))
        append("\nvoid main() {\n    hookPos = vec2(vTexCoord.x, 1.0 - vTexCoord.y);\n")
        append(if (planned.target == MAIN) "    fragColor = vec4(hook().rgb, 1.0);\n" else "    fragColor = hook();\n")
        append("}\n")
    }
}

/** What the effect is really doing to the current video. */
internal data class EnhanceStatus(val upscaledFrom: Int, val upscaledTo: Int, val sharpen: Boolean)

/**
 * [onStatus] gets the real result once the GPU has accepted the shaders, or null when frames
 * pass through untouched (HDR, an old GPU, a shader that failed). Called on the GL thread.
 */
@UnstableApi
internal class AnimeShaderEffect(
    private val passes: List<ShaderPass>,
    private val sharpen: Boolean,
    private val displayLong: Int,
    private val displayShort: Int,
    private val onStatus: (EnhanceStatus?) -> Unit,
) : GlEffect {
    override fun toGlShaderProgram(context: Context, useHdr: Boolean): GlShaderProgram =
        AnimeShaderProgram(passes, sharpen, displayLong, displayShort, useHdr, onStatus)

    companion object {
        private const val TAG = "AnimeShaderEffect"

        /** [paths] is mpv's `glsl-shaders` value. Null when it's empty or can't be read. */
        fun create(paths: String, displayLong: Int, displayShort: Int, onStatus: (EnhanceStatus?) -> Unit): AnimeShaderEffect? {
            if (paths.isEmpty()) return null
            return runCatching {
                AnimeShaderEffect(paths.split(':').flatMap { UserShader.parse(File(it).readText()) },
                    sharpen = "Sharpen" in paths, displayLong, displayShort, onStatus)
            }.onFailure { Log.w(TAG, "Anime4K shaders not readable, playing without them", it) }.getOrNull()
        }

        /** The plan for one video. The 2x upscale is brought back down if it overshoots what's useful. */
        fun planFor(passes: List<ShaderPass>, input: TexSize, displayLong: Int, displayShort: Int): ShaderPlan {
            val display = fit(input, displayLong, displayShort)
            val plan = UserShader.plan(passes, input, display)
            // At least 1440p, or the screen if that is sharper.
            val minimum = fit(input, 2560, 1440)
            val target = if (minimum.width > display.width) minimum else display
            val out = plan.output
            if (out.width <= input.width || (out.width <= target.width && out.height <= target.height)) return plan
            return plan.copy(output = if (target.width >= input.width) target else input)
        }

        private fun fit(input: TexSize, long: Int, short: Int): TexSize {
            if (input.width <= 0 || input.height <= 0 || long <= 0 || short <= 0) return input
            val wide = input.width >= input.height
            val scale = min((if (wide) long else short) / input.width.toFloat(),
                (if (wide) short else long) / input.height.toFloat())
            return TexSize(max(1, (input.width * scale).roundToInt()), max(1, (input.height * scale).roundToInt()))
        }
    }
}

@UnstableApi
private class AnimeShaderProgram(
    private val passes: List<ShaderPass>,
    private val sharpen: Boolean,
    private val displayLong: Int,
    private val displayShort: Int,
    private val useHdr: Boolean,
    private val onStatus: (EnhanceStatus?) -> Unit,
) : BaseGlShaderProgram(useHdr, /* texturePoolCapacity= */ 3) {

    private class Compiled(
        val program: Int, val position: Int, val samplers: List<Int>, val sizes: List<Int>, val pts: List<Int>,
        val tapOffset: Int,
    )

    private class Target(val texId: Int, val fboId: Int, val size: TexSize)

    private val quad = ByteBuffer.allocateDirect(32).order(ByteOrder.nativeOrder()).asFloatBuffer()
        .apply { put(floatArrayOf(-1f, -1f, 1f, -1f, -1f, 1f, 1f, 1f)); position(0) }

    private var input = TexSize(0, 0)
    private var plan = ShaderPlan(emptyList(), input)
    private val compiled = mutableMapOf<ShaderPass, Compiled>()
    private val targets = mutableListOf<Target?>()
    private var copy: Compiled? = null
    private var disabled = false

    override fun configure(inputWidth: Int, inputHeight: Int): Size {
        releaseTargets()
        input = TexSize(inputWidth, inputHeight)
        plan = ShaderPlan(emptyList(), input)
        if (!disabled && !useHdr && floatTexturesWork()) {
            try {
                val wanted = AnimeShaderEffect.planFor(passes, input, displayLong, displayShort)
                for (p in wanted.passes) {
                    if (p.pass !in compiled) compiled[p.pass] = compile(PASS_VERTEX, UserShader.fragmentShader(p), p.binds)
                }
                wanted.passes.forEachIndexed { i, p ->
                    // The last pass can draw straight into the player's frame.
                    val direct = i == wanted.passes.lastIndex && p.target == UserShader.MAIN && p.size == wanted.output
                    targets += if (direct) null else {
                        // The networks' in-between results go below 0 and above 1.
                        val tex = GlUtil.createTexture(p.size.width, p.size.height, p.target != UserShader.MAIN)
                        Target(tex, GlUtil.createFboForTexture(tex), p.size)
                    }
                }
                plan = wanted
            } catch (e: Exception) {
                Log.w(TAG, "Anime4K setup failed, playing without it", e)
                disabled = true
                releaseTargets()
            }
        }
        onStatus(if (plan.passes.isEmpty()) null else EnhanceStatus(
            min(input.width, input.height), min(plan.output.width, plan.output.height), sharpen))
        if (copy == null) {
            copy = try {
                compile(PASS_VERTEX, COPY_FRAGMENT, listOf(UserShader.MAIN))
            } catch (e: IllegalStateException) {
                throw VideoFrameProcessingException(e)
            }
        }
        return Size(plan.output.width, plan.output.height)
    }

    override fun drawFrame(inputTexId: Int, presentationTimeUs: Long) {
        try {
            val outputFbo = IntArray(1)
            GLES20.glGetIntegerv(GLES20.GL_FRAMEBUFFER_BINDING, outputFbo, 0)
            GLES20.glDisable(GLES20.GL_BLEND)
            val textures = mutableMapOf(UserShader.MAIN to (inputTexId to input))
            var drawn = false
            plan.passes.forEachIndexed { i, p ->
                val target = targets[i]
                GlUtil.focusFramebufferUsingCurrentContext(target?.fboId ?: outputFbo[0], p.size.width, p.size.height)
                draw(compiled.getValue(p.pass), p.binds.map { textures.getValue(it) })
                if (target == null) drawn = true else textures[p.target] = target.texId to target.size
            }
            if (!drawn) {
                val main = textures.getValue(UserShader.MAIN)
                val out = plan.output
                GlUtil.focusFramebufferUsingCurrentContext(outputFbo[0], out.width, out.height)
                // Four nearby samples when shrinking, so thin lines don't shimmer.
                val tap = if (main.second == out) 0f to 0f else 0.25f / out.width to 0.25f / out.height
                draw(checkNotNull(copy), listOf(main), tap)
            }
            GlUtil.checkGlError()
        } catch (e: GlUtil.GlException) {
            throw VideoFrameProcessingException(e, presentationTimeUs)
        }
    }

    override fun release() {
        super.release()
        try {
            releaseTargets()
            (compiled.values + listOfNotNull(copy)).forEach { GLES20.glDeleteProgram(it.program) }
            compiled.clear()
            copy = null
        } catch (e: GlUtil.GlException) {
            throw VideoFrameProcessingException(e)
        }
    }

    private fun releaseTargets() {
        for (t in targets.filterNotNull()) {
            GlUtil.deleteFbo(t.fboId)
            GlUtil.deleteTexture(t.texId)
        }
        targets.clear()
    }

    private fun draw(pass: Compiled, inputs: List<Pair<Int, TexSize>>, tap: Pair<Float, Float> = 0f to 0f) {
        GLES20.glUseProgram(pass.program)
        if (pass.tapOffset >= 0) GLES20.glUniform2f(pass.tapOffset, tap.first, tap.second)
        GLES20.glBindBuffer(GLES20.GL_ARRAY_BUFFER, 0)
        inputs.forEachIndexed { unit, (texId, size) ->
            GLES20.glActiveTexture(GLES20.GL_TEXTURE0 + unit)
            GLES20.glBindTexture(GLES20.GL_TEXTURE_2D, texId)
            GLES20.glUniform1i(pass.samplers[unit], unit)
            GLES20.glUniform2f(pass.sizes[unit], size.width.toFloat(), size.height.toFloat())
            GLES20.glUniform2f(pass.pts[unit], 1f / size.width, 1f / size.height)
        }
        GLES20.glEnableVertexAttribArray(pass.position)
        GLES20.glVertexAttribPointer(pass.position, 2, GLES20.GL_FLOAT, false, 0, quad)
        GLES20.glDrawArrays(GLES20.GL_TRIANGLE_STRIP, 0, 4)
        GLES20.glDisableVertexAttribArray(pass.position)
    }

    private fun compile(vertex: String, fragment: String, binds: List<String>): Compiled {
        val program = GLES20.glCreateProgram()
        val status = IntArray(1)
        for ((type, source) in listOf(GLES20.GL_VERTEX_SHADER to vertex, GLES20.GL_FRAGMENT_SHADER to fragment)) {
            val shader = GLES20.glCreateShader(type)
            GLES20.glShaderSource(shader, source)
            GLES20.glCompileShader(shader)
            GLES20.glGetShaderiv(shader, GLES20.GL_COMPILE_STATUS, status, 0)
            val log = if (status[0] == GLES20.GL_TRUE) null else GLES20.glGetShaderInfoLog(shader)
            GLES20.glAttachShader(program, shader)
            GLES20.glDeleteShader(shader) // Freed together with the program.
            if (log != null) {
                GLES20.glDeleteProgram(program)
                error("Shader compile failed: $log")
            }
        }
        GLES20.glLinkProgram(program)
        GLES20.glGetProgramiv(program, GLES20.GL_LINK_STATUS, status, 0)
        if (status[0] != GLES20.GL_TRUE) {
            val log = GLES20.glGetProgramInfoLog(program)
            GLES20.glDeleteProgram(program)
            error("Shader link failed: $log")
        }
        fun uniforms(suffix: String) = binds.map { GLES20.glGetUniformLocation(program, it + suffix) }
        return Compiled(program, GLES20.glGetAttribLocation(program, "aPosition"),
            uniforms("_raw"), uniforms("_size"), uniforms("_pt"), GLES20.glGetUniformLocation(program, "tapOffset"))
    }

    private fun floatTexturesWork(): Boolean {
        val version = Regex("OpenGL ES (\\d+)\\.(\\d+)").find(GLES20.glGetString(GLES20.GL_VERSION).orEmpty()) ?: return false
        val (major, minor) = version.destructured.let { (a, b) -> a.toInt() to b.toInt() }
        if (major != 3) return major > 3
        val extensions = GLES20.glGetString(GLES20.GL_EXTENSIONS).orEmpty()
        return minor >= 2 || "GL_EXT_color_buffer_half_float" in extensions || "GL_EXT_color_buffer_float" in extensions
    }

    private companion object {
        const val TAG = "AnimeShaderEffect"
        const val PASS_VERTEX = "#version 300 es\nin vec2 aPosition;\nout vec2 vTexCoord;\n" +
            "void main() {\n    vTexCoord = aPosition * 0.5 + 0.5;\n    gl_Position = vec4(aPosition, 0.0, 1.0);\n}\n"
        const val COPY_FRAGMENT = "#version 300 es\nprecision highp float;\nin vec2 vTexCoord;\nout vec4 fragColor;\n" +
            "uniform sampler2D MAIN_raw;\nuniform vec2 tapOffset;\nvoid main() {\n    fragColor = 0.25 * (\n" +
            "        texture(MAIN_raw, vTexCoord - tapOffset) + texture(MAIN_raw, vTexCoord + tapOffset) +\n" +
            "        texture(MAIN_raw, vTexCoord + vec2(tapOffset.x, -tapOffset.y)) +\n" +
            "        texture(MAIN_raw, vTexCoord + vec2(-tapOffset.x, tapOffset.y)));\n}\n"
    }
}
