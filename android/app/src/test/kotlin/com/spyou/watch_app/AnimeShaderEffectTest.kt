package com.spyou.watch_app

import java.io.File
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** Uses the shader files the app ships, so a changed file that ExoPlayer can't run fails here. */
class AnimeShaderEffectTest {
    private val dir = generateSequence(File("").absoluteFile) { it.parentFile }
        .map { File(it, "assets/anime4k") }.first { it.isDirectory }

    private fun load(vararg names: String) = names.flatMap { UserShader.parse(File(dir, "$it.glsl").readText()) }

    private val upscale = load("Anime4K_Upscale_CNN_x2_S")
    private val quality = load("Anime4K_Restore_CNN_S", "Anime4K_Darken_HQ", "Anime4K_Thin_HQ") + upscale + load("Line_Sharpen")

    private fun plan(passes: List<ShaderPass>, w: Int, h: Int) =
        AnimeShaderEffect.planFor(passes, TexSize(w, h), 2400, 1080)

    @Test
    fun `every pass of every shader runs on 720p`() {
        assertEquals(23, quality.size)
        assertEquals(23, plan(quality, 1280, 720).passes.size)
    }

    @Test
    fun `anime is upscaled to 1440p, and 1440p is left alone`() {
        assertEquals(TexSize(2560, 1440), plan(upscale, 1280, 720).output)
        assertEquals(TexSize(2560, 1440), plan(upscale, 1920, 1080).output)
        assertEquals(TexSize(1706, 960), plan(upscale, 853, 480).output)
        assertTrue(plan(upscale, 2560, 1440).passes.isEmpty())
        assertTrue(plan(upscale, 3840, 2160).passes.isEmpty())
    }

    @Test
    fun `sharpening alone keeps the size`() {
        assertEquals(TexSize(1280, 720), plan(load("Line_Sharpen"), 1280, 720).output)
        assertEquals(TexSize(3840, 2160), plan(load("Anime4K_Restore_CNN_S", "Line_Sharpen"), 3840, 2160).output)
    }

    @Test
    fun `the picture is only read through the flipped lookup`() {
        for (p in plan(quality, 1280, 720).passes) {
            val glsl = UserShader.fragmentShader(p).lineSequence().filterNot { it.startsWith("#define ") && "_tex(pos)" in it }
            val body = glsl.joinToString("\n")
            assertFalse(body, Regex("texture\\(\\w+_raw|HOOKED|_mul").containsMatchIn(body))
        }
    }

    @Test
    fun `a broken expression is skipped, not a crash`() {
        assertNull(UserShader.evaluate("MAIN.w +") { _, _ -> 1f })
        assertNull(UserShader.evaluate("NOPE.w 2 *") { _, _ -> null })
        assertEquals(6f, UserShader.evaluate("MAIN.w 2 *") { _, _ -> 3f })
    }

    @Test
    fun `no shaders means no effect`() {
        assertNull(AnimeShaderEffect.create("", 2400, 1080) {})
    }
}
