package com.spyou.watch_app

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File

class FlickerFixTest {
    @get:Rule val folder = TemporaryFolder()

    private fun launch() = FlickerFix(folder.root)

    @Test
    fun offUntilTurnedOnAndRemembered() {
        assertFalse(launch().beginLaunch())
        launch().enabled = true
        assertTrue(launch().beginLaunch())
        launch().enabled = false
        assertFalse(launch().beginLaunch())
    }

    @Test
    fun staysOnAfterALaunchThatDrew() {
        launch().enabled = true
        launch().apply { assertTrue(beginLaunch()); markStarting(); markStarted() }
        assertTrue(launch().beginLaunch())
    }

    @Test
    fun turnsItselfOffAfterALaunchThatNeverDrew() {
        launch().enabled = true
        launch().apply { assertTrue(beginLaunch()); markStarting() }
        assertFalse(launch().beginLaunch())
        assertFalse(launch().enabled)
        // Turning it on again gets a fresh try.
        launch().enabled = true
        assertTrue(launch().beginLaunch())
    }

    @Test
    fun storageThatCannotBeWrittenLeavesItOffWithoutCrashing() {
        val fix = FlickerFix(File(folder.root, "missing"))
        fix.enabled = true
        fix.markStarting()
        assertFalse(fix.beginLaunch())
    }
}
