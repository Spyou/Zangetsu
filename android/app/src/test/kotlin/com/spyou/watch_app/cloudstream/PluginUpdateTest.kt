package com.spyou.watch_app.cloudstream

import android.app.Application
import android.content.Context
import androidx.test.core.app.ApplicationProvider
import java.io.File
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34], application = Application::class)
class PluginUpdateTest {
    private val context: Context get() = ApplicationProvider.getApplicationContext()
    private lateinit var host: PluginHost
    private lateinit var dir: File
    private lateinit var old: File
    private lateinit var new: File

    @Before
    fun setUp() {
        host = PluginHost(context)
        dir = File(context.filesDir, "cs3").apply { mkdirs() }
        old = File(dir, "Src@1@tag").withExt("old")
        new = File(dir, "Src@2@tag").withExt("new")
        // As if the old one had been loaded.
        val loaded = PluginHost::class.java.getDeclaredField("loaded").apply { isAccessible = true }
        @Suppress("UNCHECKED_CAST")
        (loaded.get(host) as MutableSet<String>).add(old.absolutePath)
    }

    private fun File.withExt(text: String) = File("$path.cs3").apply { writeText(text) }

    @Test
    fun `a new version that loads replaces the old one`() {
        assertTrue(host.replacePlugin("tag", "Src", new) { true })
        assertFalse(old.exists())
        assertEquals("new", new.readText())
    }

    @Test
    fun `a new version that does not load leaves the old one installed`() {
        val tried = mutableListOf<File>()
        assertFalse(host.replacePlugin("tag", "Src", new) { tried += it; it == old })
        assertEquals("old", old.readText())
        assertFalse(new.exists())
        assertEquals(listOf(new, old), tried)
    }

    @Test
    fun `a failed download leaves nothing behind`() {
        val missing = File(dir, "missing").toURI().toString()
        assertTrue(runCatching { RepoManager(context).download(missing, "X", 3, "r") }.isFailure)
        assertEquals(setOf(old.name, new.name), dir.list()!!.toSet())
    }
}
